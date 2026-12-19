// Roots are open directory descriptors (is.ars.zeugwart.PATH-002), opened at start with O_NOFOLLOW_ANY, their
// dev:ino recorded. Forbidden locations (is.ars.zeugwart.PATH-009) are checked by inode, not spelling.
public import ZeugwartSys
import SystemPackage
import Synchronization

/// One root of one client. A final class so per-connection threads can share it; the
/// descriptor inside is borrowed, never copied.
public final class Root: Sendable {
    public let client: String
    public let id: String
    public let path: String
    public let fd: OwnedFD
    public let identity: FileIdentity
    public let verbs: Set<Verb>
    public let caps: Caps
    /// The byte budget of the root (`max_root_bytes`), nil when the row sets none (is.ars.zeugwart.FS-020).
    public let budget: Int64?
    private let used: Mutex<Int64>

    init(row: ClientRow, fd: consuming OwnedFD, identity: FileIdentity, usedBytes: Int64 = 0) {
        self.client = row.client
        self.id = row.id
        self.path = row.target
        self.fd = fd
        self.identity = identity
        self.verbs = row.verbs
        self.caps = row.caps
        self.budget = row.caps.maxRootBytes.map { Int64($0) }
        self.used = Mutex(usedBytes)
    }

    /// The disk space a file of `size` bytes takes: whole blocks of 4096 bytes, none for an empty file.
    static func allocation(ofSize size: Int) -> Int64 {
        size <= 0 ? 0 : Int64((size + 4095) / 4096) * 4096
    }

    /// Bytes the broker counts in the root: measured once when the root opened, then kept by counters.
    public var usedBytes: Int64 { used.withLock { $0 } }

    /// Takes `bytes` of the budget for a write that grows the root; false (nothing taken) when it would pass the budget.
    func reserve(_ bytes: Int64) -> Bool {
        guard let budget else { return true }
        return used.withLock { u in
            if bytes > 0 && u + bytes > budget { return false }
            u += bytes
            return true
        }
    }

    /// Changes the count by `delta` (a removal, a shrinking write, a give-back of a failed write).
    func adjust(_ delta: Int64) {
        guard budget != nil else { return }
        used.withLock { $0 = max(0, $0 + delta) }
    }

    /// A root that stands for a local directory on the client side (the `mirror` source).
    /// Not subject to the forbidden-location rule: the client already has that access.
    public static func local(directory: String) throws(BrokerError) -> Root {
        let row = ClientRow(client: "local", capability: "fs", id: "local", target: directory,
                            verbs: Set(Verb.allCases), caps: Caps(), rawCaps: "")
        do {
            let fd = try Paths.openDirectory(absolutePath: directory)
            let info = try Paths.stat(fd)
            guard info.kind == .dir else { throw BrokerError.refused("not a directory") }
            return Root(row: row, fd: fd, identity: info.identity)
        } catch let e as Errno {
            throw Resolver.map(e, "open \(directory)")
        } catch let e as BrokerError {
            throw e
        } catch {
            throw BrokerError.other("open \(directory) failed", nil)
        }
    }

    public var json: JSONValue {
        .object([
            "id": .string(id),
            "verbs": .array(verbs.sorted().map { .string($0.rawValue) }),
            "caps": caps.json,
        ])
    }
}

/// The locations no root may be or lie under (is.ars.zeugwart.PATH-009), resolved to inodes at start.
public struct ForbiddenLocations: Sendable {
    let rootOfFilesystem: FileIdentity?      // "/"
    let home: FileIdentity?                  // $HOME: refused as the root itself, allowed as an ancestor
    let hard: [FileIdentity]                 // ~/.ssh, ~/.claude, ~/.config, keychains, the broker's state dir: refused as self or ancestor
    let enclosing: [FileIdentity]            // the directories above each hard location's real target: refused as the root
    let containers: [FileIdentity]           // ancestors of $HOME and the data volume: refused as the root (they contain every forbidden location)
    let library: FileIdentity?               // ~/Library: forbidden unless ...
    let mobileDocuments: FileIdentity?       // ... the root is under ~/Library/Mobile Documents
    let unresolved: [String]                 // locations that exist but could not be identified: every root is refused
    let danglingLinks: [String]              // links inside a location that lead nowhere: skipped, logged
    let limitedWalks: [String]               // walks of a folder a link leads to that could not finish: logged, the roots that contain the folder are refused anyway

    /// Appends the paths of the symlinks below `dir`, walking real folders only (a link is never
    /// followed here, so the walk cannot loop). False when a folder cannot be listed or the walk
    /// passes 512 levels: the links below it are unknown (is.ars.zeugwart.PATH-015). A name that is
    /// gone or no longer a folder when the walk reaches it, because a client removed it meanwhile, is
    /// skipped, as `fs.list` skips it (is.ars.zeugwart.PATH-018).
    static func collectLinks(in dir: borrowing OwnedFD, path: String, into links: inout [String], depth: Int) -> Bool {
        if depth > 512 { return false }
        let names: [String]
        do { names = try Paths.listDirectory(dir) } catch { return false }
        for name in names {
            let info: FileInfo
            do { info = try Paths.statAt(dir, name) } catch {
                if error == .noSuchFileOrDirectory || error == .notDirectory { continue }
                return false
            }
            switch info.kind {
            case .dir:
                do {
                    let sub = try Paths.openAt(dir, name, .directory)
                    guard collectLinks(in: sub, path: path + "/" + name, into: &links, depth: depth + 1) else { return false }
                } catch {
                    if error == .noSuchFileOrDirectory || error == .notDirectory { continue }
                    return false
                }
            case .other:
                links.append(path + "/" + name)        // a symlink, socket or fifo; linkTarget tells them apart
            case .file:
                continue
            }
        }
        return true
    }

    static func parent(of dir: borrowing OwnedFD) -> OwnedFD? {
        do { return try Paths.openAt(dir, "..", .directory) } catch { return nil }
    }

    /// Appends the identities of `dir`'s ancestors up to and including "/". Recursive, because
    /// a noncopyable descriptor cannot be reassigned conditionally in a loop.
    static func collectAncestors(of dir: borrowing OwnedFD, into lineage: inout [FileIdentity], depth: Int) -> Bool {
        if depth > 512 { return false }
        guard let parent = parent(of: dir) else { return false }
        let info: FileInfo
        do { info = try Paths.stat(parent) } catch { return false }
        if info.identity == lineage[lineage.count - 1] { return true }      // ".." of "/" is "/"
        lineage.append(info.identity)
        return collectAncestors(of: parent, into: &lineage, depth: depth + 1)
    }

    /// The identities above `path`, nearest first, up to "/"; nil when the path cannot be opened.
    static func ancestors(of path: String) -> [FileIdentity]? {
        do {
            let fd = try Paths.openDirectory(absolutePath: path, followingSymlinks: true)
            var lineage = [try Paths.stat(fd).identity]
            guard collectAncestors(of: fd, into: &lineage, depth: 0) else { return nil }
            return Array(lineage.dropFirst())
        } catch {
            return nil
        }
    }

    enum Lookup {
        case found(FileIdentity)
        case absent                 // ENOENT: nothing there to protect
        case unresolved             // there, but not identifiable (permissions, a dangling link, ...)
    }

    /// A symlinked location is followed to its target, so the target is what is protected; only
    /// a location that does not exist is skipped. Anything else fails closed (see `unresolved`).
    /// ENOENT is also what a dangling symlink answers, so it means "absent" only when lstat finds
    /// nothing at the spelling: a dangling ~/.claude into a granted root let a client create the
    /// target inside its root (deep run 3, is.ars.zeugwart.PATH-014).
    static func lookup(_ path: String) -> Lookup {
        do {
            let fd = try Paths.openDirectory(absolutePath: path, followingSymlinks: true)
            return .found(try Paths.stat(fd).identity)
        } catch {
            return error == .noSuchFileOrDirectory && !Paths.entryExists(absolutePath: path) ? .absent : .unresolved
        }
    }

    public init(home: String, stateDirectory: String) {
        var unresolved: [String] = []
        // Labels with "~" for $HOME, like the other refusal reasons: no home path in a reason.
        func label(_ path: String) -> String {
            path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        }
        func required(_ path: String) -> FileIdentity? {
            switch ForbiddenLocations.lookup(path) {
            case .found(let i): return i
            case .absent, .unresolved: unresolved.append(label(path)); return nil
            }
        }
        func optional(_ path: String) -> FileIdentity? {
            switch ForbiddenLocations.lookup(path) {
            case .found(let i): return i
            case .absent: return nil
            case .unresolved: unresolved.append(label(path)); return nil
            }
        }
        rootOfFilesystem = required("/")
        self.home = required(home)
        var hard: [FileIdentity] = []
        var enclosing: [FileIdentity] = []
        var walk: [String] = []
        // The folders holding the links of a chain, each with the folders above it: a root that
        // contains one could rename it and point the chain at the client's own files
        // (is.ars.zeugwart.PATH-016). Folders inside a protected location are already closed.
        var limited: [String] = []
        // A problem with something the owner put in a secret location refuses every root. A problem
        // inside a folder that a link leads to is bounded (is.ars.zeugwart.PATH-018): that folder is itself
        // protected, so every root that contains it or lies under it is refused already, and the roots
        // elsewhere keep working; the problem is logged.
        func problem(_ what: String, top: Bool) {
            if top { unresolved.append(what) } else { limited.append(what) }
        }
        func protectChain(_ link: String, _ folders: [String], top: Bool = true) {
            for folder in folders {
                guard case .found(let i) = ForbiddenLocations.lookup(folder),
                      let above = ForbiddenLocations.ancestors(of: folder) else {
                    problem(label(link), top: top); continue
                }
                if hard.contains(i) || above.contains(where: { hard.contains($0) }) { continue }
                enclosing.append(i)
                enclosing += above
            }
        }
        var locationLinks: [(String, [String])] = []
        for p in [home + "/.ssh", home + "/.claude", home + "/.config", home + "/Library/Keychains", stateDirectory] {
            guard let i = optional(p) else { continue }
            hard.append(i)
            walk.append(p)
            // The directories above the location's real target: a symlinked ~/.ssh may point into
            // ~/Documents, and a root there must not contain it (is.ars.zeugwart.PATH-013).
            if let above = ForbiddenLocations.ancestors(of: p) { enclosing += above } else { unresolved.append(label(p) + "/..") }
            do {
                locationLinks.append((p, try Paths.linkFolders(absolutePath: p)))      // a link anywhere on its path
            } catch {
                unresolved.append(label(p))
            }
        }
        for (p, folders) in locationLinks { protectChain(p, folders) }
        // What a symlink inside a location leads to is protected like the location: a linked folder
        // is added to `hard` (and walked in turn), a linked file's folder and every folder above a
        // target to `enclosing`. A link that leads nowhere has nothing to protect and is skipped
        // (is.ars.zeugwart.PATH-015).
        var dangling: [String] = []
        var next = 0
        let locations = walk.count          // the first entries are the locations themselves, the rest are linked folders
        while next < walk.count {
            let start = walk[next]
            let top = next < locations
            next += 1
            var links: [String] = []
            let listed: Bool
            do {
                let fd = try Paths.openDirectory(absolutePath: start, followingSymlinks: true)
                listed = ForbiddenLocations.collectLinks(in: fd, path: start, into: &links, depth: 0)
            } catch {
                listed = false
            }
            if !listed { problem(label(start) + "/*", top: top); continue }
            for link in links {
                let target: Paths.LinkTarget
                do {
                    guard let t = try Paths.linkTarget(absolutePath: link) else { continue }
                    target = t
                } catch {
                    // ENOTDIR is a link that runs through a file: it leads nowhere as ENOENT does, and a client
                    // that may write could otherwise make every root refused by planting that file (PATH-015).
                    if error == .noSuchFileOrDirectory || error == .notDirectory || error == .tooManySymbolicLinkLevels {
                        dangling.append(label(link))
                    } else {
                        problem(label(link), top: top)
                    }
                    continue
                }
                // The folder that holds what the link leads to: the target itself for a folder. Cut at the last
                // "/" byte: `lastIndex(of: "/")` on the String missed a "/" that a mark beside it joins into one
                // Character, and named the folder above (is.ars.zeugwart.PATH-015).
                let folder: String
                if target.kind == .dir {
                    folder = target.realPath
                } else if let above = Paths.folder(of: target.realPath) {
                    folder = above
                } else {
                    problem(label(link), top: top); continue
                }
                guard case .found(let folderIdentity) = ForbiddenLocations.lookup(folder),
                      let above = ForbiddenLocations.ancestors(of: folder) else {
                    problem(label(link), top: top); continue
                }
                protectChain(link, target.linkFolders, top: top)
                // Inside a location already protected (most links in ~/.claude point back into it).
                if hard.contains(folderIdentity) || above.contains(where: { hard.contains($0) }) { continue }
                if target.kind == .dir {
                    hard.append(folderIdentity)
                    enclosing += above
                    walk.append(folder)
                } else {
                    enclosing.append(folderIdentity)
                    enclosing += above
                }
            }
        }
        self.hard = hard
        var seen: Set<FileIdentity> = []
        self.enclosing = enclosing.filter { seen.insert($0).inserted }
        self.danglingLinks = dangling
        self.limitedWalks = limited
        // A root ABOVE $HOME (/Users, /, the data volume, "~/Documents/../..") contains ~/.ssh and
        // every other forbidden location, and the ancestor walk cannot see that; the spec's list
        // is read as "nor any ancestor of $HOME" (review 2026-10-12, finding 3).
        var containers: [FileIdentity] = []
        if let above = ForbiddenLocations.ancestors(of: home) { containers = above } else { unresolved.append("~/..") }
        for p in ["/System/Volumes/Data", "/private"] {
            if let i = optional(p) { containers.append(i) }
        }
        self.containers = containers
        // ~/Library must be known: without it the "outside Mobile Documents" rule cannot apply.
        library = required(home + "/Library")
        // Mobile Documents is an exception, not a protection: unknown, the ~/Library rule refuses
        // every root under ~/Library, which is already closed. Without the iCloud Drive grant it
        // cannot be opened, and that must not cost the roots elsewhere.
        if case .found(let i) = ForbiddenLocations.lookup(home + "/Library/Mobile Documents") { mobileDocuments = i } else { mobileDocuments = nil }
        self.unresolved = unresolved
    }

    /// Walks the ancestry of `fd` up to "/", itself included, and names the rule a root breaks.
    func check(root fd: borrowing OwnedFD, identity: FileIdentity) -> String? {
        if let first = unresolved.first { return "forbidden location \(first) could not be resolved" }
        if identity == rootOfFilesystem { return "root is /" }
        if identity == home { return "root is $HOME" }
        if hard.contains(identity) { return "root is a forbidden location" }
        if containers.contains(identity) { return "root contains $HOME" }
        if enclosing.contains(identity) { return "root contains a forbidden location" }
        var lineage: [FileIdentity] = [identity]
        guard ForbiddenLocations.collectAncestors(of: fd, into: &lineage, depth: 0) else {
            return "cannot walk up from the root to /"
        }
        for ancestor in lineage.dropFirst() where hard.contains(ancestor) {
            return "root lies under a forbidden location"
        }
        if let library, lineage.contains(library) {
            guard let mobileDocuments, lineage.contains(mobileDocuments) else {
                return "root lies under ~/Library outside Mobile Documents"
            }
        }
        return nil
    }
}

public struct RootFailure: Sendable {
    public let client: String
    public let id: String
    public let reason: String
}

public enum RootLoader {
    private struct Rejected: Error {
        let reason: String
    }

    private static func openDirectory(_ path: String) throws(Rejected) -> OwnedFD {
        do { return try Paths.openDirectory(absolutePath: path) } catch { throw Rejected(reason: "open failed: \(error)") }
    }

    private static func statOf(_ fd: borrowing OwnedFD) throws(Rejected) -> FileInfo {
        do { return try Paths.stat(fd) } catch { throw Rejected(reason: "stat failed: \(error)") }
    }

    private static func openOne(_ row: ClientRow, forbidden: ForbiddenLocations) throws(Rejected) -> Root {
        let fd = try openDirectory(row.target)
        let info = try statOf(fd)
        guard info.kind == .dir else { throw Rejected(reason: "not a directory") }
        if let why = forbidden.check(root: fd, identity: info.identity) { throw Rejected(reason: why) }
        var used: Int64 = 0
        if row.caps.maxRootBytes != nil {
            guard let measured = RootUsage.measure(fd, device: info.identity.dev) else {
                throw Rejected(reason: "cannot measure the root for its byte budget")
            }
            used = measured
        }
        return Root(row: row, fd: fd, identity: info.identity, usedBytes: used)
    }

    /// Opens every fs row's target. A root that fails is reported and skipped (is.ars.zeugwart.PATH-011).
    public static func openAll(_ table: ClientTable, forbidden: ForbiddenLocations) -> (roots: [Root], failures: [RootFailure]) {
        var roots: [Root] = []
        var failures: [RootFailure] = []
        for row in table.rows where row.capability == "fs" {
            do {
                roots.append(try openOne(row, forbidden: forbidden))
            } catch {
                failures.append(RootFailure(client: row.client, id: row.id, reason: error.reason))
            }
        }
        return (roots, failures)
    }
}
