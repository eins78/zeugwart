// Fix round 1 after deep run 4 of the security review (2026-10-31, main 99606df): each suite fails on the code
// before its fix.
import Testing
import Foundation
import ZeugwartSys
import SystemPackage
import Synchronization
@testable import ZeugwartCore

@Suite struct TrickledAnswerTests {
    /// is.ars.zeugwart.WIRE-020: writing one answer must finish within the timeout. The deadline bounded
    /// each write(2) through SO_SNDTIMEO, and the kernel restarts that wait whenever the peer takes some
    /// bytes, so a client reading 4 KiB every 0.4 s held a 2 MiB answer for 12 s against a 500 ms deadline
    /// (deep run 4, confirmed). Here the reader takes 4 KiB every 0.3 s for at most 6 s.
    @Test func anAnswerReadInDripsIsCutAtTheTimeout() throws {
        let dir = try Fixture.make("trickle-answer", "true")
        let listener = try ListeningSocket.bind(path: dir + "/s")
        let reader = Process()
        reader.launchPath = "/usr/bin/perl"
        reader.arguments = ["-MIO::Socket::UNIX", "-MTime::HiRes=sleep", "-e",
                            #"my $s = IO::Socket::UNIX->new(Peer => $ARGV[0]) or die; for (1..20) { sysread($s, my $b, 4096) or last; sleep 0.3 }"#,
                            dir + "/s"]
        try reader.run()
        defer { reader.terminate() }
        let server = try listener.accept()
        let started = Date()
        var failure: Errno?
        do { try server.writeLine([UInt8](repeating: 0x41, count: 2 << 20), timeoutMs: 500) } catch { failure = error }
        let seconds = Date().timeIntervalSince(started)
        #expect(failure == .timedOut, "write ended with \(String(describing: failure))")
        #expect(seconds < 2, "the answer write lasted \(seconds) s against a 0.5 s deadline")
    }
}

/// The broker's lines, collected for a test.
final class LogLines: Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}

@Suite struct ConnectionLogVolumeTests {
    /// The diagnostic log grows by a bounded amount per minute whatever a client does. Before, every
    /// connect that hung up before the accept, every answer the client did not stay for and every
    /// refusal after an admission wrote one stderr line, ahead of the rate limit and the audit: 200
    /// connect/close cycles gave 200 lines (deep run 4, confirmed). Here 100 + 30 + 20 such cycles.
    @Test func connectionsCostAFewLinesAMinute() throws {
        let lines = LogLines()
        let t = try TestBroker.start("lv", table: "c\\tfs\\tdata\\t~/data\\tlist\\t\\n", roots: ["data"],
                                     limits: ConnectionLimits(perClient: 1, idleTimeoutMs: 5_000), log: { lines.add($0) })
        defer { t.stop() }
        let ping = Array(#"{"jsonrpc":"2.0","id":1,"method":"sys.ping","params":{}}"#.utf8)
        // The listen queue holds 16: while the broker accepts, the kernel refuses the connects past it with
        // ECONNREFUSED. Such a connect never reaches the broker and costs no line, so the floods let it fail
        // (CI on 22509fe, and 3 of 10 local runs, ended here with "Connection refused").
        for _ in 0..<100 { _ = try? Connection.connect(path: t.socket("c")) }
        for _ in 0..<30 { try? Connection.connect(path: t.socket("c")).writeLine(ping) }
        Thread.sleep(forTimeInterval: 0.5)
        for _ in 0..<20 {
            do {
                let held = try BrokerClient(socketPath: t.socket("c"), timeoutMs: 2_000)
                _ = try held.call("sys.ping", .object([:]))
                _ = try? Connection.connect(path: t.socket("c"))       // refused: the client is at its cap
                Thread.sleep(forTimeInterval: 0.05)
                withExtendedLifetime(held) {}
            }
            Thread.sleep(forTimeInterval: 0.2)                        // the slot is released
        }
        Thread.sleep(forTimeInterval: 0.5)
        let logged = lines.all
        #expect(logged.count <= 6, Comment(rawValue: "\(logged.count) lines:\n" + logged.prefix(12).joined(separator: "\n")))
    }
}

@Suite struct LinkChainTests {
    /// is.ars.zeugwart.PATH-016: the folder of every link a chain passes through is closed like the folders
    /// above its target. Only the end of the chain was protected, so with `~/.ssh -> Dev/repo/links/keys
    /// -> ../../../Vault/keys` a client with rename on `~/Dev/repo` renamed `links`, put its own `keys`
    /// there and served the owner's ssh config (deep run 4, confirmed). A chain from a link inside
    /// ~/.claude counts the same way.
    @Test func everyFolderOnALinkChainIsClosed() throws {
        let home = try Fixture.make("home-chain", """
            mkdir -p Dev/repo/links Vault/keys Work/hooks Work/via Work/other Library .claude \
            && ln -s ../../../Vault/keys Dev/repo/links/keys && ln -s Dev/repo/links/keys .ssh \
            && ln -s ../hooks/hook.sh Work/via/hook.sh && printf h > Work/hooks/hook.sh \
            && ln -s ../Work/via/hook.sh .claude/hook.sh
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Vault/keys") == "root is a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Dev/repo") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Dev/repo/links") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Work") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Work/via") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Work/other") == nil)
    }

    /// is.ars.zeugwart.PATH-016: a link in the middle of a location's own path counts too: with `~/Library ->
    /// A/B/lib -> ../../C/Lib`, a root on `~/A` could rename `B` and move `~/Library/Keychains`.
    @Test func aLinkInsideALocationsPathIsClosedToo() throws {
        let home = try Fixture.make("home-chain2", """
            mkdir -p A/B C/Lib/Keychains A/other && ln -s ../../C/Lib A/B/lib && ln -s A/B/lib Library
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/A") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/A/B") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/A/other") == nil)
    }
}

@Suite struct ValueCountTests {
    static func ping(values: Int) -> String {
        #"{"jsonrpc":"2.0","id":1,"method":"sys.ping","params":{"x":["#
            + Array(repeating: "0", count: values).joined(separator: ",") + "]}}"
    }

    /// is.ars.zeugwart.WIRE-022: a line carrying more than 4096 values is refused with `-32600` before it is
    /// decoded, and the connection stays open. The decoder builds one value per scalar, about 60 to 130
    /// times the line's size: an 8 MiB ping cost about 500 MiB and 5.8 s of CPU, before the rate limit
    /// and the audit (deep run 4, confirmed). A string of any length is one value.
    @Test func aLineOfManyValuesIsRefusedAndTheBrokerServesOn() throws {
        let t = try TestBroker.start("vc", table: NestingDepthTests.table)
        defer { t.stop() }
        let c = try Connection.connect(path: t.socket("a"))
        let refused = try NestingDepthTests.roundTrip(c, Self.ping(values: 100_000))
        #expect(refused.contains("-32600") && refused.contains("values"), Comment(rawValue: refused))
        let fine = try NestingDepthTests.roundTrip(c, Self.ping(values: 4000))
        #expect(fine.contains(#""result""#), Comment(rawValue: fine))
        let long = #"{"jsonrpc":"2.0","id":2,"method":"sys.ping","params":{"x":""# + String(repeating: "a,", count: 500_000) + #""}}"#
        #expect(try NestingDepthTests.roundTrip(c, long).contains(#""result""#))
    }
}
