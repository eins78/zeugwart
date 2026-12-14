# is.ars.zeugwart.DEC-001 — Build v1 as a single-owner proof of concept, with the existing paths as fallback

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** On macOS, privacy (TCC) grants are recorded against the responsible process. Agents
  started from launchd jobs or from a terminal either have no grant at all or borrow the terminal's,
  and binaries that are ad-hoc signed or change identity on every update re-prompt after each update.
  In the example deployment (one personal Mac with a host-side assistant agent and nightly launchd
  jobs), 20 recorded incidents from January to October 2026 traced back to this; 6 were file access to
  iCloud Drive or `~/Documents` from launchd jobs, 5 were Calendar and Reminders reads. A research
  review proposed a standalone one-day test first, to show that a signed bundle keeps its grants across
  rebuilds, before deciding whether to build a broker at all.
- **Decision:** The owner decided against the standalone test and for building the broker directly,
  as a proof of concept for one owner and one client on one Mac. Every caller tries the broker first
  and, on any failure, runs the path it used before, and reports which path ran. The identity-stability
  claim the standalone test would have checked became the first test of the build (T0, milestone M0):
  if it fails, the build stops. Authentication stays simple in v1: the client is identified by the
  socket it connects to, and the broker accepts a peer only if the kernel reports the broker's own uid
  (`LOCAL_PEERCRED`). That is no weaker than the terminal grants it replaces, and scoped roots, a fixed
  verb set with no execute, descriptor-based path handling and a broker-side audit log make it
  stronger. Per-client sockets and a client table are in v1 anyway, so more clients and capabilities
  are additions, not rewrites.
- **Alternatives considered:**
  - Run the one-day identity-stability test as a separate project first, and decide afterwards.
  - Do not build; keep running the jobs under the terminal's grants.
- **Consequences / accepted cost:** Any process of the same user can connect to any client's socket
  and act as that client; per-program authentication by code signature is deferred (see
  is.ars.zeugwart.DEC-026 for when it becomes required). The broker trusts its own client table, which
  any process of the user can edit. The fallback paths keep the old grants in place until the trial
  ends (is.ars.zeugwart.DEC-012), so v1 removes no exposure until then; it adds a working path and
  evidence.
- **Evidence:** T0 passed on 2026-10-12: the first Developer ID build raised two prompts named after
  the bundle; exactly two TCC rows were created, keyed to the bundle id with the Developer ID
  designated requirement, and no terminal row changed. A second build with a new `CFBundleVersion`
  raised no prompt and left the rows byte-identical. The ad-hoc counter-case was killed by launchd at
  spawn ("Launch Constraint Violation"), with no prompt and no row. The rows stayed unchanged across 13
  upgrade cycles (builds 1 to 17) by 2026-10-14 (T7). T2 (peer uid): another local user's `connect(2)`
  fails with `EACCES`; root connects and is refused with `-32001` and an audit row. T5: with the broker
  stopped, every caller ran its old path.
- **Supersedes:** none
