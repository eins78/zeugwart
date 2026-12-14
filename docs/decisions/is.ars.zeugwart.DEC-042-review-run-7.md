# is.ars.zeugwart.DEC-042 — Review run 7, round 7

- **Status:** accepted 2026-12-06 (the owner's answers to ask 909: "zw round7")
- **Date:** 2026-12-06
- **Context:** Deep run 7 (2026-12-06, on `main` after PR 18, the changes since run 6: PATH-018, FS-019, FS-020) found four
  confirmed lows, rejected four, and left one lead to validate. None of run 6's findings returned. This is the third round
  after a deep run; the owner decides, as ZW-07 says.
- **Decision:**
  - **Budget in blocks** (finding 4). The root byte budget counts the disk space of files (`st_blocks`; a write is charged its
    size rounded up to whole 4096-byte blocks), not their size, so a client cannot hold thousands of one-byte files at the cost
    of one byte each. Empty files and folders take no data blocks and stay uncounted (A13). This supersedes in part
    is.ars.zeugwart.DEC-041, which counted sizes; the cap keeps its name `max_root_bytes`.
  - **A10 reworded** (finding 2): the walk refuses every root at or below a moved symlink's target, one root only when that
    target lies inside one root.
  - **A11 reworded** (finding 1): a line costs about 3.5 times its size, so about 336 MiB per connection, about 10 GiB per
    client, not 3 GiB.
  - **A14 accepted** (finding 3): a client that creates and removes a name an owner link points at can make a reload refuse
    every root until the next reload; the retry that would remove it is not built.
  - **Test homes** (the lead): the fake homes of the broker tests live in a private `mktemp` directory made once per test run,
    not at pid-named paths in the shared `/private/tmp`, and a fixture script that fails ends the test instead of recording a
    soft failure.
- **Alternatives considered:**
  - Keep counting sizes and say so: not chosen; the owner asked for the count in blocks.
  - Count inodes as well: not chosen; no way for a client to take inodes without blocks beyond the per-minute rate, and the
    volume's own limit is far away.
  - Fix finding 3 with a retry of the reopen: not chosen; a reload clears it, and a retry hides a real change of the tree.
- **Consequences / accepted cost:** A write to a root with a budget needs one more block than before for each small file; a
  root that was measured by size before is measured by blocks now and may show more use; the owner's numbers may need to rise.
- **Evidence:** `RootBudgetTests.smallFilesCountAsWholeBlocks` (fails on the size count), the other `RootBudgetTests` in
  blocks; the broker tests run under `Fixture.shortBase`.
- **Supersedes:** in part is.ars.zeugwart.DEC-041 (the unit of the count).
