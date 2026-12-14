# is.ars.zeugwart.DEC-029 — Review fixes: caps and checks fail closed

- **Status:** accepted
- **Date:** 2026-10-19
- **Context:** A review of the extracted code found six defects. Four changed behaviour a client or
  an operator can see: `reminders.list` without `due_days` returned every incomplete reminder,
  whatever the row's `due_days<=N`; a JSON number at 2^63 trapped the integer conversion and
  crashed the agent; the `fs.write` temp file was readable by others at the umask's bits until the
  requested mode was applied after the write; and a forbidden location that was a symlink, or could
  not be opened, silently dropped out of the root check. Two were gaps the specification already
  marked **(not implemented)**: socket files left behind on a clean exit, and no bound of its own on
  `events.list`.
- **Decision:** The owner decided to fix all six, each so that the failure is closed:
  - Without `due_days`, `reminders.list` applies the row's cap as `due_days`; undated reminders are
    then excluded, as with any bound (is.ars.zeugwart.EVT-003).
  - An integer parameter that is fractional or outside the integer range is `-32602`
    (is.ars.zeugwart.WIRE-013).
  - The temp file is created `0600` and gets its final mode before the first byte; without `mode`
    the file gets `0644` less the process umask, as before (is.ars.zeugwart.PATH-007,
    is.ars.zeugwart.FS-007).
  - Forbidden locations are resolved following symlinks; one that exists but cannot be opened
    refuses every root, except `~/Library/Mobile Documents`, whose absence already refuses every
    root under `~/Library` (is.ars.zeugwart.PATH-012).
  - `SIGTERM` and `SIGINT` unlink the bound sockets, then the broker exits 0
    (is.ars.zeugwart.WIRE-003).
  - `events.list` waits at most 25 s for EventKit (is.ars.zeugwart.EVT-007).
- **Alternatives considered:**
  - A `due_days<=all` cap that allows an unbounded call explicitly; rejected for now, since no
    known caller needs undated reminders and the table syntax would grow for it.
  - Refusing `reminders.list` without `due_days`; rejected because the cap is a sensible default.
  - Refusing to start when a forbidden location cannot be resolved; rejected because the events
    capability does not depend on roots and should keep serving.
- **Consequences / accepted cost:** A caller that relied on getting undated reminders without
  `due_days` loses them; T6's unbounded comparison became `--due 30`. A Mac where a protected
  directory exists but the broker cannot open it serves no roots until that is fixed and the broker
  restarted (the locations are resolved once at start). An overrunning `events.list` query keeps
  running in the background until EventKit returns.
- **Evidence:** unit tests `ProtocolTests.integerAtTwoToThe63IsNotAnInteger`,
  `EventsRenderTests.absentDueDaysMeansTheCap`, `ResolverTests.fsRoundTrip`,
  `ForbiddenLocationTests.aSymlinkedLocationProtectsItsTarget`,
  `ForbiddenLocationTests.anUnreadableLocationRefusesEveryRoot`,
  `ForbiddenLocationTests.anUnreadableMobileDocumentsOnlyClosesLibrary`,
  `ShutdownTests.unlinkSocketsRemovesEveryBoundSocket`. The 25 s bound on `events.list` is covered
  by review only (it needs EventKit). The acceptance scripts were not re-run for these fixes.
- **Supersedes:** the earlier text of is.ars.zeugwart.EVT-003 (unbounded without `due_days`) and
  is.ars.zeugwart.PATH-007 (mode set after the write)
