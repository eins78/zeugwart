// Fix round 2 of the security review of 2026-10-20: each suite fails on the code before its fix.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct TimeOverflowTests {
    static let table = "w\\tfs\\tarch\\t~/arch\\tlist,stat,read,write\\t\\no\\tfs\\tarch\\t~/arch\\tlist,stat,read\\t\\n"

    static func mtime(_ client: BrokerClient, _ path: String) throws -> Int64? {
        try client.call("fs.stat", .object(["root": .string("arch"), "path": .string(path)]))["mtime_ns"]?.int64Value
    }

    /// is.ars.zeugwart.FS-015: an `fs.write` at either end of the Int64 range is set and read back
    /// without trapping, and the broker keeps serving. Before the fix the read-back of Int64.min
    /// trapped and ended the broker for every client.
    @Test func aWriteAtTheEndsOfTheRangeDoesNotStopTheBroker() throws {
        let t = try TestBroker.start("tm", table: Self.table, roots: ["arch"])
        defer { t.stop() }
        let w = try BrokerClient(socketPath: t.socket("w"), timeoutMs: 5_000)
        let o = try BrokerClient(socketPath: t.socket("o"), timeoutMs: 5_000)
        for (name, ns) in [("min", Int64.min), ("max", Int64.max), ("before", Int64(-1_500_000_001))] {
            _ = try w.call("fs.write", .object(["root": .string("arch"), "path": .string(name),
                                                "data_b64": .string("eA=="), "mtime_ns": .int64(ns)]))
            #expect(try Self.mtime(o, name) == ns, "\(name)")
        }
        #expect(try t.shell("ls -a arch") == ".\n..\nbefore\nmax\nmin\n")    // no temp file left
        _ = try o.call("sys.ping", .object([:]))
    }

    /// is.ars.zeugwart.FS-015: a file whose time does not fit Int64 nanoseconds (set outside the
    /// broker) is listed and stat'ed with the time saturated, for a read-only client too.
    @Test func anOutOfRangeTimeOnDiskIsSaturated() throws {
        let t = try TestBroker.start("ts", table: Self.table, roots: ["arch"])
        defer { t.stop() }
        _ = try t.shell("printf x > arch/old && printf y > arch/new && "
            + "perl -e 'utime(undef, -10_000_000_000, \"arch/old\") and utime(undef, 10_000_000_000, \"arch/new\") or die'")
        let o = try BrokerClient(socketPath: t.socket("o"), timeoutMs: 5_000)
        #expect(try Self.mtime(o, "old") == Int64.min)
        #expect(try Self.mtime(o, "new") == Int64.max)
        let list = try o.call("fs.list", .object(["root": .string("arch"), "path": .string("")]))
        let times = (list["entries"]?.arrayValue ?? list.arrayValue ?? []).compactMap { $0["mtime_ns"]?.int64Value }
        #expect(times.sorted() == [Int64.min, Int64.max], Comment(rawValue: "\(list)"))
    }
}

@Suite struct ForbiddenContainmentTests {
    /// is.ars.zeugwart.PATH-013: a root that contains the real target of a symlinked forbidden location
    /// is refused, the folders in between too; a sibling folder is not. Before the fix only the
    /// target itself and the folders below it were refused.
    @Test func aRootAboveASymlinkedTargetIsRefused() throws {
        let home = try Fixture.make("home-contain", """
            mkdir -p Documents/dotfiles/ssh Documents/notes Library && ln -s Documents/dotfiles/ssh .ssh
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        func verdict(_ path: String) throws -> String? {
            let fd = try Paths.openDirectory(absolutePath: home + path)
            return forbidden.check(root: fd, identity: try Paths.stat(fd).identity)
        }
        #expect(try verdict("/Documents") == "root contains a forbidden location")
        #expect(try verdict("/Documents/dotfiles") == "root contains a forbidden location")
        #expect(try verdict("/Documents/dotfiles/ssh") == "root is a forbidden location")
        #expect(try verdict("/Documents/notes") == nil)
    }

    /// is.ars.zeugwart.PATH-013 end to end: through a root on ~/Documents the dummy key behind a
    /// symlinked ~/.ssh was read and ~/.ssh/authorized_keys written, both audited `ok` (deep review
    /// 2026-10-20, confirmed in the review sandbox). Now the root is skipped and nothing is served.
    @Test func noRootServesWhatASymlinkedSshHolds() throws {
        let t = try TestBroker.start("cn", table: "c\\tfs\\tdocs\\t~/Documents\\tlist,stat,read,write\\t\\nc\\tfs\\tnotes\\t~/Documents/notes\\tlist,read\\t\\n",
                                     setup: "mkdir -p Documents/dotfiles/ssh Documents/notes && printf KEY > Documents/dotfiles/ssh/id && ln -s Documents/dotfiles/ssh .ssh")
        defer { t.stop() }
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        let roots = try client.call("sys.whoami", .object([:]))["roots"]?.arrayValue ?? []
        #expect(roots.compactMap { $0["id"]?.stringValue } == ["notes"])
        #expect(throws: (any Error).self) {
            try client.call("fs.read", .object(["root": .string("docs"), "path": .string("dotfiles/ssh/id"), "len": .int(10)]))
        }
        #expect(throws: (any Error).self) {
            try client.call("fs.write", .object(["root": .string("docs"), "path": .string("dotfiles/ssh/authorized_keys"),
                                                 "data_b64": .string("eA==")]))
        }
        #expect(try t.shell("ls .ssh/") == "id\n")
    }
}

@Suite struct AuditFieldBoundTests {
    /// is.ars.zeugwart.AUDIT-011: a rename whose two paths are each accepted (2259 bytes, nine
    /// 250-byte names deep) but whose joined field exceeds 4096 bytes is refused before the act.
    /// Before the fix it was performed and both rows were cut, the destination lost.
    @Test func aRenameWhoseRowWouldBeCutIsRefused() throws {
        let name = String(repeating: "a", count: 250)
        let dir = Array(repeating: name, count: 9).joined(separator: "/")
        let t = try TestBroker.start("af", table: "c\\tfs\\tn\\t~/n\\tlist,stat,read,rename\\t\\n", roots: ["n"],
                                     setup: "cd n && for i in 1 2 3 4 5 6 7 8 9; do mkdir \(name) && cd \(name); done && printf x > f")
        defer { t.stop() }
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        #expect(throws: (any Error).self) {
            try client.call("fs.rename", .object(["root": .string("n"), "from": .string(dir + "/f"), "to": .string(dir + "/g")]))
        }
        let rows = try t.shell("grep 'fs.rename' Library/Logs/is.ars.zeugwart/audit.tsv | cut -f9")
        #expect(rows.split(separator: "\n").count == 2, Comment(rawValue: rows))
        #expect(!rows.contains("ok"), Comment(rawValue: rows))
        #expect(try client.call("fs.stat", .object(["root": .string("n"), "path": .string(dir + "/f")]))["size"]?.intValue == 1)
    }

    /// is.ars.zeugwart.AUDIT-012: renaming "a -> b" to "c" and "a" to "b -> c" gave the same row,
    /// `a -> b -> c`. Each side is now escaped alone with `>` escaped, so the rows differ and each
    /// splits on the separator into exactly the two names sent.
    @Test func aNameWithTheSeparatorCannotMakeARenameRowAmbiguous() throws {
        let t = try TestBroker.start("ar", table: "c\\tfs\\tn\\t~/n\\tlist,stat,read,rename\\t\\n", roots: ["n"],
                                     setup: "printf 1 > 'n/a -> b' && printf 2 > n/a")
        defer { t.stop() }
        let client = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 5_000)
        _ = try client.call("fs.rename", .object(["root": .string("n"), "from": .string("a -> b"), "to": .string("c")]))
        _ = try client.call("fs.rename", .object(["root": .string("n"), "from": .string("a"), "to": .string("b -> c")]))
        let fields = try t.shell("grep 'fs.rename' Library/Logs/is.ars.zeugwart/audit.tsv | grep -v start | cut -f5")
            .split(separator: "\n").map(String.init)
        #expect(fields.count == 2, Comment(rawValue: "\(fields)"))
        #expect(Set(fields).count == 2, Comment(rawValue: "\(fields)"))
        #expect(fields.allSatisfy { $0.components(separatedBy: " -> ").count == 2 }, Comment(rawValue: "\(fields)"))
        #expect(fields == [#"a -\x3e b -> c"#, #"a -> b -\x3e c"#])
    }
}

@Suite struct NestingDepthTests {
    static let table = "a\\tevents\\tcalendar\\t-\\tlist\\t\\nb\\tevents\\tcalendar\\t-\\tlist\\t\\n"

    static func roundTrip(_ c: Connection, _ line: String) throws -> String {
        try c.writeLine(Array(line.utf8))
        return String(decoding: try c.readLine(maxBytes: 1 << 16, timeoutMs: 5_000) ?? [], as: UTF8.self)
    }

    static func ping(params nesting: Int) -> String {
        #"{"jsonrpc":"2.0","id":1,"method":"sys.ping","params":{"x":"#
            + String(repeating: "[", count: nesting) + String(repeating: "]", count: nesting) + "}}"
    }

    /// is.ars.zeugwart.WIRE-018: a line nested deeper than 32 levels is refused before it is decoded,
    /// and the broker keeps serving. Before the fix a 1 KB line of 490 nested arrays overflowed the
    /// connection thread's stack in a debug build and ended the broker for every client (deep review
    /// 2026-10-20, confirmed in the review sandbox).
    @Test func aDeeplyNestedLineIsRefusedAndTheBrokerServesOn() throws {
        let t = try TestBroker.start("nd", table: Self.table)
        defer { t.stop() }
        let a = try Connection.connect(path: t.socket("a"))
        let b = try Connection.connect(path: t.socket("b"))
        #expect(try Self.roundTrip(a, Self.ping(params: 30)).contains("\"result\""))         // 32 levels: served
        let deep = try Self.roundTrip(a, Self.ping(params: 31))                               // 33 levels
        #expect(deep.contains("-32600") && deep.contains("nested deeper than 32"), Comment(rawValue: deep))
        let crash = try Self.roundTrip(a, Self.ping(params: 490))      // the depth that overflowed the stack
        #expect(crash.contains("-32600"), Comment(rawValue: crash))
        let quoted = try Self.roundTrip(a, #"{"jsonrpc":"2.0","id":2,"method":"sys.ping","params":{"x":""# + String(repeating: "[", count: 600) + #""}}"#)
        #expect(quoted.contains("\"result\""), Comment(rawValue: quoted))                  // brackets in a string do not count
        #expect(try Self.roundTrip(b, #"{"jsonrpc":"2.0","id":3,"method":"sys.ping"}"#).contains("\"result\""))
    }
}
