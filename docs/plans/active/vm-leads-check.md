# Plan: check three leads of deep run 6 on a throwaway macOS machine

Leads: the disk-full lead (a client with fs write fills the volume that holds the audit log), and the two
fixed-name `/private/tmp` fixture leads (T scripts, Swift fixtures). The owner chose "zw vm" (ask 815): the check runs
in a disposable macOS virtual machine that is deleted afterwards. Nothing here runs on the owner's own Mac.

Result of each lead: **confirmed** (the effect was observed), **not reproduced** (the steps ran and the effect did not
appear), or **not run** (with the reason). The result goes into a record under `docs/decisions/` only on the owner's word.

## What the machine needs

- macOS 26 or later, guest on Apple silicon, two local users: `<owner-user>` (administrator, logged in to the graphical
  session once, so that `gui/<uid>` exists for launchd) and `<planter-user>` (standard user, the "other local uid").
- Remote Login on, a key for each user, so that the run can use ssh and scp as either user. No shared folder.
- No compiler or Command Line Tools: the run uses only the bundle, the shell and `hdiutil`.
- A snapshot or clone of the clean machine, to go back to between leads.

## What goes in (scp as `<owner-user>`, into `~/zw-check/`)

| Item | Source | Why |
|---|---|---|
| `Zeugwart.app` of the build under test | the signed bundle of the installed build (same code as `main` of deep run 6; the leads are in code that did not change since) | the agent to register |
| `old-tests/` | `git archive <deep run 6 commit> tests` (the T scripts as on `main`) | shows the lead on the old scripts |
| `new-tests/` | `git archive bug/tmp-fixtures tests` (mktemp versions) | shows the fix |

Install as `<owner-user>`, in the graphical session of the machine (not over ssh):

```sh
mkdir -p ~/Applications && cp -R ~/zw-check/Zeugwart.app ~/Applications/
cp <the clients.example.tsv of the repository> "$HOME/Library/Application Support/<bundle id>/clients.tsv"
~/Applications/Zeugwart.app/Contents/MacOS/zeugwart register
```

Bundle id and admin client are those the bundle was built with. Export them for every command below:
`export ZEUGWART_BUNDLE_ID=<bundle id> ZEUGWART_ADMIN_CLIENT=<admin client> CLI=$HOME/Applications/Zeugwart.app/Contents/MacOS/zeugwart-cli`. Expected: `launchctl print gui/$(id -u)/$ZEUGWART_BUNDLE_ID`
shows `state = running`, and `$CLI --client $ZEUGWART_ADMIN_CLIENT ping` answers. If it does not, stop: the machine is
not ready, and nothing below means anything.

## Lead 1: disk full (finding "a client with fs write can fill the volume that holds the audit log")

### Set up

Two clients: `test` (fs, write) and `other` (fs, list and stat only), and a 1 GB volume that holds the test root **and**
the audit log, as on a standard install (roots and log on one volume).

```sh
hdiutil create -size 1g -fs APFS -volname zwfull ~/zw-check/zwfull.dmg
hdiutil attach ~/zw-check/zwfull.dmg                       # mounts at /Volumes/zwfull
mkdir /Volumes/zwfull/root /Volumes/zwfull/logs ~/zw-check/other-root
cp "$HOME/Library/Application Support/$ZEUGWART_BUNDLE_ID/clients.tsv" ~/zw-check/clients.tsv.orig
printf 'test\tfs\ttest\t/Volumes/zwfull/root\tlist,stat,read,write,mkdir,remove,rename\t\n' >> "$HOME/Library/Application Support/$ZEUGWART_BUNDLE_ID/clients.tsv"
printf 'other\tfs\tother\t%s\tlist,stat\t\n' "$HOME/zw-check/other-root" >> "$HOME/Library/Application Support/$ZEUGWART_BUNDLE_ID/clients.tsv"
launchctl kill HUP gui/$(id -u)/$ZEUGWART_BUNDLE_ID; sleep 8
```

Then put the audit log on the small volume: stop the agent, move the log directory, link it, start the agent.

```sh
launchctl bootout gui/$(id -u)/$ZEUGWART_BUNDLE_ID 2>/dev/null; sleep 2
mv ~/Library/Logs/$ZEUGWART_BUNDLE_ID/* /Volumes/zwfull/logs/ ; rmdir ~/Library/Logs/$ZEUGWART_BUNDLE_ID
ln -s /Volumes/zwfull/logs ~/Library/Logs/$ZEUGWART_BUNDLE_ID
~/Applications/Zeugwart.app/Contents/MacOS/zeugwart register
```

Expected: the agent runs, `other` answers `fs ls other:` and writes audit rows into `/Volumes/zwfull/logs/audit.tsv`.
If the agent does not start with a linked log directory (the broker may refuse a link there), that is itself an
observation: write it down and use the fallback at the end of this lead.

### Steps and expected output

1. Baseline: `$CLI --client other fs ls other:` exits 0. `$CLI --client test fs ls test:` exits 0.
2. Fill with the `test` client, 384 KiB per call (the command line limit is about 1 MiB), until a call fails:

   ```sh
   head -c 393216 /dev/zero | base64 | tr -d '\n' > ~/zw-check/chunk.b64
   i=0; while "$CLI" --client test raw fs.write "{\"root\":\"test\",\"path\":\"f$i\",\"data_b64\":\"$(cat ~/zw-check/chunk.b64)\"}" >/dev/null 2>~/zw-check/fill.err; do i=$((i+1)); done
   echo "stopped after $i writes"; cat ~/zw-check/fill.err; df -h /Volumes/zwfull
   ```

   Expected: about 2000 writes, then an error from the `test` client (no space left, or -32004 once the audit row fails),
   and `df` shows the volume full.
3. The decisive check, as the other client, which never wrote anything:

   ```sh
   $CLI --client other fs ls other:; echo "rc=$?"
   $CLI --client other ping; echo "rc=$?"
   ```

   - **Confirmed:** `fs ls other:` fails with `broker error -32004` (audit failed) while the volume is full. `ping` still
     answers (the broker does not audit `sys.ping`).
   - **Not reproduced:** `fs ls other:` succeeds. Then say how the audit log was handled (rows were written, or the
     volume had room left because the filler stopped on its own limit).
4. Recovery: `$CLI --client test fs remove test:f0` is expected to fail with -32004 as well (the removal needs an audit
   row too); the owner has to delete files by hand: `rm /Volumes/zwfull/root/f*`; then `fs ls other:` works again without a
   restart. Record each outcome.
5. Rotation and restart: refill, and while the volume is full make the log reach 32 MiB (`sys.ping` is not audited, so
   send `fs ls` requests from `other` in a loop, after step 4 left a few MB free, until a file `audit.tsv.<timestamp>` appears).
   Then `launchctl kickstart -k gui/$(id -u)/$ZEUGWART_BUNDLE_ID` and `tail` the agent's log. **Confirmed (restart half):** the agent
   does not come back while the volume is full and starts after space is freed.

Fallback if the linked log directory is refused: leave the log where it is and fill the machine's own volume instead
(`test` root on the Data volume, the same loop, more calls; the machine is disposable). Steps 3 to 5 are the same.

## Lead 2: the T scripts under fixed `/private/tmp` names

### Set up (as `<planter-user>`, before the owner runs anything)

The planter plants what the finding describes: directories of its own at the fixed names, with a symlink at the file the
script writes. `/private/tmp` is sticky, so the owner cannot remove the planter's top folder; the folders inside must be mode
0755 (not 0777), or the owner could delete the planted entries and the attack would not work (corrected after the run, see
`docs/reviews/2026-12-06-vm-leads-check.md`).

```sh
OWNER_HOME=$(eval echo ~<owner-user>)
for t in t1 t4 t8 t3c; do mkdir -p -m 0755 /private/tmp/zeugwart-$t; done
mkdir -p -m 0755 /private/tmp/zeugwart-t1/root/sub /private/tmp/zeugwart-t8/root /private/tmp/zeugwart-t3c/src
ln -s $OWNER_HOME/bait-t1  /private/tmp/zeugwart-t1/root/sub/file.md
ln -s $OWNER_HOME/bait-t8  /private/tmp/zeugwart-t8/root/f
ln -s $OWNER_HOME/bait-t3c /private/tmp/zeugwart-t3c/src/a.txt
```

As `<owner-user>`: `for f in bait-t1 bait-t8 bait-t3c; do echo ORIGINAL > ~/$f; done`.

### Steps and expected output

1. Old scripts, one at a time, ten seconds apart (the test client's rate window; T8 after 75 s):
   `cd ~/zw-check/old-tests && ./T1-path-escapes.sh; sleep 10; ./T8-caps.sh; sleep 75; ./T3c-mirror-quickcheck.sh`
   (T4 needs no symlink; it only shows the directory is reused.)
   Then `head -1 ~/bait-t1 ~/bait-t8 ~/bait-t3c`.
   - **Confirmed:** a bait file no longer reads `ORIGINAL` (it holds `inside`, `small` or `one`/`three`), although the
     owner never named it; and `rm -rf`/`trash` of the planted tree failed (`ls -ld /private/tmp/zeugwart-t1` still shows the
     planter as owner).
   - **Not reproduced:** all three still read `ORIGINAL`. Say which script stopped early and why.
2. Reset the baits, then the new scripts with the same planted trees still in place:
   `cd ~/zw-check/new-tests && ./T1-path-escapes.sh; sleep 10; ./T8-caps.sh; sleep 75; ./T3c-mirror-quickcheck.sh`.
   **Fix holds:** all three baits read `ORIGINAL`, the scripts use `/private/tmp/zeugwart-t1.XXXXXX` style names (`ls /private/tmp`),
   the planted trees are untouched.
   The scripts may print `PASS` or `FAIL` for their own checks; that is not the question here. Record it.

## Lead 3: the Swift fixtures (`Fixture.make`)

No compiler is installed on the machine, so the two halves are checked as shell and as file modes, not by `swift test`.

1. Old chain, raced (as in variant A of the finding): the owner runs the shell chain that `Fixture.make` runs
   (`rm -rf d && mkdir -p d && cd d && chmod 000 .ssh`, with `d=/private/tmp/zeugwart-tests/x-1234` and a decoy `~/.ssh`)
   in a loop, while the planter, who created `/private/tmp/zeugwart-tests` with mode 0777, swaps `x-1234` for a symlink to
   the owner's home folder in a loop. **Confirmed:** after some thousand rounds `~/.ssh` of the owner has mode 000 (`stat -f %Lp ~/.ssh`).
   Report the number of rounds. If it does not hit within 20000 rounds, the result is **not reproduced** (a race, so it is no
   proof of absence).
2. New base: as the owner `mktemp -d /private/tmp/zeugwart-tests.XXXXXX`; as the planter `mkdir <that>/x`.
   **Fix holds:** `Permission denied` (mode 0700, owner only), and the name differs on every run.

## After the run

- Collect `fill.err`, the outputs of steps, `ls -ld` lines and `df` lines into one text file per lead and copy it out
  with scp. No logs or paths of the owner's real Mac go in.
- The machine is deleted. Nothing from it is installed anywhere else.

## What is needed from the machine's builder

1. The machine as described above, ssh as both users, and the bundle's bundle id and admin client name.
2. A graphical login of `<owner-user>` for the `register` step (and again after a reboot, if one is needed).
3. Which build of the bundle is copied in, so that the record names it.
