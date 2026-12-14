# is.ars.zeugwart.DEC-016 — Outcomes of the security review of 2026-10-12

- **Status:** accepted; the pruning clause is superseded by is.ars.zeugwart.DEC-017
- **Date:** 2026-10-12
- **Context:** After milestone M2 the owner had the whole repository reviewed for security, with
  findings to be fixed in small changes and the covering tests re-run. The review
  ([`../reviews/2026-10-12-security-review.md`](../reviews/2026-10-12-security-review.md)) reported
  two findings, both in the audit log: (1) a client confined to its socket could flush the whole audit
  history in two requests, because client-supplied fields were unbounded and rotation overwrote a
  single slot (Medium); (2) a CRLF in a path passed the audit-field cleaner, because `"\r\n"` is one
  Swift `Character`, and let a client forge audit rows (Low to Medium). It also excluded three
  candidates, two of which were one-line hardening fixes.
- **Decision:**
  - Every client-supplied audit field is escaped per Unicode scalar (control scalars become visible
    `\xNN`, a backslash is doubled) and bounded (method 64, root 255, path 4096 bytes), so a row is
    under 5 KiB whatever the request.
  - Rotation renames the log to a timestamped generation `audit.tsv.<ts_ns>` and never overwrites;
    nothing is pruned. (This clause is superseded by is.ars.zeugwart.DEC-017.)
  - Paths containing control characters are refused with `-32003`.
  - A root that is an ancestor of `$HOME` (or of the data volume) is refused at start.
  - `fs.rename` rows carry `from -> to`.
  - Not changed: event and list titles containing line breaks are rendered as they are in the CLI's
    text output, because the output must match the scripts it replaced byte for byte (T6), and a title
    can mislead a reader just as well without a line break.
- **Alternatives considered:**
  - Keep the single rotation slot and only bound the fields.
  - Flatten line breaks in rendered titles, and change the replaced scripts in the same step.
- **Consequences / accepted cost:** Without pruning, a hostile client at the rate cap can grow the log
  by roughly 30 MiB a minute with no ceiling; the trade-off between history and disk was put to the
  owner and decided in is.ars.zeugwart.DEC-017.
- **Evidence:** on build 13: unit suites `AuditRowTests` (CRLF, control scalars, backslash, field
  bounds), `RelativePathTests` (control characters), `ForbiddenLocationTests` (roots above home);
  T1, T4, T8, T6 and T3b pass; TCC rows unchanged. A live forgery attempt produced one escaped 10-field
  row followed by `refused`.
- **Supersedes:** the single overwritten rotation slot of the first milestone (not a record).
