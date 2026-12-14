# is.ars.zeugwart.DEC-010 — No Full Disk Access in v1

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** In the example deployment, one job needs Full Disk Access: a scan that reads the Mail
  data directory directly. Every other job is covered by category grants. Full Disk Access changes the
  broker's blast radius (is.ars.zeugwart.DEC-009).
- **Decision:** The owner decided that the broker holds no Full Disk Access in v1; the job that needs
  it stays where it runs today. The owner left the door open to an optional Full Disk Access
  capability later, if a need appears, and then only in a separate bundle (is.ars.zeugwart.DEC-009).
- **Alternatives considered:**
  - Later, in a separate Full Disk Access bundle, so that job can move behind a broker.
  - Yes, in the one broker, once v1 is stable.
- **Consequences / accepted cost:** Mail data stays out of reach of the broker. The deployment keeps
  one job under another process's Full Disk Access grant.
- **Evidence:** the v1 bundle requests and holds four grants (Documents Folder, iCloud Drive,
  Calendars, Reminders) and no others; `zeugwart selftest` reports exactly those.
- **Supersedes:** none
