// Fix round 4 of the security review of 2026-10-20 (confirm run on 0ac40a5): each suite fails on the code before its fix.
import Testing
import Foundation
import Synchronization
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct ClientNameAsciiTests {
    /// is.ars.zeugwart.TABLE-009: TABLE-008 folded with `lowercased()`, which misses pairs the
    /// case-insensitive state volume folds (ſ/s, ς/σ, µ/μ), so `sam` and `ſam` parsed and shared one
    /// socket, served as the client bound last (confirm run, confirmed). Client names are ASCII.
    @Test func nonAsciiClientNamesAreRefused() throws {
        let refused = [
            "sam\tfs\ta\t~/a\tlist\t\n\u{17F}am\tfs\tb\t~/b\tlist\t",
            "\u{3C3}x\tfs\ta\t~/a\tlist\t\n\u{3C2}x\tfs\tb\t~/b\tlist\t",
            "\u{3BC}x\tfs\ta\t~/a\tlist\t\n\u{B5}x\tfs\tb\t~/b\tlist\t",
            "caf\u{E9}\tfs\ta\t~/a\tlist\t",
            "\u{FF41}gent\tfs\ta\t~/a\tlist\t",
        ]
        for text in refused {
            #expect(throws: TableError.self, "\(text)") { try ClientTable.parse(text, home: "/Users/x") }
        }
        let table = try ClientTable.parse("Agent-2_x\tfs\ta\t~/a\tlist\t", home: "/Users/x")
        #expect(table.clients == ["Agent-2_x"])
    }
}

@Suite struct SharedClientDirectoryTests {
    /// is.ars.zeugwart.WIRE-021: a second client whose name the volume folds into a directory already
    /// bound is not bound. `bind` unlinked the first client's socket and the client bound last was
    /// served on both paths; the table rules keep such names out, and the bind loop no longer relies
    /// on them (confirm run, suggested defence in depth). The table is handed in directly, since the
    /// parser refuses it.
    @Test func aSecondClientInOneDirectoryIsRefusedAtStart() throws {
        let home = "\(Fixture.shortBase)/shared"
        let state = home + "/Library/Application Support/is.ars.zeugwart"
        try Fixture.run(in: "/private/tmp", "rm -rf '\(home)' && mkdir -p '\(state)/clients/sam' '\(home)/Library/Logs/is.ars.zeugwart' && chmod 700 '\(state)' '\(state)/clients' '\(state)/clients/sam'")
        let clientsDir = try Paths.openDirectory(absolutePath: state + "/clients")
        let foldsCase = (try? Paths.statAt(clientsDir, "SAM")) != nil
        try #require(foldsCase, "the fixture volume must ignore case")
        let rows = try ClientTable.parse("sam\tevents\tcalendar\t-\tlist\t", home: home).rows
            + ClientTable.parse("SAM\tevents\treminders\t-\tlist\t", home: home).rows
        let broker = try Broker(config: BrokerConfig(home: home, version: "test", build: "0"), limits: .standard,
                                table: ClientTable(rows: rows))
        let outcome = Mutex<String?>(nil)
        let thread = Thread { do { try broker.serve() } catch { outcome.withLock { $0 = "\(error)" } } }
        thread.start()
        var waited = 0
        while outcome.withLock({ $0 }) == nil && waited < 50 {
            Thread.sleep(forTimeInterval: 0.1); waited += 1
        }
        let message = outcome.withLock { $0 }
        #expect(message?.contains("name one directory") == true, "serve: \(message ?? "still serving")")
    }
}

@Suite struct ExclusiveWriteTests {
    /// is.ars.zeugwart.FS-017: `if_absent` was a stat before the write and a plain `renameat` after
    /// it, so two writers that both found the name absent both succeeded and the second replaced the
    /// first (confirm run, rejected as a correctness bug: 30 of 30 rounds). The final rename is
    /// exclusive, so of concurrent `if_absent` writes to one name exactly one succeeds.
    @Test func ofConcurrentIfAbsentWritesExactlyOneSucceeds() throws {
        let dir = try Fixture.make("excl", "true")
        let root = try Fixture.root(dir)
        let rounds = 20
        let wins = Mutex<[Int]>(Array(repeating: 0, count: rounds))
        for round in 0..<rounds {
            DispatchQueue.concurrentPerform(iterations: 2) { writer in
                let data = [UInt8](repeating: UInt8(writer), count: 1 << 16)
                do {
                    _ = try FsCapability.write(root: root, path: "f\(round)", data: data, mtimeNs: nil, ifAbsent: true)
                    wins.withLock { $0[round] += 1 }
                } catch {
                    #expect(error as? BrokerError == .refused("already exists"), "round \(round): \(error)")
                }
            }
        }
        let perRound = wins.withLock { $0 }
        #expect(perRound.allSatisfy { $0 == 1 }, "successes per round: \(perRound)")
        let leftovers = try Paths.listDirectory(try Paths.openDirectory(absolutePath: dir)).filter { $0.hasPrefix(".zeugwart-") }
        #expect(leftovers.isEmpty, "temp files left: \(leftovers)")
    }
}
