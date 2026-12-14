# Decision records

A decision record states one decision about Zeugwart: what was decided, why, what else was on the
table, and what it costs. The records are the project's memory of choices that the code alone does
not explain.

## Rules

- **Identifier.** Every record has the id `is.ars.zeugwart.DEC-NNN`, numbered from 001 in the order
  the decisions were taken. The file is `is.ars.zeugwart.DEC-NNN-<slug>.md`. Code comments, tests and
  other documents cite the id, never the file name.
- **Never edited.** Once a record is accepted, its text does not change. Typos may be fixed; meaning
  may not.
- **Superseded, not rewritten.** A decision that changes gets a new record. The new record names the
  old one under *Supersedes*, and the old record's status line is the only line that is updated, to
  "superseded by is.ars.zeugwart.DEC-NNN". A record can be superseded in part; its status line then
  says which part.
- **The owner decides.** Records paraphrase the owner's reasoning; they do not quote it. "The owner"
  is the maintainer of this repository.
- **Dates are days.** A record carries the day of the decision, never a clock time.

## Fields

Every record has these fields, in this order:

| Field | Content |
|---|---|
| Status | `accepted`, or `superseded by is.ars.zeugwart.DEC-NNN` (in full or in part) |
| Date | the day the decision was taken, `YYYY-MM-DD` |
| Context | the situation and the forces that made a decision necessary |
| Decision | what was decided, stated so it can be checked against the code |
| Alternatives considered | the options that were put to the owner and not chosen |
| Consequences / accepted cost | what follows, including what is knowingly given up |
| Evidence | test ids and measured values that support or verify the decision |
| Supersedes | the record (or the earlier design text) this one replaces, or "none" |

The tests named under *Evidence* are the acceptance scripts `tests/T*.sh` and the unit test suites
under `tests/ZeugwartTests/`. The design note on the implementation language is
[`../design/language.md`](../design/language.md).

## Index

| Id | Title | Status | Date |
|---|---|---|---|
| [is.ars.zeugwart.DEC-001](is.ars.zeugwart.DEC-001-single-owner-proof-of-concept.md) | Build v1 as a single-owner proof of concept, with the existing paths as fallback | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-002](is.ars.zeugwart.DEC-002-developer-id-signing.md) | Sign with Developer ID | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-003](is.ars.zeugwart.DEC-003-swift.md) | Swift, under five conditions | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-004](is.ars.zeugwart.DEC-004-two-audit-rows-per-request.md) | Two audit rows per request | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-005](is.ars.zeugwart.DEC-005-ping-unaudited.md) | `sys.ping` is neither audited nor rate-limited | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-006](is.ars.zeugwart.DEC-006-mutexes-not-actors.md) | Shared state behind Mutexes, not actors | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-007](is.ars.zeugwart.DEC-007-dataless-cap-deferred.md) | The time cap on dataless iCloud files is deferred | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-008](is.ars.zeugwart.DEC-008-mirror-size-then-content.md) | The mirror compares size, then content | superseded by is.ars.zeugwart.DEC-018 | 2026-10-12 |
| [is.ars.zeugwart.DEC-009](is.ars.zeugwart.DEC-009-one-bundle-non-fda.md) | One bundle for every capability that does not need Full Disk Access | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-010](is.ars.zeugwart.DEC-010-no-full-disk-access-in-v1.md) | No Full Disk Access in v1 | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-011](is.ars.zeugwart.DEC-011-calendar-reminders-in-v1.md) | Calendar and Reminders in v1 | accepted; superseded in part by is.ars.zeugwart.DEC-037 | 2026-10-12 |
| [is.ars.zeugwart.DEC-012](is.ars.zeugwart.DEC-012-trial-exit-seven-days.md) | The trial ends after 7 consecutive green days | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-013](is.ars.zeugwart.DEC-013-mount-proof-of-concept-parked.md) | A mount proof of concept is parked | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-014](is.ars.zeugwart.DEC-014-calendar-entitlement.md) | Claim the Calendars entitlement under the hardened runtime | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-015](is.ars.zeugwart.DEC-015-only-selftest-requests-access.md) | Only `sys.selftest` requests Calendar and Reminders access | accepted | 2026-10-12 |
| [is.ars.zeugwart.DEC-016](is.ars.zeugwart.DEC-016-security-review-outcomes.md) | Outcomes of the security review of 2026-10-12 | accepted; pruning clause superseded by is.ars.zeugwart.DEC-017 | 2026-10-12 |
| [is.ars.zeugwart.DEC-017](is.ars.zeugwart.DEC-017-audit-rotation-cap.md) | Audit rotation keeps a fixed number of generations | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-018](is.ars.zeugwart.DEC-018-mirror-quick-check-with-mode.md) | The mirror uses a quick check on size, mtime and mode | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-019](is.ars.zeugwart.DEC-019-public-unmarketed-personal-tool.md) | A personal tool, public but unmarketed | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-020](is.ars.zeugwart.DEC-020-owner-is-the-maintainer.md) | The maintainer owns the project personally | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-021](is.ars.zeugwart.DEC-021-private-history-never-published.md) | The private repository's history is never published | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-022](is.ars.zeugwart.DEC-022-product-shape-reopens-three-part.md) | The product shape is re-opened at a three-part checkpoint | superseded by is.ars.zeugwart.DEC-027 | 2026-10-14 |
| [is.ars.zeugwart.DEC-023](is.ars.zeugwart.DEC-023-oversize-files-skipped.md) | Files above the frame are skipped; chunked transfer is backlog | accepted | 2026-10-14 |
| [is.ars.zeugwart.DEC-024](is.ars.zeugwart.DEC-024-licence-apache-2.md) | Licence Apache-2.0 | accepted | 2026-10-17 |
| [is.ars.zeugwart.DEC-025](is.ars.zeugwart.DEC-025-distribution.md) | Distribution by notarized direct download and a personal tap | accepted | 2026-10-17 |
| [is.ars.zeugwart.DEC-026](is.ars.zeugwart.DEC-026-security-floor.md) | Security floor before the first announced release | accepted | 2026-10-17 |
| [is.ars.zeugwart.DEC-027](is.ars.zeugwart.DEC-027-product-shape-reopens-two-part.md) | The product shape is re-opened at a two-part checkpoint | accepted | 2026-10-17 |
| [is.ars.zeugwart.DEC-028](is.ars.zeugwart.DEC-028-name-and-bundle-id.md) | Name Zeugwart, bundle id and id prefix `is.ars.zeugwart` | accepted | 2026-10-17 |
| [is.ars.zeugwart.DEC-029](is.ars.zeugwart.DEC-029-review-fixes-fail-closed.md) | Review fixes: caps and checks fail closed | accepted | 2026-10-19 |
| [is.ars.zeugwart.DEC-030](is.ars.zeugwart.DEC-030-review-round-2.md) | Review round 2: times saturate, roots never contain a forbidden location, rename rows stay whole, nesting is bounded | accepted; superseded in part by is.ars.zeugwart.DEC-031 and is.ars.zeugwart.DEC-033 | 2026-10-20 |
| [is.ars.zeugwart.DEC-031](is.ars.zeugwart.DEC-031-review-round-3.md) | Review round 3: client names fold, dangling secrets links fail closed, connections end on time | accepted; superseded in part by is.ars.zeugwart.DEC-032 | 2026-10-20 |
| [is.ars.zeugwart.DEC-032](is.ars.zeugwart.DEC-032-review-round-4.md) | Review round 4: client names are ASCII, one client per directory, `if_absent` is exclusive | accepted | 2026-10-20 |
| [is.ars.zeugwart.DEC-033](is.ars.zeugwart.DEC-033-links-inside-forbidden-locations.md) | What a link inside a forbidden location leads to is protected | accepted; superseded in part by is.ars.zeugwart.DEC-035 and is.ars.zeugwart.DEC-038 | 2026-10-31 |
| [is.ars.zeugwart.DEC-034](is.ars.zeugwart.DEC-034-hardening-before-public.md) | Hardening before public: private directories, checked socket mode, peers closed at accept, bounded read offset | accepted | 2026-10-31 |
| [is.ars.zeugwart.DEC-035](is.ars.zeugwart.DEC-035-review-run-4.md) | Review run 4: every folder on a link chain is closed, a request line carries at most 4096 values | accepted | 2026-11-01 |
| [is.ars.zeugwart.DEC-036](is.ars.zeugwart.DEC-036-library-links-not-walked.md) | Links inside `~/Library` are not walked; the gap is accepted | accepted | 2026-11-13 |
| [is.ars.zeugwart.DEC-037](is.ars.zeugwart.DEC-037-reminders-write.md) | Reminders: one write method, behind its own verb | accepted; superseded in part by is.ars.zeugwart.DEC-038 | 2026-11-06 |
| [is.ars.zeugwart.DEC-038](is.ars.zeugwart.DEC-038-review-run-5.md) | Review run 5: a link through a file leads nowhere, a character has at most 32 scalars | accepted | 2026-11-15 |
| [is.ars.zeugwart.DEC-039](is.ars.zeugwart.DEC-039-match-unbounded.md) | `reminders.add` with `match` is not bounded by `due_days`; the gap is accepted | accepted | 2026-11-15 |
| [is.ars.zeugwart.DEC-043](is.ars.zeugwart.DEC-043-council-round-8.md) | Council review of main after PR 19, round 8: five fixes, PATH-005 and WIRE-022 worded as the code works, five findings accepted | accepted | 2026-12-06 |
| [is.ars.zeugwart.DEC-042](is.ars.zeugwart.DEC-042-review-run-7.md) | Review run 7, round 7: the budget counts disk blocks, A10 and A11 reworded, A14 accepted, test homes under a private directory | accepted | 2026-12-06 |
| [is.ars.zeugwart.DEC-041](is.ars.zeugwart.DEC-041-root-byte-budget.md) | A byte budget per fs root (`max_root_bytes`): no default, measured at open, counters, only `fs.write` refused | accepted | 2026-12-06 |
| [is.ars.zeugwart.DEC-040](is.ars.zeugwart.DEC-040-review-run-6.md) | Review run 6: a problem inside a folder a link leads to is bounded to the roots that hold it | accepted | 2026-12-06 |
