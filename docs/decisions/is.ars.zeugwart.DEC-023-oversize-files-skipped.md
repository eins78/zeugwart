# is.ars.zeugwart.DEC-023 — Files above the frame are skipped; chunked transfer is backlog

- **Status:** accepted
- **Date:** 2026-10-14
- **Context:** Requests and responses are one JSON line each, with file content base64-encoded inside.
  That frame bounds `fs.write` to 64 MiB of content per file, whatever the client row's
  `max_write_bytes` says. The first real archive run through the broker found one file above it: a
  280 MB binary inside a large, reinstallable directory (317 MB in all). The mirror skipped the file
  and counted it as `skipped_oversize`, left the destination copy alone and exited 0, while the
  `rsync` fallback would have copied it, so the two paths disagreed about one name.
- **Decision:** The owner decided:
  - The mirror keeps its behaviour for any file above the frame: skip it, count it as
    `skipped_oversize`, name it in the summary line, leave the destination copy, exit 0.
  - In the example deployment, the operator excluded the whole reinstallable directory from the
    archive on both paths (broker caller and fallback) and in the T3 check, since it is
    machine-specific, records how to recreate itself, and is unusable without the large file anyway.
  - Raising the per-file limit is backlog, not v1: a chunked or streaming `fs.write` and `fs.read`
    (offset and append semantics under one audit row, or a binary side channel), so that the limit
    becomes the client row's cap instead of the frame.
- **Alternatives considered:**
  - Exclude only the one large file and keep the rest of the directory in the archive.
  - Build chunked transfer now, before the trial.
- **Consequences / accepted cost:** No file above 64 MiB can be written through the broker until the
  backlog item is built, and a client row's `max_write_bytes` above that is unreachable. Neither
  `rsync --delete` (without `--delete-excluded`) nor the mirror removes names that are excluded, so a
  copy that existed before an exclusion stays at the destination until the operator removes it by
  hand; in the example deployment a stale 316 MB copy was removed once.
- **Evidence:** T3 from launchd after the exclusion: `skipped_oversize=0`, no skip line, archives 0
  stale differences. One run of the fallback path transferred only live files and no excluded name;
  the destination shrank from 1.48 GB to 1.1 GB. T3c covers the oversize skip on a scratch root.
- **Supersedes:** none (the skip-and-count behaviour had been an interim of milestone M3, not a
  record).
