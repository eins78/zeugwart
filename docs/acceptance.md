# Acceptance record

What was measured when Zeugwart was built, milestone by milestone, on the one Mac it was built for. The values are
evidence and are kept as measured; names of that machine, its accounts and its callers are left out. The tests are
described in `docs/spec.md` ("Test plan"); the scripts are under `tests/`. Builds were numbered by `CFBundleVersion`,
1 to 17. The product was renamed after these measurements; the measured bundles carried the earlier name and bundle
id, and nothing below depends on either.

Toolchain throughout: macOS 15.8.1 (24H32), Xcode 26.3 (17C529), Swift 6.2.4 (`swiftlang-6.2.4.1.4`, target
`arm64-apple-macosx15.0`), SwiftPM tools version 6.2. One Developer ID Application identity; hardened runtime on; no
notarisation (the bundle was built locally and never quarantined).

## Summary

| Test | Result | Build |
|---|---|---|
| T0 identity stability | pass | 1 → 2 |
| T1 path escapes | pass | 7, re-run 13 |
| T2 peer uid | pass (on the audit evidence) | 11 |
| T3 callers from launchd | pass (operator's callers; T3a, T3b, T3c are the shipped parts) | 17 |
| T4 audit fail-closed | pass | 7, re-run 13 and 14 |
| T5 fallback | pass (operator's callers) | 17 |
| T6 EventKit parity | pass | 11, re-run 13 |
| T7 upgrade | pass, 13 upgrade cycles with no TCC row change | 3 → 17 |
| T8 caps | pass | 7, re-run 13 |
| unit tests and gates | pass (17 at M1, 26 at M2, 28 after the review, 30 at M3) | each build |

## M0 — T0, identity stability (2026-10-12)

The throwaway agent did nothing but list `~/Documents` and an app container in iCloud Drive once a minute, from its
own launchd process, so that the two Files & Folders grants would be attributed to the bundle and not to Terminal.

| Step | Observed |
|---|---|
| Registration dry run (`--probe`, the job runs `version`) | `SMAppService` status `enabled`, launchd ran the binary from the bundle, log written, then unregistered |
| Build 1 (Developer ID) registered, owner at the Mac | two prompts named after the app (Documents Folder, iCloud Drive), both allowed; the agent's first listing blocked for six seconds while the dialog was up, then all three targets listed |
| TCC rows after build 1 | exactly two new rows, keyed by bundle id, allowed; the stored requirement decodes to the Developer ID designated requirement with the team id. No row keyed to a path, no change to any Terminal row |
| Ad-hoc counter-case registered | killed by launchd at spawn: `SIGKILL (Code Signature Invalid)`, "Launch Constraint Violation", empty team id. No prompt, no row. An ad-hoc bundle cannot run on the SMAppService route at all |
| Build 2 (Developer ID, new `CFBundleVersion`): unregister, replace, register | no prompt; all three targets listed in the second the agent started; the row comparison shows no change (same requirement blob, same timestamps) |

So the grants are keyed to the bundle's Developer ID requirement and survive a rebuild: the property everything else
depends on.

## M1 — `fs`, `sys`, client table, audit, CLI (2026-10-12)

| Test | Result |
|---|---|
| unit tests and gates (17 tests) | pass |
| T1 path escapes | pass: symlink, trailing slash, `..`, absolute, upper-case spelling of a symlink, hardlink, FIFO, a mount inside the root, writes through an escape, all `-32003`; the NFD spelling of an existing name resolves (no normalisation in the broker) |
| T2 peer uid | pass on the audit evidence (the root probe's `unauthorised` row; the script's own output was not captured). As a second local user, connect(2) fails with EACCES in the kernel before the broker is reached; as root, connect succeeds and the broker answers `-32001` and writes the `unauthorised` row |
| T4 audit fail-closed | pass. Measured on APFS: the user-immutable flag does not stop a write to an already open descriptor, and neither does an unwritable directory; so the broker checks before every row that its descriptor is still the file named `audit.tsv` and reopens otherwise, and T4 moves the file away and makes the directory unwritable |
| T8 caps | pass: 17 MiB read, 11 000-entry listing, `max_entries` above the cap, ops per minute; `sys.ping` still answers |
| T3a mirror from launchd | pass: a launchd job with no Terminal ancestor mirrored a 28-file notes tree into an iCloud app container with `--delete`; `rsync --dry-run --checksum` afterwards found no difference |
| T7 data | builds 3 to 7: TCC rows unchanged across every install |

## M2 — `events` (2026-10-12)

| Test | Result |
|---|---|
| unit tests and gates (26 tests) | pass |
| T6 EventKit parity | pass: `events list` for 1 and 7 days and with `--render-days`, `reminders list` with `--due 0 --skip-repeating`, `--due 14` and unbounded, each identical to the replaced scripts' output (reminders compared as sorted lines, because the script prints its list blocks in completion order) |
| T3b events from launchd | pass: a launchd job with no Terminal ancestor ran both commands, exit 0 |
| T7 data | builds 8 to 11: no prompt, rows unchanged; the Reminders row also survived the re-sign that added the Calendars entitlement |

Finding: with the hardened runtime, a Calendars request returned `granted=false` with no error in 60 ms and tccd was
never asked, until the bundle claimed `com.apple.security.personal-information.calendars` (build 10). Reminders and
Files & Folders are not gated that way.

## Security review (2026-10-12, build 13)

See `docs/reviews/2026-10-12-security-review.md`. After the fixes: 28 unit tests, gates, T1, T4, T8, T6 and T3b pass;
TCC rows unchanged from build 12 to 13.

## M3 — callers switched, trial (2026-10-14)

| Test | Result |
|---|---|
| T3 callers from launchd | pass: parent pid 1, the four caller jobs exit 0, every job reports the broker path, the notes mirror has 0 differences, both archive trees 0 stale differences (files the live sources changed after the run start are reported and excluded) |
| T5 fallback | pass: broker stopped with SIGSTOP, `sys.ping` fails on its 2 s bound, every caller ran its previous path and reported the fallback; the broker answers again after SIGCONT |
| T7 upgrade to build 17 | pass: no prompt, no row change, `selftest` reports every grant present, T3 green again |
| T3c mirror on a scratch root | pass: quick check without a read, mtime and mode round trip to the nanosecond, oversize skipped, `--checksum` reads, `--delete` deepest first |
| T4 on build 14 (audit rotation cap) | pass |
| unit tests and gates (30 tests) | pass |

Measured while switching the archive caller: the first real run over two archive roots (about 23 000 files, 4.6 GB)
showed that comparing content would read every byte back through the socket daily, where rsync's quick check takes
6 s; the mirror now treats equal size, mtime and permission bits as unchanged (archive runs take 3 to 8 s; the mtime
round trip on the iCloud volume holds to the nanosecond). The same run found files created `0644` where the source
had `0600`, which is why `fs.write` takes `mode`. One 280 MB file exceeded the 64 MiB frame and is skipped and counted
(`skipped_oversize`); the operator excluded its directory. The archive's largest directory had 9 237 entries, so the
archive rows carry `max_entries=100000`.

Across the 13 upgrade cycles from build 3 to build 17 the four TCC rows (Documents, iCloud Drive, Calendars,
Reminders) did not change.

## Not measured

- The 10 s cap on dataless iCloud files is not implemented (`fs.read` retries `EINTR` three times, then answers
  `-32006`).
- The acceptance scripts were last run against the pre-rename build 17. The public tree's rename and settings have
  been checked by build, unit tests (34) and gates only; the first install of a `Zeugwart.app` is a new T0.
