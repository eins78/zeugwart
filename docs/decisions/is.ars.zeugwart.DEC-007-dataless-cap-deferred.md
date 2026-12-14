# is.ars.zeugwart.DEC-007 — The time cap on dataless iCloud files is deferred

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** A file in iCloud Drive can be dataless: its content lives only in the cloud, and the
  first `open` or `read` blocks while it downloads, or returns `EINTR`. The design called for a 10 s
  cap on that wait, enforced as a `poll`/`kevent` timeout on the descriptor (a task cancellation
  cannot interrupt a blocking `open(2)`).
- **Decision:** Taken while building the first milestone. `fs.read` retries `EINTR` three times and
  then answers `-32006 busy`, so the caller can retry later. The 10 s cap is not implemented; the
  retries are the whole wait. The gap is recorded as known.
- **Alternatives considered:**
  - Implement the 10 s cap with a `kevent` timeout before the first real traffic on iCloud roots.
- **Consequences / accepted cost:** An `open` that blocks on a download without returning `EINTR`
  holds that connection's thread for as long as the download takes. Other connections are unaffected
  (thread per connection), and the rate cap and entry caps still bound how many such opens a client
  can start.
- **Evidence:** none yet; no test exercises a dataless file.
- **Supersedes:** none
