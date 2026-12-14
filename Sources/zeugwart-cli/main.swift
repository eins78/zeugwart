// zeugwart-cli (is.ars.zeugwart.CLI-001): ping, whoami, selftest, fs ls|stat|cat|put|rm|mkdir|mv, mirror,
// events list, reminders list|add|completed, audit tail. Exit status is non-zero on any failure so callers can fall back.
import ZeugwartCore
import ZeugwartSys
import Darwin
import Foundation

/// Messages carry names from the broker and the mirror (a file name, an error that quotes one):
/// controls are escaped before they reach the terminal (is.ars.zeugwart.CLI-008).
func stderr(_ text: String) {
    FileHandle.standardError.write(Data((VisibleText.forTerminal(text) + "\n").utf8))
}

func fail(_ text: String, code: Int32 = 1) -> Never {
    stderr("zeugwart-cli: " + text)
    exit(code)
}

func usage() -> Never {
    stderr("""
    usage: zeugwart-cli [--client NAME] [--json] <command>
      ping                              sys.ping; exit 1 if no answer within 2 s
      whoami                            sys.whoami
      selftest                          sys.selftest (admin client only)
      fs ls <root>[:<path>]             list one directory
      fs stat <root>:<path>
      fs cat <root>:<path>              file content to stdout
      fs put <local-file> <root>:<path> whole-file replace, atomic
      fs rm <root>:<path>               regular file or empty directory
      fs mkdir <root>:<path>
      fs mv <root>:<from> <to>          within one root
      mirror <local-dir> <root>[:<sub>] [--delete] [--exclude NAME]... [--checksum] [-v]
      events list [--days N] [--render-days M]   events.list as plain text
      reminders list [--due N] [--skip-repeating] reminders.list as plain text
      reminders add --title T [--list L] [--notes N] [--match S]
                    [--arrive LAT,LON[,RADIUS] | --leave LAT,LON[,RADIUS]] [--location-title X]
                                        reminders.add; prints <existing|created>\\t<id>\\t<list>\\t<title>
      reminders completed --since ISO [--list L]
                                        reminders.completed; prints completed_at\\tid\\tlist\\ttitle, newest first
      audit tail [N]                    last N audit rows (default 20)
      raw <method> [<json-params>]      one request as given (tests)
    """)
    exit(2)
}

let home = NSHomeDirectory()
// The bundle id (and so the state directory) and the admin client come from the Info.plist of
// the bundle this executable sits in, also when it is run through the ~/.local/bin symlink
// (measured: Bundle.main does not follow the symlink, so the bundle is found from the real path).
let ownBundle: Bundle = {
    if Bundle.main.bundleIdentifier != nil { return Bundle.main }
    if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath(),
       let bundle = Bundle(url: exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()),
       bundle.bundleIdentifier != nil {
        return bundle
    }
    return Bundle.main
}()
let config = BrokerConfig.fromInfo(bundleIdentifier: ownBundle.bundleIdentifier,
                                   adminClient: ownBundle.infoDictionary?[BrokerConfig.adminClientInfoKey] as? String,
                                   home: home, version: "cli", build: "cli")
var args = Array(CommandLine.arguments.dropFirst())
var clientName = ProcessInfo.processInfo.environment["ZEUGWART_CLIENT"] ?? config.adminClient
var jsonOutput = false
while let first = args.first, first.hasPrefix("--") {
    switch first {
    case "--client":
        guard args.count >= 2 else { usage() }
        clientName = args[1]
        args.removeFirst(2)
    case "--json":
        jsonOutput = true
        args.removeFirst()
    default:
        usage()
    }
}
guard let command = args.first else { usage() }
args.removeFirst()

let socketPath = config.socketPath(for: clientName)

func connect(timeoutMs: Int32 = 60_000) -> BrokerClient {
    do { return try BrokerClient(socketPath: socketPath, timeoutMs: timeoutMs) } catch {
        fail("\(error)")
    }
}

func call(_ client: BrokerClient, _ method: String, _ params: JSONValue? = nil) -> JSONValue {
    do { return try client.call(method, params) } catch {
        fail("\(method): \(error)")
    }
}

func emit(_ value: JSONValue) {
    print(String(decoding: JSONLine.encode(value), as: UTF8.self))
}

/// "root:path" → (root, path); "root" → (root, "").
func splitTarget(_ text: String) -> (root: String, path: String) {
    guard let colon = text.firstIndex(of: ":") else { return (text, "") }
    return (String(text[..<colon]), String(text[text.index(after: colon)...]))
}

/// Reads a local file by splitting the path into directory and name, then descriptor-relative.
func readLocalFile(_ path: String) -> [UInt8] {
    let absolute = path.hasPrefix("/") ? path : WorkingDirectory.currentDirectory() + "/" + path
    guard let slash = absolute.lastIndex(of: "/") else { fail("bad path \(path)") }
    let dir = slash == absolute.startIndex ? "/" : String(absolute[..<slash])
    let name = String(absolute[absolute.index(after: slash)...])
    do {
        let root = try Root.local(directory: dir)
        let resolver = Resolver(root: root)
        let entry = try resolver.entry([name], expect: .file)
        return try Paths.read(entry.fd, offset: 0, length: Int(entry.info.size))
    } catch let e as BrokerError {
        fail("read \(path): \(e.message)")
    } catch {
        fail("read \(path): \(error)")
    }
}

enum WorkingDirectory {
    /// launchd jobs have no PWD and start in "/", so a relative path there is almost always a
    /// mistake; the kernel's answer is used, never the environment.
    static func currentDirectory() -> String {
        guard let cwd = Paths.currentDirectory() else { fail("cannot determine the working directory; use an absolute path") }
        return cwd
    }
}

switch command {
case "ping":
    let client = connect(timeoutMs: 2_000)
    emit(call(client, "sys.ping"))

case "whoami":
    emit(call(connect(), "sys.whoami"))

case "selftest":
    emit(call(connect(), "sys.selftest"))

case "fs":
    guard let sub = args.first else { usage() }
    args.removeFirst()
    let client = connect()
    switch sub {
    case "ls":
        guard let target = args.first else { usage() }
        let (root, path) = splitTarget(target)
        let result = call(client, "fs.list", .object(["root": .string(root), "path": .string(path)]))
        if jsonOutput { emit(result); break }
        for entry in result.arrayValue ?? [] {
            let name = entry["name"]?.stringValue ?? "?"
            let type = entry["type"]?.stringValue ?? "?"
            let size = entry["size"]?.intValue.map(String.init) ?? "-"
            let flag = (entry["dataless"]?.boolValue ?? false) ? " (dataless)" : ""
            print("\(type == "dir" ? "d" : type == "file" ? "-" : "?") \(size.padding(toLength: 10, withPad: " ", startingAt: 0)) \(VisibleText.forTerminal(name))\(flag)")
        }
    case "stat":
        guard let target = args.first else { usage() }
        let (root, path) = splitTarget(target)
        emit(call(client, "fs.stat", .object(["root": .string(root), "path": .string(path)])))
    case "cat":
        guard let target = args.first else { usage() }
        let (root, path) = splitTarget(target)
        let stat = call(client, "fs.stat", .object(["root": .string(root), "path": .string(path)]))
        let size = stat["size"]?.intValue ?? 0
        var offset = 0
        let out = FileHandle.standardOutput
        while offset < size {
            let len = min(16 * 1024 * 1024, size - offset)
            let reply = call(client, "fs.read", .object(["root": .string(root), "path": .string(path), "offset": .int(offset), "len": .int(len)]))
            guard let b64 = reply["data_b64"]?.stringValue, let data = Data(base64Encoded: b64) else { fail("bad read reply") }
            out.write(data)
            if data.isEmpty || (reply["eof"]?.boolValue ?? false) { break }
            offset += data.count
        }
    case "put":
        guard args.count >= 2 else { usage() }
        let bytes = readLocalFile(args[0])
        let (root, path) = splitTarget(args[1])
        emit(call(client, "fs.write", .object(["root": .string(root), "path": .string(path), "data_b64": .string(Data(bytes).base64EncodedString())])))
    case "rm":
        guard let target = args.first else { usage() }
        let (root, path) = splitTarget(target)
        emit(call(client, "fs.remove", .object(["root": .string(root), "path": .string(path)])))
    case "mkdir":
        guard let target = args.first else { usage() }
        let (root, path) = splitTarget(target)
        emit(call(client, "fs.mkdir", .object(["root": .string(root), "path": .string(path)])))
    case "mv":
        guard args.count >= 2 else { usage() }
        let (root, from) = splitTarget(args[0])
        emit(call(client, "fs.rename", .object(["root": .string(root), "from": .string(from), "to": .string(args[1])])))
    default:
        usage()
    }

case "mirror":
    guard args.count >= 2 else { usage() }
    let localDirectory = args[0].hasPrefix("/") ? args[0] : WorkingDirectory.currentDirectory() + "/" + args[0]
    let (root, sub) = splitTarget(args[1])
    var options = MirrorOptions()
    var rest = Array(args.dropFirst(2))
    while let flag = rest.first {
        rest.removeFirst()
        switch flag {
        case "--delete": options.delete = true
        case "--checksum": options.checksum = true
        case "-v", "--verbose": options.verbose = true
        case "--exclude":
            guard let name = rest.first else { usage() }
            rest.removeFirst()
            options.excludes.append(name)
        default: usage()
        }
    }
    var trimmed = localDirectory
    while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
    let client = connect(timeoutMs: 120_000)
    do {
        let report = try Mirror.run(client: client, localDirectory: trimmed, rootId: root, sub: sub.isEmpty ? nil : sub,
                                    options: options, log: { stderr($0) })
        print("mirror \(trimmed) -> \(args[1]): \(report.summary)")
        for f in report.failures { stderr("  failed: \(f)") }
        exit(report.failures.isEmpty ? 0 : 1)
    } catch {
        fail("mirror: \(error.message)")
    }

case "events":
    guard args.first == "list" else { usage() }
    var days = 1
    var renderDays: Int?
    var rest = Array(args.dropFirst())
    while let flag = rest.first {
        rest.removeFirst()
        switch flag {
        case "--days":
            guard let v = rest.first, let n = Int(v), n > 0 else { usage() }
            days = n; rest.removeFirst()
        case "--render-days":
            guard let v = rest.first, let n = Int(v) else { usage() }
            renderDays = n; rest.removeFirst()
        default: usage()
        }
    }
    let now = Date()
    let result = call(connect(timeoutMs: 30_000), "events.list", .object(["days": .int(days)]))
    if jsonOutput { emit(result); break }
    let events = (result.arrayValue ?? []).compactMap(EventsCapability.event(from:))
    let rendered = EventsRender.calendarText(events, days: days, renderDays: renderDays, now: now)
    FileHandle.standardOutput.write(Data(rendered.stdout.utf8))
    if !rendered.stderr.isEmpty { FileHandle.standardError.write(Data(rendered.stderr.utf8)) }

case "reminders" where args.first == "add":
    let params: JSONValue
    do { params = try RemindersCLI.addParams(Array(args.dropFirst())) } catch {
        stderr("zeugwart-cli: reminders add: \(error)")
        usage()
    }
    // Up to three EventKit steps (lists, match, save), each bounded at 25 s by the broker.
    let result = call(connect(timeoutMs: 90_000), "reminders.add", params)
    if jsonOutput { emit(result); break }
    guard let line = RemindersCLI.addLine(result) else { fail("reminders add: unexpected reply") }
    print(line)

case "reminders" where args.first == "completed":
    let params: JSONValue
    do { params = try RemindersCLI.completedParams(Array(args.dropFirst())) } catch {
        stderr("zeugwart-cli: reminders completed: \(error)")
        usage()
    }
    let result = call(connect(timeoutMs: 60_000), "reminders.completed", params)
    if jsonOutput { emit(result); break }
    FileHandle.standardOutput.write(Data(RemindersCLI.completedLines(result).utf8))

case "reminders":
    guard args.first == "list" else { usage() }
    var params: [String: JSONValue] = [:]
    var rest = Array(args.dropFirst())
    while let flag = rest.first {
        rest.removeFirst()
        switch flag {
        case "--due":
            guard let v = rest.first, let n = Int(v) else { usage() }
            params["due_days"] = .int(n); rest.removeFirst()
        case "--skip-repeating":
            params["skip_repeating"] = .bool(true)
        default: usage()
        }
    }
    let result = call(connect(timeoutMs: 30_000), "reminders.list", .object(params))
    if jsonOutput { emit(result); break }
    let reminders = (result.arrayValue ?? []).compactMap(EventsCapability.reminder(from:))
    FileHandle.standardOutput.write(Data(EventsRender.remindersText(reminders).utf8))

case "raw":
    guard let method = args.first else { usage() }
    var params: JSONValue? = nil
    if args.count >= 2 {
        do { params = try JSONLine.decode(JSONValue.self, from: Array(args[1].utf8)) } catch { fail("params: \(error.message)") }
    }
    emit(call(connect(), method, params))

case "audit":
    guard args.first == "tail" else { usage() }
    let count = args.count >= 2 ? (Int(args[1]) ?? 20) : 20
    do {
        let dir = try Paths.openDirectory(absolutePath: config.logsDirectory)
        let fd = try Paths.openAt(dir, AuditLog.fileName, .readOnly)
        let info = try Paths.stat(fd)
        let window = min(info.size, 1 << 20)
        let bytes = try Paths.read(fd, offset: info.size - window, length: Int(window))
        let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
        // Rows written before is.ars.zeugwart.AUDIT-013 may hold C1 and bidi controls raw.
        for line in lines.suffix(count) { print(VisibleText.forTerminal(String(line))) }
    } catch {
        fail("audit: \(error)")
    }

default:
    usage()
}
