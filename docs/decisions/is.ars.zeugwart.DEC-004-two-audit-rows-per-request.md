# is.ars.zeugwart.DEC-004 — Two audit rows per request

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** The design called for one audit row per request, written and `fsync`ed before the
  operation runs, with the request failing (`-32004`) if the row cannot be written. A single row
  written before the act cannot hold the act's result. Building the fail-closed test (T4) also showed
  that the obvious ways to make the log unwritable do not stop the broker: on APFS the user-immutable
  flag does not stop a write to a descriptor that is already open, and neither does an unwritable
  directory (both measured on 2026-10-12).
- **Decision:** Taken while building the first milestone. Each request writes a `start` row before
  the act (written and `fsync`ed; no row, no act) and a completion row after it, carrying `ok` or the
  error label with `errno`. Both rows carry the start timestamp, so they pair up. Before every row
  the broker checks that its open descriptor is still the file named `audit.tsv` (by inode); if the
  file was moved or removed it reopens it, and if that fails the request fails with `-32004` and
  nothing is performed.
- **Alternatives considered:**
  - One row before the act, as designed, without the result.
  - One row after the act, with the result (breaks "audit before the act").
- **Consequences / accepted cost:** The log grows by two rows per request, which every size figure
  (rotation, caps) accounts for. A request that crashes the broker mid-act leaves a `start` row with no
  completion row, which is the intended trace. T4 is run by moving the file away and making the
  directory unwritable, not by setting a flag.
- **Evidence:** T4 (audit fail-closed) passes; unit suite `AuditLogTests`.
- **Supersedes:** the one-row-per-request design (not a record).
