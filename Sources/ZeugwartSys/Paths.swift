// Paths.swift: the ONLY file that may hold a path-string file API or an open(2)-family call
// (gate 2, docs/design/language.md §6.3). Every open carries O_NOFOLLOW_ANY (is.ars.zeugwart.PATH-003). The kernel decides
// about symlinks; this file never inspects a path string beyond passing it to a syscall.
//
// `openDirectory(absolutePath:)` is the open that takes an absolute path, used for the roots of
// the client table, the state and log directories, and the local side of `mirror`.
// `entryExists(absolutePath:)` and `linkTarget(absolutePath:)` serve the forbidden locations alone.
// Everything else is relative to a borrowed descriptor and takes a single name component.
import Darwin
public import SystemPackage

public enum FileKind: String, Sendable, Codable {
    case file, dir, other
}

public struct FileIdentity: Sendable, Hashable {
    public let dev: Int32
    public let ino: UInt64
    public init(dev: Int32, ino: UInt64) {
        self.dev = dev
        self.ino = ino
    }
}

public struct FileInfo: Sendable, Equatable {
    public let kind: FileKind
    public let size: Int64
    public let allocatedBytes: Int64   // st_blocks * 512: the disk space the file takes (is.ars.zeugwart.FS-020)
    public let mtimeNs: Int64
    public let nlink: Int
    public let dataless: Bool
    public let mode: UInt16            // permission bits only (st_mode & 0o777)
    public let owner: UInt32           // st_uid
    public let identity: FileIdentity

    fileprivate init(_ st: stat) {
        switch st.st_mode & S_IFMT {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .dir
        default: kind = .other
        }
        size = Int64(st.st_size)
        allocatedBytes = Int64(st.st_blocks) * 512
        mtimeNs = FileInfo.nanoseconds(seconds: Int64(st.st_mtimespec.tv_sec), nanos: Int64(st.st_mtimespec.tv_nsec))
        nlink = Int(st.st_nlink)
        dataless = (st.st_flags & UInt32(SF_DATALESS)) != 0
        mode = UInt16(st.st_mode & 0o777)
        owner = st.st_uid
        identity = FileIdentity(dev: st.st_dev, ino: st.st_ino)
    }

    /// `seconds * 10^9 + nanos`, saturated at the Int64 bounds (is.ars.zeugwart.FS-015). A file's time
    /// is set by whoever wrote it, a client among them, and a trapping multiply on it ended the
    /// broker for every client (security review 2026-10-20).
    static func nanoseconds(seconds: Int64, nanos: Int64) -> Int64 {
        let (scaled, over) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if over { return seconds < 0 ? .min : .max }
        let (sum, carry) = scaled.addingReportingOverflow(nanos)
        if carry { return nanos < 0 ? .min : .max }
        return sum
    }
}

/// The fixed set of open modes the broker uses. No caller composes flags.
public struct OpenMode: Sendable {
    fileprivate let flags: Int32
    fileprivate let mode: mode_t

    private static let common = O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC

    /// A directory, for listing and for openat-relative work.
    public static let directory = OpenMode(flags: O_RDONLY | O_DIRECTORY | common, mode: 0)
    /// Any existing entry, read-only; the caller checks the kind with `stat` after the open.
    public static let readOnly = OpenMode(flags: O_RDONLY | common, mode: 0)
    /// A new file that must not exist yet (the temp file of an atomic write). Owner-only at
    /// creation; the writer sets the final bits with `setMode` before the first byte.
    public static let createExclusive = OpenMode(flags: O_WRONLY | O_CREAT | O_EXCL | common, mode: 0o600)
    /// Append-only, created if missing (the audit log).
    public static let appendCreate = OpenMode(flags: O_WRONLY | O_APPEND | O_CREAT | common, mode: 0o600)
}

public enum Paths {
    public static let interruptRetries = 3

    /// Whether a failed call is tried again: an interruption, and no more than `allowing` times so far
    /// (is.ars.zeugwart.FS-013: a read retries it, a client's write does not).
    public static func mayRetry(_ e: Errno, after interruptions: Int, allowing: Int) -> Bool {
        e == .interrupted && interruptions <= allowing
    }

    // MARK: Opening

    /// The one absolute-path open. Refuses a relative spelling and any symlink in the path (ELOOP).
    /// `followingSymlinks` is for the forbidden locations alone (is.ars.zeugwart.PATH-012): the broker's own list,
    /// read once at start, where a symlinked ~/.config must protect its target, not be skipped.
    public static func openDirectory(absolutePath: String, followingSymlinks: Bool = false) throws(Errno) -> OwnedFD {
        guard absolutePath.hasPrefix("/"), !absolutePath.utf8.contains(0) else {
            throw Errno.invalidArgument
        }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followingSymlinks ? 0 : O_NOFOLLOW_ANY)
        var attempt = 0
        while true {
            let fd = unsafe openat(AT_FDCWD, absolutePath, flags)
            if fd >= 0 { return OwnedFD(takingOwnershipOf: fd) }
            let e = Errno(rawValue: errno)
            attempt += 1
            if e != .interrupted || attempt > interruptRetries { throw e }
        }
    }

    /// openat(2) of one name relative to `dir`. `name` is one component, or ".." for the walk-up
    /// check, or "." for a fresh descriptor of the same directory (its own offset, for readdir).
    public static func openAt(_ dir: borrowing OwnedFD, _ name: String, _ mode: OpenMode) throws(Errno) -> OwnedFD {
        guard isSingleComponent(name) || name == ".." || name == "." else { throw Errno.invalidArgument }
        var attempt = 0
        while true {
            let fd = dir.withRaw { (d: Int32) -> Int32 in
                unsafe openat(d, name, mode.flags, mode.mode)
            }
            if fd >= 0 { return OwnedFD(takingOwnershipOf: fd) }
            let e = Errno(rawValue: errno)
            attempt += 1
            if e != .interrupted || attempt > interruptRetries { throw e }
        }
    }

    /// Whether anything stands at `absolutePath` itself, a dangling symlink included (lstat(2)).
    /// For the forbidden locations alone (is.ars.zeugwart.PATH-014): a followed open that meets
    /// ENOENT means "absent" only when nothing is there; any lstat error but ENOENT counts as there.
    public static func entryExists(absolutePath: String) -> Bool {
        guard absolutePath.hasPrefix("/"), !absolutePath.utf8.contains(0) else { return true }
        var st = Darwin.stat()
        if unsafe lstat(absolutePath, &st) == 0 { return true }
        return Errno(rawValue: errno) != .noSuchFileOrDirectory
    }

    /// Where a symlink inside a forbidden location leads (is.ars.zeugwart.PATH-015).
    public struct LinkTarget: Sendable {
        public let kind: FileKind
        public let identity: FileIdentity
        public let realPath: String        // every link on the way resolved, for the walk above it
        /// The real folder that holds each link the chain passes through, the first included: whoever
        /// can rename one of them can point the chain elsewhere (is.ars.zeugwart.PATH-016).
        public let linkFolders: [String]
    }

    /// The real folders holding every symlink met while resolving `absolutePath`, hop by hop as
    /// realpath(3) does: links in the middle of a path and links a link leads to alike.
    public static func linkFolders(absolutePath: String) throws(Errno) -> [String] {
        var folders: [String] = []
        var pending = Array(byteComponents(absolutePath).reversed())
        var real: [String] = []
        var links = 0
        while let c = pending.popLast() {
            if c.isEmpty || c == "." { continue }
            if c == ".." { if !real.isEmpty { real.removeLast() }; continue }
            let candidate = "/" + (real + [c]).joined(separator: "/")
            var st = Darwin.stat()
            guard unsafe lstat(candidate, &st) == 0 else { throw Errno(rawValue: errno) }
            guard (st.st_mode & S_IFMT) == S_IFLNK else { real.append(c); continue }
            links += 1
            guard links <= 32 else { throw Errno.tooManySymbolicLinkLevels }
            folders.append("/" + real.joined(separator: "/"))
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
#if compiler(>=6.4)
            let n = buffer.withUnsafeMutableBufferPointer { p in
                unsafe readlink(candidate, p.baseAddress, p.count - 1)
            }
#else
            let n = unsafe buffer.withUnsafeMutableBufferPointer { p in
                unsafe readlink(candidate, p.baseAddress, p.count - 1)
            }
#endif
            guard n >= 0 else { throw Errno(rawValue: errno) }
            let destination = String(decoding: buffer[..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if destination.utf8.first == slash { real = [] }
            pending += byteComponents(destination).reversed()
        }
        return folders
    }

    private static let slash = UInt8(ascii: "/")

    /// The components of a path between "/" bytes, empty ones dropped, as the kernel reads them. Swift's
    /// `split(separator: "/")` works on Characters, and a "/" with a combining mark, a joiner or a spacing mark
    /// after it, or a prepended mark before it, is part of one Character: the split left it inside a component.
    public static func byteComponents(_ path: String) -> [String] {
        path.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The folder that holds `path`: everything before its last "/" byte, "/" for a top-level name, nil without a
    /// "/". On bytes, for the reason `byteComponents` gives.
    public static func folder(of path: String) -> String? {
        guard let last = path.utf8.lastIndex(of: slash) else { return nil }
        if last == path.utf8.startIndex { return "/" }
        return String(decoding: path.utf8[..<last], as: UTF8.self)
    }

    /// What the symlink at `absolutePath` leads to, the kernel following the whole chain; nil when
    /// the entry there is not a symlink. For the forbidden locations alone (is.ars.zeugwart.PATH-015):
    /// ENOENT (or ELOOP) means the link leads nowhere.
    public static func linkTarget(absolutePath: String) throws(Errno) -> LinkTarget? {
        guard absolutePath.hasPrefix("/"), !absolutePath.utf8.contains(0) else { throw Errno.invalidArgument }
        var st = Darwin.stat()
        guard unsafe lstat(absolutePath, &st) == 0 else { throw Errno(rawValue: errno) }
        guard (st.st_mode & S_IFMT) == S_IFLNK else { return nil }
        guard let resolved = unsafe realpath(absolutePath, nil) else { throw Errno(rawValue: errno) }
        defer { unsafe free(resolved) }
        let real = unsafe String(cString: resolved)
        var target = Darwin.stat()
        guard unsafe fstatat(AT_FDCWD, real, &target, 0) == 0 else { throw Errno(rawValue: errno) }
        let info = FileInfo(target)
        return LinkTarget(kind: info.kind, identity: info.identity, realPath: real,
                          linkFolders: try linkFolders(absolutePath: absolutePath))
    }

    // MARK: Inspecting

    public static func stat(_ fd: borrowing OwnedFD) throws(Errno) -> FileInfo {
        var st = Darwin.stat()
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            unsafe fstat(d, &st)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
        return FileInfo(st)
    }

    /// fstatat(2) of one name, never following a symlink (a symlink reports as `.other`).
    /// The identity behind a raw descriptor number, or nil when the number is not open. Used by
    /// the OwnedFD unit test only: suites run in parallel, so a closed number may already be
    /// another open, and "closed" is then "a different file behind the number".
    public static func identity(ofRawDescriptor fd: Int32) -> FileIdentity? {
        var st = Darwin.stat()
        guard unsafe fstat(fd, &st) == 0 else { return nil }
        return FileIdentity(dev: st.st_dev, ino: st.st_ino)
    }

    public static func statAt(_ dir: borrowing OwnedFD, _ name: String) throws(Errno) -> FileInfo {
        guard isSingleComponent(name) else { throw Errno.invalidArgument }
        var st = Darwin.stat()
        let rc = dir.withRaw { (d: Int32) -> Int32 in
            unsafe fstatat(d, name, &st, AT_SYMLINK_NOFOLLOW)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
        return FileInfo(st)
    }

    /// Names in a directory, excluding "." and "..", unsorted. Reads through a fresh open of "."
    /// so the caller's descriptor keeps its offset (a dup would share it, and a second listing
    /// through the same root would start at the end). With a `limit`, reading stops at the entry after the
    /// limit and fails with `Errno.argListTooLong`: a directory of millions of names is never held whole
    /// (is.ars.zeugwart.FS-019).
    public static func listDirectory(_ dir: borrowing OwnedFD, limit: Int? = nil) throws(Errno) -> [String] {
        let fresh = try openAt(dir, ".", .directory)
        guard let stream = unsafe fdopendir(fresh.take()) else {
            throw Errno(rawValue: errno)
        }
        defer { _ = unsafe closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = unsafe readdir(stream) else {
                if errno != 0 { throw Errno(rawValue: errno) }
                return names
            }
            let name: String = unsafe withUnsafePointer(to: entry.pointee.d_name) { tuple in
                unsafe tuple.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { chars in
                    unsafe String(cString: chars)
                }
            }
            if name != "." && name != ".." {
                names.append(name)
                if let limit, names.count > limit { throw Errno.argListTooLong }
            }
        }
    }

    // MARK: Reading and writing

    /// pread(2) up to `length` bytes at `offset`. Fewer bytes means end of file.
    /// EINTR (a dataless iCloud file still downloading) is retried three times, then thrown.
    public static func read(_ fd: borrowing OwnedFD, offset: Int64, length: Int) throws(Errno) -> [UInt8] {
        // offset + length fits in off_t, so no sum below can trap (is.ars.zeugwart.FS-018).
        guard length >= 0, offset >= 0, offset <= Int64.max - Int64(length) else { throw Errno.invalidArgument }
        var buffer = [UInt8](repeating: 0, count: length)
        var filled = 0
        var interruptions = 0
        while filled < length {
            let n = fd.withRaw { (d: Int32) -> Int in
#if compiler(>=6.4)
                return buffer.withUnsafeMutableBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + filled }
                    return unsafe pread(d, at, length - filled, off_t(offset) + off_t(filled))
                }
#else
                return unsafe buffer.withUnsafeMutableBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + filled }
                    return unsafe pread(d, at, length - filled, off_t(offset) + off_t(filled))
                }
#endif
            }
            if n > 0 {
                filled += n
            } else if n == 0 {
                break
            } else {
                let e = Errno(rawValue: errno)
                interruptions += 1
                if e != .interrupted || interruptions > interruptRetries { throw e }
            }
        }
        buffer.removeSubrange(filled...)
        return buffer
    }

    /// write(2) until every byte is written. An interruption is tried again `retries` times, then thrown.
    public static func writeAll(_ fd: borrowing OwnedFD, _ bytes: [UInt8], retries: Int = Paths.interruptRetries) throws(Errno) {
        var written = 0
        var interruptions = 0
        while written < bytes.count {
            let n = fd.withRaw { (d: Int32) -> Int in
#if compiler(>=6.4)
                return bytes.withUnsafeBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + written }
                    return unsafe Darwin.write(d, at, bytes.count - written)
                }
#else
                return unsafe bytes.withUnsafeBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + written }
                    return unsafe Darwin.write(d, at, bytes.count - written)
                }
#endif
            }
            if n >= 0 {
                written += n
            } else {
                let e = Errno(rawValue: errno)
                interruptions += 1
                if !mayRetry(e, after: interruptions, allowing: retries) { throw e }
            }
        }
    }

    public static func sync(_ fd: borrowing OwnedFD) throws(Errno) {
        let rc = fd.withRaw { (d: Int32) -> Int32 in fsync(d) }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    /// futimens(2): set the modification time. Not used on iCloud roots (the 2026-07-26 wedge).
    /// Floor division, so `tv_nsec` stays in 0..<10^9 for a time before the epoch too
    /// (is.ars.zeugwart.FS-015); truncation handed the kernel a negative `tv_nsec`.
    public static func setModificationTime(_ fd: borrowing OwnedFD, nanoseconds: Int64) throws(Errno) {
        let (q, r) = nanoseconds.quotientAndRemainder(dividingBy: 1_000_000_000)
        let floored = r < 0 ? (q - 1, r + 1_000_000_000) : (q, r)
        let spec = timespec(tv_sec: Int(floored.0), tv_nsec: Int(floored.1))
        let omit = timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))
        let times = [omit, spec]
        let rc = fd.withRaw { (d: Int32) -> Int32 in
#if compiler(>=6.4)
            return times.withUnsafeBufferPointer { p in
                unsafe futimens(d, p.baseAddress)
            }
#else
            return unsafe times.withUnsafeBufferPointer { p in
                unsafe futimens(d, p.baseAddress)
            }
#endif
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    // MARK: Namespace changes, all relative to a borrowed directory descriptor

    /// The process umask, read once. umask(2) can only be read by setting it, so this sets and
    /// restores it; `Broker.init` reads it before any connection thread exists.
    public static let creationMask: UInt16 = {
        let current = umask(0o022)
        umask(current)
        return UInt16(current) & 0o777
    }()

    /// fchmod(2) through the descriptor; permission bits only, never setuid, setgid or sticky.
    public static func setMode(_ fd: borrowing OwnedFD, _ mode: UInt16) throws(Errno) {
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            fchmod(d, mode_t(mode & 0o777))
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    public static func makeDirectory(in dir: borrowing OwnedFD, _ name: String, mode: UInt16 = 0o755) throws(Errno) {
        guard isSingleComponent(name) else { throw Errno.invalidArgument }
        let rc = dir.withRaw { (d: Int32) -> Int32 in
            unsafe mkdirat(d, name, mode_t(mode))
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    public static func remove(in dir: borrowing OwnedFD, _ name: String, directory: Bool) throws(Errno) {
        guard isSingleComponent(name) else { throw Errno.invalidArgument }
        let rc = dir.withRaw { (d: Int32) -> Int32 in
            unsafe unlinkat(d, name, directory ? AT_REMOVEDIR : 0)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    /// `exclusive`: fail with EEXIST instead of replacing an existing `toName` (RENAME_EXCL), so a
    /// check for absence made earlier cannot be overtaken by a concurrent writer.
    public static func rename(in fromDir: borrowing OwnedFD, _ fromName: String,
                              to toDir: borrowing OwnedFD, _ toName: String, exclusive: Bool = false) throws(Errno) {
        guard isSingleComponent(fromName), isSingleComponent(toName) else { throw Errno.invalidArgument }
        let rc = fromDir.withRaw { (f: Int32) -> Int32 in
            toDir.withRaw { (t: Int32) -> Int32 in
                unsafe renameatx_np(f, fromName, t, toName, exclusive ? UInt32(RENAME_EXCL) : 0)
            }
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    /// chflags(2) through the descriptor; used only by tests (T4 makes the audit file immutable).
    public static func setUserImmutable(_ fd: borrowing OwnedFD, _ on: Bool) throws(Errno) {
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            fchflags(d, on ? UInt32(UF_IMMUTABLE) : 0)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    // MARK: Socket files and the working directory (path-string calls, kept here for gate 2)

    /// unlink(2) of a socket file by absolute path (a stale socket before bind, a clean exit).
    public static func removeSocketFile(absolutePath: String) {
        guard absolutePath.hasPrefix("/") else { return }
        _ = unsafe unlink(absolutePath)
    }

    /// chmod(2) of a socket file by absolute path, then lstat(2) to see that a socket with exactly
    /// these bits is there. Either failing is an error, so a bind never goes on with a socket file
    /// whose mode was not set (is.ars.zeugwart.AUTH-008).
    public static func setSocketFileMode(absolutePath: String, mode: UInt16) throws(Errno) {
        guard absolutePath.hasPrefix("/"), !absolutePath.utf8.contains(0) else { throw Errno.invalidArgument }
        guard unsafe chmod(absolutePath, mode_t(mode)) == 0 else { throw Errno(rawValue: errno) }
        var st = Darwin.stat()
        guard unsafe lstat(absolutePath, &st) == 0 else { throw Errno(rawValue: errno) }
        guard (st.st_mode & S_IFMT) == S_IFSOCK, UInt16(st.st_mode & 0o7777) == mode else { throw Errno.permissionDenied }
    }

    /// getcwd(3); nil when the directory is gone or unreadable.
    public static func currentDirectory() -> String? {
        guard let p = unsafe getcwd(nil, 0) else { return nil }
        defer { unsafe free(p) }
        return unsafe String(cString: p)
    }

    // MARK: Helpers

    /// One path component: non-empty, no "/", no NUL, not "." or "..".
    public static func isSingleComponent(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return false }
        for byte in name.utf8 where byte == 0x2F || byte == 0 { return false }
        return true
    }
}
