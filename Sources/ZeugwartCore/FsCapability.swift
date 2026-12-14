// Capability `fs` (is.ars.zeugwart.FS-001) on top of the path rules of is.ars.zeugwart.PATH-003. Every method takes a Root the
// authorisation layer already matched to the client and verb.
public import ZeugwartSys
import Foundation
import SystemPackage

public struct FsResult: Sendable {
    public let value: JSONValue
    public let identity: FileIdentity?
    public let bytes: Int
}

public enum FsCapability {
    private static let datalessRetries = 3

    private static func entryJSON(name: String?, _ info: FileInfo, withIdentity: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "type": .string(info.kind.rawValue),
            "size": .int64(info.size),
            "mtime_ns": .int64(info.mtimeNs),
            "mode": .int(Int(info.mode)),
            "nlink": .int(info.nlink),
            "dataless": .bool(info.dataless),
        ]
        if let name { o["name"] = .string(name) }
        if withIdentity {
            o["dev"] = .int(Int(info.identity.dev))
            o["ino"] = .uint64(info.identity.ino)
        }
        return .object(o)
    }

    // MARK: fs.list

    public static func list(root: Root, path: String, maxEntries: Int?) throws(BrokerError) -> FsResult {
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let dir = try resolver.directory(components)
        let dirInfo: FileInfo
        do { dirInfo = try Paths.stat(dir) } catch { throw Resolver.map(error, "stat") }
        let limit = maxEntries ?? root.caps.maxEntries
        guard limit >= 0, limit <= root.caps.maxEntries else {
            throw BrokerError.refused("max_entries exceeds the cap of \(root.caps.maxEntries)")
        }
        let names: [String]
        do { names = try Paths.listDirectory(dir, limit: limit) } catch {
            if error == .argListTooLong { throw BrokerError.refused("directory holds more than \(limit) entries") }
            throw Resolver.map(error, "list")
        }
        var entries: [JSONValue] = []
        for name in names.sorted() {
            let info: FileInfo
            do { info = try Paths.statAt(dir, name) } catch {
                if error == .noSuchFileOrDirectory { continue }      // raced with a removal
                throw Resolver.map(error, "stat")
            }
            // Entries on another volume or of another type are listed by name only (is.ars.zeugwart.FS-003).
            if info.kind == .other || info.identity.dev != root.identity.dev {
                entries.append(.object(["name": .string(name), "type": .string("other")]))
            } else {
                entries.append(entryJSON(name: name, info, withIdentity: false))
            }
        }
        return FsResult(value: .array(entries), identity: dirInfo.identity, bytes: entries.count)
    }

    // MARK: fs.stat

    public static func statPath(root: Root, path: String) throws(BrokerError) -> FsResult {
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let entry = try resolver.entry(components)
        return FsResult(value: entryJSON(name: nil, entry.info, withIdentity: true), identity: entry.info.identity, bytes: 0)
    }

    // MARK: fs.read

    public static func read(root: Root, path: String, offset: Int64, length: Int) throws(BrokerError) -> FsResult {
        guard offset >= 0 else { throw BrokerError.invalidParams("offset must be >= 0") }
        guard length >= 0, length <= root.caps.maxReadBytes else {
            throw BrokerError.refused("len exceeds the cap of \(root.caps.maxReadBytes) bytes")
        }
        // The end-of-file test and the read loop add the two (is.ars.zeugwart.FS-018).
        guard !offset.addingReportingOverflow(Int64(length)).overflow else {
            throw BrokerError.invalidParams("offset + len exceeds 2^63 - 1")
        }
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let entry = try resolver.entry(components, expect: .file)
        let info = entry.info
        // A dataless (evicted) iCloud file: the read may block while the download runs or return
        // EINTR. Paths.read retries EINTR three times; after that the request is `busy`. The 10 s
        // cap of is.ars.zeugwart.FS-014 is not implemented in M1; the retries are the whole wait.
        let bytes: [UInt8]
        do { bytes = try Paths.read(entry.fd, offset: offset, length: length) } catch {
            throw error == .interrupted ? BrokerError.busy : Resolver.map(error, "read")
        }
        let eof = offset + Int64(bytes.count) >= info.size || bytes.count < length
        let value: JSONValue = .object([
            "data_b64": .string(Data(bytes).base64EncodedString()),
            "eof": .bool(eof),
        ])
        return FsResult(value: value, identity: info.identity, bytes: bytes.count)
    }

    // MARK: fs.write

    /// `mode` is the permission bits for the new file (0o644 when absent, as before M3); a mirror
    /// passes the source's bits so a 0600 file does not become 0644 in the archive.
    public static func write(root: Root, path: String, data: [UInt8], mtimeNs: Int64?, mode: UInt16? = nil, ifAbsent: Bool) throws(BrokerError) -> FsResult {
        guard data.count <= root.caps.maxWriteBytes else {
            throw BrokerError.refused("data exceeds the cap of \(root.caps.maxWriteBytes) bytes")
        }
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let parent = try resolver.parent(components)
        let leaf = parent.leaf
        // What is there now? Only a regular file (or nothing) may be replaced.
        var replacedBytes: Int64 = 0
        do {
            let existing = try Paths.statAt(parent.dir, leaf)
            if ifAbsent { throw BrokerError.refused("already exists") }
            guard existing.kind == .file, existing.identity.dev == root.identity.dev else {
                throw BrokerError.refused("target is not a regular file")
            }
            guard existing.nlink <= 1 else { throw BrokerError.refused("hardlinked file") }
            replacedBytes = existing.allocatedBytes
        } catch let e as Errno {
            if e != .noSuchFileOrDirectory { throw Resolver.map(e, "stat") }
        } catch let e as BrokerError {
            throw e
        } catch {
            throw BrokerError.other("stat failed", nil)
        }
        // The root's byte budget (is.ars.zeugwart.FS-020): a write that grows the root past it is refused before
        // anything is created; the growth is taken now and given back if the write fails.
        let growth = Root.allocation(ofSize: data.count) - replacedBytes
        if growth > 0, !root.reserve(growth), let budget = root.budget {
            throw BrokerError.refused("the root's byte budget of \(budget) bytes would be exceeded")
        }
        let temp = ".zeugwart-" + String(UInt64.random(in: .min ... .max), radix: 16)
        let tempFD: OwnedFD
        do { tempFD = try Paths.openAt(parent.dir, temp, .createExclusive) } catch {
            if growth > 0 { root.adjust(-growth) }
            throw Resolver.map(error, "create")
        }
        do {
            // The bits are set before the first byte: the temp file is created 0600, so a 0600
            // file is never readable by others at the umask's bits while it is being written.
            // Without `mode` the file gets 0644 less the umask, as a plain create with 0644 would.
            try Paths.setMode(tempFD, mode ?? (0o644 & ~Paths.creationMask))
            // A write that meets EINTR answers busy at once; only a read retries (is.ars.zeugwart.FS-013).
            try Paths.writeAll(tempFD, data, retries: 0)
            try Paths.sync(tempFD)
            if let mtimeNs { try Paths.setModificationTime(tempFD, nanoseconds: mtimeNs) }
            let info = try Paths.stat(tempFD)
            // With `if_absent` the stat above is only a fast refusal: a writer that found the name
            // absent too may have renamed into it since, and the exclusive rename refuses then
            // (EEXIST, "already exists") instead of replacing its file (is.ars.zeugwart.FS-017).
            try Paths.rename(in: parent.dir, temp, to: parent.dir, leaf, exclusive: ifAbsent)
            if growth < 0 { root.adjust(growth) }
            let value: JSONValue = .object([
                "size": .int64(info.size),
                "dev": .int(Int(info.identity.dev)),
                "ino": .uint64(info.identity.ino),
            ])
            return FsResult(value: value, identity: info.identity, bytes: data.count)
        } catch {
            do { try Paths.remove(in: parent.dir, temp, directory: false) } catch { /* the temp name may already be gone */ }
            if growth > 0 { root.adjust(-growth) }
            throw error == .interrupted ? BrokerError.busy : Resolver.map(error, "write")
        }
    }

    // MARK: fs.mkdir

    public static func makeDirectory(root: Root, path: String) throws(BrokerError) -> FsResult {
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let parent = try resolver.parent(components)
        do { try Paths.makeDirectory(in: parent.dir, parent.leaf) } catch { throw Resolver.map(error, "mkdir") }
        let info: FileInfo
        do { info = try Paths.statAt(parent.dir, parent.leaf) } catch { throw Resolver.map(error, "stat") }
        return FsResult(value: .object([:]), identity: info.identity, bytes: 0)
    }

    // MARK: fs.remove

    public static func remove(root: Root, path: String) throws(BrokerError) -> FsResult {
        let resolver = Resolver(root: root)
        let components = try RelativePath.components(path)
        let parent = try resolver.parent(components)
        let info: FileInfo
        do { info = try Paths.statAt(parent.dir, parent.leaf) } catch { throw Resolver.map(error, "stat") }
        guard info.identity.dev == root.identity.dev else { throw BrokerError.refused("crosses a volume") }
        switch info.kind {
        case .file:
            do { try Paths.remove(in: parent.dir, parent.leaf, directory: false) } catch { throw Resolver.map(error, "remove") }
            if info.nlink <= 1 { root.adjust(-info.allocatedBytes) }
        case .dir:
            do { try Paths.remove(in: parent.dir, parent.leaf, directory: true) } catch { throw Resolver.map(error, "rmdir") }
        case .other:
            throw BrokerError.refused("not a regular file or directory")
        }
        return FsResult(value: .object([:]), identity: info.identity, bytes: 0)
    }

    // MARK: fs.rename

    public static func renamePath(root: Root, from: String, to: String) throws(BrokerError) -> FsResult {
        let resolver = Resolver(root: root)
        let source = try resolver.parent(try RelativePath.components(from))
        let target = try resolver.parent(try RelativePath.components(to))
        let info: FileInfo
        do { info = try Paths.statAt(source.dir, source.leaf) } catch { throw Resolver.map(error, "stat") }
        guard info.kind != .other, info.identity.dev == root.identity.dev else {
            throw BrokerError.refused("not a regular file or directory")
        }
        var replacedBytes: Int64 = 0      // a regular file the rename replaces: its bytes leave the root
        do {
            let existing = try Paths.statAt(target.dir, target.leaf)
            if existing.kind == .other { throw BrokerError.refused("target is not a regular file or directory") }
            if existing.kind == .file, existing.nlink <= 1, existing.identity != info.identity { replacedBytes = existing.allocatedBytes }
        } catch let e as Errno {
            if e != .noSuchFileOrDirectory { throw Resolver.map(e, "stat") }
        } catch let e as BrokerError {
            throw e
        } catch {
            throw BrokerError.other("stat failed", nil)
        }
        do { try Paths.rename(in: source.dir, source.leaf, to: target.dir, target.leaf) } catch { throw Resolver.map(error, "rename") }
        root.adjust(-replacedBytes)
        return FsResult(value: .object([:]), identity: info.identity, bytes: 0)
    }
}
