// The disk space a root takes, for its budget (is.ars.zeugwart.FS-020): the blocks of the regular files below it, a file with
// several names counted once, a folder on another volume and anything that is not a regular file or folder skipped.
import SystemPackage
import ZeugwartSys

enum RootUsage {
    /// nil when the root cannot be measured: a folder cannot be listed or the tree passes 512 levels.
    static func measure(_ dir: borrowing OwnedFD, device: Int32) -> Int64? {
        var seen: Set<FileIdentity> = []
        var total: Int64 = 0
        guard walk(dir, device: device, depth: 0, seen: &seen, total: &total) else { return nil }
        return total
    }

    private static func walk(_ dir: borrowing OwnedFD, device: Int32, depth: Int, seen: inout Set<FileIdentity>, total: inout Int64) -> Bool {
        if depth > 512 { return false }
        let names: [String]
        do { names = try Paths.listDirectory(dir) } catch { return false }
        for name in names {
            let info: FileInfo
            do { info = try Paths.statAt(dir, name) } catch {
                if error == .noSuchFileOrDirectory || error == .notDirectory { continue }      // gone since the listing
                return false
            }
            guard info.identity.dev == device else { continue }
            switch info.kind {
            case .file:
                if seen.insert(info.identity).inserted { total += info.allocatedBytes }
            case .dir:
                do {
                    let sub = try Paths.openAt(dir, name, .directory)
                    guard walk(sub, device: device, depth: depth + 1, seen: &seen, total: &total) else { return false }
                } catch {
                    if error == .noSuchFileOrDirectory || error == .notDirectory { continue }
                    return false
                }
            case .other:
                continue
            }
        }
        return true
    }
}
