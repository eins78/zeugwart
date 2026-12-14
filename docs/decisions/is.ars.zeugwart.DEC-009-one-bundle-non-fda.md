# is.ars.zeugwart.DEC-009 — One bundle for every capability that does not need Full Disk Access

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** The broker is meant to grow beyond files: Calendar and Reminders first, later Mail and
  other Apple data. Each capability could live in the one broker or in a service of its own. TCC
  rows are per signing identity, so every extra service is another set of one-time grants to make and
  keep stable across rebuilds. Full Disk Access is different from every category grant: a process that
  holds it and also serves file roots has nothing but its root table between a client and the Mail
  store, Messages or the keychain directory.
- **Decision:** The owner decided on one bundle, one process, one client table and one audit log for
  everything that runs on category grants (Files & Folders, Calendars, Reminders, Automation). A
  capability that needs Full Disk Access goes into a separate bundle with its own identity and socket.
  A separate executable inside the same bundle does not count as separate, because the bundle holds
  the grant for every executable in it.
- **Alternatives considered:**
  - One bundle for everything, Full Disk Access included, once a job that needs it moves behind the
    broker.
  - One bundle per capability (files, events, mail), each with its own grants.
- **Consequences / accepted cost:** One identity, one grant sitting, one per-client view of what a
  client may do. Capabilities are modules with their own method prefix and their own rows in the
  client table, so a client without a row for a capability cannot use it although the process
  serves it. The one-process design means a memory-safety bug in any capability shares the process
  with every other capability's grants; the language rules (is.ars.zeugwart.DEC-003) are the answer to
  that.
- **Evidence:** none needed beyond the design; the files and events capabilities have shared one
  bundle and one identity since 2026-10-12 (four TCC rows, one requirement, unchanged through T7).
- **Supersedes:** none
