# is.ars.zeugwart.DEC-011 — Calendar and Reminders in v1

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** After file access, Calendar and Reminders reads were the second-largest class of
  recorded failures in the example deployment (5 of 20 incidents) and caused the longest outage (five
  days): a morning briefing read them through small Swift scripts from a context where the prompt
  could not surface, and grants were lost after tool updates. Adding them costs an estimated one to two
  days and two one-time grants, and proves that a non-file capability fits the broker's module shape
  before anything harder (Mail) is attempted.
- **Decision:** The owner decided to include a read-only `events` capability (`events.list`,
  `reminders.list`) in v1, as milestone M2, with options matching the scripts it replaces.
- **Alternatives considered:**
  - v1.1, after the file capability has run 14 green days.
  - Not in the broker at all; keep the scripts and plan a move to network calendar APIs.
- **Consequences / accepted cost:** Two more grants on the broker's identity (Calendars, Reminders),
  EventKit inside `ZeugwartSys`, and an entitlement under the hardened runtime
  (is.ars.zeugwart.DEC-014). Reads are bounded by the client row (`days<=N`, `due_days<=N`).
- **Evidence:** M2 accepted on 2026-10-12. T6 (EventKit parity): `events list` for 1 and 7 days and
  with a render boundary, and `reminders list` with three option sets, each identical to the scripts'
  output. T3b: both commands from a launchd job with no terminal ancestor, exit 0.
- **Supersedes:** none
