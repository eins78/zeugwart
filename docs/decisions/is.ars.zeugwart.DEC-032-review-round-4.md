# is.ars.zeugwart.DEC-032 — Review round 4: client names are ASCII, one client per directory, `if_absent` is exclusive

- **Status:** accepted
- **Date:** 2026-10-20
- **Context:** The confirm run of the security review of 2026-10-20, on the fixes of round 3,
  confirmed one low finding: TABLE-008 folded client names with `lowercased()`, and the
  case-insensitive state volume folds more than that. It also rejected one candidate as a
  correctness bug that breaks a MUST.
- **Decision:**
  - Client names are ASCII letters, digits, `-` and `_`. Before, any Unicode letter was allowed, and
    `sam` and `ſam` (U+017F), `σx` and `ςx`, `μx` and `µx` passed TABLE-008 but named one directory:
    `clients/sam/sock` was served as `ſam`, with `ſam`'s roots and verbs, and `sam`'s own were
    refused (confirm run, confirmed low) (is.ars.zeugwart.TABLE-009).
  - The bind loop compares client directories by device and inode and binds at most one client
    into each: at start a second one stops the broker, on a reload it stays unbound and is logged
    once. The table rules keep such names out; this keeps the socket path from being the only
    check, as the confirm run suggested for defence in depth (is.ars.zeugwart.WIRE-021).
  - `fs.write` with `if_absent` renames its temp file into place with `RENAME_EXCL`. Before, the
    check was an `fstatat` before the write and the rename a plain `renameat`, so two writers that
    both found the name absent both succeeded and the second replaced the first's file: FS-007's
    MUST failed under concurrency (confirm run: 30 of 30 rounds, rejected as a security finding
    because every racer already holds `write` on the root, kept as a correctness bug). The stat
    stays as the fast refusal (is.ars.zeugwart.FS-017).
- **Alternatives considered:**
  - Folding with Foundation's case-insensitive folding plus canonical decomposition, as the
    confirm run suggested. Rejected: it is a second implementation of the volume's fold, not the
    fold itself. APFS folds by its own tables, and any scalar on which the two disagree brings the
    silent shared socket back with nothing to show for it. The ASCII rule is exact: for ASCII,
    lowercasing is the volume's whole fold, and the requirement is one sentence a reader can check
    without knowing Unicode's folding tables.
  - Keeping the wide set and comparing the names by opening the client directories; rejected: it
    moves a table rule into the bind loop, and the parse error names the line, which a bind failure
    cannot.
  - This round narrows what DEC-031 rejected as "lowercase ASCII only": uppercase stays allowed,
    so a table of ASCII names that loads today still loads.
- **Consequences / accepted cost:** A table with a non-ASCII client name no longer loads; on a
  reload the previous table stays, as for any parse error (is.ars.zeugwart.TABLE-002). Client names
  are identifiers for agents, not display names, and the admin client's name was ASCII already. The
  broker takes a table directly for the first load (internal, for the test of a table the parser
  refuses); a reload always reads the file. A writer that loses an `if_absent` race gets
  `-32003` "already exists" after writing its temp file, which is then removed.
- **Evidence:** unit tests in `tests/ZeugwartTests/ReviewRound4Tests.swift`, each failing on the code
  before its fix: `ClientNameAsciiTests.nonAsciiClientNamesAreRefused`,
  `SharedClientDirectoryTests.aSecondClientInOneDirectoryIsRefusedAtStart` (fails with the guard
  removed; the reload branch is covered by review),
  `ExclusiveWriteTests.ofConcurrentIfAbsentWritesExactlyOneSucceeds`.
- **Supersedes:** in part, is.ars.zeugwart.DEC-031 (its rejection of an ASCII-only client name),
  and the earlier character set of is.ars.zeugwart.TABLE-004 (any Unicode letter or digit)
