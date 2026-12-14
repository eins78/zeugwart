import Testing
import Foundation
import ZeugwartSys
import SystemPackage
@testable import ZeugwartCore

// Fixtures live under /private/tmp (a real directory; /tmp is a symlink and O_NOFOLLOW_ANY
// refuses it). They are created by a shell, because Tests may not use path-string file APIs
// either (gate 2 scans Tests).
enum Fixture {
    /// One private directory per test run, made by mktemp (mode 0700, a fresh name): a fixed name in the shared
    /// sticky /private/tmp could hold a tree another local user planted (deep run 6).
    static let base: String = {
        let p = Process()
        let out = Pipe()
        p.launchPath = "/usr/bin/mktemp"
        p.arguments = ["-d", "/private/tmp/zeugwart-tests.XXXXXX"]
        p.standardOutput = out
        // A path that cannot be created: the fixtures fail loudly and never fall back to a fixed name.
        do { try p.run() } catch { return "/nonexistent/zeugwart-tests" }
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    /// A second private directory with a short name, for the fake homes of the broker tests: the socket path holds 103
    /// bytes, so the home must stay short (is.ars.zeugwart.WIRE-003). Fresh per run, mode 0700, like `base` (deep run 7).
    static let shortBase: String = {
        let p = Process()
        let out = Pipe()
        p.launchPath = "/usr/bin/mktemp"
        p.arguments = ["-d", "/private/tmp/zw.XXXXXX"]
        p.standardOutput = out
        do { try p.run() } catch { return "/nonexistent/zw" }
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    /// A setup script that fails ends the test: what comes after would run on a tree that was not made.
    struct SetupFailed: Error, CustomStringConvertible {
        let status: Int32
        var description: String { "fixture script failed with status \(status)" }
    }

    static func make(_ name: String, _ script: String) throws -> String {
        let dir = "\(base)/\(name)-\(getpid())"
        let p = Process()
        p.launchPath = "/bin/sh"
        p.arguments = ["-c", "rm -rf '\(dir)' && mkdir -p '\(dir)' && cd '\(dir)' && \(script)"]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SetupFailed(status: p.terminationStatus) }
        return dir
    }

    static func root(_ dir: String) throws -> Root {
        try Root.local(directory: dir)
    }

    /// Runs a shell script inside an existing fixture directory (no wipe).
    static func run(in dir: String, _ script: String) throws {
        let p = Process()
        p.launchPath = "/bin/sh"
        p.arguments = ["-c", "cd '\(dir)' && \(script)"]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SetupFailed(status: p.terminationStatus) }
    }
}

@Suite struct GateTests {
    @Test func gatesPass() throws {
        let p = Process()
        p.launchPath = "/bin/bash"
        p.arguments = ["tests/gates.sh"]
        p.currentDirectoryPath = String(#filePath).components(separatedBy: "/Tests/")[0]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus == 0, Comment(rawValue: text))
    }
}

@Suite struct OwnedFDTests {
    @Test func closesExactlyOnceAtScopeExit() throws {
        var raw: Int32 = -1
        var original = FileIdentity(dev: 0, ino: 0)
        do {
            let fd = try Paths.openDirectory(absolutePath: "/private/tmp")
            raw = fd.withRaw { (d: Int32) -> Int32 in d }
            original = try Paths.stat(fd).identity
            #expect(fcntl(raw, F_GETFD) >= 0)
        }
        // Suites run in parallel, so the number may already belong to another test's open; then
        // the descriptor behind it is a different file, which proves the close just as well.
        if let now = Paths.identity(ofRawDescriptor: raw) {
            #expect(now != original, "the number was not closed")
        } else {
            #expect(errno == EBADF)
        }
    }

    @Test func takeEndsTheValueWithoutClosing() throws {
        let fd = try Paths.openDirectory(absolutePath: "/private/tmp")
        let raw = fd.take()
        #expect(fcntl(raw, F_GETFD) >= 0)
        _ = close(raw)
    }

    @Test func refusesSymlinkedSpelling() {
        #expect(throws: Errno.self) {
            let fd = try Paths.openDirectory(absolutePath: "/tmp")
            _ = fd.take()
        }
    }
}

@Suite struct RelativePathTests {
    @Test func acceptsPlainRelativePaths() throws {
        #expect(try RelativePath.components("") == [])
        #expect(try RelativePath.components("a/b/c.md") == ["a", "b", "c.md"])
    }

    @Test func refusesEscapes() {
        for bad in ["/etc/passwd", "../x", "a/../b", "a//b", "a/", "./a", "a/.", "a\u{0}b", "a\r\nb", "a\u{1}b", "a\u{7f}"] {
            #expect(throws: BrokerError.self, "\(bad)") { try RelativePath.components(bad) }
        }
    }
}

@Suite struct ClientTableTests {
    @Test func parsesTheCommittedTable() throws {
        let text = """
        client\tcapability\tid\ttarget\tverbs\tcaps
        agent\tfs\tvault\t~/Library/Mobile Documents/iCloud~md~obsidian/Documents/vault\tlist,stat,read,write,mkdir,remove,rename\t
        agent\tfs\tarchive\t~/Documents/archive\tlist,stat,read,write,mkdir,remove,rename\tmax_write_bytes=256MiB
        agent\tevents\tcalendar\t-\tlist\tdays<=14
        """
        let table = try ClientTable.parse(text, home: "/Users/x")
        #expect(table.rows.count == 3)
        #expect(table.clients == ["agent"])
        #expect(table.rows[0].target == "/Users/x/Library/Mobile Documents/iCloud~md~obsidian/Documents/vault")
        #expect(table.rows[0].caps.maxWriteBytes == 64 << 20)
        #expect(table.rows[1].caps.maxWriteBytes == 256 << 20)
        #expect(table.rows[1].verbs == Set(Verb.allCases))
        #expect(table.rows[2].capability == "events")
    }

    @Test func refusesBadRows() {
        let bad = [
            "x\tfs\tr\t~/d\texecute\t",
            "x\tfs\tr\trelative/path\tlist\t",
            "x\tfs\tr\t~/d\tlist\tmax_entries=lots",
            "x\tfs\tr\t~/d\tlist\t\nx\tfs\tr\t~/e\tlist\t",
            "x\tmail\tr\t-\tlist\t",
        ]
        for text in bad {
            #expect(throws: TableError.self, "\(text)") { try ClientTable.parse(text, home: "/Users/x") }
        }
    }

    @Test func parsesTheExampleTable() throws {
        // clients.example.tsv at the repository root is what install.sh puts in place when no
        // table is installed; it must stay valid.
        // Read through cat, like the fixtures, because tests may not use path-string file APIs.
        let repo = (#filePath as NSString).deletingLastPathComponent + "/../.."
        let p = Process()
        let out = Pipe()
        p.launchPath = "/bin/cat"
        p.arguments = [repo + "/clients.example.tsv"]
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let table = try ClientTable.parse(text, home: "/Users/x")
        #expect(table.clients == [BrokerConfig.defaultAdminClient])
        #expect(table.rows.count == 5)
    }

    @Test func parsesSizes() {
        #expect(ClientTable.parseSize("16MiB") == 16 << 20)
        #expect(ClientTable.parseSize("6000") == 6000)
        #expect(ClientTable.parseSize("1GiB") == 1 << 30)
        #expect(ClientTable.parseSize("-1") == nil)
    }
}

@Suite struct ConfigTests {
    @Test func defaultsOutsideABundle() {
        let c = BrokerConfig.fromInfo(bundleIdentifier: nil, adminClient: nil, home: "/Users/x", version: "v", build: "b")
        #expect(c.bundleIdentifier == "is.ars.zeugwart")
        #expect(c.adminClient == "agent")
        #expect(c.stateDirectory == "/Users/x/Library/Application Support/is.ars.zeugwart")
        #expect(c.logsDirectory == "/Users/x/Library/Logs/is.ars.zeugwart")
        #expect(c.socketPath(for: "agent") == "/Users/x/Library/Application Support/is.ars.zeugwart/clients/agent/sock")
    }

    @Test func takesTheBundleValues() {
        let c = BrokerConfig.fromInfo(bundleIdentifier: "com.example.broker", adminClient: "ops", home: "/Users/x", version: "v", build: "b")
        #expect(c.stateDirectory == "/Users/x/Library/Application Support/com.example.broker")
        #expect(c.adminClient == "ops")
    }

    @Test func refusesValuesThatAreNotOneName() {
        for bad in ["", ".", "..", "a/b", "../x", "a b", "a\u{0}b"] {
            let c = BrokerConfig.fromInfo(bundleIdentifier: bad, adminClient: bad, home: "/Users/x", version: "v", build: "b")
            #expect(c.bundleIdentifier == BrokerConfig.defaultBundleIdentifier, "\(bad)")
            #expect(c.adminClient == BrokerConfig.defaultAdminClient, "\(bad)")
        }
    }
}

@Suite struct ProtocolTests {
    @Test func decodesRequestAndEncodesResponse() throws {
        let req = try JSONLine.decode(Request.self, from: Array(#"{"jsonrpc":"2.0","id":7,"method":"fs.stat","params":{"root":"r","path":"a"}}"#.utf8))
        #expect(req.method == "fs.stat")
        #expect(req.id?.intValue == 7)
        let ok = String(decoding: JSONLine.encode(Response(id: req.id, result: .object(["x": .int(1)]))), as: UTF8.self)
        #expect(ok == #"{"id":7,"jsonrpc":"2.0","result":{"x":1}}"#)
        let err = String(decoding: JSONLine.encode(Response(id: req.id, error: .other("boom", .permissionDenied))), as: UTF8.self)
        #expect(err.contains(#""code":-32000"#))
        #expect(err.contains(#""errno":1"#))
    }

    @Test func integerAtTwoToThe63IsNotAnInteger() throws {
        // 2^63 decodes as a Double (it overflows Int64) and must be refused, not trapped.
        for text in ["9223372036854775808", "1e19", "-1e19", "1.5"] {
            let v = try JSONLine.decode(JSONValue.self, from: Array(text.utf8))
            #expect(v.intValue == nil)
            #expect(v.int64Value == nil)
        }
        #expect(try JSONLine.decode(JSONValue.self, from: Array("4.0".utf8)).intValue == 4)
        let params = try Params(try JSONLine.decode(JSONValue.self, from: Array(#"{"days":9223372036854775808}"#.utf8)))
        #expect(throws: BrokerError.invalidParams("days must be an integer")) { _ = try params.int("days") }
    }

    @Test func errorCodesAreStable() {
        #expect(BrokerError.unauthorised("").code == -32001)
        #expect(BrokerError.forbidden("").code == -32002)
        #expect(BrokerError.refused("").code == -32003)
        #expect(BrokerError.auditFailed(nil).code == -32004)
        #expect(BrokerError.notFound.code == -32005)
        #expect(BrokerError.busy.code == -32006)
    }

    @Test func peerIdentity() {
        #expect(PeerIdentity.check(peerUID: 1111, ownUID: 1111) == nil)
        #expect(PeerIdentity.check(peerUID: 502, ownUID: 1111)?.code == -32001)
        #expect(PeerIdentity.check(peerUID: nil, ownUID: 1111)?.code == -32001)
    }
}

@Suite struct ForbiddenLocationTests {
    @Test func refusesForbiddenRootLocations() throws {
        let home = try Fixture.make("home", """
            mkdir -p Documents/archive .ssh/keys .claude/x .config/y \\
                     'Library/Mobile Documents/iCloud~md~obsidian/Documents/vault' Library/Keychains/k \\
                     Library/Logs/z 'Library/Application Support/is.ars.zeugwart/state'
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/Library/Application Support/is.ars.zeugwart")
        func verdict(_ path: String) throws -> String? {
            let fd = try Paths.openDirectory(absolutePath: path)
            return forbidden.check(root: fd, identity: try Paths.stat(fd).identity)
        }
        #expect(try verdict(home + "/Documents/archive") == nil)
        #expect(try verdict(home + "/Library/Mobile Documents/iCloud~md~obsidian/Documents/vault") == nil)
        #expect(try verdict(home) != nil)
        #expect(try verdict("/") != nil)
        #expect(try verdict(Fixture.base) != nil)   // contains the (fake) home
        #expect(try verdict("/private/tmp") != nil)
        #expect(try verdict(home + "/.ssh/keys") != nil)
        #expect(try verdict(home + "/.claude/x") != nil)
        #expect(try verdict(home + "/.config/y") != nil)
        #expect(try verdict(home + "/Library/Keychains/k") != nil)
        #expect(try verdict(home + "/Library/Logs/z") != nil)
        #expect(try verdict(home + "/Library/Application Support/is.ars.zeugwart/state") != nil)
    }

    @Test func aSymlinkedLocationProtectsItsTarget() throws {
        let home = try Fixture.make("home-link", """
            mkdir -p dotfiles/config/y Documents/notes Library && ln -s dotfiles/config .config
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        let fd = try Paths.openDirectory(absolutePath: home + "/dotfiles/config/y")
        #expect(forbidden.check(root: fd, identity: try Paths.stat(fd).identity) == "root lies under a forbidden location")
        let ok = try Paths.openDirectory(absolutePath: home + "/Documents/notes")
        #expect(forbidden.check(root: ok, identity: try Paths.stat(ok).identity) == nil)
    }

    @Test func anUnreadableLocationRefusesEveryRoot() throws {
        let home = try Fixture.make("home-locked", "mkdir -p .ssh Documents/notes Library && chmod 000 .ssh")
        defer { try? Fixture.run(in: home, "chmod 700 .ssh") }
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved == ["~/.ssh"])
        let fd = try Paths.openDirectory(absolutePath: home + "/Documents/notes")
        #expect(forbidden.check(root: fd, identity: try Paths.stat(fd).identity) == "forbidden location ~/.ssh could not be resolved")
    }

    @Test func anUnreadableMobileDocumentsOnlyClosesLibrary() throws {
        let home = try Fixture.make("home-icloud", "mkdir -p 'Library/Mobile Documents/x' Library/Other Documents/notes && chmod 000 'Library/Mobile Documents'")
        defer { try? Fixture.run(in: home, "chmod 700 'Library/Mobile Documents'") }
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        let notes = try Paths.openDirectory(absolutePath: home + "/Documents/notes")
        #expect(forbidden.check(root: notes, identity: try Paths.stat(notes).identity) == nil)
        let other = try Paths.openDirectory(absolutePath: home + "/Library/Other")
        #expect(forbidden.check(root: other, identity: try Paths.stat(other).identity) == "root lies under ~/Library outside Mobile Documents")
    }
}

@Suite struct ResolverTests {
    @Test func refusesSymlinkHardlinkFifoAndEscapes() throws {
        let dir = try Fixture.make("resolver", """
            mkdir -p sub/deep && echo hi > sub/file.txt && \
            ln -s /etc sub/etclink && ln -s ../../.. up && \
            touch outside-target && ln outside-target sub/hard && \
            mkfifo sub/fifo
            """)
        let root = try Fixture.root(dir + "/sub")
        let r = Resolver(root: root)
        _ = try r.entry(["file.txt"], expect: .file)
        _ = try r.entry(["deep"], expect: .dir)
        #expect(throws: BrokerError.refused("symlink in path")) { _ = try r.entry(["etclink"]).info }
        #expect(throws: BrokerError.refused("symlink in path")) { _ = try r.entry(["etclink", "passwd"]).info }
        #expect(throws: BrokerError.refused("hardlinked file")) { _ = try r.entry(["hard"]).info }
        #expect(throws: BrokerError.refused("not a regular file or directory")) { _ = try r.entry(["fifo"]).info }
        #expect(throws: BrokerError.notFound) { _ = try r.entry(["missing"]).info }
    }

    @Test func fsRoundTrip() throws {
        let dir = try Fixture.make("fs", "mkdir -p root")
        let root = try Fixture.root(dir + "/root")
        _ = try FsCapability.makeDirectory(root: root, path: "d")
        let w = try FsCapability.write(root: root, path: "d/a.txt", data: Array("hello".utf8), mtimeNs: nil, mode: 0o600, ifAbsent: true)
        #expect(try FsCapability.statPath(root: root, path: "d/a.txt").value["size"]?.intValue == 5)
        #expect(try Resolver(root: root).entry(["d", "a.txt"], expect: .file).info.mode == 0o600)
        #expect(w.bytes == 5)
        // The temp file is created owner-only, so the bits above held from the first byte on;
        // without `mode` the result is 0644 less the umask.
        let probe = try Paths.openAt(root.fd, "probe", .createExclusive)
        #expect(try Paths.stat(probe).mode == 0o600)
        try Paths.remove(in: root.fd, "probe", directory: false)
        _ = try FsCapability.write(root: root, path: "d/default.txt", data: [], mtimeNs: nil, ifAbsent: true)
        #expect(try Resolver(root: root).entry(["d", "default.txt"], expect: .file).info.mode == 0o644 & ~Paths.creationMask)
        _ = try FsCapability.remove(root: root, path: "d/default.txt")
        #expect(throws: BrokerError.refused("already exists")) {
            _ = try FsCapability.write(root: root, path: "d/a.txt", data: [], mtimeNs: nil, ifAbsent: true)
        }
        let r = try FsCapability.read(root: root, path: "d/a.txt", offset: 1, length: 10)
        #expect(r.value["data_b64"]?.stringValue == Data("ello".utf8).base64EncodedString())
        #expect(r.value["eof"]?.boolValue == true)
        let l = try FsCapability.list(root: root, path: "d", maxEntries: nil)
        #expect(l.value.arrayValue?.count == 1)
        #expect(l.value.arrayValue?[0]["name"]?.stringValue == "a.txt")
        #expect(throws: BrokerError.refused("directory not empty")) { _ = try FsCapability.remove(root: root, path: "d") }
        _ = try FsCapability.renamePath(root: root, from: "d/a.txt", to: "b.txt")
        #expect(try FsCapability.statPath(root: root, path: "b.txt").value["size"]?.intValue == 5)
        _ = try FsCapability.remove(root: root, path: "b.txt")
        _ = try FsCapability.remove(root: root, path: "d")
        #expect(try FsCapability.list(root: root, path: "", maxEntries: nil).value.arrayValue?.isEmpty == true)
        // No temp file is left behind.
        #expect(try Paths.listDirectory(root.fd).isEmpty)
    }

    @Test func capsAreEnforced() throws {
        let dir = try Fixture.make("caps", "mkdir -p root && echo x > root/f")
        let root = try Fixture.root(dir + "/root")
        #expect(throws: BrokerError.self) { _ = try FsCapability.read(root: root, path: "f", offset: 0, length: 17 << 20) }
        #expect(throws: BrokerError.self) { _ = try FsCapability.list(root: root, path: "", maxEntries: 10_001) }
        #expect(throws: BrokerError.self) { _ = try FsCapability.write(root: root, path: "g", data: [UInt8](repeating: 0, count: (64 << 20) + 1), mtimeNs: nil, ifAbsent: false) }
    }

    @Test func rateLimiter() {
        let limiter = RateLimiter()
        let t0: Int64 = 1_000_000_000_000
        for _ in 0..<5 { #expect(limiter.admit(client: "c", limit: 5, nowNs: t0)) }
        #expect(!limiter.admit(client: "c", limit: 5, nowNs: t0 + 1))
        #expect(limiter.admit(client: "c", limit: 5, nowNs: t0 + 61_000_000_000))
    }
}

@Suite struct EventsTableTests {
    @Test func parsesEventsRowsAndTheirCaps() throws {
        let text = """
        agent\tevents\tcalendar\t-\tlist\tdays<=7
        agent\tevents\treminders\t-\tlist\tdue_days<=30
        other\tevents\tcalendar\t-\tlist\t
        """
        let table = try ClientTable.parse(text, home: "/Users/x")
        #expect(table.rows[0].caps.maxDays == 7)
        #expect(table.rows[1].caps.maxDueDays == 30)
        #expect(table.rows[2].caps.maxDays == 14)
        #expect(table.rows[0].verbs == [.list])
    }

    @Test func refusesBadEventsRows() {
        let bad = [
            "x\tevents\tmail\t-\tlist\t",
            "x\tevents\tcalendar\t-\tlist,write\t",
            "x\tevents\tcalendar\t-\tlist\tdays<=15",
            "x\tevents\tcalendar\t-\tlist\tdue_days<=3",
            "x\tevents\treminders\t-\tlist\tdue_days<=31",
            "x\tevents\treminders\t-\tlist\tdays=3",
        ]
        for text in bad {
            #expect(throws: TableError.self, "\(text)") { try ClientTable.parse(text, home: "/Users/x") }
        }
    }
}

@Suite struct EventsRenderTests {
    // Fixed calendar and clock: Europe/Berlin, Tuesday 2026-10-13, at 08:00 local.
    static var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute)) ?? .distantPast
    }
    static let now = at(13, 8)

    static func weekday(_ day: Int) -> String {
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = "EEE"
        return f.string(from: at(day, 12))
    }

    @Test func emptyIsNoEvents() {
        let out = EventsRender.calendarText([], days: 1, renderDays: nil, now: Self.now, calendar: Self.cal)
        #expect(out == EventsRender.Output(stdout: "(no events)\n", stderr: ""))
    }

    @Test func todayTimedAllDayEndedAndLocation() {
        let events = [
            EventRecord(calendar: "HOME", title: "Dentist", start: Self.at(13, 10), end: Self.at(13, 11), allDay: false,
                        location: "Main Street 1\n1000 Town"),
            EventRecord(calendar: "HOME", title: "Holiday", start: Self.at(13, 0), end: Self.at(13, 23, 59), allDay: true),
            EventRecord(calendar: "WORK", title: "Early", start: Self.at(13, 6), end: Self.at(13, 7), allDay: false),
        ]
        let out = EventsRender.calendarText(events, days: 1, renderDays: nil, now: Self.now, calendar: Self.cal)
        let expected = """
        ## 2026-10-13 \(Self.weekday(13))
        - (all-day) Holiday [HOME]
        - 10:00–11:00 Dentist @ Main Street 1, 1000 Town [HOME]

        """
        #expect(out.stdout == expected)
        #expect(out.stderr == "NOTE: 1 event(s) already ended before 08:00 — omitted from today\n")
    }

    @Test func multiDaySpansAndTheBoundary() {
        // A timed event from Monday 20:00 to Wednesday 02:00 (3 days), and one ending at midnight.
        let events = [
            EventRecord(calendar: "HOME", title: "Festival", start: Self.at(12, 20), end: Self.at(14, 2), allDay: false),
            EventRecord(calendar: "HOME", title: "Late show", start: Self.at(14, 22), end: Self.at(15, 0), allDay: false),
        ]
        let out = EventsRender.calendarText(events, days: 3, renderDays: 1, now: Self.now, calendar: Self.cal)
        let expected = """
        ## 2026-10-13 \(Self.weekday(13))
        - 12.10. 20:00–02:00 Festival — day 2 of 3, until 14.10. [HOME]

        === VERIFY-ONLY — DO NOT RENDER BELOW THIS LINE ===
        These days were fetched only to check claims about future dates.
        Strip this marker and everything under it before composing output.
        ## 2026-10-14 \(Self.weekday(14))
        - 12.10. 20:00–02:00 Festival — last day (day 3 of 3) [HOME]
        - 22:00–00:00 Late show [HOME]

        """
        #expect(out.stdout == expected)
        #expect(out.stderr == "")
    }

    @Test func remindersBlocks() {
        let items = [
            ReminderRecord(list: "Household", title: "Windows", due: Self.at(13, 12), priority: 1),
            ReminderRecord(list: "Household", title: "Cellar", due: nil, priority: 9),
            ReminderRecord(list: "Projects", title: "Taxes", due: Self.at(20, 0), priority: 5),
        ]
        let expected = """
        ## Household (2 items)
        - Windows [due: 2026-10-13] [high]
        - Cellar [low]

        ## Projects (1 items)
        - Taxes [due: 2026-10-20] [medium]


        """
        #expect(EventsRender.remindersText(items, calendar: Self.cal) == expected)
    }

    @Test func skipRepeatingThreshold() {
        func r(_ f: String, _ i: Int) -> ReminderRecord {
            ReminderRecord(list: "l", title: "t", recurrence: ReminderRecord.Recurrence(frequency: f, interval: i))
        }
        #expect(EventsCapability.repeatsMoreOftenThanYearly(r("weekly", 1)))
        #expect(EventsCapability.repeatsMoreOftenThanYearly(r("daily", 1)))
        #expect(EventsCapability.repeatsMoreOftenThanYearly(r("monthly", 6)))
        #expect(!EventsCapability.repeatsMoreOftenThanYearly(r("yearly", 1)))
        #expect(!EventsCapability.repeatsMoreOftenThanYearly(r("monthly", 12)))
        #expect(!EventsCapability.repeatsMoreOftenThanYearly(r("weekly", 52)))
        #expect(!EventsCapability.repeatsMoreOftenThanYearly(r("daily", 365)))
        #expect(!EventsCapability.repeatsMoreOftenThanYearly(ReminderRecord(list: "l", title: "t")))
    }

    @Test func jsonRoundTrip() {
        let e = EventRecord(calendar: "c", title: "t", start: Self.at(13, 9), end: Self.at(13, 10), allDay: false, location: "x")
        #expect(EventsCapability.event(from: EventsCapability.json(e)) == e)
        let r = ReminderRecord(list: "l", title: "t", due: Self.at(14, 0), priority: 5,
                               recurrence: ReminderRecord.Recurrence(frequency: "weekly", interval: 2))
        #expect(EventsCapability.reminder(from: EventsCapability.json(r)) == r)
        #expect(EventsCapability.json(e)["start"]?.int64Value == Int64(Self.at(13, 9).timeIntervalSince1970))
    }

    @Test func paramBounds() {
        #expect(throws: BrokerError.invalidParams("days must be at least 1")) { _ = try EventsCapability.listEvents(days: 0, cap: 14) }
        #expect(throws: BrokerError.refused("days 8 exceeds the cap 7")) { _ = try EventsCapability.listEvents(days: 8, cap: 7) }
        #expect(throws: BrokerError.invalidParams("due_days must be at least 0")) { _ = try EventsCapability.listReminders(dueDays: -1, skipRepeating: false, cap: 30) }
        #expect(throws: BrokerError.refused("due_days 31 exceeds the cap 30")) { _ = try EventsCapability.listReminders(dueDays: 31, skipRepeating: false, cap: 30) }
    }

    @Test func absentDueDaysMeansTheCap() throws {
        let cal = Self.cal, now = Self.at(13, 9)
        let midnight = cal.startOfDay(for: now)
        #expect(try EventsCapability.dueBound(dueDays: nil, cap: 30, now: now, calendar: cal) == cal.date(byAdding: .day, value: 31, to: midnight))
        #expect(try EventsCapability.dueBound(dueDays: 0, cap: 30, now: now, calendar: cal) == cal.date(byAdding: .day, value: 1, to: midnight))
        #expect(throws: BrokerError.invalidParams("due_days must be at least 0")) { _ = try EventsCapability.dueBound(dueDays: nil, cap: -1, now: now) }
    }
}

@Suite struct AuditRowTests {
    static func fields(_ row: AuditRow) -> [String] {
        String(decoding: row.line, as: UTF8.self).dropLast().split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }

    @Test func controlScalarsAndCRLFCannotBreakTheRow() {
        let forged = "notes.md\r\n1\tagent\tfs.write\tr\tnotes.md\t-\t-\t0\trefused\t-"
        let row = AuditRow(tsNs: 1, client: "c", method: "m\u{1}", rootId: "r\\", path: forged, result: "start")
        let text = String(decoding: row.line, as: UTF8.self)
        #expect(text.filter { $0 == "\n" }.count == 1 && text.hasSuffix("\n"))
        #expect(!text.contains("\r"))
        let f = Self.fields(row)
        #expect(f.count == 10)
        #expect(f[2] == "m\\x01")
        #expect(f[3] == "r\\\\")
        #expect(f[4].hasPrefix("notes.md\\x0d\\x0a1\\x09agent"))
    }

    @Test func fieldsAreBounded() {
        let long = String(repeating: "a", count: 10_000)
        let row = AuditRow(tsNs: 1, client: "c", method: long, rootId: long, path: long, result: "ok")
        let f = Self.fields(row)
        #expect(f[2].utf8.count <= AuditRow.maxMethodBytes + 20 && f[2].hasSuffix("bytes]"))
        #expect(f[3].utf8.count <= AuditRow.maxRootBytes + 20)
        #expect(f[4].utf8.count <= AuditRow.maxPathBytes + 20 && f[4].contains("…[+5904 bytes]"))
        #expect(row.line.count < 5000)
    }
}

@Suite struct AuditLogTests {
    static func names(_ dir: String) throws -> [String] {
        try Paths.listDirectory(try Paths.openDirectory(absolutePath: dir))
    }

    /// is.ars.zeugwart.AUDIT-008 / is.ars.zeugwart.DEC-017: after every rotation at most `keepGenerations` rotated files remain,
    /// and they are the newest ones; the ceiling is rotateAtBytes × (keepGenerations + 1).
    @Test func rotationKeepsTheNewestGenerationsOnly() throws {
        let dir = try Fixture.make("audit-rotation", "true")
        let log = try AuditLog(logsDirectory: dir, rotateAtBytes: 2048, keepGenerations: 3)
        var seen: Set<Int64> = []
        for i in 0..<800 {
            try log.record(AuditRow(tsNs: Int64(i), client: "c", method: "fs.list", rootId: "r", path: "p/\(i)", result: "start"))
            for g in AuditLog.generations(in: try Self.names(dir)) { seen.insert(g.tsNs) }
        }
        let survivors = AuditLog.generations(in: try Self.names(dir))
        #expect(seen.count >= 8, "expected several rotations, saw \(seen.count)")
        #expect(survivors.count == 3)
        #expect(survivors.map(\.tsNs) == seen.sorted().suffix(3).map { $0 })
        #expect(try Self.names(dir).count == 4)                       // live file + 3 generations
        for g in survivors {
            let size = try Paths.statAt(try Paths.openDirectory(absolutePath: dir), g.name).size
            #expect(size >= 2048 && size < 2048 + 200)
        }
    }

    @Test func startPrunesAndIgnoresForeignNames() throws {
        let dir = try Fixture.make("audit-prune", "true")
        try Fixture.run(in: dir, "touch audit.tsv.5 audit.tsv.7 audit.tsv.9 audit.tsv.11 audit.tsv.t-backup audit.tsv.+3 clients.tsv")
        _ = try AuditLog(logsDirectory: dir, rotateAtBytes: 2048, keepGenerations: 2)
        let names = Set(try Self.names(dir))
        #expect(names == ["audit.tsv", "audit.tsv.9", "audit.tsv.11", "audit.tsv.t-backup", "audit.tsv.+3", "clients.tsv"])
        #expect(AuditLog.generations(in: ["audit.tsv.+3", "audit.tsv.007", "audit.tsv.-1", "audit.tsv.12", "audit.tsv.3"]).map(\.name) == ["audit.tsv.3", "audit.tsv.12"])
    }
}

@Suite struct ShutdownTests {
    /// is.ars.zeugwart.WIRE-003: a clean exit unlinks the sockets it bound. A short fake home, because sun_path
    /// holds 103 bytes and the state directory's name is long.
    @Test func unlinkSocketsRemovesEveryBoundSocket() throws {
        let home = "\(Fixture.shortBase)/shutdown"
        let state = home + "/Library/Application Support/is.ars.zeugwart"
        try Fixture.run(in: "/private/tmp", """
            rm -rf '\(home)' && mkdir -p '\(state)' '\(home)/Library/Logs/is.ars.zeugwart' && chmod 700 '\(state)' && \
            printf 'client\\tcapability\\tid\\ttarget\\tverbs\\tcaps\\nc\\tevents\\tcalendar\\t-\\tlist\\tdays<=1\\n' > '\(state)/clients.tsv'
            """)
        defer { try? Fixture.run(in: "/private/tmp", "rm -rf '\(home)'") }
        let broker = try Broker(config: BrokerConfig(home: home, version: "test", build: "0"))
        let thread = Thread { do { try broker.serve() } catch { return } }
        thread.start()
        func socketExists() -> Bool {
            do { _ = try Paths.statAt(try Paths.openDirectory(absolutePath: state + "/clients/c"), "sock"); return true } catch { return false }
        }
        var waited = 0
        while !socketExists() && waited < 50 { Thread.sleep(forTimeInterval: 0.1); waited += 1 }
        #expect(socketExists())
        #expect(broker.unlinkSockets() == 1)
        #expect(!socketExists())
    }

    /// is.ars.zeugwart.WIRE-003 end to end: the built `zeugwart serve` exits 0 on SIGTERM and leaves no
    /// socket. The fake home lies under the real one, because Foundation spells a home under
    /// /private/tmp as /tmp, a symlink that O_NOFOLLOW_ANY refuses.
    @Test func serveExitsOnSigtermAndUnlinks() throws {
        let products = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }?.bundleURL.deletingLastPathComponent().path
        let binary = (products ?? ".build/debug") + "/zeugwart"
        let home = NSHomeDirectory() + "/Library/Caches/zw-\(getpid())-term"
        let state = home + "/Library/Application Support/is.ars.zeugwart"
        try Fixture.run(in: "/private/tmp", """
            rm -rf '\(home)' && mkdir -p '\(state)' '\(home)/Library/Logs/is.ars.zeugwart' && chmod 700 '\(state)' && \
            printf 'client\\tcapability\\tid\\ttarget\\tverbs\\tcaps\\nc\\tevents\\tcalendar\\t-\\tlist\\tdays<=1\\n' > '\(state)/clients.tsv'
            """)
        defer { try? Fixture.run(in: "/private/tmp", "rm -rf '\(home)'") }
        let p = Process()
        p.launchPath = binary
        p.arguments = ["serve"]
        p.environment = ["HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin"]
        p.standardError = FileHandle.nullDevice
        try p.run()
        defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        func socketExists() -> Bool {
            do { _ = try Paths.statAt(try Paths.openDirectory(absolutePath: state + "/clients/c"), "sock"); return true } catch { return false }
        }
        var waited = 0
        while !socketExists() && waited < 50 { Thread.sleep(forTimeInterval: 0.1); waited += 1 }
        #expect(socketExists(), "the broker did not bind under \(home)")
        kill(p.processIdentifier, SIGTERM)
        waited = 0
        while p.isRunning && waited < 50 { Thread.sleep(forTimeInterval: 0.1); waited += 1 }
        #expect(!p.isRunning, "still running 5 s after SIGTERM")
        if !p.isRunning { #expect(p.terminationStatus == 0) }
        #expect(!socketExists())
    }
}

/// A broker serving on a thread under a short fake home (sun_path holds 103 bytes). The table and
/// the fixtures are written by a shell (gate 2); `~/x` targets resolve under the fake home.
struct TestBroker {
    let home: String
    let state: String
    let broker: Broker

    /// `setup` runs in the fake home after the roots exist and before the broker starts.
    static func start(_ tag: String, table: String, roots: [String] = [], setup: String = "true",
                      limits: ConnectionLimits = .standard, log: @escaping @Sendable (String) -> Void = Log.line) throws -> TestBroker {
        let home = "\(Fixture.shortBase)/\(tag)"
        let state = home + "/Library/Application Support/is.ars.zeugwart"
        let mkRoots = roots.map { " '\(home)/\($0)'" }.joined()
        try Fixture.run(in: "/private/tmp", """
            rm -rf '\(home)' && mkdir -p '\(state)' '\(home)/Library/Logs/is.ars.zeugwart'\(mkRoots) && chmod 700 '\(state)' && \
            printf 'client\\tcapability\\tid\\ttarget\\tverbs\\tcaps\\n\(table)' > '\(state)/clients.tsv' && \
            cd '\(home)' && \(setup)
            """)
        let broker = try Broker(config: BrokerConfig(home: home, version: "test", build: "0"), limits: limits, table: nil, log: log)
        let thread = Thread { do { try broker.serve() } catch { return } }
        thread.start()
        let t = TestBroker(home: home, state: state, broker: broker)
        var waited = 0
        while !broker.clients.allSatisfy(t.bound) && waited < 50 {
            Thread.sleep(forTimeInterval: 0.1); waited += 1
        }
        return t
    }

    func socket(_ client: String) -> String { state + "/clients/" + client + "/sock" }

    func bound(_ client: String) -> Bool {
        do { _ = try Paths.statAt(try Paths.openDirectory(absolutePath: state + "/clients/" + client), "sock"); return true } catch { return false }
    }

    /// Stdout of a shell script run in the fake home.
    func shell(_ script: String) throws -> String {
        let p = Process()
        p.launchPath = "/bin/sh"
        p.arguments = ["-c", "cd '\(home)' && \(script)"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return text
    }

    /// The serving thread keeps running until the test process exits; its sockets and home go now.
    func stop() {
        _ = broker.unlinkSockets()
        try? Fixture.run(in: "/private/tmp", "rm -rf '\(home)'")
    }
}

@Suite struct RenameAuditTests {
    /// is.ars.zeugwart.AUDIT-005, is.ars.zeugwart.AUDIT-010: an `fs.rename` row names `<from> -> <to>`
    /// whatever else the request carries; an extra `path` is not what was moved (security review 2026-10-20).
    @Test func anExtraPathCannotNameADecoy() throws {
        let t = try TestBroker.start("rn", table: "c\\tfs\\tnotes\\t~/notes\\tlist,stat,read,rename\\t\\n", roots: ["notes"])
        defer { t.stop() }
        _ = try t.shell("printf s > notes/secret.txt && printf d > notes/decoy.txt")
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        _ = try client.call("fs.rename", .object(["root": .string("notes"), "path": .string("decoy.txt"),
                                                  "from": .string("secret.txt"), "to": .string("moved.txt")]))
        let rows = try t.shell("grep 'fs.rename' Library/Logs/is.ars.zeugwart/audit.tsv")
        let lines = rows.split(separator: "\n")
        #expect(lines.count == 2, Comment(rawValue: rows))
        #expect(lines.allSatisfy { $0.contains("\tsecret.txt -> moved.txt\t") }, Comment(rawValue: rows))
        #expect(!rows.contains("decoy"))
        #expect(try t.shell("ls notes") == "decoy.txt\nmoved.txt\n")
    }
}

@Suite struct ConnectionLimitTests {
    static let table = "a\\tevents\\tcalendar\\t-\\tlist\\t\\nb\\tevents\\tcalendar\\t-\\tlist\\t\\n"
    static let ping = Array(#"{"jsonrpc":"2.0","id":1,"method":"sys.ping"}"#.utf8)

    /// One round trip, so the broker has accepted (and counted) the connection; nil if it closed it.
    static func pinged(_ c: Connection) -> [UInt8]? {
        do {
            try c.writeLine(ping)
            return try c.readLine(maxBytes: 1 << 16, timeoutMs: 3_000)
        } catch {
            return nil      // EPIPE or a reset: closed as well
        }
    }

    /// is.ars.zeugwart.WIRE-014: one client's connections stop at the cap; the one over it is closed at
    /// once, and another client is still served (security review 2026-10-20: idle connections of one
    /// client exhausted the broker's descriptors and every client's accept failed).
    @Test func oneClientCannotHoldMoreThanTheCap() throws {
        let t = try TestBroker.start("cap", table: Self.table)
        defer { t.stop() }
        let cap = ConnectionLimits.standard.perClient
        var held: [Connection] = []
        for _ in 0..<cap {
            let c = try Connection.connect(path: t.socket("a"))
            #expect(Self.pinged(c) != nil)
            held.append(c)
        }
        let over = try Connection.connect(path: t.socket("a"))
        #expect(Self.pinged(over) == nil, "connection \(cap + 1) was served")
        let b = try BrokerClient(socketPath: t.socket("b"), timeoutMs: 3_000)
        #expect(try b.call("sys.ping")["version"] != nil)
        // A closed connection frees its slot.
        held.removeLast()
        var again: [UInt8]? = nil
        for _ in 0..<20 where again == nil {
            Thread.sleep(forTimeInterval: 0.1)
            again = Self.pinged(try Connection.connect(path: t.socket("a")))
        }
        #expect(again != nil, "no slot after a connection closed")
    }

    /// is.ars.zeugwart.WIRE-017: connections over all clients stop at the total, even for a client below
    /// its own cap; the default total leaves the reserve free of the raised descriptor limit.
    @Test func allClientsTogetherStopAtTheTotal() throws {
        let t = try TestBroker.start("tot", table: Self.table, limits: ConnectionLimits(perClient: 4, idleTimeoutMs: 60_000, total: 6))
        defer { t.stop() }
        var held: [Connection] = []
        for client in ["a", "a", "a", "a", "b", "b"] {
            let c = try Connection.connect(path: t.socket(client))
            #expect(Self.pinged(c) != nil)
            held.append(c)
        }
        #expect(Self.pinged(try Connection.connect(path: t.socket("b"))) == nil, "b was served past the total")
        held.removeFirst()
        var again: [UInt8]? = nil
        for _ in 0..<20 where again == nil {
            Thread.sleep(forTimeInterval: 0.1)
            again = Self.pinged(try Connection.connect(path: t.socket("b")))
        }
        #expect(again != nil, "no slot after a connection closed")
        let standard = try Broker(config: BrokerConfig(home: t.home, version: "test", build: "0"))
        #expect(standard.limits.total == max(32, DescriptorLimit.raise() - ConnectionLimits.reservedDescriptors))
        #expect(DescriptorLimit.raise() > 256)
    }

    /// is.ars.zeugwart.WIRE-015: a connection that sends nothing is closed after the idle timeout; one
    /// that keeps sending is not. The busy connection pings at once and then every 0.2 s against a
    /// 0.6 s timeout: with 0.3 s and its first ping after the idle one, a loaded CI runner missed the
    /// window (main, 2026-10-31).
    @Test func anIdleConnectionIsClosed() throws {
        let t = try TestBroker.start("idle", table: Self.table, limits: ConnectionLimits(perClient: 4, idleTimeoutMs: 600))
        defer { t.stop() }
        let busy = try Connection.connect(path: t.socket("a"))
        #expect(Self.pinged(busy) != nil)
        let idle = try Connection.connect(path: t.socket("a"))
        #expect(Self.pinged(idle) != nil)
        for _ in 0..<5 {
            Thread.sleep(forTimeInterval: 0.2)
            #expect(Self.pinged(busy) != nil)
        }
        #expect(try idle.readLine(maxBytes: 1 << 16, timeoutMs: 3_000) == nil)
    }

    /// is.ars.zeugwart.WIRE-016: a client that sends requests and hangs up before the answers does not
    /// stop the broker. Without SO_NOSIGPIPE the answer's write raises SIGPIPE and ends the process
    /// (here: the test process, which hosts the broker).
    @Test func aClientThatHangsUpDoesNotStopTheBroker() throws {
        let t = try TestBroker.start("pipe", table: Self.table)
        defer { t.stop() }
        let burst = Array(repeating: #"{"jsonrpc":"2.0","id":1,"method":"sys.whoami"}"#, count: 100).joined(separator: "\n")
        for _ in 0..<5 {
            let c = try Connection.connect(path: t.socket("a"))
            try c.writeLine(Array(burst.utf8))
        }   // each connection closes here, with its answers unread
        Thread.sleep(forTimeInterval: 0.5)
        let b = try BrokerClient(socketPath: t.socket("b"), timeoutMs: 3_000)
        #expect(try b.call("sys.ping")["version"] != nil)
    }
}
