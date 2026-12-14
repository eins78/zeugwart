# is.ars.zeugwart.DEC-008 — The mirror compares size, then content

- **Status:** superseded by is.ars.zeugwart.DEC-018
- **Date:** 2026-10-12
- **Context:** `zeugwart-cli mirror` copies a local tree into a root through the broker's verbs, in
  place of `rsync`. It needs a rule for "unchanged". At the time it was believed that a file's
  modification time could not be set reliably in an iCloud app container, because setting attributes
  there had been seen to hang.
- **Decision:** Taken while building the first milestone. The mirror treats a file as unchanged when
  its size matches and its content, read back through the broker, matches; it never compares mtimes.
  Local symlinks are skipped and counted (the broker has no symlink verb). An exclude matches a name at
  any depth, like `rsync --exclude=NAME`.
- **Alternatives considered:**
  - rsync's quick check on size and mtime.
- **Consequences / accepted cost:** Every run reads the full content of every same-size file back
  through the socket. Fine for a small tree of notes; expensive for large archives.
- **Evidence:** T3a: a launchd job with no terminal ancestor mirrored a 28-file notes tree into an
  iCloud app container; a `rsync --dry-run --checksum` afterwards found no difference.
- **Supersedes:** none
