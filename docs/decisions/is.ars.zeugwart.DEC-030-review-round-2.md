# is.ars.zeugwart.DEC-030 — Review round 2: times saturate, roots never contain a forbidden location, rename rows stay whole, nesting is bounded

- **Status:** accepted; superseded in part by is.ars.zeugwart.DEC-031 (forbidden locations are resolved on reload too) and is.ars.zeugwart.DEC-033 (what a link inside a forbidden location leads to is protected)
- **Date:** 2026-10-20
- **Context:** The deep security review of 2026-10-20 and its validation inside the review sandbox
  found defects the first fix round did not cover. Each lets one client end or mislead the broker
  for every client, or reach a location the specification protects.
- **Decision:**
  - A file time is converted to Int64 nanoseconds with saturation, and a client's `mtime_ns` is
    split with floor division. Before, an `fs.write` with `mtime_ns` = Int64.min trapped the
    broker after the start row, left a `.zeugwart-*` temp file behind, and that file trapped every
    later stat of its directory, so the broker went down again after each restart
    (is.ars.zeugwart.FS-015).
  - A root may not contain the real target of a forbidden location: the directories above each
    target are refused as roots. Before, with `~/.ssh` a symlink into `~/Documents/dotfiles`, a
    row on `~/.ssh` was refused but a root on `~/Documents` served the key and created
    `~/.ssh/authorized_keys`. PATH-009's check looked only at the root and its ancestors, so the
    promise of PATH-012 ("a symlinked location protects its target") did not hold
    (is.ars.zeugwart.PATH-013).
  - A request whose escaped `path_as_requested` would exceed the 4096-byte audit bound is not
    performed and is answered `-32602`; its start row is written cut. Before, a rename of two
    accepted paths of 2259 bytes each was performed while both rows lost the destination
    (is.ars.zeugwart.AUDIT-011).
  - The two sides of a rename row are escaped on their own, with `>` escaped too, before they
    are joined with ` -> `. Before, renaming `a -> b` to `c` and `a` to `b -> c` wrote the same
    row (is.ars.zeugwart.AUDIT-012).
  - A line nested deeper than 32 levels is answered `-32600` before it is decoded. Before, the
    only bound was Foundation's own (about 511 levels): a debug build overflowed a connection
    thread's 1 MiB stack at about 490 nested arrays, a 1 KB line, and ended the broker for every
    client. The shipped release build survived every depth up to that bound in the review
    sandbox, with headroom that no rule kept (is.ars.zeugwart.WIRE-018).
- **Alternatives considered:**
  - Refusing an `mtime_ns` outside a plausible range; rejected: every Int64 value can be set and
    read back exactly once the conversion is floor-correct, and a range would be arbitrary. A time
    set on disk by another program cannot be refused anyway, so saturation on read is needed in
    any case.
  - Checking each resolved path at request time against the forbidden targets; rejected as the
    larger change: the resolver already refuses symlinks inside a root, so the only way to reach a
    target is a root above it, which is decided once at start.
  - Raising the path bound to fit two escaped 4096-byte paths (about 16 KiB); rejected: AUDIT-006
    keeps a row under 5 KiB, and no real caller sends paths that long.
  - Two separate columns for `from` and `to`; rejected: it changes the column layout every
    reader of the log relies on (AUDIT-004), where escaping one more scalar changes nothing for a
    name without `>`.
  - Following the symlinks found inside the forbidden locations and protecting their targets too
    (an automated commit review suggested it); not done: on the maintainer's machine `~/.claude`
    holds links to hook scripts and command files in working folders, so those folders, and every
    root above them, would be refused. Left for the owner to decide.
  - A larger connection-thread stack instead of a depth bound; rejected: it moves the limit
    without stating it, and the per-level cost differs between builds and toolchains.
- **Consequences / accepted cost:** A time beyond about 292 years from the epoch is reported as
  the Int64 bound, not as itself, and a mirrored copy of such a file gets the bound as its time.
  A root above a symlinked secrets directory's target is skipped with "root contains a forbidden
  location"; the owner narrows the root or moves the target. As with PATH-009, the targets are
  resolved at start: a symlink created or moved later is seen on the next restart, not on reload.
  Content that a forbidden location only links to (a symlink inside `~/.ssh` pointing elsewhere)
  or shares by a hard link is not protected; a root on that other place serves it.
  A `>` in a renamed name shows as `\x3e` in the log.
- **Evidence:** unit tests `TimeOverflowTests.aWriteAtTheEndsOfTheRangeDoesNotStopTheBroker`,
  `TimeOverflowTests.anOutOfRangeTimeOnDiskIsSaturated`,
  `ForbiddenContainmentTests.aRootAboveASymlinkedTargetIsRefused`,
  `ForbiddenContainmentTests.noRootServesWhatASymlinkedSshHolds`,
  `AuditFieldBoundTests.aRenameWhoseRowWouldBeCutIsRefused`,
  `AuditFieldBoundTests.aNameWithTheSeparatorCannotMakeARenameRowAmbiguous`,
  `NestingDepthTests.aDeeplyNestedLineIsRefusedAndTheBrokerServesOn` (each fails on the code
  before its fix).
