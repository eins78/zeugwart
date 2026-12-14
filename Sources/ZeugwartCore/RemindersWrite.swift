// reminders.add and reminders.completed (capability `events`, row `reminders`). The first is the
// broker's one EventKit WRITE: it needs verb `write` on the client's reminders row, separately
// from `list`, so a client that may read reminders cannot add one unless clients.tsv says so.
//
// Every decision (validation, list resolution, `match`, the since bound, order and cap) is made
// here against a `ReminderStore`; the EventKit side is four primitives in ZeugwartSys, so the
// unit tests drive this file with a fake store.
public import ZeugwartSys
public import Foundation

/// The four EventKit primitives the two verbs need. Errors are EventKit's, mapped by the caller.
public protocol ReminderStore: Sendable {
    func lists() throws(EventKitError) -> [ReminderList]
    func incomplete(listIDs: [String]) throws(EventKitError) -> [ReminderItem]
    func completed(since: Date, until: Date, listIDs: [String]?) throws(EventKitError) -> [ReminderItem]
    func create(_ draft: ReminderDraft) throws(EventKitError) -> String
}

/// The real store: a fresh EKEventStore per primitive, 25 s each, never a request (no prompt).
public struct EventKitReminderStore: ReminderStore {
    public init() {}
    public func lists() throws(EventKitError) -> [ReminderList] { try EventKitAccess.reminderLists() }
    public func incomplete(listIDs: [String]) throws(EventKitError) -> [ReminderItem] {
        try EventKitAccess.incompleteReminders(listIDs: listIDs)
    }
    public func completed(since: Date, until: Date, listIDs: [String]?) throws(EventKitError) -> [ReminderItem] {
        try EventKitAccess.completedReminders(since: since, until: until, listIDs: listIDs)
    }
    public func create(_ draft: ReminderDraft) throws(EventKitError) -> String { try EventKitAccess.createReminder(draft) }
}

extension EventsCapability {
    public static let titleMaxChars = 200
    public static let notesMaxChars = 1000
    public static let locationTitleMaxChars = 100
    /// The most Unicode scalars one character may have: the stream-safe limit of UAX #15.
    public static let clusterMaxScalars = 32
    public static let radiusRange: ClosedRange<Double> = 50...1000
    public static let defaultRadius: Double = 150
    public static let completedMaxDays = 30
    public static let completedRowCap = 200

    // MARK: reminders.add

    /// `{title, list?, notes?, match?, location?}` → `{id, list, title, existing}`. With `match`, an
    /// INCOMPLETE reminder on the target list whose title contains it is returned with
    /// `existing: true` and nothing is created (idempotence for "#n" titles). An unknown list is
    /// `invalid_params`; lists are never created.
    public static func addReminder(_ params: Params, store: any ReminderStore) throws(BrokerError) -> FsResult {
        let title = try text(params, "title", max: titleMaxChars, required: true) ?? ""
        let listName = try text(params, "list", max: titleMaxChars, required: false)
        let notes = try text(params, "notes", max: notesMaxChars, required: false, allowEmpty: true, allowNewlines: true)
        let match = try text(params, "match", max: titleMaxChars, required: false)
        let location = try locationAlarm(params)

        let lists: [ReminderList]
        do { lists = try store.lists() } catch { throw map(error) }
        let target: ReminderList
        if let listName {
            // Two lists may share a title; the first in the store's order wins, as reminders.list.
            guard let found = lists.first(where: { $0.title == listName }) else {
                throw BrokerError.invalidParams("unknown reminders list \(listName)")
            }
            target = found
        } else {
            guard let found = lists.first(where: \.isDefault) else {
                throw BrokerError.other("there is no default reminders list", nil)
            }
            target = found
        }
        guard target.writable else { throw BrokerError.refused("reminders list \(target.title) is read-only") }

        if let match {
            let open: [ReminderItem]
            do { open = try store.incomplete(listIDs: [target.id]) } catch { throw map(error) }
            if let hit = open.first(where: { $0.title.contains(match) }) {
                return FsResult(value: addResult(id: hit.id, list: target.title, title: hit.title, existing: true),
                                identity: nil, bytes: 0)
            }
        }
        let id: String
        do {
            id = try store.create(ReminderDraft(listID: target.id, title: title, notes: notes, location: location))
        } catch { throw map(error) }
        return FsResult(value: addResult(id: id, list: target.title, title: title, existing: false), identity: nil, bytes: 1)
    }

    private static func addResult(id: String, list: String, title: String, existing: Bool) -> JSONValue {
        .object(["id": .string(id), "list": .string(list), "title": .string(title), "existing": .bool(existing)])
    }

    private static func locationAlarm(_ params: Params) throws(BrokerError) -> ReminderDraft.LocationAlarm? {
        guard let loc = try params.optionalObject("location") else { return nil }
        guard let title = try text(loc, "title", max: locationTitleMaxChars, required: true, label: "location.title") else { return nil }
        guard let lat = try loc.optionalDouble("latitude"), (-90.0...90.0).contains(lat) else {
            throw BrokerError.invalidParams("location.latitude must be a number in -90...90")
        }
        guard let lon = try loc.optionalDouble("longitude"), (-180.0...180.0).contains(lon) else {
            throw BrokerError.invalidParams("location.longitude must be a number in -180...180")
        }
        let radius = try loc.optionalDouble("radius_m") ?? defaultRadius
        guard radiusRange.contains(radius) else { throw BrokerError.invalidParams("location.radius_m must be 50...1000") }
        guard let raw = try loc.optionalString("proximity"), let proximity = ReminderDraft.LocationAlarm.Proximity(rawValue: raw) else {
            throw BrokerError.invalidParams("location.proximity must be \"enter\" or \"leave\"")
        }
        return ReminderDraft.LocationAlarm(title: title, latitude: lat, longitude: lon, radiusMeters: radius, proximity: proximity)
    }

    /// A string param bounded in characters, without control characters (notes may hold \n and \t).
    static func text(_ params: Params, _ key: String, max: Int, required: Bool, allowEmpty: Bool = false,
                     allowNewlines: Bool = false, label: String? = nil) throws(BrokerError) -> String? {
        let name = label ?? key
        guard let s = try params.optionalString(key) else {
            if required { throw BrokerError.invalidParams("\(name) is required") }
            return nil
        }
        if s.isEmpty && allowEmpty { return s }
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw BrokerError.invalidParams("\(name) must not be empty") }
        guard s.count <= max else { throw BrokerError.invalidParams("\(name) is longer than \(max) characters") }
        // A character is a grapheme cluster, so one base letter with any number of combining marks counts
        // once: the count alone would let 1000 "characters" be megabytes (EVT-009, DEC-038).
        guard !s.contains(where: { $0.unicodeScalars.count > clusterMaxScalars }) else {
            throw BrokerError.invalidParams("\(name) has a character of more than \(clusterMaxScalars) code points")
        }
        let control = s.unicodeScalars.contains { u in
            guard u.properties.generalCategory == .control else { return false }
            return !(allowNewlines && (u == "\n" || u == "\t"))
        }
        guard !control else { throw BrokerError.invalidParams("\(name) must not contain control characters") }
        return s
    }

    // MARK: reminders.completed

    /// `{since, list?}` → `[{id, title, list, completed_at}]`, newest first, at most 200 rows.
    /// `since` is ISO 8601 with a zone designator (an offset or Z), at most 30 days back and not in
    /// the future; further back is a cap (`refused`), as `due_days` above its cap.
    public static func completedReminders(_ params: Params, store: any ReminderStore, now: Date = Date()) throws(BrokerError) -> FsResult {
        let since = try sinceBound(try params.string("since"), now: now)
        let listName = try text(params, "list", max: titleMaxChars, required: false)
        var listIDs: [String]? = nil
        if let listName {
            let lists: [ReminderList]
            do { lists = try store.lists() } catch { throw map(error) }
            guard let found = lists.first(where: { $0.title == listName }) else {
                throw BrokerError.invalidParams("unknown reminders list \(listName)")
            }
            listIDs = [found.id]
        }
        let items: [ReminderItem]
        do { items = try store.completed(since: since, until: now, listIDs: listIDs) } catch { throw map(error) }
        let rows = items
            .compactMap { item -> (ReminderItem, Date)? in item.completedAt.map { (item, $0) } }
            .filter { $0.1 >= since }
            .sorted { $0.1 > $1.1 }
            .prefix(completedRowCap)
        return FsResult(value: .array(rows.map { item, at in
            JSONValue.object(["id": .string(item.id), "title": .string(item.title), "list": .string(item.list),
                              "completed_at": .integer(Int64(at.timeIntervalSince1970.rounded()))])
        }), identity: nil, bytes: rows.count)
    }

    public static let sinceFormatMessage = "since must be ISO 8601 with an offset or Z, as YYYY-MM-DDThh:mm:ss+hh:mm"

    /// Parses `since` and checks the window: not in the future, at most `completedMaxDays` back.
    public static func sinceBound(_ text: String, now: Date) throws(BrokerError) -> Date {
        guard let since = parseISO8601(text) else {
            throw BrokerError.invalidParams(sinceFormatMessage)
        }
        guard since <= now else { throw BrokerError.invalidParams("since is in the future") }
        guard now.timeIntervalSince(since) <= Double(completedMaxDays) * 86_400 else {
            throw BrokerError.refused("since is more than \(completedMaxDays) days back")
        }
        return since
    }

    /// `ISO8601DateFormatter`'s internet date-time requires a zone designator, which is the
    /// "with offset" rule; fractional seconds are accepted too.
    public static func parseISO8601(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: text) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// The CLI's `reminders add` and `reminders completed`: argument parsing and the line output,
/// kept here as pure functions so the unit tests reach them (the CLI's main.swift cannot be
/// imported).
public enum RemindersCLI {
    public struct UsageError: Error, Sendable, Equatable, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// `--title T [--list L] [--notes N] [--match S] [--arrive LAT,LON[,RADIUS] | --leave LAT,LON[,RADIUS]]
    /// [--location-title X]` → the params of reminders.add.
    public static func addParams(_ args: [String]) throws(UsageError) -> JSONValue {
        var params: [String: JSONValue] = [:]
        var point: (text: String, proximity: String)?
        var locationTitle: String?
        var rest = args[...]
        while let flag = rest.first {
            rest = rest.dropFirst()
            guard let value = rest.first else { throw UsageError("\(flag) needs a value") }
            rest = rest.dropFirst()
            switch flag {
            case "--title": params["title"] = .string(value)
            case "--list": params["list"] = .string(value)
            case "--notes": params["notes"] = .string(value)
            case "--match": params["match"] = .string(value)
            case "--arrive", "--leave":
                guard point == nil else { throw UsageError("give one of --arrive and --leave, once") }
                point = (value, flag == "--arrive" ? "enter" : "leave")
            case "--location-title": locationTitle = value
            default: throw UsageError("unknown option \(flag)")
            }
        }
        guard params["title"] != nil else { throw UsageError("--title is required") }
        if let point {
            let parts = point.text.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 2 || parts.count == 3, let lat = Double(parts[0]), let lon = Double(parts[1]) else {
                throw UsageError("expected LAT,LON[,RADIUS], got \(point.text)")
            }
            var loc: [String: JSONValue] = [
                "title": .string(locationTitle ?? "\(parts[0]),\(parts[1])"),
                "latitude": .number(lat), "longitude": .number(lon), "proximity": .string(point.proximity),
            ]
            if parts.count == 3 {
                guard let radius = Double(parts[2]) else { throw UsageError("RADIUS must be a number of metres, got \(parts[2])") }
                loc["radius_m"] = .number(radius)
            }
            params["location"] = .object(loc)
        } else if locationTitle != nil {
            throw UsageError("--location-title needs --arrive or --leave")
        }
        return .object(params)
    }

    /// `--since ISO [--list L]` → the params of reminders.completed.
    public static func completedParams(_ args: [String]) throws(UsageError) -> JSONValue {
        var params: [String: JSONValue] = [:]
        var rest = args[...]
        while let flag = rest.first {
            rest = rest.dropFirst()
            guard let value = rest.first else { throw UsageError("\(flag) needs a value") }
            rest = rest.dropFirst()
            switch flag {
            case "--since": params["since"] = .string(value)
            case "--list": params["list"] = .string(value)
            default: throw UsageError("unknown option \(flag)")
            }
        }
        guard params["since"] != nil else { throw UsageError("--since is required") }
        return .object(params)
    }

    /// `<existing|created>\t<id>\t<list>\t<title>`, or nil if the reply is not an add result.
    public static func addLine(_ result: JSONValue) -> String? {
        guard let id = result["id"]?.stringValue, let list = result["list"]?.stringValue,
              let title = result["title"]?.stringValue, let existing = result["existing"]?.boolValue else { return nil }
        return [existing ? "existing" : "created", id, list, title].map(field).joined(separator: "\t")
    }

    /// One `completed_at\tid\tlist\ttitle` line per row, completed_at as ISO 8601 in `timeZone`.
    public static func completedLines(_ result: JSONValue, timeZone: TimeZone = .current) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = timeZone
        var out = ""
        for row in result.arrayValue ?? [] {
            guard let at = row["completed_at"]?.int64Value, let id = row["id"]?.stringValue,
                  let list = row["list"]?.stringValue, let title = row["title"]?.stringValue else { continue }
            let when = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(at)))
            out += [when, id, list, title].map(field).joined(separator: "\t") + "\n"
        }
        return out
    }

    /// A TSV field: a tab or line break inside a stored title would split the line, so it becomes a
    /// space; every other control is escaped for the terminal (is.ars.zeugwart.CLI-008).
    private static func field(_ s: String) -> String {
        VisibleText.forTerminal(String(s.unicodeScalars.map { $0 == "\t" || $0 == "\n" || $0 == "\r" ? " " : Character($0) }))
    }
}
