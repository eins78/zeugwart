# is.ars.zeugwart.DEC-039 — `reminders.add` with `match` is not bounded by `due_days`; the gap is accepted

- **Status:** accepted (the owner, Heads-Up ask 503 of 2026-11-15: "zw match keep"; rule ZW-07 of the decision
  ballot of 2026-10-31)
- **Date:** 2026-11-15
- **Context:** Deep run 5 of the security review (2026-11-14) confirmed a low finding: `reminders.list` always
  applies the `due_days` limit of the client's row (EVT-003), but the lookup that `reminders.add` runs for `match`
  (EVT-010) does not. A client whose reminders row is `list,write` with `due_days<=0` is refused by
  `reminders.list`, yet `reminders.add` with a `match` text answers the stored title and id of an open reminder
  on the target list that lies past the limit or has no due date. DEC-037 gave `match` its purpose: a caller can
  retry an add without filing the same reminder twice, and a reminder without a due date is the usual case.
- **Decision:**
  - The lookup of `match` stays unbounded: it covers every open reminder on the target list
    (is.ars.zeugwart.EVT-010 says so).
  - The gap is accepted as A9 of FAIL-002. What narrows it: `match` needs verb `list` on the row as well as
    `write`; no example row grants `write` (TABLE-010); a client learns one title per guess, and a miss files a
    visible reminder.
  - No code change. A guard test passes before and after this record, so a later change to the lookup is
    deliberate.
- **Alternatives considered:**
  - Apply the row's cap to the lookup; not chosen. A reminder without a due date, or one due after the limit,
    would never match, so a retry would file a second copy, which is what `match` prevents. The owner's own
    client row adds undated reminders.
  - Keep the full search, but answer a hit past the limit with its id and no title; not chosen. It closes the
    title leak and keeps retries working, but needs a due date on the reminder item and a new rule for the
    answer, for a leak that needs a table that already grants `list` and `write`. The id and the fact that a
    reminder exists would still be shown.
- **Consequences / accepted cost:** A client with `list` and `write` on a reminders row can read the title and
  id of any open reminder on a list it can add to, by guessing a part of the title, whatever the row's
  `due_days`. An owner who sets `due_days` as a privacy limit for a client should not give that client `write`.
- **Evidence:** `MatchGapTests.aMatchFindsAReminderWithoutADueDate` in `tests/ZeugwartTests/MatchGapTests.swift`
  passes before and after this record.
- **Supersedes:** none (it adds to is.ars.zeugwart.DEC-037, which stays as it is).
