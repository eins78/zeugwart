// The owner's choice of 2026-11-15 ("keep", DEC-039): the lookup of `match` is not bounded by the row's
// due_days. This suite guards that: it passes on the code before the record, which only writes the gap down,
// so a later change to the lookup has to change it on purpose.
import Testing
import Foundation
import ZeugwartSys
@testable import ZeugwartCore

@Suite struct MatchGapTests {
    /// is.ars.zeugwart.EVT-010 guard (accepted risk A9): `reminders.add` answers the stored title and id of an
    /// open reminder that has no due date, so a `due_days` limit of the row does not reach the lookup. The
    /// capability takes no cap at all, which is why the limit cannot apply.
    @Test func aMatchFindsAReminderWithoutADueDate() throws {
        let store = FakeReminderStore(incomplete: [ReminderItem(id: "OPEN-1", title: "Dummy undated item alpha", list: "Haushalt")])
        let params = try Params(.object(["title": .string("probe"), "list": .string("Haushalt"), "match": .string("alpha")]))
        let r = try EventsCapability.addReminder(params, store: store)
        #expect(r.value == .object(["id": .string("OPEN-1"), "list": .string("Haushalt"),
                                    "title": .string("Dummy undated item alpha"), "existing": .bool(true)]))
        #expect(store.created.isEmpty)
    }
}
