# is.ars.zeugwart.DEC-017 — Audit rotation keeps a fixed number of generations

- **Status:** accepted
- **Date:** 2026-10-14
- **Context:** The security review replaced the single overwritten rotation slot with timestamped
  generations and no pruning (is.ars.zeugwart.DEC-016). That closed history destruction through the
  protocol but moved the cost to disk: with no ceiling, a hostile client could grow the log without
  bound. The open question was whether to leave the log unbounded, with the operator pruning by hand,
  or to cap it.
- **Decision:** The owner decided to cap it. The per-field bounds and the `audit.tsv.<ts_ns>` names
  stay. The log rotates at 32 MiB; the three newest rotated generations are kept and older ones are
  unlinked, right after each rotation and once at start. Ceiling: 32 MiB × (3 + 1) = 128 MiB, the
  figure the design had before the review. A prune that fails refuses the request like any other
  audit failure (`-32004`).
- **Alternatives considered:**
  - Leave the log unbounded; the operator prunes by hand.
- **Consequences / accepted cost:** A hostile client at the rate cap (6 000 requests a minute, two rows
  each, under 5 KiB a row, about 30 MiB a minute) fills a generation in about a minute and pushes the
  oldest one out, so it can flush the whole history in four to five minutes of such traffic. The cap
  buys a disk ceiling, not time. What it changes against the original finding is granularity (four
  files, not two), and that every bounded row of the flood stays visible under the flooding client's
  own name while it runs. The log is readable and writable by the user and therefore tamper-resistant
  by location only; forwarding it off the machine is a later item.
- **Evidence:** unit suite `AuditLogTests` (the count holds, the newest generations survive, files with
  other names are untouched); T4 re-run on build 14.
- **Supersedes:** the "nothing is pruned" clause of is.ars.zeugwart.DEC-016.
