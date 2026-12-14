// The council review of 2026-12-06 on main 134946c, round 8 (is.ars.zeugwart.DEC-043).
import Testing
import Foundation
import SystemPackage
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct CouncilRound8Tests {
    static let table = "c\\tfs\\tnotes\\t~/notes\\tlist,stat\\t\\n"
    static let list = #"{"jsonrpc":"2.0","id":1,"method":"fs.list","params":{"root":"notes","path":""}}"#

    static func auditRows(_ t: TestBroker) throws -> Int {
        let text = try t.shell("cat Library/Logs/is.ars.zeugwart/audit.tsv 2>/dev/null | wc -l")
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    static func reply(_ c: Connection) throws -> String {
        String(decoding: try c.readLine(maxBytes: 1 << 16, timeoutMs: 5_000) ?? [], as: UTF8.self)
    }

    /// is.ars.zeugwart.TABLE-011: a size that does not fit is a table error, not a trap that ends the agent at start
    /// and on every reload.
    @Test func aSizeThatDoesNotFitIsATableError() throws {
        #expect(ClientTable.parseSize("9223372036854775807KiB") == nil)
        #expect(ClientTable.parseSize("99999999999GiB") == nil)
        #expect(ClientTable.parseSize("8589934591GiB") == 8_589_934_591 << 30)
        let row = "c\tfs\tb\t/private/tmp\tlist\tmax_root_bytes=99999999999GiB\n"
        #expect(throws: TableError.self) { _ = try ClientTable.parse(row, home: "/private/tmp") }
    }

    /// is.ars.zeugwart.TABLE-003: the header is the line of the column names; a first row for a client named
    /// `client` is a row.
    @Test func aRowNamedClientIsNotAHeader() throws {
        let only = try ClientTable.parse("client\tfs\tb\t/private/tmp\tlist\t\n", home: "/private/tmp")
        #expect(only.clients == ["client"])
        #expect(only.rows.count == 1)
        let header = "client\tcapability\tid\ttarget\tverbs\tcaps\n"
        let both = try ClientTable.parse(header + "client\tfs\tb\t/private/tmp\tlist\t\n", home: "/private/tmp")
        #expect(both.rows.count == 1)
    }

    /// is.ars.zeugwart.FS-013: a write that meets an interruption is not tried again (the client's `fs.write` passes
    /// no retries); a read is, three times. The decision is tested here; an interruption cannot be injected without
    /// a signal handler, which the tests may not build (gate 1).
    @Test func aWriteDoesNotRetryAnInterruption() {
        #expect(!Paths.mayRetry(.interrupted, after: 1, allowing: 0))
        #expect(Paths.mayRetry(.interrupted, after: 1, allowing: Paths.interruptRetries))
        #expect(Paths.mayRetry(.interrupted, after: 3, allowing: 3))
        #expect(!Paths.mayRetry(.interrupted, after: 4, allowing: 3))
        #expect(!Paths.mayRetry(.ioError, after: 1, allowing: 3))
    }

    /// is.ars.zeugwart.WIRE-023: bytes after the last line feed at the end of the stream are not a request. The
    /// same request with its line feed is performed and audited, so the empty log is not a vacuous result.
    @Test func anUnterminatedTailIsNotARequest() throws {
        let t = try TestBroker.start("eof", table: Self.table, roots: ["notes"])
        defer { t.stop() }
        do {
            let c = try Connection.connect(path: t.socket("c"))
            try c.writeBytes(Array(Self.list.utf8))
            Thread.sleep(forTimeInterval: 0.3)      // the broker has accepted and is reading when the stream ends
        }
        Thread.sleep(forTimeInterval: 0.5)
        #expect(try Self.auditRows(t) == 0)
        let c = try Connection.connect(path: t.socket("c"))
        try c.writeLine(Array(Self.list.utf8))
        #expect(try Self.reply(c).contains("\"result\""))
        #expect(try Self.auditRows(t) == 2)
    }

    /// is.ars.zeugwart.AUDIT-015: a request whose `params` are not an object leaves its two rows and is answered
    /// -32602; `sys.ping` stays unaudited.
    @Test func aRequestWithBadParamsLeavesRows() throws {
        let t = try TestBroker.start("prm", table: Self.table, roots: ["notes"])
        defer { t.stop() }
        let c = try Connection.connect(path: t.socket("c"))
        try c.writeLine(Array(#"{"jsonrpc":"2.0","id":1,"method":"fs.list","params":"x"}"#.utf8))
        #expect(try Self.reply(c).contains("-32602"))
        #expect(try t.shell("grep 'fs.list' Library/Logs/is.ars.zeugwart/audit.tsv | cut -f9") == "start\ninvalid_params\n")
        try c.writeLine(Array(#"{"jsonrpc":"2.0","id":2,"method":"sys.ping","params":[1]}"#.utf8))
        #expect(try Self.reply(c).contains("-32602"))
        #expect(try Self.auditRows(t) == 2)
    }
}
