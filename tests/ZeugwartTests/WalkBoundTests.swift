// Deep run 6 of the security review (2026-12-04, DEC-040): what goes wrong inside a folder that a link leads to
// is bounded to the roots that hold that folder; what goes wrong in a secret location itself still refuses every root.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct WalkBoundTests {
    /// is.ars.zeugwart.PATH-018: a client with mkdir and rename can build a tree deeper than 512 levels under the folder
    /// an owner link leads to. The walk of that tree cannot finish; that must not refuse the roots of other clients.
    /// The root that holds the folder is refused anyway, as PATH-015 closes the folder to every root.
    @Test func aTreeTooDeepToWalkRefusesOnlyTheRootThatHoldsIt() throws {
        let home = try Fixture.make("home-walk-depth", """
            mkdir -p .ssh Documents/other Projects/b Library && ln -s ../Documents/other/missing .ssh/deep \
            && mkdir Documents/other/missing && cd Documents/other/missing \
            && i=0 && while [ $i -lt 520 ]; do mkdir d && cd d; i=$((i+1)); done
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(!forbidden.limitedWalks.isEmpty)
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Documents/other") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Documents/other/missing") == "root is a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Projects/b") == nil)
    }

    /// is.ars.zeugwart.PATH-018: a path longer than the system limit below the linked folder (a link, FIFO or socket
    /// a client moved there) cannot be examined by path. Bounded in the same way.
    @Test func aPathTooLongToExamineRefusesOnlyTheRootThatHoldsIt() throws {
        let n = String(repeating: "n", count: 250)
        let home = try Fixture.make("home-walk-long", """
            mkdir -p .ssh Documents/other Projects/b Library && ln -s ../Documents/other/missing .ssh/deep \
            && mkdir Documents/other/missing && cd Documents/other/missing \
            && for i in 1 2 3 4 5; do mkdir \(n) && cd \(n); done && ln -s nowhere link
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(!forbidden.limitedWalks.isEmpty)
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Documents/other") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Projects/b") == nil)
    }

    /// is.ars.zeugwart.PATH-015 and PATH-018: a folder the broker cannot list inside a secret location itself is the
    /// owner's own and still refuses every root.
    @Test func aFolderInsideASecretLocationThatCannotBeListedStillRefusesEveryRoot() throws {
        let home = try Fixture.make("home-walk-top", """
            mkdir -p .ssh/locked Projects/b Library && chmod 000 .ssh/locked
            """)
        defer {
            let p = Process()
            p.launchPath = "/bin/chmod"
            p.arguments = ["755", home + "/.ssh/locked"]
            do { try p.run(); p.waitUntilExit() } catch {}
        }
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(!forbidden.unresolved.isEmpty)
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Projects/b") != nil)
    }
}
