// Fix round 3 of the security review of 2026-10-20 (deep run 3): each suite fails on the code before its fix.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct ClientNameFoldingTests {
    /// is.ars.zeugwart.TABLE-008: `Agent` and `agent` named one socket file on the case-insensitive
    /// state volume, and the client bound last was served on both paths, the admin's included (deep
    /// run 3, confirmed). Names equal under case folding or normalisation are a parse error; the same
    /// name on several rows stays valid.
    @Test func namesThatDifferOnlyInCaseOrNormalisationAreRefused() throws {
        let colliding = [
            "Agent\tfs\tpub\t~/pub\tlist\t\nagent\tfs\tsecret\t~/secret\tlist,read\t",
            "agent\tfs\tsecret\t~/secret\tlist,read\t\nAGENT\tevents\tcalendar\t-\tlist\t",
            "caf\u{E9}\tfs\ta\t~/a\tlist\t\ncafe\u{301}\tfs\tb\t~/b\tlist\t",
        ]
        for text in colliding {
            #expect(throws: TableError.self, "\(text)") { try ClientTable.parse(text, home: "/Users/x") }
        }
        let table = try ClientTable.parse("agent\tfs\ta\t~/a\tlist\t\nagent\tfs\tb\t~/b\tlist\t\nagent2\tfs\ta\t~/a\tlist\t", home: "/Users/x")
        #expect(table.clients.sorted() == ["agent", "agent2"])
    }
}

@Suite struct EventsRowRateLimitTests {
    /// is.ars.zeugwart.FS-016: the limit is the largest `max_ops_per_min` among the client's fs rows.
    /// An events row, which always carried the 6000 default, lifted a client with fs rows at 3/min to
    /// 6000/min (deep run 3, confirmed); a client with events rows only keeps the default.
    @Test func anEventsRowDoesNotLiftTheFsLimit() throws {
        let t = try TestBroker.start("rl", table: "c\\tfs\\tdata\\t~/data\\tlist,stat\\tmax_ops_per_min=3\\nc\\tevents\\tcalendar\\t-\\tlist\\tdays<=1\\ne\\tevents\\treminders\\t-\\tlist\\t\\n",
                                     roots: ["data"])
        defer { t.stop() }
        let c = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        var refused = 0
        for _ in 0..<5 {
            do { _ = try c.call("fs.stat", .object(["root": .string("data"), "path": .string("")])) } catch { refused += 1 }
        }
        #expect(refused == 2)
        let e = try BrokerClient(socketPath: t.socket("e"), timeoutMs: 5_000)
        #expect(try e.call("sys.whoami", .object([:]))["client"]?.stringValue == "e")    // well under 6000
    }
}

@Suite struct LineFramingCostTests {
    /// Seconds the reading side spends on one line of `mebibytes` MiB sent over a Unix socket.
    static func secondsToRead(mebibytes: Int, tag: String) throws -> Double {
        let dir = try Fixture.make("framing-\(tag)", "true")
        let listener = try ListeningSocket.bind(path: dir + "/s")
        let writer = Thread {
            do {
                let c = try Connection.connect(path: dir + "/s")
                try c.writeLine([UInt8](repeating: 0x41, count: mebibytes << 20))
                Thread.sleep(forTimeInterval: 30)          // keep the peer open until the reader is done
            } catch { return }
        }
        writer.start()
        let server = try listener.accept()
        let started = Date()
        let line = try server.readLine(maxBytes: 96 << 20, timeoutMs: 30_000)
        let seconds = Date().timeIntervalSince(started)
        #expect(line?.count == mebibytes << 20)
        return seconds
    }

    /// is.ars.zeugwart.WIRE-019: reading a line costs time linear in its length. The newline search ran
    /// from the start of the buffer after every read of about 8 KiB, so a 96 MiB line cost minutes of
    /// broker CPU before the rate limit and the audit (deep run 3, confirmed: 19/76/302/1231 ms for
    /// 1/2/4/8 MiB in a release build). In a debug build 8 MiB took 141 s that way, and 32
    /// MiB did not finish in ten; linear, 8 MiB takes about a third of a second.
    @Test func aLongLineIsReadInLinearTime() throws {
        let seconds = try Self.secondsToRead(mebibytes: 8, tag: "8")
        #expect(seconds < 5, "8 MiB line read in \(seconds) s")
    }
}

@Suite struct HangUpTests {
    /// Sends `count` lines in one write and closes at once, without reading an answer.
    static func pipelineAndHangUp(_ socket: String, _ line: String, count: Int) throws {
        let c = try Connection.connect(path: socket)
        try c.writeLine(Array(Array(repeating: line, count: count).joined(separator: "\n").utf8))
    }

    /// is.ars.zeugwart.WIRE-016: a write to a peer that hung up ends that connection. Before, the
    /// broker went on serving every line already buffered, each failed answer one stderr line; with
    /// `sys.ping`, which passes the rate limit and the audit, that let any client grow the agent's
    /// log without bound (deep run 3, lead validated). Seen here through audited requests: 20 lines,
    /// padded so that their answers stay well inside the socket buffer (the sender reads none), are
    /// sent and the sender hangs up; before, all 20 were performed.
    @Test func aConnectionEndsAtTheFirstFailedWrite() throws {
        let t = try TestBroker.start("hu", table: "c\\tfs\\tdata\\t~/data\\tlist,stat\\t\\n", roots: ["data"])
        defer { t.stop() }
        let pad = String(repeating: "p", count: 1000)
        try Self.pipelineAndHangUp(t.socket("c"), #"{"jsonrpc":"2.0","id":1,"method":"fs.stat","params":{"root":"data","path":"","pad":""# + pad + #""}}"#, count: 20)
        Thread.sleep(forTimeInterval: 2)
        let performed = try t.shell("grep -c 'fs.stat.*start' Library/Logs/is.ars.zeugwart/audit.tsv || true")
        let n = Int(performed.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        #expect(n >= 0 && n < 20, "\(n) of 20 pipelined requests performed after the hang-up")
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        _ = try client.call("sys.ping", .object([:]))
    }
}

@Suite struct ConnectionDeadlineTests {
    static let limits = ConnectionLimits(perClient: 1, idleTimeoutMs: 500)

    /// is.ars.zeugwart.WIRE-020: a line must be complete within the idle timeout. The wait restarted on
    /// every byte, so one byte per timeout held the connection and a buffer growing to 96 MiB for good
    /// (deep run 3, lead validated). A byte every 100 ms is sent here for 3 s, with a 500 ms timeout.
    @Test func aTrickledLineIsCutAtTheTimeout() throws {
        let t = try TestBroker.start("tk", table: "c\\tfs\\tdata\\t~/data\\tlist\\t\\n", roots: ["data"], limits: Self.limits)
        defer { t.stop() }
        let trickle = """
            perl -MIO::Socket::UNIX -MTime::HiRes=sleep,time -e '$SIG{PIPE}="IGNORE"; \
            my $s = IO::Socket::UNIX->new(Peer => $ARGV[0]) or die "connect: $!"; my $t = time; \
            for (1..30) { if (!defined syswrite($s, "x")) { printf "closed %.1f\\n", time - $t; exit } sleep 0.1 } print "open\\n"' \
            '\(t.socket("c"))'
            """
        let out = try t.shell(trickle)
        #expect(out.hasPrefix("closed 0.") || out.hasPrefix("closed 1."), Comment(rawValue: out))
    }

    /// is.ars.zeugwart.WIRE-020: an answer must be taken by the client within the idle timeout. A
    /// client that asked for 8 MiB and never read held the connection thread, the answer and its
    /// connection slot for good (deep run 3, lead validated); with one connection allowed, the next
    /// one was closed at once.
    @Test func anAnswerNobodyReadsEndsTheConnection() throws {
        let t = try TestBroker.start("wd", table: "c\\tfs\\tdata\\t~/data\\tlist,read\\t\\n", roots: ["data"],
                                     setup: "dd if=/dev/zero of=data/big bs=1048576 count=8 2>/dev/null", limits: Self.limits)
        defer { t.stop() }
        let stuck = try Connection.connect(path: t.socket("c"))
        try stuck.writeLine(Array(#"{"jsonrpc":"2.0","id":1,"method":"fs.read","params":{"root":"data","path":"big","len":8388608}}"#.utf8))
        Thread.sleep(forTimeInterval: 2)
        let next = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 2_000)
        #expect(throws: Never.self) { _ = try next.call("sys.ping", .object([:])) }
        withExtendedLifetime(stuck) {}
    }
}

@Suite struct AuditEscapeTests {
    static func pathField(_ path: String) -> String {
        let row = AuditRow(tsNs: 1, client: "c", method: "fs.stat", rootId: "r", path: path, result: "start")
        return String(decoding: row.line, as: UTF8.self).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)[4]
    }

    /// is.ars.zeugwart.AUDIT-013: C1 controls (U+009B is CSI to a terminal that honours C1) and the
    /// bidirectional controls (U+202E shows the rest of the name reversed) went into the row raw and
    /// `audit tail` printed them (deep run 3, lead validated: PATH-001 lets both through). And escapes
    /// were not fixed-width, so U+0001 followed by `f` gave the same field as U+001F.
    @Test func c1BidiAndEscapeBoundariesAreVisible() {
        #expect(Self.pathField("a\u{9B}31mb") == #"a\x9b31mb"#)
        #expect(Self.pathField("invoice\u{202E}fdp.exe") == #"invoice\u{202e}fdp.exe"#)
        #expect(Self.pathField("\u{1}f") == #"\x01f"#)
        #expect(Self.pathField("\u{1F}") == #"\x1f"#)
        #expect(Self.pathField("x\u{2028}y\u{85}") == #"x\u{2028}y\x85"#)
        #expect(Self.pathField("caf\u{E9} \u{1F600}") == "caf\u{E9} \u{1F600}")       // printable stays as is
    }
}

@Suite struct TerminalTextTests {
    /// is.ars.zeugwart.CLI-008: the CLI's text renderings escape controls. An invitation's title,
    /// location or calendar name reached the owner's terminal with its ESC sequences intact (deep run 3,
    /// lead validated: EventKit passes them through, the renderer appended them raw). Line structure
    /// and printable text stay as the scripts print them.
    @Test func eventAndReminderTextCarriesNoTerminalControls() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let start = cal.startOfDay(for: day)
        let event = EventRecord(calendar: "W\u{1B}]0;x\u{7}", title: "Sync \u{1B}]52;c;ZXZpbA==\u{7}\u{1B}[2J", start: start,
                                end: start.addingTimeInterval(86_400), allDay: true, location: "Room\u{202E}1")
        let text = EventsRender.calendarText([event], days: 1, renderDays: nil, now: day, calendar: cal).stdout
        #expect(!text.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 || $0.value == 0x202E }, Comment(rawValue: text))
        #expect(text.contains(#"Sync \x1b]52;c;ZXZpbA==\x07\x1b[2J @ Room\u{202e}1 "#) && text.contains(#" [W\x1b]0;x\x07]"#), Comment(rawValue: text))
        #expect(text.hasPrefix("## ") && text.hasSuffix("\n"))
        let reminders = EventsRender.remindersText([ReminderRecord(list: "L\u{9B}1m", title: "Pay\u{1B}[8m", due: nil, priority: 0)], calendar: cal)
        #expect(reminders == "## L\\x9b1m (1 items)\n- Pay\\x1b[8m\n\n", Comment(rawValue: reminders))
    }
}

@Suite struct DanglingForbiddenLinkTests {
    /// is.ars.zeugwart.PATH-014: a dangling symlinked ~/.claude counted as absent, so a root holding
    /// the place its target would be was accepted and a client created the target, `~/.claude/...`,
    /// inside its root (deep run 3, confirmed). Now the location is unresolved and every root fails
    /// closed, as for any location that exists but cannot be identified (is.ars.zeugwart.PATH-012).
    @Test func aDanglingSecretsLinkRefusesEveryRoot() throws {
        let home = try Fixture.make("home-dangling", "mkdir -p Documents/proj Library && ln -s Documents/proj/claude .claude")
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.contains("~/.claude"), Comment(rawValue: "\(forbidden.unresolved)"))
        let fd = try Paths.openDirectory(absolutePath: home + "/Documents/proj")
        #expect(forbidden.check(root: fd, identity: try Paths.stat(fd).identity) == "forbidden location ~/.claude could not be resolved")
        let plain = try Fixture.make("home-nolink", "mkdir -p Documents/proj Library")
        let absent = ForbiddenLocations(home: plain, stateDirectory: plain + "/state-missing")
        #expect(absent.unresolved.isEmpty)            // a location that is not there at all is still skipped
    }

    /// is.ars.zeugwart.PATH-014: the forbidden locations are resolved again on reload. Before, they were
    /// resolved once at start, so a ~/.ssh symlinked into a granted root after start was not seen
    /// until a restart and the root kept serving its target.
    @Test func aReloadSeesASecretsLinkCreatedAfterStart() throws {
        let t = try TestBroker.start("dl", table: "c\\tfs\\tdocs\\t~/Documents\\tlist,read\\t\\n",
                                     setup: "mkdir -p Documents/dotfiles/ssh && printf KEY > Documents/dotfiles/ssh/id")
        defer { t.stop() }
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        func roots() throws -> [String] {
            try client.call("sys.whoami", .object([:]))["roots"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        }
        #expect(try roots() == ["docs"])
        _ = try t.shell("ln -s Documents/dotfiles/ssh .ssh")
        t.broker.reload()
        #expect(try roots() == [])
        #expect(throws: (any Error).self) {
            try client.call("fs.read", .object(["root": .string("docs"), "path": .string("dotfiles/ssh/id"), "len": .int(10)]))
        }
    }
}
