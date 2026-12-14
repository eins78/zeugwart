// The owner's choice of 2026-11-13 ("narrow", DEC-036): the walk for links covers the five secret locations,
// not the rest of ~/Library. These suites guard that scope: they pass on the code before the record, which
// only writes the scope down, so a later change to the walk has to change them on purpose.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct LibraryLinkTests {
    /// is.ars.zeugwart.PATH-017 guard: a link inside ~/Library outside Keychains is not followed, so the
    /// folder it leads to stays open to roots (accepted risk A8): `LaunchAgents/job.plist` and
    /// `Preferences/app` link into folders a client may hold.
    @Test func aLinkInsideLibraryIsNotFollowed() throws {
        let home = try Fixture.make("home-lib-links", """
            mkdir -p Library/LaunchAgents Library/Preferences Dev/agents Dotfiles/prefs \
            && printf j > Dev/agents/job.plist && ln -s ../../Dev/agents/job.plist Library/LaunchAgents/job.plist \
            && ln -s ../../Dotfiles/prefs Library/Preferences/app
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Dev/agents") == nil)
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Dotfiles/prefs") == nil)
    }

    /// is.ars.zeugwart.PATH-017 guard: a folder in ~/Library the broker cannot list is not walked, so it
    /// does not fail every root as an unlistable folder inside a secret location does (PATH-015). macOS
    /// closes such folders in `Application Support` to a process without Full Disk Access.
    @Test func anUnlistableFolderInLibraryLeavesRootsOpen() throws {
        let home = try Fixture.make("home-lib-closed", """
            mkdir -p 'Library/Application Support/Closed' Documents/other && chmod 000 'Library/Application Support/Closed'
            """)
        defer {      // open it again, so the fixture directory can be removed later
            let p = Process()
            p.launchPath = "/bin/chmod"
            p.arguments = ["755", home + "/Library/Application Support/Closed"]
            do { try p.run(); p.waitUntilExit() } catch {}
        }
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Documents/other") == nil)
    }

    /// is.ars.zeugwart.PATH-017 guard: `~/Library/Keychains` is one of the five, so a link inside it is
    /// followed although it lies in ~/Library.
    @Test func aLinkInsideKeychainsIsFollowed() throws {
        let home = try Fixture.make("home-lib-keychains", """
            mkdir -p Library/Keychains Vault/kc Vault/other && ln -s ../../Vault/kc Library/Keychains/kc
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty, Comment(rawValue: forbidden.unresolved.joined(separator: ", ")))
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Vault/kc") == "root is a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Vault") == "root contains a forbidden location")
        #expect(try LinkInsideForbiddenTests.verdict(forbidden, home + "/Vault/other") == nil)
    }
}
