// The owner's ballot of 2026-10-31 and the fix rounds after deep run 4: each suite fails on the code before its fix,
// unless it says it guards a case the fix must keep open.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct LinkInsideForbiddenTests {
    static func verdict(_ forbidden: ForbiddenLocations, _ path: String) throws -> String? {
        let fd = try Paths.openDirectory(absolutePath: path)
        return forbidden.check(root: fd, identity: try Paths.stat(fd).identity)
    }

    /// is.ars.zeugwart.PATH-015: what a symlink inside a forbidden location leads to is protected like the
    /// location. Before, `~/.ssh/key -> ~/Documents/keys/key` and `~/.ssh/proj -> ~/Documents/proj` were
    /// served by a root on `~/Documents` (DEC-030's open item; the owner's ballot, ZW-01).
    @Test func whatALinkInsideSshLeadsToIsProtected() throws {
        let home = try Fixture.make("home-links", """
            mkdir -p .ssh Documents/keys Documents/proj/sub Documents/other Library && printf K > Documents/keys/key \
            && ln -s ../Documents/keys/key .ssh/key && ln -s ../Documents/proj .ssh/proj
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        #expect(try Self.verdict(forbidden, home + "/Documents") == "root contains a forbidden location")
        #expect(try Self.verdict(forbidden, home + "/Documents/keys") == "root contains a forbidden location")
        #expect(try Self.verdict(forbidden, home + "/Documents/proj") == "root is a forbidden location")
        #expect(try Self.verdict(forbidden, home + "/Documents/proj/sub") == "root lies under a forbidden location")
        #expect(try Self.verdict(forbidden, home + "/Documents/other") == nil)
    }

    /// is.ars.zeugwart.PATH-015: a linked folder is walked as well, so a link inside it is followed too.
    @Test func linksInsideALinkedFolderAreFollowed() throws {
        let home = try Fixture.make("home-links2", """
            mkdir -p .claude Documents/skills Documents/scripts Documents/other Library \
            && ln -s ../Documents/skills .claude/skills && ln -s ../scripts Documents/skills/scripts
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        #expect(try Self.verdict(forbidden, home + "/Documents/scripts") == "root is a forbidden location")
        #expect(try Self.verdict(forbidden, home + "/Documents/other") == nil)
    }

    /// is.ars.zeugwart.PATH-015 guard: a link inside a forbidden location that leads nowhere has no inode to
    /// protect and is skipped. It must not refuse every root, as a dangling location does (PATH-014):
    /// a working `~/.claude` holds such links (stale plugin caches). Passes before the fix too.
    @Test func aDanglingLinkInsideALocationLeavesRootsOpen() throws {
        let home = try Fixture.make("home-links3", """
            mkdir -p .ssh Documents/other Library && ln -s ../Documents/gone .ssh/gone \
            && ln -s ../Documents/other/missing/x .ssh/deep
            """)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        #expect(forbidden.unresolved.isEmpty)
        #expect(try Self.verdict(forbidden, home + "/Documents/other") == nil)
    }
}

@Suite struct PrivateStateDirectoryTests {
    /// is.ars.zeugwart.AUTH-007: a client directory that grants group or others anything is not bound.
    /// AUTH-003 relied on the installer: the broker accepted a 0755 client directory as it found it
    /// (confirm run, hardening note; the owner's ballot, ZW-12).
    @Test func aClientDirectoryOpenToOthersIsNotBound() throws {
        let t = try TestBroker.start("open-dir", table: "c\\tevents\\tcalendar\\t-\\tlist\\t\\n",
                                     setup: "mkdir -p 'Library/Application Support/is.ars.zeugwart/clients/c' && chmod 755 'Library/Application Support/is.ars.zeugwart/clients/c'")
        defer { t.stop() }
        #expect(!t.bound("c"), "a 0755 client directory was bound")
    }

    /// is.ars.zeugwart.AUTH-007: the same for the state directory itself.
    @Test func aStateDirectoryOpenToOthersBindsNothing() throws {
        let t = try TestBroker.start("open-state", table: "c\\tevents\\tcalendar\\t-\\tlist\\t\\n",
                                     setup: "chmod 755 'Library/Application Support/is.ars.zeugwart'")
        defer { t.stop() }
        #expect(!t.bound("c"), "a client was bound under a 0755 state directory")
    }
}

@Suite struct ReadOffsetBoundTests {
    /// is.ars.zeugwart.FS-018: `offset + len` must fit in 63 bits. The sum was unchecked in `fs.read`'s
    /// end-of-file test and in the read loop, a trap on the request path for any data that far out
    /// (confirm run, hardening note; the owner's ballot, ZW-12). Now it is refused before the read.
    @Test func anOffsetThatOverflowsWithLenIsRefused() throws {
        let dir = try Fixture.make("offset", "printf abc > f")
        let root = try Fixture.root(dir)
        #expect(throws: BrokerError.invalidParams("offset + len exceeds 2^63 - 1")) {
            _ = try FsCapability.read(root: root, path: "f", offset: Int64.max - 1, length: 10)
        }
        let ok = try FsCapability.read(root: root, path: "f", offset: 1, length: 10)
        #expect(ok.bytes == 2)
    }
}
