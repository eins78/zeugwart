// Capability `events` (is.ars.zeugwart.EVT-001, is.ars.zeugwart.EVT-005): events.list and reminders.list, read-only, bounded by the
// client row's caps. The broker returns plain records; the text callers read is
// produced by the CLI from those records (EventsRender), byte-for-byte as the two EventKit
// command-line scripts it replaces print it, so test T6 can diff the outputs.
public import ZeugwartSys
public import Foundation

public enum EventsCapability {
    /// `days` 1…cap: today and the following days, from local midnight. Range computed with the
    /// broker's current calendar, as the replaced calendar script does.
    public static func listEvents(days: Int, cap: Int, now: Date = Date()) throws(BrokerError) -> FsResult {
        guard days >= 1 else { throw BrokerError.invalidParams("days must be at least 1") }
        guard days <= cap else { throw BrokerError.refused("days \(days) exceeds the cap \(cap)") }
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: days, to: start) else {
            throw BrokerError.other("cannot compute the date range", nil)
        }
        let records: [EventRecord]
        do { records = try EventKitAccess.events(from: start, to: end) } catch { throw map(error) }
        return FsResult(value: .array(records.map(json)), identity: nil, bytes: records.count)
    }

    /// `due_days` 0…cap bounds the due date to the END of that day; absent, the row's cap applies,
    /// so a call without `due_days` can no longer read past the cap (undated reminders are then
    /// excluded too, as with any bound). `skip_repeating` drops reminders that recur more often
    /// than roughly yearly, as the replaced reminders script does.
    public static func listReminders(dueDays: Int?, skipRepeating: Bool, cap: Int, now: Date = Date()) throws(BrokerError) -> FsResult {
        let dueBefore = try dueBound(dueDays: dueDays, cap: cap, now: now)
        var records: [ReminderRecord]
        do { records = try EventKitAccess.reminders(dueBefore: dueBefore) } catch { throw map(error) }
        if skipRepeating { records = records.filter { !repeatsMoreOftenThanYearly($0) } }
        return FsResult(value: .array(records.map(json)), identity: nil, bytes: records.count)
    }

    /// The exclusive upper bound on the due date: local midnight after day `due_days` (or `cap`).
    public static func dueBound(dueDays: Int?, cap: Int, now: Date = Date(), calendar cal: Calendar = .current) throws(BrokerError) -> Date {
        let days = dueDays ?? cap
        guard days >= 0 else { throw BrokerError.invalidParams("due_days must be at least 0") }
        guard days <= cap else { throw BrokerError.refused("due_days \(days) exceeds the cap \(cap)") }
        guard let end = cal.date(byAdding: .day, value: days + 1, to: cal.startOfDay(for: now)) else {
            throw BrokerError.other("cannot compute the date range", nil)
        }
        return end
    }

    /// Threshold 350 days rather than 365 so every encoding of "once a year" survives
    /// (yearly/1, monthly/12, weekly/52, daily/365); the script's rule.
    public static func repeatsMoreOftenThanYearly(_ r: ReminderRecord) -> Bool {
        guard let rule = r.recurrence else { return false }
        return rule.periodDays < 350
    }

    static func map(_ e: EventKitError) -> BrokerError {
        switch e {
        case .notGranted(let status):
            return .forbidden("EventKit access is \(status.rawValue); run `zeugwart selftest` while at the Mac to grant it")
        case .timedOut:
            return .busy
        case .failed(let m):
            return .other(m, nil)
        }
    }

    // MARK: JSON (epoch seconds for every date; the CLI localises)

    public static func json(_ e: EventRecord) -> JSONValue {
        var o: [String: JSONValue] = [
            "calendar": .string(e.calendar), "title": .string(e.title),
            "start": .integer(seconds(e.start)), "end": .integer(seconds(e.end)),
            "all_day": .bool(e.allDay),
        ]
        if let l = e.location { o["location"] = .string(l) }
        return .object(o)
    }

    public static func json(_ r: ReminderRecord) -> JSONValue {
        var o: [String: JSONValue] = ["list": .string(r.list), "title": .string(r.title)]
        if let d = r.due { o["due"] = .integer(seconds(d)) }
        if r.priority > 0 { o["priority"] = .int(r.priority) }
        if let rule = r.recurrence {
            o["recurrence"] = .object(["frequency": .string(rule.frequency), "interval": .int(rule.interval),
                                       "period_days": .number(rule.periodDays)])
        }
        return .object(o)
    }

    public static func event(from v: JSONValue) -> EventRecord? {
        guard let calendar = v["calendar"]?.stringValue, let title = v["title"]?.stringValue,
              let start = v["start"]?.int64Value, let end = v["end"]?.int64Value, let allDay = v["all_day"]?.boolValue
        else { return nil }
        return EventRecord(calendar: calendar, title: title, start: date(start), end: date(end), allDay: allDay,
                           location: v["location"]?.stringValue)
    }

    public static func reminder(from v: JSONValue) -> ReminderRecord? {
        guard let list = v["list"]?.stringValue, let title = v["title"]?.stringValue else { return nil }
        var rule: ReminderRecord.Recurrence?
        if let r = v["recurrence"], let f = r["frequency"]?.stringValue, let i = r["interval"]?.intValue {
            rule = ReminderRecord.Recurrence(frequency: f, interval: i)
        }
        return ReminderRecord(list: list, title: title, due: v["due"]?.int64Value.map(date),
                              priority: v["priority"]?.intValue ?? 0, recurrence: rule)
    }

    private static func seconds(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970.rounded()) }
    private static func date(_ s: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }
}

/// The text of the two replaced EventKit scripts, as a pure function of records, `now` and a
/// calendar, so the unit tests can feed fixtures. `calendarText` is the calendar script's stdout
/// (and the NOTE it writes to stderr); `remindersText` is the reminders script's stdout. Unlike the
/// scripts, controls in titles, locations and list names are escaped for the terminal; line breaks
/// stay as the scripts print them (is.ars.zeugwart.CLI-008).
public enum EventsRender {
    public struct Output: Sendable, Equatable {
        public var stdout: String
        public var stderr: String
    }

    public static func calendarText(_ events: [EventRecord], days: Int, renderDays: Int?, now: Date,
                                    calendar cal: Calendar = .current) -> Output {
        var out: [String] = []
        var err: [String] = []
        let startOfDay = cal.startOfDay(for: now)
        let dayFmt = DateFormatter(); dayFmt.calendar = cal; dayFmt.timeZone = cal.timeZone; dayFmt.dateFormat = "yyyy-MM-dd EEE"
        let timeFmt = DateFormatter(); timeFmt.calendar = cal; timeFmt.timeZone = cal.timeZone; timeFmt.dateFormat = "HH:mm"
        let spanFmt = DateFormatter(); spanFmt.calendar = cal; spanFmt.timeZone = cal.timeZone; spanFmt.dateFormat = "d.M."

        if events.isEmpty { return Output(stdout: "(no events)\n", stderr: "") }

        func firstDay(_ ev: EventRecord) -> Date { cal.startOfDay(for: ev.start) }
        func lastDay(_ ev: EventRecord) -> Date {
            let end = cal.startOfDay(for: ev.end)
            if !ev.allDay, ev.end == end, ev.end > ev.start {
                return cal.date(byAdding: .day, value: -1, to: end) ?? end
            }
            return end
        }

        let renderCutoff: Date? = renderDays.flatMap { cal.date(byAdding: .day, value: $0, to: startOfDay) }
        var boundaryPrinted = false
        var printedAnyDay = false

        for offset in 0..<days {
            guard let day = cal.date(byAdding: .day, value: offset, to: startOfDay) else { continue }
            var todays = events
                .filter { firstDay($0) <= day && lastDay($0) >= day }
                .sorted {
                    if $0.allDay != $1.allDay { return $0.allDay }
                    return $0.start < $1.start
                }
            if offset == 0 {
                let ended = todays.filter { !$0.allDay && $0.end < now }
                if !ended.isEmpty {
                    todays = todays.filter { $0.allDay || $0.end >= now }
                    err.append("NOTE: \(ended.count) event(s) already ended before \(timeFmt.string(from: now)) — omitted from today")
                }
            }
            if todays.isEmpty { continue }
            if let cutoff = renderCutoff, day >= cutoff, !boundaryPrinted {
                out.append("")
                out.append("=== VERIFY-ONLY — DO NOT RENDER BELOW THIS LINE ===")
                out.append("These days were fetched only to check claims about future dates.")
                out.append("Strip this marker and everything under it before composing output.")
                boundaryPrinted = true
                printedAnyDay = false
            }
            if printedAnyDay { out.append("") }
            out.append("## \(dayFmt.string(from: day))")
            printedAnyDay = true

            for ev in todays {
                var line = "- "
                if ev.allDay {
                    line += "(all-day) "
                } else {
                    if firstDay(ev) < day { line += "\(spanFmt.string(from: ev.start)) " }
                    line += "\(timeFmt.string(from: ev.start))–\(timeFmt.string(from: ev.end)) "
                }
                line += ev.title
                if let loc = ev.location {
                    let flat = loc.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .joined(separator: ", ")
                    if !flat.isEmpty { line += " @ \(flat)" }
                }
                let first = firstDay(ev), last = lastDay(ev)
                if first < last {
                    let total = (cal.dateComponents([.day], from: first, to: last).day ?? 0) + 1
                    let index = (cal.dateComponents([.day], from: first, to: day).day ?? 0) + 1
                    if day >= last {
                        line += " — last day (day \(total) of \(total))"
                    } else {
                        line += " — day \(index) of \(total), until \(spanFmt.string(from: last))"
                    }
                }
                if !ev.calendar.isEmpty { line += " [\(ev.calendar)]" }
                out.append(line)
            }
        }
        if !printedAnyDay && !boundaryPrinted { out.append("(no events)") }
        return Output(stdout: VisibleText.forTerminal(out.joined(separator: "\n") + "\n"),
                      stderr: err.isEmpty ? "" : err.joined(separator: "\n") + "\n")
    }

    /// One block per list that has items, in the order the records arrive (the broker sorts by
    /// list, then due date); the script prints the same blocks, in whatever order its concurrent
    /// fetches complete, so T6 compares sorted lines.
    public static func remindersText(_ reminders: [ReminderRecord], calendar cal: Calendar = .current) -> String {
        let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = cal.timeZone; fmt.dateFormat = "yyyy-MM-dd"
        var listOrder: [String] = []
        var byList: [String: [ReminderRecord]] = [:]
        for r in reminders {
            if byList[r.list] == nil { listOrder.append(r.list) }
            byList[r.list, default: []].append(r)
        }
        var out = ""
        for list in listOrder {
            let items = (byList[list] ?? []).sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            out += "## \(list) (\(items.count) items)\n"
            for r in items {
                var line = "- \(r.title)"
                if let due = r.due { line += " [due: \(fmt.string(from: due))]" }
                if r.priority > 0 {
                    let p = r.priority <= 4 ? "high" : r.priority <= 5 ? "medium" : "low"
                    line += " [\(p)]"
                }
                out += line + "\n"
            }
            out += "\n"
        }
        return VisibleText.forTerminal(out)
    }
}
