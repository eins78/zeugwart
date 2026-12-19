// is.ars.zeugwart.PATH-003, is.ars.zeugwart.PATH-004: the part that must not be string logic. The only string work is the pre-check of
// is.ars.zeugwart.PATH-001 (relative, no "..", no empty component). Every decision after that is made on an open
// descriptor: openat with O_NOFOLLOW_ANY per component, fstat, dev and nlink checks, and the
// walk-up to the root's inode.
public import ZeugwartSys
public import SystemPackage

public enum RelativePath {
    public static let maxComponentBytes = 255
    public static let maxPathBytes = 4096

    /// Splits a request path into components. "" means the root itself.
    ///
    /// Every test is on the UTF-8 bytes, as the kernel reads the path. Swift's `hasPrefix`, `split` and `==` work on
    /// Characters, and a "/" with a combining mark after it ("/\u{301}") or a prepended mark before it
    /// ("\u{600}/") is part of one Character: such a path passed as relative, with its "..", "." and empty
    /// components unsplit (is.ars.zeugwart.PATH-001, is.ars.zeugwart.PATH-008).
    public static func components(_ path: String) throws(BrokerError) -> [String] {
        if path.isEmpty { return [] }
        let bytes = path.utf8
        guard bytes.count <= maxPathBytes else { throw BrokerError.refused("path too long") }
        guard bytes.first != slash else { throw BrokerError.refused("path must be relative to the root") }
        guard !bytes.contains(0) else { throw BrokerError.refused("path contains NUL") }
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw BrokerError.refused("path contains a control character")
        }
        var out: [String] = []
        for part in bytes.split(separator: slash, omittingEmptySubsequences: false) {
            guard !part.isEmpty else { throw BrokerError.refused("empty path component") }
            guard !part.elementsEqual([dot]) && !part.elementsEqual([dot, dot]) else {
                throw BrokerError.refused("'.' and '..' are not allowed")
            }
            guard part.count <= maxComponentBytes else { throw BrokerError.refused("path component too long") }
            // A split at an ASCII byte never cuts a UTF-8 sequence, so the decoding gives back the same bytes.
            out.append(String(decoding: part, as: UTF8.self))
        }
        return out
    }

    private static let slash = UInt8(ascii: "/")
    private static let dot = UInt8(ascii: ".")
}

/// A parent directory descriptor plus the leaf name an operation targets.
public struct ParentRef: ~Copyable {
    public let dir: OwnedFD
    public let leaf: String
}

/// An opened entry with the info it was verified against.
public struct OpenEntry: ~Copyable {
    public let fd: OwnedFD
    public let info: FileInfo
}

/// Resolves components against a root, descriptor by descriptor.
public struct Resolver: Sendable {
    public let root: Root

    public init(root: Root) {
        self.root = root
    }

    static func openAt(_ dir: borrowing OwnedFD, _ name: String, _ mode: OpenMode) throws(BrokerError) -> OwnedFD {
        do { return try Paths.openAt(dir, name, mode) } catch { throw Resolver.map(error, "open") }
    }

    static func statOf(_ fd: borrowing OwnedFD) throws(BrokerError) -> FileInfo {
        do { return try Paths.stat(fd) } catch { throw Resolver.map(error, "stat") }
    }

    // MARK: Errno mapping (is.ars.zeugwart.WIRE-012, is.ars.zeugwart.WIRE-011): a refusal never names a path outside the root.

    public static func map(_ e: Errno, _ what: String) -> BrokerError {
        switch e {
        case .noSuchFileOrDirectory: .notFound
        case .tooManySymbolicLinkLevels: .refused("symlink in path")      // ELOOP from O_NOFOLLOW_ANY
        case .notDirectory: .notFound
        case .isDirectory: .refused("is a directory")
        case .noSuchAddressOrDevice, .notSupported: .refused("not a regular file or directory")
        case .interrupted: .busy
        case .fileExists: .refused("already exists")
        case .directoryNotEmpty: .refused("directory not empty")
        case .improperLink: .refused("crosses a volume")
        default: .other("\(what) failed", e)
        }
    }

    // MARK: Descriptor checks (is.ars.zeugwart.PATH-004)

    /// Refuses mount-point crossings, non-regular entries and hardlinked files.
    public func verify(_ info: FileInfo, expect kind: FileKind? = nil) throws(BrokerError) {
        guard info.identity.dev == root.identity.dev else { throw BrokerError.refused("crosses a volume") }
        switch info.kind {
        case .file:
            guard info.nlink <= 1 else { throw BrokerError.refused("hardlinked file") }
        case .dir:
            break
        case .other:
            throw BrokerError.refused("not a regular file or directory")
        }
        if let kind, info.kind != kind {
            throw BrokerError.refused(kind == .dir ? "not a directory" : "not a regular file")
        }
    }

    /// Walks ".." from `dir` until the root's inode; refuses if "/" comes first (defence in depth).
    public func assertWithinRoot(_ dir: borrowing OwnedFD) throws(BrokerError) {
        var info = try Resolver.statOf(dir)
        if info.identity == root.identity { return }
        var current = try Resolver.openAt(dir, "..", .directory)
        for _ in 0..<512 {
            let previous = info.identity
            info = try Resolver.statOf(current)
            if info.identity == root.identity { return }
            if info.identity == previous { throw BrokerError.refused("outside the root") }   // reached "/"
            guard info.identity.dev == root.identity.dev else { throw BrokerError.refused("crosses a volume") }
            current = try Resolver.openAt(current, "..", .directory)
        }
        throw BrokerError.refused("path too deep")
    }

    // MARK: Resolution

    /// Opens the directory named by `components` (all of them), verifying each step.
    public func directory(_ components: [String]) throws(BrokerError) -> OwnedFD {
        var current = try Resolver.duplicateRoot(root)
        for name in components {
            let next = try Resolver.openAt(current, name, .directory)
            try verify(try Resolver.statOf(next), expect: .dir)
            current = next
        }
        try assertWithinRoot(current)
        return current
    }

    private static func duplicateRoot(_ root: Root) throws(BrokerError) -> OwnedFD {
        do { return try root.fd.duplicate() } catch { throw Resolver.map(error, "dup") }
    }

    /// Opens the parent directory of the last component and returns it with the leaf name.
    public func parent(_ components: [String]) throws(BrokerError) -> ParentRef {
        guard let leaf = components.last else { throw BrokerError.refused("the root itself cannot be the target") }
        let dir = try directory(Array(components.dropLast()))
        return ParentRef(dir: dir, leaf: leaf)
    }

    /// Opens the entry named by `components` read-only and returns it with its verified info.
    public func entry(_ components: [String], expect kind: FileKind? = nil) throws(BrokerError) -> OpenEntry {
        if components.isEmpty {
            let dir = try directory([])
            let info = try Resolver.statOf(dir)
            try verify(info, expect: kind)
            return OpenEntry(fd: dir, info: info)
        }
        let parent = try parent(components)
        let fd = try Resolver.openAt(parent.dir, parent.leaf, .readOnly)
        let info = try Resolver.statOf(fd)
        try verify(info, expect: kind)
        if info.kind == .dir { try assertWithinRoot(fd) }
        return OpenEntry(fd: fd, info: info)
    }
}
