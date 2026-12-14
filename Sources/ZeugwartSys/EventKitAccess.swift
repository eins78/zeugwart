// The one file that imports EventKit (is.ars.zeugwart.EVT-005, is.ars.zeugwart.LANG-005). Nothing from EventKit leaves this file:
// every call creates its own EKEventStore, converts what it reads into the plain Sendable
// records below on the calling thread (or inside the completion handler), and waits at most
// `timeoutSeconds` on a semaphore, as the two Swift scripts do. The access REQUEST, which raises
// the TCC prompt, is a separate entry point (`request`) so that only sys.selftest can call it;
// the list calls refuse when access was never determined, instead of raising a prompt nobody
// can click at 06:00.
import CoreLocation
import Dispatch
import EventKit
public import Foundation
import Synchronization

public enum EventsKind: String, Sendable, CaseIterable {
    case calendar, reminders
}

public enum EventsAccess: String, Sendable {
    case notDetermined = "not_determined"
    case restricted
    case denied
    case fullAccess = "full_access"
    case writeOnly = "write_only"
    case timedOut = "timed_out"
    case unknown
}

public struct EventRecord: Sendable, Equatable {
    public var calendar: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?

    public init(calendar: String, title: String, start: Date, end: Date, allDay: Bool, location: String? = nil) {
        self.calendar = calendar
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
    }
}

public struct ReminderRecord: Sendable, Equatable {
    public var list: String
    public var title: String
    public var due: Date?
    public var priority: Int                 // EventKit's 0 (none), 1–4 high, 5 medium, 6–9 low
    public var recurrence: Recurrence?       // the shortest rule, when the reminder repeats

    public struct Recurrence: Sendable, Equatable {
        public var frequency: String         // daily, weekly, monthly, yearly
        public var interval: Int
        public init(frequency: String, interval: Int) {
            self.frequency = frequency
            self.interval = interval
        }
        /// The rule's period in days, the one axis the four frequencies compare on.
        public var periodDays: Double {
            let n = Double(interval)
            switch frequency {
            case "daily": return n
            case "weekly": return n * 7
            case "monthly": return n * 30.44
            case "yearly": return n * 365.25
            default: return n            // unknown frequency: assume frequent
            }
        }
    }

    public init(list: String, title: String, due: Date? = nil, priority: Int = 0, recurrence: Recurrence? = nil) {
        self.list = list
        self.title = title
        self.due = due
        self.priority = priority
        self.recurrence = recurrence
    }
}

/// One reminders list as the store reports it; `id` is EventKit's calendarIdentifier.
public struct ReminderList: Sendable, Equatable {
    public var id: String
    public var title: String
    public var isDefault: Bool
    public var writable: Bool
    public init(id: String, title: String, isDefault: Bool = false, writable: Bool = true) {
        self.id = id
        self.title = title
        self.isDefault = isDefault
        self.writable = writable
    }
}

/// A reminder by identity, for `match` (incomplete) and `reminders.completed` (completedAt set).
public struct ReminderItem: Sendable, Equatable {
    public var id: String                    // calendarItemIdentifier
    public var title: String
    public var list: String
    public var completedAt: Date?
    public init(id: String, title: String, list: String, completedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.list = list
        self.completedAt = completedAt
    }
}

/// What `reminders.add` creates, already validated by the capability; the list is named by id.
public struct ReminderDraft: Sendable, Equatable {
    public var listID: String
    public var title: String
    public var notes: String?
    public var location: LocationAlarm?

    /// One EKAlarm with an EKStructuredLocation (geoLocation + radius) and a proximity.
    public struct LocationAlarm: Sendable, Equatable {
        public enum Proximity: String, Sendable { case enter, leave }
        public var title: String
        public var latitude: Double
        public var longitude: Double
        public var radiusMeters: Double
        public var proximity: Proximity
        public init(title: String, latitude: Double, longitude: Double, radiusMeters: Double, proximity: Proximity) {
            self.title = title
            self.latitude = latitude
            self.longitude = longitude
            self.radiusMeters = radiusMeters
            self.proximity = proximity
        }
    }

    public init(listID: String, title: String, notes: String? = nil, location: LocationAlarm? = nil) {
        self.listID = listID
        self.title = title
        self.notes = notes
        self.location = location
    }
}

public enum EventKitError: Error, Sendable, Equatable, CustomStringConvertible {
    case notGranted(EventsAccess)
    case timedOut
    case failed(String)

    public var description: String {
        switch self {
        case .notGranted(let a): return "access is \(a.rawValue)"
        case .timedOut: return "EventKit did not answer within the time limit"
        case .failed(let m): return m
        }
    }
}

public enum EventKitAccess {
    public static let timeoutSeconds = 25

    /// The current grant, read without any request (no prompt).
    public static func status(_ kind: EventsKind) -> EventsAccess {
        map(EKEventStore.authorizationStatus(for: entity(kind)))
    }

    public struct RequestOutcome: Sendable {
        public var status: EventsAccess
        public var granted: Bool
        public var error: String?        // what EventKit said when it refused, for selftest
    }

    /// Requests full access, which raises the system prompt when the grant is not determined.
    /// Returns the status afterwards. Only sys.selftest calls this (is.ars.zeugwart.GRANT-005).
    public static func request(_ kind: EventsKind) -> RequestOutcome {
        let store = EKEventStore()
        let done = DispatchSemaphore(value: 0)
        let answer = Mutex<(Bool, String?)>((false, nil))
        let handler: @Sendable (Bool, (any Error)?) -> Void = { granted, error in
            answer.withLock { $0 = (granted, error.map { "\($0)" }) }
            done.signal()
        }
        switch kind {
        case .calendar: store.requestFullAccessToEvents(completion: handler)
        case .reminders: store.requestFullAccessToReminders(completion: handler)
        }
        let result = done.wait(timeout: .now() + .seconds(timeoutSeconds))
        return withExtendedLifetime(store) {
            let (granted, error) = answer.withLock { $0 }
            return RequestOutcome(status: result == .timedOut ? .timedOut : status(kind), granted: granted, error: error)
        }
    }

    /// Events from every calendar whose span intersects [from, to). `events(matching:)` is
    /// synchronous and has no time limit of its own, so it runs on a global queue with its own
    /// store and the caller waits at most `timeoutSeconds`, like `reminders`; a query that
    /// overruns finishes in the background and its records are dropped.
    public static func events(from: Date, to: Date) throws(EventKitError) -> [EventRecord] {
        let current = status(.calendar)
        guard current == .fullAccess else { throw EventKitError.notGranted(current) }
        let outcome = Mutex<[EventRecord]?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let store = EKEventStore()
            let predicate = store.predicateForEvents(withStart: from, end: to, calendars: store.calendars(for: .event))
            var records: [EventRecord] = []
            for ev in store.events(matching: predicate) {
                guard let start = ev.startDate, let end = ev.endDate else { continue }
                records.append(EventRecord(calendar: ev.calendar?.title ?? "", title: ev.title ?? "(untitled)",
                                           start: start, end: end, allDay: ev.isAllDay, location: ev.location))
            }
            outcome.withLock { $0 = records }
            done.signal()
        }
        guard done.wait(timeout: .now() + .seconds(timeoutSeconds)) != .timedOut,
              let records = outcome.withLock({ $0 }) else { throw EventKitError.timedOut }
        return records
    }

    /// Incomplete reminders from every list, in the store's list order and then by due date.
    /// `dueBefore` bounds the due date (items without one are then excluded, as EventKit's range
    /// predicate does); nil returns every incomplete reminder (the broker always passes a bound).
    public static func reminders(dueBefore: Date?) throws(EventKitError) -> [ReminderRecord] {
        let store = try openedStore(.reminders)
        let lists = store.calendars(for: .reminder)
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBefore, calendars: lists)
        let outcome = Mutex<[ReminderRecord]?>(nil)
        let done = DispatchSemaphore(value: 0)
        store.fetchReminders(matching: predicate) { found in
            let records = (found ?? []).map { r in
                ReminderRecord(list: r.calendar?.title ?? "", title: r.title ?? "(untitled)",
                               due: r.dueDateComponents?.date, priority: r.priority,
                               recurrence: shortestRule(r.recurrenceRules ?? []))
            }
            outcome.withLock { $0 = records }
            done.signal()
        }
        let waited = done.wait(timeout: .now() + .seconds(timeoutSeconds))
        return try withExtendedLifetime(store) { () throws(EventKitError) -> [ReminderRecord] in
            guard waited != .timedOut, let records = outcome.withLock({ $0 }) else { throw EventKitError.timedOut }
            // Two lists may share a title (an iCloud and an Exchange "Reminders"); the first wins.
            // `uniqueKeysWithValues:` would trap here, and gate 3 cannot see that.
            let order = Dictionary(lists.enumerated().map { ($0.element.title, $0.offset) }, uniquingKeysWith: { first, _ in first })
            return records.sorted { a, b in
                let la = order[a.list] ?? Int.max, lb = order[b.list] ?? Int.max
                if la != lb { return la < lb }
                return (a.due ?? .distantFuture) < (b.due ?? .distantFuture)
            }
        }
    }

    // MARK: Reminders writes and completed reads (reminders.add, reminders.completed)
    //
    // Primitives only: list resolution, `match`, the since bound, sorting and the cap are decided
    // in ZeugwartCore (EventsCapability), so the unit tests can drive them with a fake store.
    // Each primitive opens its own store on a global queue and the caller waits at most
    // `timeoutSeconds`, like `events`; none of them ever requests access.

    /// Every reminders list, in the store's order, with the default list for new reminders marked.
    public static func reminderLists() throws(EventKitError) -> [ReminderList] {
        try bounded(.reminders) { store in
            let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
            return .success(store.calendars(for: .reminder).map { list in
                ReminderList(id: list.calendarIdentifier, title: list.title,
                             isDefault: list.calendarIdentifier == defaultID, writable: list.allowsContentModifications)
            })
        }
    }

    /// Incomplete reminders on the given lists (by calendarIdentifier), any due date.
    public static func incompleteReminders(listIDs: [String]) throws(EventKitError) -> [ReminderItem] {
        try bounded(.reminders) { store in
            let lists = listIDs.compactMap { store.calendar(withIdentifier: $0) }
            guard !lists.isEmpty else { return .success([]) }
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
            return fetch(store, predicate)
        }
    }

    /// Reminders completed in [since, until) on the given lists (nil: every list).
    public static func completedReminders(since: Date, until: Date, listIDs: [String]?) throws(EventKitError) -> [ReminderItem] {
        try bounded(.reminders) { store in
            let lists: [EKCalendar]
            if let listIDs {
                lists = listIDs.compactMap { store.calendar(withIdentifier: $0) }
                guard !lists.isEmpty else { return .success([]) }
            } else {
                lists = store.calendars(for: .reminder)
            }
            let predicate = store.predicateForCompletedReminders(withCompletionDateStarting: since, ending: until, calendars: lists)
            return fetch(store, predicate)
        }
    }

    /// Creates one reminder and commits it; returns its calendarItemIdentifier. A location
    /// becomes one EKAlarm whose EKStructuredLocation carries the point and radius.
    public static func createReminder(_ draft: ReminderDraft) throws(EventKitError) -> String {
        try bounded(.reminders) { store in
            guard let list = store.calendar(withIdentifier: draft.listID) else {
                return .failure(.failed("the reminders list disappeared before the save"))
            }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = draft.title
            reminder.notes = draft.notes
            if let loc = draft.location {
                let place = EKStructuredLocation(title: loc.title)
                place.geoLocation = CLLocation(latitude: loc.latitude, longitude: loc.longitude)
                place.radius = loc.radiusMeters
                let alarm = EKAlarm()
                alarm.structuredLocation = place
                alarm.proximity = loc.proximity == .enter ? .enter : .leave
                reminder.addAlarm(alarm)
            }
            do { try store.save(reminder, commit: true) } catch {
                return .failure(.failed("EventKit refused the save: \(error.localizedDescription)"))
            }
            return .success(reminder.calendarItemIdentifier)
        }
    }

    // MARK: Private

    /// Runs `work` with a fresh store on a global queue, only when full access is already
    /// granted, and waits at most `timeoutSeconds`; an overrun finishes in the background and its
    /// result is dropped (as `events`).
    private static func bounded<T: Sendable>(_ kind: EventsKind,
                                             _ work: @escaping @Sendable (EKEventStore) -> Result<T, EventKitError>) throws(EventKitError) -> T {
        let current = status(kind)
        guard current == .fullAccess else { throw EventKitError.notGranted(current) }
        let outcome = Mutex<Result<T, EventKitError>?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let result = work(EKEventStore())
            outcome.withLock { $0 = result }
            done.signal()
        }
        guard done.wait(timeout: .now() + .seconds(timeoutSeconds)) != .timedOut,
              let result = outcome.withLock({ $0 }) else { throw EventKitError.timedOut }
        return try result.get()
    }

    /// fetchReminders on the calling (global-queue) thread, converted to records in the handler.
    private static func fetch(_ store: EKEventStore, _ predicate: NSPredicate) -> Result<[ReminderItem], EventKitError> {
        let found = Mutex<[ReminderItem]?>(nil)
        let done = DispatchSemaphore(value: 0)
        store.fetchReminders(matching: predicate) { reminders in
            let items = (reminders ?? []).map { r in
                ReminderItem(id: r.calendarItemIdentifier, title: r.title ?? "(untitled)",
                             list: r.calendar?.title ?? "", completedAt: r.completionDate)
            }
            found.withLock { $0 = items }
            done.signal()
        }
        let waited = done.wait(timeout: .now() + .seconds(timeoutSeconds))
        return withExtendedLifetime(store) {
            guard waited != .timedOut, let items = found.withLock({ $0 }) else { return .failure(.timedOut) }
            return .success(items)
        }
    }

    /// A store for reading, only when full access is already granted; never a request, so a
    /// list call can never raise a prompt (that is `request`, called by sys.selftest alone).
    private static func openedStore(_ kind: EventsKind) throws(EventKitError) -> EKEventStore {
        let current = status(kind)
        guard current == .fullAccess else { throw EventKitError.notGranted(current) }
        return EKEventStore()
    }

    private static func entity(_ kind: EventsKind) -> EKEntityType {
        switch kind {
        case .calendar: return .event
        case .reminders: return .reminder
        }
    }

    private static func map(_ s: EKAuthorizationStatus) -> EventsAccess {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .fullAccess: return .fullAccess
        case .writeOnly: return .writeOnly
        @unknown default: return .unknown
        }
    }

    private static func shortestRule(_ rules: [EKRecurrenceRule]) -> ReminderRecord.Recurrence? {
        var best: ReminderRecord.Recurrence?
        for rule in rules {
            let name: String
            switch rule.frequency {
            case .daily: name = "daily"
            case .weekly: name = "weekly"
            case .monthly: name = "monthly"
            case .yearly: name = "yearly"
            @unknown default: name = "unknown"
            }
            let candidate = ReminderRecord.Recurrence(frequency: name, interval: rule.interval)
            if best == nil || candidate.periodDays < (best?.periodDays ?? .infinity) { best = candidate }
        }
        return best
    }
}
