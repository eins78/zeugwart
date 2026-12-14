# is.ars.zeugwart.DEC-037 — Reminders: one write method, behind its own verb

- **Status:** accepted (the owner, Heads-Up answer of 2026-11-06 to question 301: "254 port verbs"); superseded in part by is.ars.zeugwart.DEC-038 (the bound on one character)
- **Date:** 2026-11-06
- **Context:** DEC-011 made `events` read-only. The example deployment's agent now files the asks
  it cannot finish itself as reminders on the owner's phone, some of them tied to a place, and
  reads back which ones were ticked off. Without a broker method it does that through its own
  EventKit script, which is the failure class DEC-011 moved into the broker: a grant held by a tool
  that the next update can lose. The deployment is moving onto this bundle, and the move would
  remove the two methods its predecessor already serves.
- **Decision:**
  - `reminders.add` creates one reminder on a named list or the default list, with optional notes
    and at most one location alarm. With `match`, an incomplete reminder on that list whose title
    contains the text is returned instead and nothing is created, so a retried call does not file
    a second copy (is.ars.zeugwart.EVT-009 to is.ars.zeugwart.EVT-011).
  - `reminders.completed` returns the reminders completed since a time at most 30 days back,
    newest first, at most 200 (is.ars.zeugwart.EVT-012).
  - Adding needs verb `write` on the client's `reminders` row, a grant separate from `list`; the
    calendar row stays read-only, and the example table grants `write` to nobody
    (is.ars.zeugwart.TABLE-010). Reading completed reminders needs `list`, and so does `match`: a
    hit answers a stored reminder's title, so `write` alone would let a client probe the open
    reminders. A client with `write` alone can still learn whether a list title exists, from the
    unknown-list error.
  - Nothing else is written: no edit, completion, deletion, list creation, due date or recurrence.
    EventKit stays in `ZeugwartSys` as four primitives that never request access, each bounded at
    25 s (is.ars.zeugwart.EVT-013); the decisions are made in `ZeugwartCore` against a store
    protocol, so the unit tests run on a fake store.
- **Alternatives considered:**
  - Keep `events` read-only and leave the agent's script in place; rejected by the owner: the
    script holds its own grant, which is what the broker exists to end.
  - A general `reminders.update` (complete, edit, delete); not asked for, and each is a way for a
    client to remove what the owner wrote.
  - `write` implied by `list`; rejected: a client that may read reminders must not be able to add
    one unless the table says so.
- **Consequences / accepted cost:** The broker's identity can now change the owner's Reminders,
  for a client the owner's table names. A client with `write` can create reminders up to its
  request rate (is.ars.zeugwart.FS-012's limit applies to every request); each one has an audit row
  naming its title (is.ars.zeugwart.AUDIT-014). CoreLocation joins EventKit in `ZeugwartSys` for the
  alarm's point (is.ars.zeugwart.LANG-005); it reads no location and needs no grant. The methods
  follow the predecessor's names and parameters, so callers need no change; the error texts differ
  where the scrub rules need it.
- **Evidence:** `tests/ZeugwartTests/RemindersWriteTests.swift` (validation, `match`, the location
  alarm, the since bound, order and cap, the table rule, the CLI arguments and lines, and the verb
  check and audit rows through a real broker on its sockets with the fake store). Not yet run
  against EventKit: that is the post-install check.
- **Supersedes:** in part, is.ars.zeugwart.DEC-011 (its read-only `events` capability)
