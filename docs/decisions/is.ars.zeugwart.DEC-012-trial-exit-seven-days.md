# is.ars.zeugwart.DEC-012 — The trial ends after 7 consecutive green days

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** Every caller runs the broker first and its old path on failure, and reports which path
  ran (is.ars.zeugwart.DEC-001). The fallback paths keep the old grants in place, so at some point they
  have to go, or the broker never removes any exposure. The proposal was 14 consecutive days on which
  every job took the broker path and no TCC denial was logged.
- **Decision:** The owner shortened the window to 7 consecutive days: a day is green when every caller
  took the broker path and no TCC denial was logged. After 7 green days the fallback paths and their
  markers are removed for those callers, as a separate change that the owner approves.
- **Alternatives considered:**
  - 14 consecutive green days (the proposal).
  - 30 consecutive green days.
  - Keep the fallbacks for good.
- **Consequences / accepted cost:** A shorter window sees fewer rare events (a monthly job, an OS
  point update, a certificate renewal). Each caller reports both outcomes on every run, so a missing
  report is visible and does not count as green.
- **Evidence:** the trial in the example deployment started on 2026-10-15, the first day every caller
  ran on schedule through the broker; its outcome is not part of this record. T3 (all callers from
  launchd, every job on the broker path) and T5 (broker stopped, every job on its fallback path) pass.
- **Supersedes:** none
