# is.ars.zeugwart.DEC-040 — Review run 6: a problem inside a folder a link leads to is bounded to the roots that hold it

- **Status:** accepted 2026-12-06 (the owner chose "zw walk bound" on 2026-12-05, ask 786, question Q2, and answered the
  ballot of the run on 2026-12-06, ask 876: this record as written, finding 3.3 as accepted risk A10, `fs.list` fixed
  with a limit, memory and reply cap as A11 and A12)
- **Date:** 2026-12-05
- **Context:** Deep run 6 of the security review (2026-12-04, on `main` after the fixes of run 5; 4 confirmed findings,
  all low) found one weakness four times. At every start and reload the broker walks the five secret locations
  and every folder a link in them leads to (PATH-015), and any problem on the way refused every root of every
  client. A folder that a link leads to may lie inside a client's own root, so the client controls what the walk meets
  there. A client with `mkdir` and `rename` could build a tree deeper than 512 levels, or a path longer than the system
  allows with a link at its end, and a client with `remove` could take a name away while the walk read the folder; each
  cost every client its file roots until the owner removed the tree or the link. It needs an owner-made link in a
  secret location that no longer resolves and points into that client's root. Nothing was disclosed; the broker
  failed closed, for everybody.
- **Decision:**
  - A problem inside a folder that a link leads to is skipped and logged and no longer fails every root
    (is.ars.zeugwart.PATH-018). That folder is closed to every root by PATH-015, so a root that holds it is
    refused anyway: the client that built the problem loses its own root and the others keep theirs.
  - A name that is gone, or no longer a folder, when the walk reaches it is skipped in every folder.
  - A problem with the owner's own material in the five locations fails every root as before.
- **Alternatives considered:**
  - Keep failing every root and accept the outage as a risk (A10); not chosen. A client could lock out every other
    client at will, and the owner would need to find the cause by hand.
  - Skip every problem, in the locations too; not chosen. The owner's material is the part the broker
    must be able to read in full; skipping it would give up the fail-closed rule where it protects the most.
  - Refuse the client's moves (`rename` of a deep tree, of a folder that holds links); not chosen. It changes what
    `fs.rename` means for every client, and each new way to make the walk fail would need its own check.
- **Not covered (finding 3.3):** a client with `rename` can move an owner folder that holds an owner symlink to a
  folder that a link leads to. The walk then follows that symlink, as PATH-015 requires, and another client's root,
  which holds the symlink's target, is refused until the owner puts the folder back. The effect needs an owner
  symlink to that other root inside the first client's root, and it refuses a root, not every root. The
  owner accepted it as risk A10; the walk keeps its protection for links below a linked folder.
- **The six leads of the run (needs_validation), as checked so far:**
  - `fs.list` reads every name before it compares the count with the limit: **measured, low.** A directory of 200000
    entries with `max_entries` 10 is refused as FS-004 says, and the broker grows by about 25 MiB resident, linear
    (about 130 bytes per entry; `LeadsProbeTests`, run with `ZEUGWART_PROBES=1`). Hundreds of MB would need several million
    files in the client's own root, each costing an inode and disk. The owner chose the fix: a limit inside
    `Paths.listDirectory` (is.ars.zeugwart.FS-019, `FsListBoundTests`), so no risk row is needed.
  - No memory budget for unfinished request lines: **source only, not measured.** `readLine` holds up to 96 MiB per
    connection and a client may hold 32 connections, so up to about 3 GiB for one client, before decode, rate limit and audit,
    bounded by the 600 s idle deadline. Accepted as A11.
  - No byte cap on the replies of `events.list`, `reminders.list` and `reminders.completed`: **source only.** A reply
    over the client's 96 MiB line limit makes those reads fail for that store content; it needs a store with that much
    content, which a fake store cannot show. Accepted as A12.
  - The disk-full lead, and the two leads about fixed names in `/private/tmp` (T scripts, Swift fixtures): the
    two fixed-name leads are fixed in the test tree (`mktemp`, not a spec change); all three are to be checked on a
    throwaway machine (`docs/plans/active/vm-leads-check.md`) and are **not yet run**.
- **Accepted risks (rows of FAIL-002):** A10 finding 3.3, A11 the memory budget, A12 the reply cap.
- **Consequences / accepted cost:** What lies below a folder that a link leads to may be seen in part. The folder
  itself stays protected and no root can hold it, so the part that is not seen cannot be changed through
  the broker; links that an incomplete walk missed protect nothing for other roots. The log names every skipped
  problem.
- **Evidence:** `WalkBoundTests.aTreeTooDeepToWalkRefusesOnlyTheRootThatHoldsIt`,
  `WalkBoundTests.aPathTooLongToExamineRefusesOnlyTheRootThatHoldsIt` (both fail on the code before this record),
  `WalkBoundTests.aFolderInsideASecretLocationThatCannotBeListedStillRefusesEveryRoot` (passes before and after).
  The race of finding 3.2 has no deterministic test; the change is that a vanished name no longer ends the walk.
- **Supersedes:** in part is.ars.zeugwart.DEC-033 and is.ars.zeugwart.DEC-035 (the rule that any problem in
  the walk fails every root).
