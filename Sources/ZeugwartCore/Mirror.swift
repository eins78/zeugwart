// The one composite of the CLI (is.ars.zeugwart.MIRROR-001): mirror a local directory into a broker root.
// Lists the remote tree, walks the local tree descriptor-relative (never following a local
// symlink), writes files whose size, mtime or permission bits differ, removes remote entries
// absent locally when `delete` is set.
//
// The quick check is rsync's: a file whose size, mtime and permission bits match on both sides
// is unchanged; anything else is written (a touched file with the same bytes included, so the
// remote mtime follows and the next run is quick again). Writes carry the local mtime and mode
// (`fs.write` sets both on the temp file before the rename), so the broker path and the
// `rsync -a` fallback agree on what is up to date, and a run over an unchanged archive costs one
// listing per directory, not a read of every byte (M3: the two archive roots hold 23 000 files
// and 4.6 GB; the content compare of M1 read all of it). `checksum` is the verification mode:
// every size match is compared by content through `fs.read`, a file with the same bytes counts
// as unchanged whatever its mtime, and only a content difference is written.
//
// Writes also carry the local permission bits (`mode`), so a 0600 file stays 0600 in the archive;
// a file whose bits differ remotely is rewritten (there is no chmod verb, and it is rare).
//
// A local file above the protocol's 64 MiB frame cannot go through `fs.write`; it is counted as
// skipped, the remote copy (if any) stays as it is, and the run still exits 0. Deleting it
// remotely would make the two paths flap the same name every day.
import ZeugwartSys
import Foundation
import SystemPackage

public struct MirrorOptions: Sendable {
    public var delete = false
    public var excludes: [String] = []          // basenames, matched at any depth (rsync --exclude=name)
    public var checksum = false                 // compare content even when size and mtime match
    public var verbose = false
    public init() {}
}

public struct MirrorReport: Sendable {
    public var written = 0
    public var unchanged = 0
    public var directoriesCreated = 0
    public var removed = 0
    public var skippedSymlinks = 0
    public var skippedOther = 0
    public var skippedOversize = 0
    public var failures: [String] = []
    public init() {}

    public var summary: String {
        "written=\(written) unchanged=\(unchanged) mkdir=\(directoriesCreated) removed=\(removed) skipped_symlinks=\(skippedSymlinks) skipped_other=\(skippedOther) skipped_oversize=\(skippedOversize) failures=\(failures.count)"
    }
}

public enum Mirror {
    private static let chunk = 16 * 1024 * 1024
    public static let maxFileBytes: Int64 = 64 * 1024 * 1024   // one fs.write frame (is.ars.zeugwart.WIRE-006, is.ars.zeugwart.MIRROR-007)

    struct Entry: Equatable {
        var size: Int64
        var mtimeNs: Int64
        var mode: UInt16
    }

    private struct RemoteTree {
        var files: [String: Entry] = [:]       // relative path → size, mtime
        var directories: Set<String> = []       // relative paths
    }

    private struct LocalTree {
        var files: [String: Entry] = [:]
        var directories: [String] = []          // pre-order
        var skippedSymlinks = 0
        var skippedOther = 0
    }

    public static func run(client: BrokerClient, localDirectory: String, rootId: String, sub: String?,
                           options: MirrorOptions, log: (String) -> Void) throws(BrokerError) -> MirrorReport {
        var report = MirrorReport()
        let local = try Root.local(directory: localDirectory)
        let excluded = Set(options.excludes)

        // Remote first: a failure here means the broker path is unavailable, and the caller falls back.
        var remote = RemoteTree()
        try listRemote(client, rootId: rootId, prefix: sub ?? "", relative: "", into: &remote, excluded: excluded)

        var tree = LocalTree()
        try walkLocal(local, components: [], relative: "", into: &tree, excluded: excluded)
        report.skippedSymlinks = tree.skippedSymlinks
        report.skippedOther = tree.skippedOther

        func remotePath(_ rel: String) -> String {
            guard let sub, !sub.isEmpty else { return rel }
            return rel.isEmpty ? sub : sub + "/" + rel
        }

        // Directories, pre-order, so parents exist before children. fs.mkdir is one level
        // (is.ars.zeugwart.FS-008), so a sub path like "host-a/state" is created prefix by prefix.
        if let sub, !sub.isEmpty, !remote.directories.contains("") {
            var prefix = ""
            for component in sub.split(separator: "/") {
                prefix = prefix.isEmpty ? String(component) : prefix + "/" + component
                try ensureRemoteDirectory(client, rootId: rootId, path: prefix, exists: false, report: &report, log: log)
            }
        }
        for dir in tree.directories where !remote.directories.contains(dir) {
            try ensureRemoteDirectory(client, rootId: rootId, path: remotePath(dir), exists: false, report: &report, log: log)
            remote.directories.insert(dir)
        }

        // Files: unchanged when size and mtime match (quick check); otherwise write when missing,
        // when the size differs, or when the content differs. Oversize files are skipped, not failed.
        for (rel, entry) in tree.files.sorted(by: { $0.key < $1.key }) {
            let path = remotePath(rel)
            if entry.size > Mirror.maxFileBytes {
                report.skippedOversize += 1
                log("skip \(rel): \(entry.size) bytes is above the \(Mirror.maxFileBytes) byte frame; the remote copy is left as it is")
                continue
            }
            if !options.checksum, let r = remote.files[rel], r == entry {
                report.unchanged += 1
                continue
            }
            do {
                let bytes = try readLocal(local, rel)
                if options.checksum, let r = remote.files[rel], r.size == entry.size,
                   try sameContent(client, rootId: rootId, path: path, local: bytes) {
                    report.unchanged += 1
                    continue
                }
                _ = try client.call("fs.write", .object([
                    "root": .string(rootId), "path": .string(path),
                    "data_b64": .string(Data(bytes).base64EncodedString()),
                    "mtime_ns": .int64(entry.mtimeNs),
                    "mode": .int(Int(entry.mode)),
                ]))
                report.written += 1
                if options.verbose { log("put \(rel) (\(entry.size) bytes)") }
            } catch let e as ClientError {
                report.failures.append("\(rel): \(e)")
            } catch let e as BrokerError {
                report.failures.append("\(rel): \(e.message)")
            } catch {
                report.failures.append("\(rel): \(error)")
            }
        }

        // Deletions, post-order: files, then directories deepest first.
        if options.delete {
            for rel in remote.files.keys.sorted() where tree.files[rel] == nil {
                remove(client, rootId: rootId, path: remotePath(rel), label: rel, report: &report, log: log, verbose: options.verbose)
            }
            let localDirs = Set(tree.directories)
            for rel in remote.directories.sorted(by: { $0.count > $1.count }) where !rel.isEmpty && !localDirs.contains(rel) {
                remove(client, rootId: rootId, path: remotePath(rel), label: rel + "/", report: &report, log: log, verbose: options.verbose)
            }
        }
        return report
    }

    // MARK: Remote side

    private static func listRemote(_ client: BrokerClient, rootId: String, prefix: String, relative: String,
                                   into tree: inout RemoteTree, excluded: Set<String>) throws(BrokerError) {
        let path = relative.isEmpty ? prefix : (prefix.isEmpty ? relative : prefix + "/" + relative)
        let entries: JSONValue
        do { entries = try client.call("fs.list", .object(["root": .string(rootId), "path": .string(path)])) } catch {
            if case .rpc(let code, _, _) = error, code == -32005, !relative.isEmpty || !prefix.isEmpty {
                return      // the sub directory does not exist yet; mkdir creates it
            }
            throw BrokerError.other("fs.list \(path): \(error)", nil)
        }
        tree.directories.insert(relative)
        for entry in entries.arrayValue ?? [] {
            guard let name = entry["name"]?.stringValue, let type = entry["type"]?.stringValue else { continue }
            if excluded.contains(name) { continue }
            let rel = relative.isEmpty ? name : relative + "/" + name
            switch type {
            case "file":
                tree.files[rel] = Entry(size: entry["size"]?.int64Value ?? 0, mtimeNs: entry["mtime_ns"]?.int64Value ?? 0,
                                        mode: UInt16(clamping: entry["mode"]?.intValue ?? 0o644))
            case "dir":
                try listRemote(client, rootId: rootId, prefix: prefix, relative: rel, into: &tree, excluded: excluded)
            default:
                continue        // `other` entries are never touched
            }
        }
    }

    private static func ensureRemoteDirectory(_ client: BrokerClient, rootId: String, path: String, exists: Bool,
                                              report: inout MirrorReport, log: (String) -> Void) throws(BrokerError) {
        if exists { return }
        do {
            _ = try client.call("fs.mkdir", .object(["root": .string(rootId), "path": .string(path)]))
            report.directoriesCreated += 1
            log("mkdir \(path)")
        } catch {
            if case .rpc(let code, let message, _) = error, code == -32003, message.contains("already exists") { return }
            throw BrokerError.other("fs.mkdir \(path): \(error)", nil)
        }
    }

    private static func sameContent(_ client: BrokerClient, rootId: String, path: String, local: [UInt8]) throws(ClientError) -> Bool {
        var offset = 0
        while offset < local.count {
            let len = min(chunk, local.count - offset)
            let reply = try client.call("fs.read", .object([
                "root": .string(rootId), "path": .string(path),
                "offset": .int(offset), "len": .int(len),
            ]))
            guard let b64 = reply["data_b64"]?.stringValue, let data = Data(base64Encoded: b64) else { return false }
            if Array(data) != Array(local[offset..<(offset + len)]) { return false }
            offset += len
        }
        return true
    }

    private static func remove(_ client: BrokerClient, rootId: String, path: String, label: String,
                               report: inout MirrorReport, log: (String) -> Void, verbose: Bool) {
        do {
            _ = try client.call("fs.remove", .object(["root": .string(rootId), "path": .string(path)]))
            report.removed += 1
            if verbose { log("rm \(label)") }
        } catch {
            report.failures.append("rm \(label): \(error)")
        }
    }

    // MARK: Local side (descriptor-relative, symlinks never followed)

    private static func walkLocal(_ root: Root, components: [String], relative: String,
                                  into tree: inout LocalTree, excluded: Set<String>) throws(BrokerError) {
        let resolver = Resolver(root: root)
        let dir = try resolver.directory(components)
        let names: [String]
        do { names = try Paths.listDirectory(dir) } catch { throw Resolver.map(error, "list \(relative)") }
        for name in names.sorted() {
            if excluded.contains(name) { continue }
            let info: FileInfo
            do { info = try Paths.statAt(dir, name) } catch {
                if error == .noSuchFileOrDirectory { continue }
                throw Resolver.map(error, "stat \(relative)/\(name)")
            }
            let rel = relative.isEmpty ? name : relative + "/" + name
            if info.identity.dev != root.identity.dev {
                tree.skippedOther += 1
                continue
            }
            switch info.kind {
            case .file:
                tree.files[rel] = Entry(size: info.size, mtimeNs: info.mtimeNs, mode: info.mode)
            case .dir:
                tree.directories.append(rel)
                try walkLocal(root, components: components + [name], relative: rel, into: &tree, excluded: excluded)
            case .other:
                tree.skippedSymlinks += 1
            }
        }
    }

    private static func readLocal(_ root: Root, _ relative: String) throws(BrokerError) -> [UInt8] {
        let resolver = Resolver(root: root)
        let entry = try resolver.entry(try RelativePath.components(relative), expect: .file)
        guard entry.info.size <= Mirror.maxFileBytes else { throw BrokerError.refused("\(relative) is larger than 64 MiB") }
        do { return try Paths.read(entry.fd, offset: 0, length: Int(entry.info.size)) } catch {
            throw Resolver.map(error, "read \(relative)")
        }
    }
}
