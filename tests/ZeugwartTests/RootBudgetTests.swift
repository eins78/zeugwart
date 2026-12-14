// The VM check of 2026-12-06 (DEC-041) and deep run 7 (DEC-042): a client with fs write could fill the volume that also
// holds the audit log. A row's `max_root_bytes` bounds the disk space its root may take, counted in 4096 byte blocks
// (is.ars.zeugwart.FS-020).
import Testing
import Foundation
import SystemPackage
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct RootBudgetTests {
    private static let block: Int64 = 4096

    /// A fake home with a root `Projects/b` that holds a file `a` (with a second name `a2` and a link), a file `sub/c`.
    private static func fixture(_ name: String, extras: Bool = true) throws -> String {
        try Fixture.make(name, """
            mkdir -p .ssh Library Projects/b/sub && cd Projects/b \
            && head -c 300 /dev/zero > a && head -c 200 /dev/zero > sub/c\(extras ? " && ln a a2 && ln -s a link" : "")
            """)
    }

    private static func openRoot(_ home: String, caps: String) throws -> Root {
        let table = try ClientTable.parse("c\tfs\tb\t\(home)/Projects/b\tlist,stat,read,write,mkdir,remove,rename\t\(caps)\n", home: home)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        let (roots, failures) = RootLoader.openAll(table, forbidden: forbidden)
        #expect(failures.isEmpty, Comment(rawValue: failures.map(\.reason).joined(separator: ", ")))
        return try #require(roots.first)
    }

    /// The root with a budget of what it holds now plus `blocks` more blocks.
    private static func openRoot(_ home: String, spareBlocks blocks: Int64) throws -> Root {
        let used = try openRoot(home, caps: "max_root_bytes=1GiB").usedBytes
        return try openRoot(home, caps: "max_root_bytes=\(used + blocks * block)")
    }

    private enum Outcome {
        case written
        case refused(String)
        case failed(String)
    }

    /// One write of `n` bytes. No macro, no pattern in a catch and no throwing helper here: the compiler of the CI runner
    /// (Swift 6.3.3) crashes in SILGen cleanup on that shape.
    private static func attempt(_ root: Root, _ path: String, _ n: Int) -> Outcome {
        let data = [UInt8](repeating: 1, count: n)
        do {
            _ = try FsCapability.write(root: root, path: path, data: data, mtimeNs: nil, ifAbsent: false)
            return .written
        } catch {
            if case .refused(let why) = error { return .refused(why) }
            return .failed("\(error)")
        }
    }

    private static func accepted(_ root: Root, _ path: String, _ n: Int) -> Bool {
        if case .written = attempt(root, path, n) { return true }
        return false
    }

    private static func refusal(_ root: Root, _ path: String, _ n: Int) -> String? {
        if case .refused(let why) = attempt(root, path, n) { return why }
        return nil
    }

    /// The disk space the file takes now, as the volume reports it.
    private static func allocated(_ home: String, _ dir: String, _ name: String) throws -> Int64 {
        let fd = try Paths.openDirectory(absolutePath: home + "/Projects/b" + dir)
        return try Paths.statAt(fd, name).allocatedBytes
    }

    /// FS-020: the root is measured when it opens, in the space its files take; a file with two names counts once and a
    /// link not at all.
    @Test func theRootIsMeasuredWhenItOpens() throws {
        let plain = try Self.fixture("budget-scan-plain", extras: false)
        let extra = try Self.fixture("budget-scan-extra")
        let a = try Self.openRoot(plain, caps: "max_root_bytes=1GiB")
        let b = try Self.openRoot(extra, caps: "max_root_bytes=1GiB")
        #expect(a.usedBytes > 0)
        #expect(a.usedBytes == b.usedBytes)
        #expect(b.budget == 1 << 30)
    }

    /// FS-020 and deep run 7: a one byte file takes a whole block, and the budget counts the block.
    @Test func smallFilesCountAsWholeBlocks() throws {
        let home = try Self.fixture("budget-blocks")
        let root = try Self.openRoot(home, spareBlocks: 2)
        let before = root.usedBytes
        #expect(Self.accepted(root, "n1", 1))
        #expect(root.usedBytes == before + Self.block)
        #expect(Self.accepted(root, "n2", 1))
        #expect(root.usedBytes == before + 2 * Self.block)
        #expect(Self.refusal(root, "n3", 1)?.contains("budget") == true)
        #expect(root.usedBytes == before + 2 * Self.block)
    }

    /// FS-020: a write that would pass the budget is refused with the refusal code, and takes nothing.
    @Test func aWritePastTheBudgetIsRefused() throws {
        let home = try Self.fixture("budget-write")
        let root = try Self.openRoot(home, spareBlocks: 3)
        let before = root.usedBytes
        #expect(Self.accepted(root, "n1", Int(2 * Self.block)))
        #expect(root.usedBytes == before + 2 * Self.block)
        #expect(Self.refusal(root, "n2", Int(2 * Self.block))?.contains("budget") == true)
        #expect(root.usedBytes == before + 2 * Self.block)
        #expect(Self.accepted(root, "n2", 1))
        #expect(Self.refusal(root, "n3", 1) != nil)
    }

    /// FS-020: a replacement counts only its growth in blocks, and a smaller one gives blocks back.
    @Test func aReplacementCountsOnlyItsGrowth() throws {
        let home = try Self.fixture("budget-replace")
        let root = try Self.openRoot(home, spareBlocks: 2)
        let c = try Self.allocated(home, "/sub", "c")
        let before = root.usedBytes
        #expect(Self.accepted(root, "sub/c", Int(2 * Self.block)))      // grows from c to two blocks
        #expect(root.usedBytes == before + 2 * Self.block - c)
        #expect(Self.refusal(root, "sub/c", Int(5 * Self.block)) != nil)
        #expect(root.usedBytes == before + 2 * Self.block - c)
        #expect(Self.accepted(root, "sub/c", 1))                         // shrinks to one block
        #expect(root.usedBytes == before + Self.block - c)
    }

    /// FS-020: removing a file, and a rename over a file, give its space back; reading and listing are never refused.
    @Test func removeAndRenameGiveSpaceBack() throws {
        let home = try Self.fixture("budget-free")
        let root = try Self.openRoot(home, spareBlocks: 1)
        let c = try Self.allocated(home, "/sub", "c")
        let start = root.usedBytes
        #expect(Self.refusal(root, "big", Int(2 * Self.block)) != nil)
        _ = try FsCapability.remove(root: root, path: "sub/c")
        #expect(root.usedBytes == start - c)
        #expect(Self.accepted(root, "big", Int(Self.block)))
        #expect(root.usedBytes == start - c + Self.block)
        _ = try FsCapability.renamePath(root: root, from: "big", to: "a2")      // replaces a name of "a" that has another name: nothing freed
        #expect(root.usedBytes == start - c + Self.block)
        _ = try FsCapability.list(root: root, path: "", maxEntries: nil)
        #expect(try FsCapability.read(root: root, path: "a", offset: 0, length: 10).bytes == 10)
    }

    /// FS-020: a rename over a file that has no other name frees what that file took.
    @Test func aRenameOverAFileFreesIt() throws {
        let home = try Self.fixture("budget-rename")
        let root = try Self.openRoot(home, spareBlocks: 3)
        #expect(Self.accepted(root, "big", Int(2 * Self.block)))
        let c = try Self.allocated(home, "/sub", "c")
        let before = root.usedBytes
        _ = try FsCapability.renamePath(root: root, from: "big", to: "sub/c")
        #expect(root.usedBytes == before - c)
    }

    /// FS-020: a row without `max_root_bytes` has no budget and is not measured.
    @Test func aRowWithoutABudgetIsNotLimited() throws {
        let root = try Self.openRoot(try Self.fixture("budget-none"), caps: "")
        #expect(root.budget == nil)
        #expect(root.usedBytes == 0)
        #expect(Self.accepted(root, "big", 5 * 1024 * 1024))
    }

    /// FS-020: a tree too deep to measure refuses the root that has a budget, and only that one.
    @Test func aRootThatCannotBeMeasuredIsRefused() throws {
        let home = try Fixture.make("budget-deep", """
            mkdir -p .ssh Library Projects/b Projects/c && cd Projects/b \
            && i=0 && while [ $i -lt 520 ]; do mkdir d && cd d; i=$((i+1)); done
            """)
        let table = try ClientTable.parse("""
            c\tfs\tb\t\(home)/Projects/b\tlist,stat\tmax_root_bytes=1000
            c\tfs\tc\t\(home)/Projects/c\tlist,stat\t

            """, home: home)
        let forbidden = ForbiddenLocations(home: home, stateDirectory: home + "/state-missing")
        let (roots, failures) = RootLoader.openAll(table, forbidden: forbidden)
        #expect(roots.map(\.id) == ["c"])
        #expect(failures.map(\.id) == ["b"])
        #expect(failures.first?.reason.contains("byte budget") == true)
    }

    /// FS-020 and SYS-002: the cap is read from the table and shown to the client only when it is set.
    @Test func theCapParsesAndIsReported() throws {
        var caps = Caps()
        #expect(caps.json.objectValue?["max_root_bytes"] == nil)
        caps.maxRootBytes = 2048
        #expect(caps.json.objectValue?["max_root_bytes"] != nil)
        let table = try ClientTable.parse("c\tfs\tb\t/private/tmp\tlist\tmax_root_bytes=2GiB\n", home: "/private/tmp")
        #expect(table.rows.first?.caps.maxRootBytes == 2 * 1024 * 1024 * 1024)
        #expect(throws: TableError.self) { _ = try ClientTable.parse("c\tfs\tb\t/private/tmp\tlist\tmax_root_bytes=lots\n", home: "/private/tmp") }
    }
}
