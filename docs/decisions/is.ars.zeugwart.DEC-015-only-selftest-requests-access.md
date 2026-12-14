# is.ars.zeugwart.DEC-015 — Only `sys.selftest` requests Calendar and Reminders access

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** EventKit raises its permission prompt on the first access request. A request made from
  a scheduled job (a briefing at six in the morning) would raise a prompt that nobody is there to
  answer, and a first access triggered from a terminal would attribute the grant to the terminal
  instead of to the broker's bundle.
- **Decision:** Taken while building milestone M2. Only `sys.selftest`, callable by the admin client
  (`ZEUGWART_ADMIN_CLIENT`, default `agent`) and run by the operator while at the Mac, requests
  EventKit access. `events.list` and `reminders.list` check the authorisation status and, while it is
  not determined, refuse with `-32002` and a message naming `zeugwart selftest`. Each call uses a fresh
  `EKEventStore`, keeps nothing from EventKit, returns plain records, and waits at most 25 s.
- **Alternatives considered:**
  - Request access lazily on the first `events.list` or `reminders.list` call.
- **Consequences / accepted cost:** A fresh install needs one deliberate step by the operator
  (`zeugwart selftest`) before the events capability works; until then callers fall back. In
  exchange, no unattended job can ever raise a prompt or misattribute a grant.
- **Evidence:** the Reminders and Calendars prompts on 2026-10-12 were raised by `sys.selftest` in
  the broker's own launchd process; afterwards the bundle held four TCC rows (Documents Folder, iCloud
  Drive, Calendars, Reminders) under one requirement. T6 and T3b pass, the latter from a launchd job
  that never requests access.
- **Supersedes:** none
