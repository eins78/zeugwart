# is.ars.zeugwart.DEC-018 — The mirror uses a quick check on size, mtime and mode

- **Status:** accepted
- **Date:** 2026-10-14
- **Context:** The first real archive run through the broker covered two directories with about
  23 000 files and 4.6 GB. With the content compare of is.ars.zeugwart.DEC-008, every daily run would
  read all of it back through the socket; `rsync` does the same job in 6 s with its quick check. The
  belief that mtimes cannot be set in iCloud containers turned out to be wrong: the hang it rested on
  had already been traced to a TCC denial, and `rsync -a` from a granted context preserved times there
  every day. The same run showed a second problem: the mirror created every file with mode 0644,
  while the source keeps its private state and backups at 0600, so private files got wider permission
  bits in the archive. A `rsync -ain` check from a granted context found it.
- **Decision:** Taken while building milestone M3. `fs.list` entries carry `mtime_ns` and `mode`;
  `fs.write` takes `mtime_ns` and `mode` (permission bits 0 to 0o777, applied with `fchmod` on the
  temporary file before the rename). The mirror treats a file as unchanged when size, mtime and
  permission bits are equal, and writes anything else with the local mtime and mode, so the broker
  path and an `rsync -a` fallback agree on what is current. `--checksum` is the verification mode that
  reads content. Symlink and exclude rules of is.ars.zeugwart.DEC-008 stay.
- **Alternatives considered:**
  - Keep the content compare and accept the daily read of the whole tree.
  - Quick check on size and mtime only, leaving permission bits to the destination's default.
- **Consequences / accepted cost:** Like rsync, a change that keeps size and mtime (a rewrite with a
  restored mtime) is not seen without `--checksum`. A normal run no longer reads remote content, which
  also narrows the exposure of the missing dataless time cap (is.ars.zeugwart.DEC-007) to `--checksum`
  runs.
- **Evidence:** T3c on a scratch root: quick check without a read, mtime and mode round trip to the
  nanosecond, `--checksum` reads, `--delete` removes deepest first. Archive runs take 3 to 8 s; the
  mtime round trip on the iCloud volume holds to the nanosecond; the 16 files with wrong bits were
  rewritten on the next run. T3 from launchd: archives show 0 stale differences against `rsync -ain`.
- **Supersedes:** is.ars.zeugwart.DEC-008 (the comparison rule).
