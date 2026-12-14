// The four layers of is.ars.zeugwart.ARCH-001 in request order: identity (peer uid, socket name), authorisation
// (client table), capability, audit before the act. One thread per connection owns the
// connection and performs the syscalls (docs/design/language.md §6.5); shared state sits behind Mutexes.
import ZeugwartSys
import Foundation
import SystemPackage
import Synchronization

public struct BrokerConfig: Sendable {
    /// The public defaults. A build sets its own in Info.plist (scripts/build-bundle.sh:
    /// ZEUGWART_BUNDLE_ID, ZEUGWART_ADMIN_CLIENT), so an install may keep an earlier bundle id
    /// and with it the TCC grants keyed to that id.
    public static let defaultBundleIdentifier = "is.ars.zeugwart"
    public static let defaultAdminClient = "agent"
    public static let adminClientInfoKey = "ZeugwartAdminClient"

    public let home: String
    public let bundleIdentifier: String
    public let stateDirectory: String      // ~/Library/Application Support/<bundle id>
    public let logsDirectory: String       // ~/Library/Logs/<bundle id>
    public let version: String
    public let build: String
    public let adminClient: String

    public init(home: String, version: String, build: String,
                bundleIdentifier: String = BrokerConfig.defaultBundleIdentifier,
                adminClient: String = BrokerConfig.defaultAdminClient) {
        self.home = home
        self.bundleIdentifier = bundleIdentifier
        self.stateDirectory = home + "/Library/Application Support/" + bundleIdentifier
        self.logsDirectory = home + "/Library/Logs/" + bundleIdentifier
        self.version = version
        self.build = build
        self.adminClient = adminClient
    }

    /// The bundle id and admin client of the running bundle's Info.plist; the defaults outside a
    /// bundle (unit tests, `swift run`) or when a value is not one plain name. Both end up as one
    /// path component, so neither may contain a slash or be `.` / `..`.
    public static func fromInfo(bundleIdentifier: String?, adminClient: String?,
                                home: String, version: String, build: String) -> BrokerConfig {
        let id = bundleIdentifier.flatMap { isPlainName($0) ? $0 : nil }
        let admin = adminClient.flatMap { isPlainName($0) ? $0 : nil }
        return BrokerConfig(home: home, version: version, build: build,
                            bundleIdentifier: id ?? defaultBundleIdentifier,
                            adminClient: admin ?? defaultAdminClient)
    }

    static func isPlainName(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && s.utf8.count <= 255
            && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-" || $0 == "_" }
    }

    public static let tableFileName = "clients.tsv"

    public func socketPath(for client: String) -> String {
        stateDirectory + "/clients/" + client + "/sock"
    }
}

public enum Log {
    public static func line(_ message: String) {
        let stamp = Date().formatted(.iso8601)
        FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
    }
}

public struct ServeError: Error, CustomStringConvertible, Sendable {
    public let description: String
}

/// The identity decision of is.ars.zeugwart.AUTH-002, kept pure so a unit test can feed it a foreign uid.
public enum PeerIdentity {
    public static func check(peerUID: UInt32?, ownUID: UInt32) -> BrokerError? {
        guard let peerUID else { return .unauthorised("peer credential unavailable") }
        return peerUID == ownUID ? nil : .unauthorised("peer uid \(peerUID) is not the broker's uid")
    }
}

/// Connection bounds (is.ars.zeugwart.WIRE-014, is.ars.zeugwart.WIRE-015, is.ars.zeugwart.WIRE-017). Tests
/// shorten the idle timeout and set the total; the broker derives the total from its descriptor limit.
public struct ConnectionLimits: Sendable {
    public var perClient: Int
    public var idleTimeoutMs: Int32
    public var total: Int?

    public init(perClient: Int, idleTimeoutMs: Int32, total: Int? = nil) {
        self.perClient = perClient
        self.idleTimeoutMs = idleTimeoutMs
        self.total = total
    }

    public static let standard = ConnectionLimits(perClient: 32, idleTimeoutMs: 600_000)

    /// Descriptors kept free of connections: roots, the audit log, listening sockets, the table.
    public static let reservedDescriptors = 64
}

public final class Broker: Sendable {
    public let config: BrokerConfig
    public let limits: ConnectionLimits
    private let audit: AuditLog
    private let limiter = RateLimiter()
    private let connections = Mutex<[String: OpenConnections]>([:])

    private struct OpenConnections: Sendable {
        var count = 0
        var warned = false      // one log line per stretch at the cap, not one per refused connect
    }
    private let startedNs: Int64
    private let log: @Sendable (String) -> Void     // the lines a connection can cause (tests count them)
    private let quiet = Mutex<[String: Quiet]>([:])  // kind and client → when last logged

    struct Quiet: Sendable {
        var lastNs: UInt64
        var suppressed = 0
    }
    private static let logIntervalNs: UInt64 = 60_000_000_000
    private let state: Mutex<Loaded>
    private let boundPaths = Mutex<[String]>([])     // socket files to unlink on a clean exit
    private let reminderStore: any ReminderStore     // EventKit in the agent; a fake in the unit tests

    private struct Loaded: Sendable {
        var table: ClientTable
        var roots: [String: [String: Root]]     // client → root id → root
        var failures: [RootFailure]
    }

    public convenience init(config: BrokerConfig, limits: ConnectionLimits = .standard,
                            reminderStore: any ReminderStore = EventKitReminderStore()) throws(ServeError) {
        try self.init(config: config, limits: limits, table: nil, reminderStore: reminderStore)
    }

    /// `table`, when given, replaces the table file for the first load only (tests: a table the
    /// parser would refuse); a reload reads the file. `log` receives the lines a connection causes.
    init(config: BrokerConfig, limits: ConnectionLimits, table: ClientTable?,
         reminderStore: any ReminderStore = EventKitReminderStore(),
         log: @escaping @Sendable (String) -> Void = Log.line) throws(ServeError) {
        self.config = config
        self.reminderStore = reminderStore
        self.log = log
        var limits = limits
        if limits.total == nil {
            let descriptors = DescriptorLimit.raise()
            limits.total = max(limits.perClient, descriptors - ConnectionLimits.reservedDescriptors)
            Log.line("descriptor limit \(descriptors): at most \(limits.perClient) connections per client, \(limits.total ?? 0) in all")
        }
        self.limits = limits
        do {
            audit = try AuditLog(logsDirectory: config.logsDirectory)
        } catch {
            throw ServeError(description: "cannot open the audit log in \(config.logsDirectory): \(error)")
        }
        startedNs = Clock.realtimeNs()
        _ = Paths.creationMask       // read the umask now, before any connection thread exists
        let loaded = try Broker.load(config: config, table: table)
        state = Mutex(loaded)
        for f in loaded.failures { Log.line("root skipped client=\(f.client) id=\(f.id): \(f.reason)") }
        Log.line("client table: \(loaded.table.rows.count) rows, \(loaded.roots.values.map(\.count).reduce(0, +)) roots open")
    }

    // MARK: Client table

    private static func readTable(config: BrokerConfig) throws(ServeError) -> String {
        do {
            let dir = try Paths.openDirectory(absolutePath: config.stateDirectory)
            let fd = try Paths.openAt(dir, BrokerConfig.tableFileName, .readOnly)
            let info = try Paths.stat(fd)
            guard info.kind == .file, info.size <= 1 << 20 else {
                throw ServeError(description: "\(BrokerConfig.tableFileName) is not a regular file under 1 MiB")
            }
            let bytes = try Paths.read(fd, offset: 0, length: Int(info.size))
            guard let text = String(bytes: bytes, encoding: .utf8) else {
                throw ServeError(description: "\(BrokerConfig.tableFileName) is not UTF-8")
            }
            return text
        } catch let e as ServeError {
            throw e
        } catch {
            throw ServeError(description: "cannot read \(config.stateDirectory)/\(BrokerConfig.tableFileName): \(error)")
        }
    }

    /// The forbidden locations are resolved again on every load, so a secrets link created, moved
    /// or repaired after start is seen on the next reload (is.ars.zeugwart.PATH-014).
    private static func load(config: BrokerConfig, table given: ClientTable? = nil) throws(ServeError) -> Loaded {
        let table: ClientTable
        if let given {
            table = given
        } else {
            let text = try readTable(config: config)
            do { table = try ClientTable.parse(text, home: config.home) } catch {
                throw ServeError(description: "\(BrokerConfig.tableFileName) line \(error.line): \(error.description)")
            }
        }
        let forbidden = ForbiddenLocations(home: config.home, stateDirectory: config.stateDirectory)
        for p in forbidden.unresolved { Log.line("forbidden location \(p) could not be resolved: every root is refused") }
        if let first = forbidden.limitedWalks.first {
            Log.line("\(forbidden.limitedWalks.count) problem(s) inside folders that links of the forbidden locations lead to, bounded to the roots that hold them, first \(first)")
        }
        if let first = forbidden.danglingLinks.first {
            Log.line("\(forbidden.danglingLinks.count) link(s) inside the forbidden locations lead nowhere and were skipped, first \(first)")
        }
        let (roots, failures) = RootLoader.openAll(table, forbidden: forbidden)
        for r in roots {
            if let budget = r.budget { Log.line("root \(r.client):\(r.id) holds \(r.usedBytes) of its byte budget of \(budget) bytes") }
        }
        var byClient: [String: [String: Root]] = [:]
        for r in roots { byClient[r.client, default: [:]][r.id] = r }
        return Loaded(table: table, roots: byClient, failures: failures)
    }

    /// SIGHUP: re-read the table and reopen the roots. On a parse error the old table stays.
    public func reload() {
        do {
            let loaded = try Broker.load(config: config)
            state.withLock { $0 = loaded }
            for f in loaded.failures { Log.line("root skipped client=\(f.client) id=\(f.id): \(f.reason)") }
            Log.line("client table reloaded: \(loaded.table.rows.count) rows, \(loaded.roots.values.map(\.count).reduce(0, +)) roots open")
        } catch {
            Log.line("reload failed, keeping the previous table: \(error)")
        }
    }

    public var clients: [String] {
        state.withLock { $0.table.clients }
    }

    // MARK: Serving

    /// Binds one socket per client and serves until the process is terminated.
    public func serve() throws(ServeError) -> Never {
        var sockets: [ListeningSocket] = []
        var names: [String] = []
        // Client directory → the client bound into it. A second client in one directory would
        // unlink the first one's socket and be served on its path (is.ars.zeugwart.WIRE-021).
        var directories: [FileIdentity: String] = [:]
        var sharing: Set<String> = []       // clients refused on a reload, logged once
        do {
            let stateDir = try Paths.openDirectory(absolutePath: config.stateDirectory)
            if let problem = Broker.notPrivate(try Paths.stat(stateDir)) {
                throw ServeError(description: "the state directory \(problem)")
            }
            _ = try ensureDirectory(in: stateDir, "clients")
            let clientsDir = try Paths.openAt(stateDir, "clients", .directory)
            for client in clients {
                let directory = try ensureDirectory(in: clientsDir, client)
                if let other = directories[directory] {
                    throw ServeError(description: "client \(client) and client \(other) name one directory")
                }
                directories[directory] = client
                let socket = try ListeningSocket.bind(path: config.socketPath(for: client))
                sockets.append(socket)
                boundPaths.withLock { $0.append(socket.path) }
                names.append(client)
                Log.line("listening client=\(client) socket=\(socket.path)")
            }
        } catch {
            throw ServeError(description: "cannot bind sockets: \(error)")
        }
        guard !sockets.isEmpty else { throw ServeError(description: "no clients in the table, nothing to serve") }
        Log.line("serving \(config.version) build \(config.build) pid=\(getpid())")
        while true {
            // A reload (SIGHUP) may add a client; its socket is bound on the next wake-up.
            for client in clients where !names.contains(client) {
                do {
                    let stateDir = try Paths.openDirectory(absolutePath: config.stateDirectory)
                    let clientsDir = try Paths.openAt(stateDir, "clients", .directory)
                    let directory = try ensureDirectory(in: clientsDir, client)
                    if let other = directories[directory] {
                        if sharing.insert(client).inserted {
                            Log.line("cannot bind socket for new client \(client): it names the directory of client \(other)")
                        }
                        continue
                    }
                    directories[directory] = client
                    let socket = try ListeningSocket.bind(path: config.socketPath(for: client))
                    sockets.append(socket)
                    boundPaths.withLock { $0.append(socket.path) }
                    names.append(client)
                    Log.line("listening client=\(client) socket=\(socket.path)")
                } catch {
                    Log.line("cannot bind socket for new client \(client): \(error)")
                }
            }
            let ready: [Int]
            do { ready = try ListeningSocket.readyToAccept(sockets, timeoutMs: 1000) } catch {
                Log.line("poll failed: \(error)")
                continue
            }
            var outOfDescriptors = false
            for i in ready {
                let connection: Connection
                do { connection = try sockets[i].accept() } catch {
                    if error == .connectionAbort { continue }       // the peer is gone; nothing to log
                    note("accept", client: names[i], "accept failed client=\(names[i]): \(error)")
                    if error == .tooManyOpenFiles || error == .tooManyOpenFilesInSystem { outOfDescriptors = true }
                    continue
                }
                let client = names[i]
                // A peer of another uid is closed here, before it takes a slot of the client's cap:
                // one audit row, no reply (is.ars.zeugwart.AUTH-009). handle() checks again.
                if let refusal = peerRefusal(connection) {
                    recordRefusedPeer(client: client, error: refusal)
                    continue
                }
                // Over the cap the connection is closed at once (it goes out of scope), so the listen
                // queue drains and one client cannot hold every descriptor (is.ars.zeugwart.WIRE-014).
                guard admit(client) else { continue }
                let thread = Thread { [self] in
                    defer { self.release(client) }
                    self.handle(connection, client: client)
                }
                thread.stackSize = 1 << 20
                thread.start()
            }
            // poll reports the socket ready again at once while no descriptor is free: pause
            // instead of spinning (is.ars.zeugwart.WIRE-014).
            if outOfDescriptors { Thread.sleep(forTimeInterval: 0.1) }
        }
    }

    private func admit(_ client: String) -> Bool {
        let total = limits.total ?? limits.perClient
        let (admitted, warn) = connections.withLock { all -> (Bool, Bool) in
            let inAll = all.values.reduce(0) { $0 + $1.count }
            var c = all[client, default: OpenConnections()]
            defer { all[client] = c }
            if c.count < limits.perClient && inAll < total {
                c.count += 1
                c.warned = false
                return (true, false)
            }
            let first = !c.warned
            c.warned = true
            return (false, first)
        }
        if warn { note("refused", client: client, "connection refused client=\(client): at its cap of \(limits.perClient) or at \(total) in all (further refusals not logged)") }
        return admitted
    }

    private func release(_ client: String) {
        connections.withLock { all in all[client, default: OpenConnections()].count -= 1 }
    }

    /// Clean exit (is.ars.zeugwart.WIRE-003): unlinks every socket file this process bound, so a client finds no
    /// socket instead of a dead one. Called from the SIGTERM/SIGINT handler; launchd runs one
    /// instance of the agent, so no successor's socket can be at these paths yet.
    public func unlinkSockets() -> Int {
        let paths = boundPaths.withLock { $0 }
        for path in paths { Paths.removeSocketFile(absolutePath: path) }
        return paths.count
    }

    /// The directory's identity, so two names that the volume folds into one are seen. A directory
    /// found in place must be the broker's own and closed to group and others (is.ars.zeugwart.AUTH-007).
    private func ensureDirectory(in dir: borrowing OwnedFD, _ name: String) throws(ServeError) -> FileIdentity {
        do {
            try Paths.makeDirectory(in: dir, name, mode: 0o700)
        } catch {
            if error != .fileExists { throw ServeError(description: "cannot create directory \(name): \(error)") }
        }
        let info: FileInfo
        do { info = try Paths.statAt(dir, name) } catch { throw ServeError(description: "cannot stat directory \(name): \(error)") }
        guard info.kind == .dir else { throw ServeError(description: "\(name) is not a directory") }
        if let problem = Broker.notPrivate(info) { throw ServeError(description: "directory \(name) \(problem)") }
        return info.identity
    }

    /// Why a state or client directory is not private, or nil (is.ars.zeugwart.AUTH-007).
    static func notPrivate(_ info: FileInfo) -> String? {
        if info.owner != Clock.currentUID() { return "belongs to uid \(info.owner), not the broker's" }
        if info.mode & 0o077 != 0 { return "has mode \(String(info.mode, radix: 8)), open to group or others (want 700)" }
        return nil
    }

    // MARK: One connection

    private static let maxLineBytes = 96 * 1024 * 1024    // 64 MiB of base64 plus framing

    private func handle(_ connection: Connection, client: String) {
        var peerUID: UInt32?
        do { peerUID = try connection.peerUID() } catch {
            note("credential", client: client, "peer credential failed client=\(client): \(error)")
        }
        let identityError = PeerIdentity.check(peerUID: peerUID, ownUID: Clock.currentUID())
        while true {
            let line: [UInt8]?
            // An idle connection is closed after the timeout without a response (is.ars.zeugwart.WIRE-015);
            // the wait covers only the time between requests, never a request being served, and runs
            // from the end of the last answer to the end of the next line (is.ars.zeugwart.WIRE-020).
            do { line = try connection.readLine(maxBytes: Broker.maxLineBytes, timeoutMs: limits.idleTimeoutMs) } catch {
                if error != .outOfRange { return }
                respond(connection, client: client, Response(id: nil, error: .invalidRequest("line too long")))
                return
            }
            guard let line else { return }
            if line.isEmpty { continue }
            let request: Request
            do { request = try JSONLine.decodeRequest(Request.self, from: line) } catch {
                guard respond(connection, client: client, Response(id: nil, error: error)) else { return }
                continue
            }
            if let error = identityError {
                recordUnauthorised(client: client, request: request, error: error)
                respond(connection, client: client, Response(id: request.id, error: error))
                return
            }
            guard respond(connection, client: client, dispatch(request, client: client)) else { return }
        }
    }

    /// False when the answer could not be written: the peer is gone or stopped reading, and the
    /// connection ends (is.ars.zeugwart.WIRE-016). Serving on after a failed write let a client
    /// pipeline pings, which pass the rate limit and the audit, hang up, and cost the broker one
    /// stderr line per ping, without bound (deep run 3).
    @discardableResult
    private func respond(_ connection: Connection, client: String, _ response: Response) -> Bool {
        do { try connection.writeLine(JSONLine.encode(response), timeoutMs: limits.idleTimeoutMs) } catch {
            note("write", client: client, "write failed client=\(client), connection closed: \(error)")
            return false
        }
        return true
    }

    private func peerRefusal(_ connection: borrowing Connection) -> BrokerError? {
        var peerUID: UInt32?
        do { peerUID = try connection.peerUID() } catch { peerUID = nil }
        return PeerIdentity.check(peerUID: peerUID, ownUID: Clock.currentUID())
    }

    private func recordRefusedPeer(client: String, error: BrokerError) {
        let row = AuditRow(tsNs: Clock.realtimeNs(), client: client, method: "connect",
                           rootId: "-", path: "-", result: error.label)
        do { try audit.record(row) } catch { Log.line("audit write failed: \(error.message)") }
    }

    /// At most one line a minute per kind and client for what a connection can cause before the
    /// rate limit and the audit; the next line says how many were left out. One line per cycle let
    /// any process that reaches a socket grow the unrotated stderr.log without bound (deep run 4).
    private func note(_ kind: String, client: String, _ message: String) {
        // The clock is read under the lock, so the times reach the table in the order they were read.
        let left: Int? = quiet.withLock { all in Broker.admitLine(&all, key: kind + " " + client, now: Clock.monotonicNs()) }
        guard let left else { return }
        log(left > 0 ? "\(message) (\(left) like it not logged since the last one)" : message)
    }

    /// nil to leave the line out, else how many like it were left out since the last one. A time before
    /// the last line's counts as inside the interval: with the clock read before the lock, a thread that
    /// read first could come second, and `now - lastNs` on UInt64 trapped and ended the broker.
    static func admitLine(_ all: inout [String: Quiet], key: String, now: UInt64) -> Int? {
        if var q = all[key], now < q.lastNs || now - q.lastNs < logIntervalNs {
            q.suppressed += 1
            all[key] = q
            return nil
        }
        let n = all[key]?.suppressed ?? 0
        all[key] = Quiet(lastNs: now)
        return n
    }

    private func recordUnauthorised(client: String, request: Request, error: BrokerError) {
        let row = AuditRow(tsNs: Clock.realtimeNs(), client: client, method: request.method,
                           rootId: "-", path: "-", result: error.label)
        do { try audit.record(row) } catch { Log.line("audit write failed: \(error.message)") }
    }

    // MARK: Dispatch

    private func dispatch(_ request: Request, client: String) -> Response {
        // Params that are not an object are refused after the rate limit and the start row, like any other
        // refused request (is.ars.zeugwart.AUDIT-015); until then the request reads as one without params.
        let params: Params
        var paramsError: BrokerError?
        do { params = try Params(request.params) } catch {
            params = Params()
            paramsError = error
        }
        let loaded = state.withLock { $0 }
        guard !loaded.table.rows(for: client).isEmpty else {
            return Response(id: request.id, error: .unauthorised("unknown client \(client)"))
        }
        if request.method == "sys.ping" {
            if let paramsError { return Response(id: request.id, error: paramsError) }
            return Response(id: request.id, result: ping())
        }
        // Only fs rows carry max_ops_per_min; an events row's default must not lift the limit an
        // operator set on the fs rows (deep run 3, is.ars.zeugwart.FS-016).
        let rows = loaded.table.rows(for: client)
        let limit = rows.filter { $0.capability == "fs" }.map(\.caps.maxOpsPerMin).max() ?? Caps().maxOpsPerMin
        let ts = Clock.realtimeNs()
        guard limiter.admit(client: client, limit: limit, nowNs: ts) else {
            return Response(id: request.id, error: .refused("more than \(limit) requests in a minute"))
        }

        // Audit before the act (is.ars.zeugwart.AUDIT-002, is.ars.zeugwart.AUDIT-005). Which root and path a request names is read from the
        // params without resolving anything; refused paths are still logged as requested.
        var rootId = params.stringIfPresent("root")
        if request.method == "events.list" { rootId = "calendar" }
        if request.method.hasPrefix("reminders.") { rootId = "reminders" }
        var path = params.stringIfPresent("path") ?? params.stringIfPresent("from")
        // What a reminders write names: the title (the row escapes and bounds it); the completed
        // read: its since (is.ars.zeugwart.AUDIT-014).
        if request.method == "reminders.add" { path = params.stringIfPresent("title") }
        if request.method == "reminders.completed" { path = params.stringIfPresent("since").map { "since=" + $0 } }
        var pathTo: String?
        if request.method == "fs.rename" {
            // Only `from` and `to` are acted on, so only they are logged: an extra `path` must not
            // name a decoy in the row (security review 2026-10-20, AUDIT-005). The row joins them
            // with each side escaped alone (is.ars.zeugwart.AUDIT-012).
            path = params.stringIfPresent("from")
            pathTo = path == nil ? nil : params.stringIfPresent("to")
        }
        var start = AuditRow(tsNs: ts, client: client, method: request.method,
                             rootId: rootId ?? "-", path: path ?? "-", pathTo: pathTo, result: "start")
        do { try audit.record(start) } catch {
            return Response(id: request.id, error: error)
        }

        let outcome: Result<FsResult, BrokerError>
        if let paramsError {
            outcome = .failure(paramsError)
        } else if !start.pathFits {
            // The start row is written cut; nothing is performed (is.ars.zeugwart.AUDIT-011).
            outcome = .failure(.invalidParams("path too long for the audit row (\(AuditRow.maxPathBytes) bytes once escaped)"))
        } else {
            do {
                outcome = .success(try perform(request.method, params: params, client: client, loaded: loaded))
            } catch {
                outcome = .failure(error)
            }
        }

        switch outcome {
        case .success(let r):
            start.dev = r.identity?.dev
            start.ino = r.identity?.ino
            start.bytes = r.bytes
            start.result = "ok"
        case .failure(let e):
            start.result = e.label
            start.errno = e.errnoValue
        }
        do { try audit.record(start) } catch { Log.line("audit completion row failed: \(error.message)") }

        switch outcome {
        case .success(let r): return Response(id: request.id, result: r.value)
        case .failure(let e): return Response(id: request.id, error: e)
        }
    }

    private func ping() -> JSONValue {
        .object([
            "version": .string(config.version),
            "build": .string(config.build),
            "uptime_s": .int(Int((Clock.realtimeNs() - startedNs) / 1_000_000_000)),
            "capabilities": .array([.string("fs"), .string("events")]),
        ])
    }

    private func perform(_ method: String, params: Params, client: String, loaded: Loaded) throws(BrokerError) -> FsResult {
        switch method {
        case "sys.whoami":
            let roots = (loaded.roots[client] ?? [:]).values.sorted { $0.id < $1.id }.map(\.json)
            let events = loaded.table.rows(for: client).filter { $0.capability == "events" }.sorted { $0.id < $1.id }.map { row in
                JSONValue.object(["id": .string(row.id), "caps": .string(row.rawCaps),
                                  "verbs": .array(row.verbs.sorted().map { .string($0.rawValue) })])
            }
            return FsResult(value: .object([
                "client": .string(client),
                "roots": .array(roots),
                "events": .array(events),
                "capabilities": .array([.string("fs"), .string("events")]),
            ]), identity: nil, bytes: 0)
        case "sys.selftest":
            guard client == config.adminClient else { throw BrokerError.forbidden("admin client only") }
            return selftest(loaded)
        case "fs.list", "fs.stat", "fs.read", "fs.write", "fs.mkdir", "fs.remove", "fs.rename":
            return try fs(method, params: params, client: client, loaded: loaded)
        case "events.list":
            let row = try eventsRow(client, id: "calendar", verb: .list, loaded: loaded)
            return try EventsCapability.listEvents(days: try params.int("days", default: 1), cap: row.caps.maxDays)
        case "reminders.list":
            let row = try eventsRow(client, id: "reminders", verb: .list, loaded: loaded)
            let dueDays = try params.optionalInt64("due_days").map { Int(clamping: $0) }
            return try EventsCapability.listReminders(dueDays: dueDays,
                                                      skipRepeating: try params.bool("skip_repeating", default: false),
                                                      cap: row.caps.maxDueDays)
        case "reminders.add":
            let row = try eventsRow(client, id: "reminders", verb: .write, loaded: loaded)
            // A match hit answers a stored reminder's title, which is a read: `write` alone must
            // not let a client probe the open reminders (is.ars.zeugwart.TABLE-010).
            if try params.optionalString("match") != nil, !row.verbs.contains(.list) {
                throw BrokerError.forbidden("match needs verb list on reminders as well as write")
            }
            return try EventsCapability.addReminder(params, store: reminderStore)
        case "reminders.completed":
            _ = try eventsRow(client, id: "reminders", verb: .list, loaded: loaded)
            return try EventsCapability.completedReminders(params, store: reminderStore)
        default:
            throw BrokerError.methodNotFound(method)
        }
    }

    private func eventsRow(_ client: String, id: String, verb: Verb, loaded: Loaded) throws(BrokerError) -> ClientRow {
        guard let row = loaded.table.rows(for: client).first(where: { $0.capability == "events" && $0.id == id }) else {
            throw BrokerError.forbidden("events \(id) is not granted to \(client)")
        }
        guard row.verbs.contains(verb) else { throw BrokerError.forbidden("verb \(verb.rawValue) is not granted on \(id)") }
        return row
    }

    /// The broker's own process asks EventKit for both grants here, so the prompts and the TCC
    /// rows are attributed to the bundle (is.ars.zeugwart.GRANT-003, is.ars.zeugwart.GRANT-005). This is the only caller of `request`.
    private func selftest(_ loaded: Loaded) -> FsResult {
        var roots: [JSONValue] = []
        for (client, byId) in loaded.roots.sorted(by: { $0.key < $1.key }) {
            for root in byId.values.sorted(by: { $0.id < $1.id }) {
                var o: [String: JSONValue] = ["client": .string(client), "id": .string(root.id)]
                do {
                    _ = try Paths.listDirectory(root.fd)
                    o["ok"] = .bool(true)
                } catch {
                    o["ok"] = .bool(false)
                    o["errno"] = .int(Int(error.rawValue))
                }
                roots.append(.object(o))
            }
        }
        for f in loaded.failures {
            roots.append(.object(["client": .string(f.client), "id": .string(f.id), "ok": .bool(false), "reason": .string(f.reason)]))
        }
        return FsResult(value: .object([
            "roots": .array(roots),
            "events": .object(Dictionary(EventsKind.allCases.map { kind in
                let r = EventKitAccess.request(kind)
                var o: [String: JSONValue] = ["status": .string(r.status.rawValue), "granted": .bool(r.granted)]
                if let e = r.error { o["error"] = .string(e) }
                return (kind.rawValue, JSONValue.object(o))
            }, uniquingKeysWith: { first, _ in first })),
        ]), identity: nil, bytes: 0)
    }

    private func fs(_ method: String, params: Params, client: String, loaded: Loaded) throws(BrokerError) -> FsResult {
        let rootId = try params.string("root")
        guard let root = loaded.roots[client]?[rootId] else {
            throw BrokerError.forbidden("root \(rootId) is not granted to \(client)")
        }
        let verb: Verb
        switch method {
        case "fs.list": verb = .list
        case "fs.stat": verb = .stat
        case "fs.read": verb = .read
        case "fs.write": verb = .write
        case "fs.mkdir": verb = .mkdir
        case "fs.remove": verb = .remove
        default: verb = .rename
        }
        guard root.verbs.contains(verb) else {
            throw BrokerError.forbidden("verb \(verb.rawValue) is not granted on \(rootId)")
        }
        switch verb {
        case .list:
            let max = try params.int("max_entries", default: -1)
            return try FsCapability.list(root: root, path: try params.string("path"), maxEntries: max < 0 ? nil : max)
        case .stat:
            return try FsCapability.statPath(root: root, path: try params.string("path"))
        case .read:
            return try FsCapability.read(root: root, path: try params.string("path"),
                                         offset: try params.optionalInt64("offset") ?? 0,
                                         length: try params.int("len"))
        case .write:
            let b64 = try params.string("data_b64")
            guard let data = Data(base64Encoded: b64) else { throw BrokerError.invalidParams("data_b64 is not base64") }
            var mode: UInt16? = nil
            if let m = try params.optionalInt64("mode") {
                guard m >= 0, m <= 0o777 else { throw BrokerError.invalidParams("mode must be 0...0o777 (permission bits only)") }
                mode = UInt16(m)
            }
            return try FsCapability.write(root: root, path: try params.string("path"), data: Array(data),
                                          mtimeNs: try params.optionalInt64("mtime_ns"), mode: mode,
                                          ifAbsent: try params.bool("if_absent", default: false))
        case .mkdir:
            return try FsCapability.makeDirectory(root: root, path: try params.string("path"))
        case .remove:
            return try FsCapability.remove(root: root, path: try params.string("path"))
        case .rename:
            return try FsCapability.renamePath(root: root, from: try params.string("from"), to: try params.string("to"))
        }
    }
}
