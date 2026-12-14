# is.ars.zeugwart.DEC-041 — A byte budget per fs root

- **Status:** accepted 2026-12-06 (the owner's answers to the VM leads ballot, ask 887, question 1, option B, and to ask
  900: no default, counters, only `fs.write` refused)
- **Date:** 2026-12-06
- **Context:** The check of three leads of deep run 6 on a throwaway machine (`docs/reviews/2026-12-06-vm-leads-check.md`)
  observed that a client with `fs write` can fill the volume that also holds the audit log. A client that wrote nothing then
  got `-32004` on every audited request until the owner deleted files, and the agent did not restart while the disk was full.
  Nothing was disclosed; the broker failed closed, as AUDIT-002 intends. The only caps were per request (`max_write_bytes`)
  and per minute (`max_ops_per_min`).
- **Decision:**
  - An `fs` row may carry `max_root_bytes` (is.ars.zeugwart.FS-020). **No default**: absent means no budget, so no existing
    table changes its behaviour, and the owner chooses a number for each write root.
  - The root is measured once when it opens, at start and on every reload; after that the broker keeps counters (a write adds
    its growth, a remove or a rename over a file takes bytes off).
  - Only `fs.write` is refused at the budget, with `-32003` and a message that names it. Reading, listing, removing, renaming
    and `fs.mkdir` still work: they free space or use none.
  - A root that cannot be measured is refused like a root that does not open.
- **Alternatives considered:**
  - Accept the risk (the ballot's A): not chosen by the owner.
  - A free-space floor on writes (the ballot's C): protects the log from any filler, not only the clients, but refuses
    legitimate writes near the floor and was not chosen.
  - A default budget for write roots: not chosen. Usage counts what is already in the root, so a default would refuse every
    write on an existing large root until the owner sets a number.
  - A scan on every write: exact, but far too slow on a large root.
- **Consequences / accepted cost:**
  - Start and reload take as long as the walk of every root that has a budget; the log names the count.
  - The count is not exact: a change made outside the broker, a concurrent write to one name and the temp file of a write in
    flight are not seen until the next reload. Accepted as A13, with the fact that a budget does not protect the volume from a
    root without one, from other programs, or from budgets that add up to more than the volume holds.
  - The owner must set `max_root_bytes` on a write root for it to have any effect.
- **Evidence:** `RootBudgetTests` (seven tests; with the budget switched off three of them fail), and the VM check above for the
  effect the budget is meant to prevent.
- **Supersedes:** nothing.
