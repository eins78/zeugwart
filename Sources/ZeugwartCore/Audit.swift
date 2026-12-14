// is.ars.zeugwart.AUDIT-001: one append-only file outside every root, opened O_APPEND at start, rotated by size
// by the broker itself. A row is written and fsynced BEFORE the operation runs; if that write
// fails the request fails with -32004 and nothing is performed (is.ars.zeugwart.FAIL-001, audit gaps).
//
// Refinement over the spec's "one row per request": each request writes a `start` row before
// the operation and a completion row after it (`ok` or the error label, with errno), because
// the result is not known before the act. Both carry the same ts_ns of the start, so they pair.
// Columns: ts_ns, client, method, root_id, path_as_requested, dev, ino, bytes, result, errno.
import ZeugwartSys
public import SystemPackage
import Synchronization

public struct AuditRow: Sendable {
    public var tsNs: Int64
    public var client: String
    public var method: String
    public var rootId: String
    public var path: String
    public var pathTo: String?        // fs.rename: the field is `<from> -> <to>`, each side escaped alone
    public var dev: Int32?
    public var ino: UInt64?
    public var bytes: Int
    public var result: String
    public var errno: Int?

    public init(tsNs: Int64, client: String, method: String, rootId: String, path: String, pathTo: String? = nil,
                dev: Int32? = nil, ino: UInt64? = nil, bytes: Int = 0, result: String, errno: Int? = nil) {
        self.tsNs = tsNs
        self.client = client
        self.method = method
        self.rootId = rootId
        self.path = path
        self.pathTo = pathTo
        self.dev = dev
        self.ino = ino
        self.bytes = bytes
        self.result = result
        self.errno = errno
    }

    /// Bounds for the client-supplied fields. The row is written before any validation of the
    /// request (refused paths are logged as requested), so the row itself must bound them: a
    /// 70 MiB path would otherwise become a 70 MiB row and force a rotation (review 2026-10-12,
    /// finding 1).
    public static let maxMethodBytes = 64
    public static let maxRootBytes = 255
    public static let maxPathBytes = 4096

    /// Whether the path field fits its bound uncut. A request whose field would be cut is refused
    /// before the act, so every performed request has rows that name all it acted on
    /// (is.ars.zeugwart.AUDIT-011): two 4096-byte rename paths, or one path of backslashes, are
    /// each accepted as paths but did not fit the field.
    public var pathFits: Bool {
        pathField(max: Int.max).utf8.count <= AuditRow.maxPathBytes
    }

    /// The path field, cut to `max`. For `fs.rename` each side is escaped on its own with `>`
    /// escaped too, so the only literal ` -> ` in the field is the separator and the row parses back
    /// into the `from` and `to` the client sent (is.ars.zeugwart.AUDIT-012). A side never needs more
    /// than half of the bound when the whole would not fit.
    func pathField(max: Int) -> String {
        guard let pathTo else { return AuditRow.clean(path, max: max) }
        let from = AuditRow.clean(path, max: Int.max, arrow: true)
        let to = AuditRow.clean(pathTo, max: Int.max, arrow: true)
        if from.utf8.count + 4 + to.utf8.count <= max { return from + " -> " + to }
        let half = (max - 4) / 2
        return AuditRow.clean(path, max: half, arrow: true) + " -> " + AuditRow.clean(pathTo, max: half, arrow: true)
    }

    var line: [UInt8] {
        let fields = [
            String(tsNs), AuditRow.clean(client, max: AuditRow.maxRootBytes),
            AuditRow.clean(method, max: AuditRow.maxMethodBytes), AuditRow.clean(rootId, max: AuditRow.maxRootBytes),
            pathField(max: AuditRow.maxPathBytes),
            dev.map(String.init) ?? "-", ino.map(String.init) ?? "-", String(bytes),
            AuditRow.clean(result, max: AuditRow.maxRootBytes), errno.map(String.init) ?? "-",
        ]
        return Array((fields.joined(separator: "\t") + "\n").utf8)
    }

    /// One TSV field: every scalar of `VisibleText.escape` becomes a visible escape (so an injection
    /// attempt stays readable; C1 and bidi controls included, is.ars.zeugwart.AUDIT-013), `\` is
    /// doubled so the escapes cannot be faked, and the field is cut at `max` bytes with a marker.
    /// Scalars, not Characters: "\r\n" is ONE Character in Swift and equal to neither "\r" nor "\n",
    /// which is how a CRLF slipped through the earlier Character-based cleaner (review 2026-10-12,
    /// finding 2). `arrow` escapes `>` as well, for the two sides of a rename row
    /// (is.ars.zeugwart.AUDIT-012).
    static func clean(_ s: String, max: Int, arrow: Bool = false) -> String {
        var out = ""
        var bytes = 0
        var dropped = 0
        for u in s.unicodeScalars {
            var piece = ""
            if let escaped = VisibleText.escape(u) {
                piece = escaped
            } else if u == "\\" {
                piece = "\\\\"
            } else if u == ">" && arrow {
                piece = "\\x3e"
            } else {
                piece.unicodeScalars.append(u)
            }
            if dropped > 0 || bytes + piece.utf8.count > max {
                dropped += u.utf8.count
                continue
            }
            out += piece
            bytes += piece.utf8.count
        }
        if dropped > 0 { out += "…[+\(dropped) bytes]" }
        return out
    }
}

public final class AuditLog: Sendable {
    public static let fileName = "audit.tsv"

    /// Rotation threshold and the number of rotated generations kept (is.ars.zeugwart.AUDIT-008, decision record
    /// is.ars.zeugwart.DEC-017 on the audit rotation cap). The live file plus `keepGenerations` rotated ones bound the log
    /// at rotateAtBytes × (keepGenerations + 1) = 32 MiB × 4 = 128 MiB, the ceiling the two-slot
    /// design had before the review of 2026-10-12. A hostile client at the rate cap still flushes
    /// the history, now across four files instead of two; that is the accepted cost of a ceiling.
    public static let rotateAtBytes: Int64 = 32 * 1024 * 1024
    public static let keepGenerations = 3

    /// Rotation never overwrites: each generation keeps its name, `audit.tsv.<ts_ns>`; the
    /// oldest beyond `keepGenerations` are unlinked right after the rotation and once at start.
    /// A single `.1` slot let a client push the whole history out of the two files that held it
    /// (review 2026-10-12, finding 1).
    public static func rotatedName(tsNs: Int64) -> String { "\(fileName).\(tsNs)" }

    /// The rotated generations among `names`, oldest first. Only `audit.tsv.<digits>` counts;
    /// anything else next to the log (a test's `clients.tsv.t-backup`, a copy the owner made) is
    /// never touched.
    static func generations(in names: [String]) -> [(name: String, tsNs: Int64)] {
        let prefix = fileName + "."
        return names.compactMap { name -> (name: String, tsNs: Int64)? in
            guard name.hasPrefix(prefix) else { return nil }
            let suffix = name.dropFirst(prefix.count)
            guard let ts = Int64(suffix), ts >= 0, String(ts) == suffix else { return nil }
            return (name, ts)
        }.sorted { $0.tsNs < $1.tsNs }
    }

    private let directory: OwnedFD
    private let rotateAt: Int64
    private let keep: Int
    private let state: Mutex<State>

    private struct State: ~Copyable {
        var file: OwnedFD
        var size: Int64
    }

    /// Opens (creating if needed) `<logsDirectory>/audit.tsv` with O_APPEND and prunes the
    /// generations past `keepGenerations`. The two parameters exist for the unit test; the
    /// broker uses the defaults.
    public init(logsDirectory: String, rotateAtBytes: Int64 = AuditLog.rotateAtBytes,
                keepGenerations: Int = AuditLog.keepGenerations) throws(Errno) {
        directory = try Paths.openDirectory(absolutePath: logsDirectory)
        rotateAt = rotateAtBytes
        keep = max(0, keepGenerations)
        let file = try Paths.openAt(directory, AuditLog.fileName, .appendCreate)
        let size = try Paths.stat(file).size
        state = Mutex(State(file: file, size: size))
        try AuditLog.prune(directory, keep: keep)
    }

    /// Unlinks the oldest rotated generations so that at most `keep` remain. A failure here is
    /// an audit failure like any other (the request is refused with -32004): a log that cannot
    /// enforce its ceiling is not the log the spec promises, and the directory that refuses the
    /// unlink would refuse the next rotation too.
    private static func prune(_ directory: borrowing OwnedFD, keep: Int) throws(Errno) {
        let generations = generations(in: try Paths.listDirectory(directory))
        guard generations.count > keep else { return }
        for g in generations.prefix(generations.count - keep) {
            try Paths.remove(in: directory, g.name, directory: false)
        }
    }

    /// Writes one row and fsyncs it. Any failure is `auditFailed`.
    ///
    /// Before every row the open descriptor is checked against the name in the directory: if
    /// `audit.tsv` was removed, renamed or replaced, the log is reopened (created) first, and if
    /// that fails (the directory is unwritable, T4) the request fails and nothing is performed.
    /// A row must never land in a file that is no longer the audit log.
    public func record(_ row: AuditRow) throws(BrokerError) {
        let bytes = row.line
        let result: Result<Void, Errno> = state.withLock { s in
            do {
                let current = try Paths.stat(s.file).identity
                let named = try AuditLog.identityOfNamedFile(in: directory)
                if named != current || s.size >= rotateAt {
                    if named == current {
                        try Paths.rename(in: directory, AuditLog.fileName, to: directory, AuditLog.rotatedName(tsNs: Clock.realtimeNs()))
                    }
                    s.file = try Paths.openAt(directory, AuditLog.fileName, .appendCreate)
                    s.size = try Paths.stat(s.file).size
                    try AuditLog.prune(directory, keep: keep)
                }
                try Paths.writeAll(s.file, bytes)
                try Paths.sync(s.file)
                s.size += Int64(bytes.count)
                return .success(())
            } catch let e as Errno {
                return .failure(e)
            } catch {
                return .failure(Errno.ioError)
            }
        }
        if case .failure(let e) = result {
            throw BrokerError.auditFailed(e)
        }
    }

    /// The inode behind the name `audit.tsv`, or nil when no such name exists.
    private static func identityOfNamedFile(in directory: borrowing OwnedFD) throws(Errno) -> FileIdentity? {
        do {
            return try Paths.statAt(directory, AuditLog.fileName).identity
        } catch {
            if error == .noSuchFileOrDirectory { return nil }
            throw error
        }
    }

    public static func now() -> Int64 {
        Clock.realtimeNs()
    }
}
