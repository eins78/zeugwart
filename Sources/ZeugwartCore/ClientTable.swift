// clients.tsv (is.ars.zeugwart.TABLE-003): one row per client × capability × target. Parsed at start and on SIGHUP.
// Columns: client, capability, id, target, verbs, caps.

public enum Verb: String, Sendable, CaseIterable, Comparable {
    case list, stat, read, write, mkdir, remove, rename

    public static func < (a: Verb, b: Verb) -> Bool { a.rawValue < b.rawValue }
}

public struct Caps: Sendable, Equatable {
    public var maxReadBytes: Int = 16 * 1024 * 1024
    public var maxEntries: Int = 10_000
    public var maxWriteBytes: Int = 64 * 1024 * 1024
    public var maxOpsPerMin: Int = 6_000
    public var maxRootBytes: Int?             // fs rows: max_root_bytes, no default (is.ars.zeugwart.FS-020)
    public var maxDays: Int = 14              // events rows: days<=N (is.ars.zeugwart.TABLE-006: 1–14)
    public var maxDueDays: Int = 30           // events rows: due_days<=N (is.ars.zeugwart.TABLE-006: 0–30)

    public init() {}

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "max_read_bytes": .int(maxReadBytes),
            "max_entries": .int(maxEntries),
            "max_write_bytes": .int(maxWriteBytes),
            "max_ops_per_min": .int(maxOpsPerMin),
        ]
        if let maxRootBytes { o["max_root_bytes"] = .int(maxRootBytes) }
        return .object(o)
    }
}

public struct ClientRow: Sendable, Equatable {
    public let client: String
    public let capability: String      // "fs" or "events"
    public let id: String
    public let target: String          // absolute path after ~ expansion; "-" for events
    public let verbs: Set<Verb>
    public let caps: Caps
    public let rawCaps: String         // the caps column as written
}

public struct TableError: Error, CustomStringConvertible, Sendable {
    public let line: Int
    public let description: String
}

public struct ClientTable: Sendable, Equatable {
    public let rows: [ClientRow]

    public init(rows: [ClientRow]) {
        self.rows = rows
    }

    public func rows(for client: String) -> [ClientRow] {
        rows.filter { $0.client == client }
    }

    public var clients: [String] {
        var seen: [String] = []
        for r in rows where !seen.contains(r.client) { seen.append(r.client) }
        return seen
    }

    public static func parse(_ text: String, home: String) throws(TableError) -> ClientTable {
        var rows: [ClientRow] = []
        var ids: Set<String> = []
        var spellings: [String: String] = [:]      // client name folded → as first written
        for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = String(rawLine)
            if line.trimmingWhitespace().isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map { String($0).trimmingWhitespace() }
            // The header is the line of the column names; a first row for a client named `client` is a row
            // (is.ars.zeugwart.TABLE-003, council 2026-12-06).
            if number == 1, fields.count >= 3, Array(fields[0..<3]) == ["client", "capability", "id"] { continue }
            guard fields.count >= 5, fields.count <= 6 else {
                throw TableError(line: number, description: "expected 5 or 6 tab-separated columns, got \(fields.count)")
            }
            let client = fields[0], capability = fields[1], id = fields[2]
            guard !client.isEmpty, !id.isEmpty else {
                throw TableError(line: number, description: "client and id must not be empty")
            }
            // ASCII only: the volume's case folding covers more than `lowercased()` (ſ/s, ς/σ, µ/μ), so
            // a wider set could fold two names into one directory unseen (is.ars.zeugwart.TABLE-009).
            guard client.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }) else {
                throw TableError(line: number, description: "client name may hold ASCII letters, digits, - and _ only")
            }
            // The name is a directory on a volume that ignores case: two names that differ only
            // there would share one socket file, and the client bound last would be served on both
            // paths (security review 2026-10-20, is.ars.zeugwart.TABLE-008). For ASCII names
            // lowercasing is the volume's whole fold.
            let folded = client.lowercased()
            if let first = spellings[folded], Array(first.unicodeScalars) != Array(client.unicodeScalars) {
                throw TableError(line: number, description: "client \(client) differs from client \(first) only in case or normalisation")
            }
            spellings[folded] = spellings[folded] ?? client
            let key = "\(client)/\(capability)/\(id)"
            guard ids.insert(key).inserted else {
                throw TableError(line: number, description: "duplicate row \(key)")
            }
            let rawCaps = fields.count == 6 ? fields[5] : ""
            switch capability {
            case "fs":
                let target = try expand(fields[3], home: home, line: number)
                let verbs = try parseVerbs(fields[4], line: number)
                let caps = try parseCaps(rawCaps, line: number)
                rows.append(ClientRow(client: client, capability: "fs", id: id, target: target, verbs: verbs, caps: caps, rawCaps: rawCaps))
            case "events":
                guard id == "calendar" || id == "reminders" else {
                    throw TableError(line: number, description: "events id must be calendar or reminders")
                }
                let verbs = try parseVerbs(fields[4], line: number)
                // The calendar row is read-only. The reminders row may add `write` (reminders.add),
                // a grant of its own: `list` alone never lets a client create a reminder.
                if id == "calendar" {
                    guard verbs == [.list] else { throw TableError(line: number, description: "the calendar row is read-only: verbs must be list") }
                } else {
                    guard verbs.isSubset(of: [.list, .write]) else {
                        throw TableError(line: number, description: "the reminders row takes list and/or write")
                    }
                }
                let caps = try parseEventsCaps(rawCaps, id: id, line: number)
                rows.append(ClientRow(client: client, capability: "events", id: id, target: "-", verbs: verbs, caps: caps, rawCaps: rawCaps))
            default:
                throw TableError(line: number, description: "unknown capability \(capability)")
            }
        }
        return ClientTable(rows: rows)
    }

    private static func expand(_ target: String, home: String, line: Int) throws(TableError) -> String {
        var path = target
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        guard path.hasPrefix("/") else {
            throw TableError(line: line, description: "target must be absolute or start with ~/")
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func parseVerbs(_ text: String, line: Int) throws(TableError) -> Set<Verb> {
        var verbs: Set<Verb> = []
        for part in text.split(separator: ",") {
            guard let v = Verb(rawValue: String(part).trimmingWhitespace()) else {
                throw TableError(line: line, description: "unknown verb \(part)")
            }
            verbs.insert(v)
        }
        guard !verbs.isEmpty else { throw TableError(line: line, description: "no verbs") }
        return verbs
    }

    private static func parseCaps(_ text: String, line: Int) throws(TableError) -> Caps {
        var caps = Caps()
        for part in text.split(separator: ",") where !String(part).trimmingWhitespace().isEmpty {
            let kv = part.split(separator: "=", maxSplits: 1).map { String($0).trimmingWhitespace() }
            guard kv.count == 2, let value = parseSize(kv[1]) else {
                throw TableError(line: line, description: "bad cap \(part)")
            }
            switch kv[0] {
            case "max_read_bytes": caps.maxReadBytes = value
            case "max_entries": caps.maxEntries = value
            case "max_write_bytes": caps.maxWriteBytes = value
            case "max_ops_per_min": caps.maxOpsPerMin = value
            case "max_root_bytes": caps.maxRootBytes = value
            default: throw TableError(line: line, description: "unknown cap \(kv[0])")
            }
        }
        return caps
    }

    /// `days<=N` on the calendar row, `due_days<=N` on the reminders row; the spec's maxima bound N.
    private static func parseEventsCaps(_ text: String, id: String, line: Int) throws(TableError) -> Caps {
        var caps = Caps()
        for part in text.split(separator: ",") where !String(part).trimmingWhitespace().isEmpty {
            let kv = part.split(separator: "<=", maxSplits: 1).map { String($0).trimmingWhitespace() }
            guard kv.count == 2, let value = Int(kv[1]), value >= 0 else {
                throw TableError(line: line, description: "bad cap \(part); expected key<=N")
            }
            switch (kv[0], id) {
            case ("days", "calendar"):
                guard value >= 1, value <= 14 else { throw TableError(line: line, description: "days must be 1..14") }
                caps.maxDays = value
            case ("due_days", "reminders"):
                guard value <= 30 else { throw TableError(line: line, description: "due_days must be 0..30") }
                caps.maxDueDays = value
            default:
                throw TableError(line: line, description: "cap \(kv[0]) does not apply to events row \(id)")
            }
        }
        return caps
    }

    /// "16MiB", "256KiB", "6000".
    static func parseSize(_ text: String) -> Int? {
        let units: [(String, Int)] = [("GiB", 1 << 30), ("MiB", 1 << 20), ("KiB", 1 << 10)]
        for (suffix, factor) in units where text.hasSuffix(suffix) {
            guard let n = Int(text.dropLast(suffix.count)), n >= 0 else { return nil }
            // A product that does not fit is a table error, never a trap (is.ars.zeugwart.TABLE-011).
            let (product, overflow) = n.multipliedReportingOverflow(by: factor)
            return overflow ? nil : product
        }
        guard let n = Int(text), n >= 0 else { return nil }
        return n
    }
}

extension String {
    func trimmingWhitespace() -> String {
        var s = Substring(self)
        while let f = s.first, f == " " || f == "\t" || f == "\r" { s.removeFirst() }
        while let l = s.last, l == " " || l == "\t" || l == "\r" { s.removeLast() }
        return String(s)
    }
}
