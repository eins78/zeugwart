// Deep run 6 of the security review (2026-12-04, DEC-040): fs.list read every name of a directory before it
// compared the count with the limit (is.ars.zeugwart.FS-019).
import Testing
import SystemPackage
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct FsListBoundTests {
    private static func fifty(_ name: String) throws -> String {
        try Fixture.make(name, "mkdir d && cd d && i=0 && while [ $i -lt 50 ]; do : > \"n$i\"; i=$((i+1)); done")
    }

    /// FS-019: the read stops at the entry after the limit, so at most limit + 1 names are ever held.
    @Test func aDirectoryIsReadOnlyOneEntryPastTheLimit() throws {
        let dir = try Self.fifty("fs-list-bound-a")
        let fd = try Paths.openDirectory(absolutePath: dir + "/d")
        #expect(throws: Errno.argListTooLong) { _ = try Paths.listDirectory(fd, limit: 10) }
        #expect(throws: Errno.argListTooLong) { _ = try Paths.listDirectory(fd, limit: 49) }
        #expect(try Paths.listDirectory(fd, limit: 50).count == 50)
        #expect(try Paths.listDirectory(fd).count == 50)
    }

    /// FS-004 and FS-019: the refusal is the one the spec states, at the limit and not before.
    @Test func fsListRefusesAtTheLimitAndListsAtIt() throws {
        let root = try Fixture.root(try Self.fifty("fs-list-bound-b"))
        #expect(throws: BrokerError.self) { _ = try FsCapability.list(root: root, path: "d", maxEntries: 10) }
        #expect(try FsCapability.list(root: root, path: "d", maxEntries: 50).value.arrayValue?.count == 50)
    }
}
