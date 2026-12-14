import Testing
import Foundation
import ZeugwartSys
import Synchronization
@testable import ZeugwartCore

/// A ReminderStore in memory: lists, incomplete and completed items, and every draft it was
/// asked to create (so a test sees exactly what would have reached EventKit).
final class FakeReminderStore: ReminderStore {
    struct State {
        var lists: [ReminderList]
        var incomplete: [ReminderItem] = []
        var completed: [ReminderItem] = []
        var created: [ReminderDraft] = []
        var completedQueries: [(since: Date, until: Date, listIDs: [String]?)] = []
        var failure: EventKitError? = nil
    }
    let state: Mutex<State>

    init(lists: [ReminderList] = FakeReminderStore.standardLists, incomplete: [ReminderItem] = [], completed: [ReminderItem] = [],
         failure: EventKitError? = nil) {
        state = Mutex(State(lists: lists, incomplete: incomplete, completed: completed, failure: failure))
    }

    static let standardLists = [
        ReminderList(id: "L-inbox", title: "Reminders", isDefault: true),
        ReminderList(id: "L-home", title: "Haushalt"),
        ReminderList(id: "L-shared", title: "Geteilt", writable: false),
        ReminderList(id: "L-home-2", title: "Haushalt"),          // a second list with the same title
    ]

    var created: [ReminderDraft] { state.withLock { $0.created } }

    func lists() throws(EventKitError) -> [ReminderList] {
        let (lists, failure) = state.withLock { ($0.lists, $0.failure) }
        if let failure { throw failure }
        return lists
    }
    func incomplete(listIDs: [String]) throws(EventKitError) -> [ReminderItem] {
        let (items, lists) = state.withLock { ($0.incomplete, $0.lists) }
        // Items carry the list title; the fake maps the asked ids to titles.
        let titles = Set(lists.filter { listIDs.contains($0.id) }.map(\.title))
        return items.filter { titles.contains($0.list) }
    }
    func completed(since: Date, until: Date, listIDs: [String]?) throws(EventKitError) -> [ReminderItem] {
        state.withLock { s in
            s.completedQueries.append((since, until, listIDs))
            return s.completed
        }
    }
    func create(_ draft: ReminderDraft) throws(EventKitError) -> String {
        state.withLock { s in
            s.created.append(draft)
            return "NEW-\(s.created.count)"
        }
    }
}

@Suite struct RemindersAddTests {
    static func params(_ o: [String: JSONValue]) throws -> Params { try Params(.object(o)) }

    @Test func createsOnTheDefaultList() throws {
        let store = FakeReminderStore()
        let r = try EventsCapability.addReminder(try Self.params(["title": .string("Milch kaufen")]), store: store)
        #expect(r.value == .object(["id": .string("NEW-1"), "list": .string("Reminders"), "title": .string("Milch kaufen"), "existing": .bool(false)]))
        #expect(r.bytes == 1)
        #expect(store.created == [ReminderDraft(listID: "L-inbox", title: "Milch kaufen")])
    }

    @Test func namedListFirstTitleWinsAndNotesPassThrough() throws {
        let store = FakeReminderStore()
        let r = try EventsCapability.addReminder(try Self.params([
            "title": .string("Fenster"), "list": .string("Haushalt"), "notes": .string("Zeile 1\nZeile 2\tx"),
        ]), store: store)
        #expect(r.value["list"] == .string("Haushalt"))
        #expect(store.created == [ReminderDraft(listID: "L-home", title: "Fenster", notes: "Zeile 1\nZeile 2\tx")])
    }

    @Test func unknownListIsInvalidParamsAndCreatesNothing() throws {
        let store = FakeReminderStore()
        #expect(throws: BrokerError.invalidParams("unknown reminders list Einkauf")) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string("x"), "list": .string("Einkauf")]), store: store)
        }
        #expect(store.created.isEmpty)
    }

    @Test func readOnlyListIsRefused() throws {
        let store = FakeReminderStore()
        #expect(throws: BrokerError.refused("reminders list Geteilt is read-only")) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string("x"), "list": .string("Geteilt")]), store: store)
        }
        #expect(store.created.isEmpty)
    }

    @Test func noDefaultListIsAnError() throws {
        let store = FakeReminderStore(lists: [ReminderList(id: "a", title: "A")])
        #expect(throws: BrokerError.other("there is no default reminders list", nil)) {
            _ = try EventsCapability.addReminder(try Self.params(["title": .string("x")]), store: store)
        }
    }

    @Test func matchReturnsTheIncompleteReminderAndCreatesNothing() throws {
        let store = FakeReminderStore(incomplete: [
            ReminderItem(id: "OLD-7", title: "Velo flicken #7", list: "Haushalt"),
            ReminderItem(id: "OLD-8", title: "Steuern #8", list: "Reminders"),
        ])
        let hit = try EventsCapability.addReminder(try Self.params([
            "title": .string("Velo flicken #7 (neu)"), "list": .string("Haushalt"), "match": .string("#7"),
        ]), store: store)
        #expect(hit.value == .object(["id": .string("OLD-7"), "list": .string("Haushalt"), "title": .string("Velo flicken #7"), "existing": .bool(true)]))
        #expect(hit.bytes == 0)
        #expect(store.created.isEmpty)

        // The match is looked up on the target list only: #8 lives on Reminders, not Haushalt.
        let miss = try EventsCapability.addReminder(try Self.params([
            "title": .string("Steuern #8"), "list": .string("Haushalt"), "match": .string("#8"),
        ]), store: store)
        #expect(miss.value["existing"] == .bool(false))
        #expect(store.created.count == 1)

        // Only INCOMPLETE reminders match: a completed "#9" does not stop a new one.
        let completedOnly = FakeReminderStore(completed: [ReminderItem(id: "DONE", title: "x #9", list: "Reminders", completedAt: Date())])
        let again = try EventsCapability.addReminder(try Self.params(["title": .string("x #9"), "match": .string("#9")]), store: completedOnly)
        #expect(again.value["existing"] == .bool(false))
    }

    @Test func locationBecomesOneAlarmWithTheGivenFields() throws {
        let store = FakeReminderStore()
        _ = try EventsCapability.addReminder(try Self.params([
            "title": .string("Pakete"), "location": .object([
                "title": .string("Post office"), "latitude": .number(52.5163), "longitude": .integer(8),
                "proximity": .string("leave"),
            ]),
        ]), store: store)
        _ = try EventsCapability.addReminder(try Self.params([
            "title": .string("Pakete 2"), "location": .object([
                "title": .string("P"), "latitude": .number(-90), "longitude": .number(180), "radius_m": .integer(1000),
                "proximity": .string("enter"),
            ]),
        ]), store: store)
        #expect(store.created.map(\.location) == [
            ReminderDraft.LocationAlarm(title: "Post office", latitude: 52.5163, longitude: 8, radiusMeters: 150, proximity: .leave),
            ReminderDraft.LocationAlarm(title: "P", latitude: -90, longitude: 180, radiusMeters: 1000, proximity: .enter),
        ])
    }

    @Test func paramValidation() throws {
        let ok: [String: JSONValue] = ["title": .string("ok")]
        func loc(_ change: [String: JSONValue]) -> [String: JSONValue] {
            var l: [String: JSONValue] = ["title": .string("p"), "latitude": .number(47), "longitude": .number(8), "proximity": .string("enter")]
            for (k, v) in change { l[k] = v }
            return ["title": .string("ok"), "location": .object(l)]
        }
        let bad: [([String: JSONValue], String)] = [
            ([:], "title is required"),
            (["title": .integer(1)], "title must be a string"),
            (["title": .string("")], "title must not be empty"),
            (["title": .string("   ")], "title must not be empty"),
            (["title": .string(String(repeating: "a", count: 201))], "title is longer than 200 characters"),
            (["title": .string("a\nb")], "title must not contain control characters"),
            (["title": .string("a\u{7}b")], "title must not contain control characters"),
            (ok.merging(["notes": .string(String(repeating: "n", count: 1001))]) { $1 }, "notes is longer than 1000 characters"),
            (ok.merging(["notes": .string("a\u{0}")]) { $1 }, "notes must not contain control characters"),
            (ok.merging(["match": .string("")]) { $1 }, "match must not be empty"),
            (ok.merging(["list": .string("")]) { $1 }, "list must not be empty"),
            (ok.merging(["location": .string("here")]) { $1 }, "location must be an object"),
            (loc(["title": .null]), "location.title is required"),
            (loc(["title": .string(String(repeating: "t", count: 101))]), "location.title is longer than 100 characters"),
            (loc(["latitude": .number(90.5)]), "location.latitude must be a number in -90...90"),
            (loc(["latitude": .null]), "location.latitude must be a number in -90...90"),
            (loc(["longitude": .number(-180.1)]), "location.longitude must be a number in -180...180"),
            (loc(["longitude": .string("8")]), "longitude must be a number"),
            (loc(["radius_m": .integer(49)]), "location.radius_m must be 50...1000"),
            (loc(["radius_m": .number(1000.5)]), "location.radius_m must be 50...1000"),
            (loc(["proximity": .string("near")]), "location.proximity must be \"enter\" or \"leave\""),
            (loc(["proximity": .null]), "location.proximity must be \"enter\" or \"leave\""),
        ]
        for (params, message) in bad {
            let store = FakeReminderStore()
            #expect(throws: BrokerError.invalidParams(message), "\(params)") {
                _ = try EventsCapability.addReminder(try Self.params(params), store: store)
            }
            #expect(store.created.isEmpty)
        }
        // The boundaries themselves pass: 200 characters (an emoji is one), radius 50.
        let store = FakeReminderStore()
        _ = try EventsCapability.addReminder(try Self.params(["title": .string(String(repeating: "🚲", count: 200))]), store: store)
        _ = try EventsCapability.addReminder(try Self.params(loc(["radius_m": .integer(50)])), store: store)
        #expect(store.created.count == 2)
    }

    @Test func undeterminedGrantIsForbidden() throws {
        let store = FakeReminderStore(failure: .notGranted(.notDetermined))
        let params = try Self.params(["title": .string("x")])
        do throws(BrokerError) {
            _ = try EventsCapability.addReminder(params, store: store)
            Issue.record("expected a refusal")
        } catch {
            #expect(error.code == -32002)
            #expect(error.message.contains("not_determined"))
        }
        let timedOut = FakeReminderStore(failure: .timedOut)
        #expect(throws: BrokerError.busy) { _ = try EventsCapability.addReminder(try Self.params(["title": .string("x")]), store: timedOut) }
    }
}

@Suite struct RemindersCompletedTests {
    static let now = Date(timeIntervalSince1970: 1_793_000_000)      // 2026-10-26
    static let t0 = Date(timeIntervalSince1970: 1_792_915_200)        // the day before, 08:00 UTC
    // Timestamps are built from epoch seconds, never written out: scrub-check refuses a date with
    // a clock time anywhere in the tree.
    static func iso(_ d: Date, _ tz: String = "Europe/Berlin") -> String {
        let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: tz) ?? .current; return f.string(from: d)
    }
    static func iso(_ d: Date, offsetSeconds: Int, fractional: Bool = false) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .current
        f.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return f.string(from: d)
    }

    @Test func newestFirstCappedAt200() throws {
        let items = (0..<250).map { i in
            ReminderItem(id: "R\(i)", title: "t\(i)", list: "Reminders", completedAt: Self.now.addingTimeInterval(-Double(i) * 600))
        }.shuffled()
        let store = FakeReminderStore(completed: items)
        let since = Self.now.addingTimeInterval(-30 * 86_400)
        let r = try EventsCapability.completedReminders(try Params(.object(["since": .string(Self.iso(since))])), store: store, now: Self.now)
        let rows = r.value.arrayValue ?? []
        #expect(rows.count == 200)
        #expect(r.bytes == 200)
        #expect(rows.first?["id"] == .string("R0"))
        #expect(rows.last?["id"] == .string("R199"))
        #expect(rows.first?["completed_at"] == .integer(Int64(Self.now.timeIntervalSince1970)))
        #expect(rows.first == .object(["id": .string("R0"), "title": .string("t0"), "list": .string("Reminders"),
                                       "completed_at": .integer(1_793_000_000)]))
        let q = store.state.withLock { $0.completedQueries }
        #expect(q.count == 1 && q.first?.listIDs == nil && q.first?.until == Self.now)
    }

    @Test func listFilterResolvesTheFirstListOfThatTitle() throws {
        let store = FakeReminderStore()
        _ = try EventsCapability.completedReminders(try Params(.object([
            "since": .string(Self.iso(Self.t0)), "list": .string("Haushalt"),
        ])), store: store, now: Self.now)
        #expect(store.state.withLock { $0.completedQueries.first?.listIDs } == ["L-home"])
        #expect(throws: BrokerError.invalidParams("unknown reminders list Einkauf")) {
            _ = try EventsCapability.completedReminders(try Params(.object([
                "since": .string(Self.iso(Self.t0)), "list": .string("Einkauf"),
            ])), store: store, now: Self.now)
        }
    }

    @Test func sinceBound() throws {
        let store = FakeReminderStore()
        func call(_ since: JSONValue?) throws {
            var o: [String: JSONValue] = [:]
            if let since { o["since"] = since }
            _ = try EventsCapability.completedReminders(try Params(.object(o)), store: store, now: Self.now)
        }
        let format = EventsCapability.sinceFormatMessage
        #expect(throws: BrokerError.invalidParams("since must be a string")) { try call(nil) }
        #expect(throws: BrokerError.invalidParams(format)) { try call(.string(String(Self.iso(Self.t0, "UTC").dropLast()))) }    // no offset
        #expect(throws: BrokerError.invalidParams(format)) { try call(.string("2026-10-25")) }
        #expect(throws: BrokerError.invalidParams(format)) { try call(.string("yesterday")) }
        #expect(throws: BrokerError.invalidParams("since is in the future")) { try call(.string(Self.iso(Self.now.addingTimeInterval(60)))) }
        #expect(throws: BrokerError.refused("since is more than 30 days back")) {
            try call(.string(Self.iso(Self.now.addingTimeInterval(-30 * 86_400 - 1))))
        }
        try call(.string(Self.iso(Self.now.addingTimeInterval(-30 * 86_400))))
        try call(.string(Self.iso(Self.now.addingTimeInterval(-3600), "UTC")))             // Z is an offset
        let fractional = Self.iso(Self.t0.addingTimeInterval(0.25), offsetSeconds: 7200, fractional: true)
        #expect(fractional.hasSuffix(".250+02:00"))
        try call(.string(fractional))                                                        // fractional seconds
        let plus2 = Self.iso(Self.t0, offsetSeconds: 7200), zulu = Self.iso(Self.t0, "UTC")
        #expect(plus2.hasSuffix("T10:00:00+02:00") && zulu.hasSuffix("T08:00:00Z"))
        #expect(EventsCapability.parseISO8601(plus2) == EventsCapability.parseISO8601(zulu))
        #expect(EventsCapability.parseISO8601(zulu)?.timeIntervalSince1970 == 1_792_915_200)
    }
}

@Suite struct RemindersTableTests {
    @Test func writeIsItsOwnGrantOnTheRemindersRow() throws {
        let table = try ClientTable.parse("""
        a\tevents\treminders\t-\tlist,write\tdue_days<=30
        b\tevents\treminders\t-\tlist\t
        c\tevents\treminders\t-\twrite\t
        """, home: "/Users/x")
        #expect(table.rows[0].verbs == [.list, .write])
        #expect(table.rows[1].verbs == [.list])
        #expect(table.rows[2].verbs == [.write])
        for text in ["x\tevents\treminders\t-\tlist,read\t", "x\tevents\treminders\t-\tlist,remove\t", "x\tevents\tcalendar\t-\twrite\t"] {
            #expect(throws: TableError.self, "\(text)") { try ClientTable.parse(text, home: "/Users/x") }
        }
    }

    /// is.ars.zeugwart.TABLE-010: write on reminders is granted per install, never by the example
    /// table that install.sh puts in place when there is none.
    @Test func theExampleTableGrantsNoEventsWrite() throws {
        let root = String(#filePath).components(separatedBy: "/tests/")[0].components(separatedBy: "/Tests/")[0]
        let dir = try Paths.openDirectory(absolutePath: root)
        let fd = try Paths.openAt(dir, "clients.example.tsv", .readOnly)
        let bytes = try Paths.read(fd, offset: 0, length: Int(try Paths.stat(fd).size))
        let table = try ClientTable.parse(String(decoding: bytes, as: UTF8.self), home: "/Users/x")
        #expect(table.rows.contains { $0.capability == "events" && $0.id == "reminders" })
        #expect(!table.rows.contains { $0.capability == "events" && $0.verbs.contains(.write) })
    }
}

@Suite struct RemindersCLITests {
    @Test func addArguments() throws {
        #expect(try RemindersCLI.addParams(["--title", "Milch"]) == .object(["title": .string("Milch")]))
        #expect(try RemindersCLI.addParams(["--title", "Velo #3", "--list", "Haushalt", "--notes", "n", "--match", "#3"]) == .object([
            "title": .string("Velo #3"), "list": .string("Haushalt"), "notes": .string("n"), "match": .string("#3"),
        ]))
        #expect(try RemindersCLI.addParams(["--title", "P", "--arrive", "52.52,13.40"]) == .object([
            "title": .string("P"),
            "location": .object(["title": .string("52.52,13.40"), "latitude": .number(52.52), "longitude": .number(13.40), "proximity": .string("enter")]),
        ]))
        #expect(try RemindersCLI.addParams(["--leave", "52.52, 13.40, 200", "--location-title", "Office", "--title", "P"]) == .object([
            "title": .string("P"),
            "location": .object(["title": .string("Office"), "latitude": .number(52.52), "longitude": .number(13.40),
                                 "radius_m": .number(200), "proximity": .string("leave")]),
        ]))
        let bad: [([String], String)] = [
            ([], "--title is required"),
            (["--title"], "--title needs a value"),
            (["--title", "x", "--due", "3"], "unknown option --due"),
            (["--title", "x", "--arrive", "52.5"], "expected LAT,LON[,RADIUS], got 52.5"),
            (["--title", "x", "--arrive", "a,b"], "expected LAT,LON[,RADIUS], got a,b"),
            (["--title", "x", "--arrive", "1,2,3,4"], "expected LAT,LON[,RADIUS], got 1,2,3,4"),
            (["--title", "x", "--arrive", "1,2,far"], "RADIUS must be a number of metres, got far"),
            (["--title", "x", "--arrive", "1,2", "--leave", "1,2"], "give one of --arrive and --leave, once"),
            (["--title", "x", "--location-title", "y"], "--location-title needs --arrive or --leave"),
        ]
        for (args, message) in bad {
            #expect(throws: RemindersCLI.UsageError(message), "\(args)") { _ = try RemindersCLI.addParams(args) }
        }
    }

    @Test func completedArguments() throws {
        let since = RemindersCompletedTests.iso(RemindersCompletedTests.t0)
        #expect(try RemindersCLI.completedParams(["--since", since, "--list", "L"]) == .object([
            "since": .string(since), "list": .string("L"),
        ]))
        #expect(throws: RemindersCLI.UsageError("--since is required")) { _ = try RemindersCLI.completedParams(["--list", "L"]) }
        #expect(throws: RemindersCLI.UsageError("unknown option --due")) { _ = try RemindersCLI.completedParams(["--due", "1"]) }
    }

    @Test func renderLines() throws {
        let added = JSONValue.object(["id": .string("ABC"), "list": .string("Haus\thalt"), "title": .string("Velo #3"), "existing": .bool(true)])
        #expect(RemindersCLI.addLine(added) == "existing\tABC\tHaus halt\tVelo #3")
        #expect(RemindersCLI.addLine(.object(["id": .string("N"), "list": .string("R"), "title": .string("t"), "existing": .bool(false)])) == "created\tN\tR\tt")
        #expect(RemindersCLI.addLine(.object([:])) == nil)
        // A title from a shared list cannot drive the terminal (is.ars.zeugwart.CLI-008).
        let hostile = JSONValue.object(["id": .string("H"), "list": .string("R"), "title": .string("x\u{1b}]52;c;Zm9v\u{7}"), "existing": .bool(false)])
        #expect(RemindersCLI.addLine(hostile) == "created\tH\tR\tx\\x1b]52;c;Zm9v\\x07")

        let berlin = TimeZone(identifier: "Europe/Berlin") ?? .current
        let rows = JSONValue.array([
            .object(["id": .string("A"), "title": .string("Milch"), "list": .string("Reminders"), "completed_at": .integer(1_793_000_000)]),
            .object(["id": .string("B"), "title": .string("line\nbreak"), "list": .string("Haushalt"), "completed_at": .integer(1_790_000_000)]),
        ])
        let a = RemindersCompletedTests.iso(Date(timeIntervalSince1970: 1_793_000_000))
        let b = RemindersCompletedTests.iso(Date(timeIntervalSince1970: 1_790_000_000))
        #expect(a.hasSuffix("T08:33:20+01:00") && b.hasSuffix("T16:13:20+02:00"))
        #expect(RemindersCLI.completedLines(rows, timeZone: berlin) ==
                "\(a)\tA\tReminders\tMilch\n\(b)\tB\tHaushalt\tline break\n")
        #expect(RemindersCLI.completedLines(.array([])) == "")
    }
}

@Suite struct RemindersScopeTests {
    /// Through a real Broker on its sockets, with the fake store: `list` lets a client read
    /// completed reminders but not add one; `write` adds; every request leaves its audit rows.
    @Test func writeNeedsTheWriteVerb() throws {
        let home = "\(Fixture.shortBase)/rw"
        let state = home + "/Library/Application Support/is.ars.zeugwart"
        let logs = home + "/Library/Logs/is.ars.zeugwart"
        try Fixture.run(in: "/private/tmp", """
            rm -rf '\(home)' && mkdir -p '\(state)' '\(logs)' && chmod 700 '\(state)' && \
            printf 'client\\tcapability\\tid\\ttarget\\tverbs\\tcaps\\nro\\tevents\\treminders\\t-\\tlist\\t\\nrw\\tevents\\treminders\\t-\\tlist,write\\t\\ncal\\tevents\\tcalendar\\t-\\tlist\\t\\nwo\\tevents\\treminders\\t-\\twrite\\t\\n' > '\(state)/clients.tsv'
            """)
        defer { do { try Fixture.run(in: "/private/tmp", "rm -rf '\(home)'") } catch {} }
        let store = FakeReminderStore()
        let config = BrokerConfig(home: home, version: "test", build: "0")
        let broker = try Broker(config: config, reminderStore: store)
        let thread = Thread { do { try broker.serve() } catch { return } }
        thread.start()
        defer { _ = broker.unlinkSockets() }

        func client(_ name: String) throws -> BrokerClient {
            for _ in 0..<50 {
                do { return try BrokerClient(socketPath: config.socketPath(for: name), timeoutMs: 5_000) } catch {
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            return try BrokerClient(socketPath: config.socketPath(for: name), timeoutMs: 5_000)
        }
        func code(_ c: BrokerClient, _ method: String, _ params: JSONValue) -> Int? {
            do { _ = try c.call(method, params); return nil } catch { return error.rpcCode }
        }
        let add = JSONValue.object(["title": .string("Scope probe #1"), "match": .string("#1")])
        let since = JSONValue.object(["since": .string(RemindersCompletedTests.iso(Date().addingTimeInterval(-3600)))])

        let ro = try client("ro")
        #expect(code(ro, "reminders.add", add) == -32002)
        #expect(code(ro, "reminders.completed", since) == nil)
        let cal = try client("cal")
        #expect(code(cal, "reminders.add", add) == -32002)
        #expect(code(cal, "reminders.completed", since) == -32002)
        #expect(store.created.isEmpty)

        let rw = try client("rw")
        let created = try rw.call("reminders.add", add)
        #expect(created["existing"] == .bool(false) && created["id"] == .string("NEW-1"))
        #expect(code(rw, "reminders.add", .object(["title": .string("x"), "list": .string("Nope")])) == -32602)
        #expect(store.created.count == 1)

        // write without list: adding works, but a match would read the open reminders' titles.
        let wo = try client("wo")
        #expect(code(wo, "reminders.add", add) == -32002)
        #expect(code(wo, "reminders.completed", since) == -32002)
        #expect(store.created.count == 1)
        let plain = try wo.call("reminders.add", .object(["title": .string("Write only")]))
        #expect(plain["existing"] == .bool(false))
        #expect(store.created.count == 2)

        let whoami = try rw.call("sys.whoami")
        #expect(whoami["events"]?.arrayValue?.first?["verbs"] == .array([.string("list"), .string("write")]))

        // Audit: a start and a completion row per request, root `reminders`, the title as path.
        let dir = try Paths.openDirectory(absolutePath: logs)
        let fd = try Paths.openAt(dir, AuditLog.fileName, .readOnly)
        let text = String(decoding: try Paths.read(fd, offset: 0, length: Int(try Paths.stat(fd).size)), as: UTF8.self)
        let rows = text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        let adds = rows.filter { $0.count == 10 && $0[2] == "reminders.add" }
        #expect(adds.filter { $0[1] == "ro" }.map { $0[8] } == ["start", "forbidden"])
        #expect(adds.filter { $0[1] == "rw" && $0[4] == "Scope probe #1" }.map { $0[8] } == ["start", "ok"])
        #expect(adds.allSatisfy { $0[3] == "reminders" })
        #expect(rows.contains { $0.count == 10 && $0[2] == "reminders.completed" && $0[4].hasPrefix("since=") && $0[8] == "ok" })
    }
}
