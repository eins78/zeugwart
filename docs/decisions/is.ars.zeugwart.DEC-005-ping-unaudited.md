# is.ars.zeugwart.DEC-005 — `sys.ping` is neither audited nor rate-limited

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** Callers decide between the broker and their fallback path by sending `sys.ping` with
  a 2 s bound (is.ars.zeugwart.DEC-001). If `sys.ping` went through the audit log and the rate limiter
  like every other method, a client that had hit its rate cap, or a broker whose audit log had failed,
  could not even be probed, and the tests for those states (T4, T8) could not check that the broker is
  still alive.
- **Decision:** Taken while building the first milestone. `sys.ping` writes no audit row and does not
  count against `max_ops_per_min`. It still requires a connection on a client socket that passes the
  peer-uid check.
- **Alternatives considered:**
  - Audit and rate-limit `sys.ping` like every other method.
- **Consequences / accepted cost:** Pings leave no trace in the audit log. A ping reveals only the
  version, build, uptime and the capability list, and touches no root. A client can send pings without
  limit; each costs one small JSON line.
- **Evidence:** T4 and T8 both check that `sys.ping` still answers while the client is audit-blocked
  or rate-capped.
- **Supersedes:** none
