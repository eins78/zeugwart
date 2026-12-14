# Check of three leads of deep run 6 on a throwaway machine, 2026-12-06

**Requested by:** the owner ("zw vm", ask 815; the machine was changed to a command-line VM by "zw tart go", ask 881)
**Plan:** `docs/plans/active/vm-leads-check.md`
**Scope:** the disk-full lead and the two fixed-name `/private/tmp` leads (T scripts, Swift fixtures) of the run on `main`
the commit of deep run 6. The three leads of the same run about memory, reply size and `fs.list` were not checked here
([is.ars.zeugwart.DEC-040](../decisions/is.ars.zeugwart.DEC-040-review-run-6.md)).
**Machine:** a macOS 27.2 virtual machine on Apple silicon, deleted after the run; two local users, an administrator (the
owner) and a standard user (the planter); the signed bundle of build 22 (the code of `main` of deep run 6 for these leads); the T
scripts of `main` of deep run 6 (old) and of the `mktemp` fix (new, `main` with that fix).
**Outcome:** all three leads were observed. The two `/private/tmp` leads were fixed before the run (merged); the disk-full
lead waits for the owner's decision.

## Deviations from the plan

- **Planter folders are mode 0755, not 0777.** With 0777 the owner's `rm -rf` removes the planted entries (they sit in a
  folder the owner may write to), and the attack does not work. With 0755 the owner cannot remove them, and the scripts'
  writes follow the planted links. The plan is corrected.
- **Roots and audit log on the machine's own volume, not on a 1 GB image.** The broker opens the log folder without
  following links (`O_NOFOLLOW_ANY`), so a link to the small volume is refused ("Too many levels of symbolic links"), and
  a mount point of a second volume at that place needs root. Both therefore lay on the one data volume. About 11.7 GB of it
  was taken by a filler file of the owner first (to save time); the test client's `fs.write` calls took the next 450 MB until
  one failed, and a second filler took the last blocks.
- **The state folder was made mode 700 by hand** (the agent refuses to bind its sockets at mode 755; `scripts/install.sh`
  does it on an install, the run used a copied bundle and a hand-made client table).
- **The folder the bundle's launchd plist names for the agent's output had to exist** (see "Packaging" below); the
  machine's builder created it.
- Rotation of the audit log at a full volume was not reached (see lead 1) and is not run.

## Lead 3 — Swift fixtures at predictable names: confirmed

The shell chain of `Fixture.make` before the fix (`rm -rf d && mkdir -p d && cd d && mkdir -p .ssh && chmod 000 .ssh`) ran
as the owner in a loop, while the planter, who owned a world-writable `/private/tmp/zeugwart-tests`, replaced the leaf with
a link to the owner's home folder in a loop. The owner's `~/.ssh` was at mode 000 after **round 1**. It is a race, and a
tight planter wins it at once. With the fix (`mktemp -d`) the base is mode 0700 and a fresh name per run: the planter's
`mkdir` inside it failed with "Permission denied", and a second run got a different name.

## Lead 2 — T scripts at predictable names: confirmed on the old scripts, fix holds

The planter made `zeugwart-t1`, `-t3c`, `-t8` (mode 0755) with a link at the file each script writes, pointing at a bait file
in the owner's home. Old T1, T8 and T3c wrote through all three links (the baits read `inside`, `small`, `three`); the
removal of the planted trees failed with "Permission denied", and the scripts ended FAIL. The new scripts with the same
planted trees left the baits as they were, used `mktemp` names, and ended PASS (T1, T8, T3c).

## Lead 1 — a write client fills the volume that holds the audit log: confirmed

- The client with `fs write` filled the volume until its writes failed ("No space left on device"). A second client, which
  had written nothing, then got `-32004 audit_failed: No space left on device` on `fs.list` after 28 more requests (the
  audit append needed a new block); a third client got the same. `sys.ping` still answered (it is not audited). The filling
  client's own `fs.remove` also failed with -32004.
- **Recovery** needed no restart: the owner removed a filler file by hand and the next request worked.
- **Restart at a full volume:** the agent did not come back; its log says "serve failed: cannot bind sockets: No space
  left on device" (it fails at the sockets, before the audit log is opened). After space was freed it started and served.
- **Rotation at a full volume** was not reached, because the restart failed first. Not run. From the source: rotation
  decides by the size the broker counts itself, so a log padded by hand does not rotate until a restart.
- The effect is as the finding describes: one client with write can make every client's audited request fail. Nothing was
  disclosed and nothing was changed; the broker failed closed, as AUDIT-002 intends.

## Packaging (not a lead)

The launchd plist inside the signed bundle names the agent's output file in the home folder of the account that built it. On
another account the job exits with `EX_CONFIG` until that folder exists. Also seen: `zeugwart unregister` answered
"notRegistered" over ssh while the job was loaded. Both go to the owner as questions.

## What this record does not decide

Neither fix nor risk row for the disk-full lead is written here; that is the owner's decision (a per-root byte budget, or an
accepted risk next to A10 to A12 of [FAIL-002](../spec.md#is.ars.zeugwart.FAIL-002)).
