# Zeugwart

*Data and permission broker for agents on Apple platforms.*

On macOS, a script that reads `~/Documents`, iCloud Drive, Calendar or Reminders needs a privacy (TCC) grant, and the
grant belongs to whatever macOS decides is the "responsible" process: Terminal, a version-pinned `node`, an ad-hoc
signed binary that changes with every update. Agents and launchd jobs therefore lose their grants after an upgrade,
or never get them, because a job with no UI session cannot answer a prompt.

Zeugwart is one small signed app bundle whose launchd agent holds those grants once, keyed to a stable Developer ID
identity, and serves them to local clients over a Unix socket per client:

- **Scoped file access** (`fs.list`, `stat`, `read`, `write`, `mkdir`, `remove`, `rename`) inside roots that a client
  table names per client, with a client-side `mirror` (an rsync-style quick check) on top.
- **Calendar and Reminders reads** (`events.list`, `reminders.list`, `reminders.completed`), bounded per client, and
  one write, `reminders.add`, only for a client whose `reminders` row grants `write`.
- **An audit log** written before every operation, outside every root, failing closed.

No execute verb, no TCP listener, no Full Disk Access. Paths are resolved descriptor by descriptor with
`O_NOFOLLOW_ANY`, never as strings. The grants survive rebuilds: measured over 13 upgrade cycles with no prompt and no
TCC row change (`docs/acceptance.md`).

**Status:** a personal tool, public but not announced. It runs on one Mac; there is no release, no notarized
download and no package yet. macOS 15 or later, Apple silicon measured.

## Documents

| | |
|---|---|
| `docs/spec.md` | the specification; requirement ids `is.ars.zeugwart.<AREA>-<NNN>` |
| `docs/decisions/` | decision records `is.ars.zeugwart.DEC-NNN`, never edited, only superseded |
| `docs/design/language.md` | why Swift, and the rules that make it as safe as the design needs |
| `docs/acceptance.md` | what was measured when it was built |
| `docs/reviews/` | security reviews |
| `SECURITY.md` | reporting a vulnerability; what the design relies on |

## Build

Requirements: Xcode 26 (Swift 6.2), and for an installable bundle a **Developer ID Application** certificate in your
login keychain. Ad-hoc and Apple Development signatures do not work: the grants would not survive a rebuild, and an
ad-hoc bundle is killed by launchd on the SMAppService route (`docs/acceptance.md`, M0).

```
swift build && swift test && tests/gates.sh        # no signing needed

ZEUGWART_SIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
  scripts/build-bundle.sh                          # signed, verified bundle under dist/
```

Build the bundle on the account that installs it. The launchd job inside the signed bundle names its output file in the
home folder of the account that built it, so a bundle copied to another account exits at start (`EX_CONFIG`) until that
folder exists.

Build settings (environment, read by `build-bundle.sh`, `install.sh` and the test scripts):

| Setting | Default | Meaning |
|---|---|---|
| `ZEUGWART_SIGN_IDENTITY` | none, required | keychain name of the signing identity |
| `ZEUGWART_BUNDLE_ID` | `is.ars.zeugwart` | bundle id; also names the state and log directories. TCC grants are keyed to it: an install that already holds grants under another id keeps that id |
| `ZEUGWART_APP_NAME` | `Zeugwart` | the bundle's file and display name |
| `ZEUGWART_ADMIN_CLIENT` | `agent` | the client that may call `sys.selftest`; the CLI's default client |

## Install

```
scripts/install.sh --no-register     # bundle to ~/Applications, example client table, CLI symlink
$EDITOR "$HOME/Library/Application Support/is.ars.zeugwart/clients.tsv"     # your roots
~/Applications/Zeugwart.app/Contents/MacOS/zeugwart register     # at the Mac: starts the agent
~/Applications/Zeugwart.app/Contents/MacOS/zeugwart selftest     # at the Mac: the agent opens every root
                                                                 # and asks for Calendars and Reminders
scripts/install.sh                   # later upgrades: unregister, replace, register
```

Run `register` and `selftest` in your GUI session, not over SSH: the prompts must come from the agent's own process,
because a prompt raised from Terminal records the grant on Terminal instead. If a Files & Folders prompt does not
appear, toggle the category on for the app in System Settings → Privacy & Security and run `selftest` again.

The client table (`clients.example.tsv` is the template) has one row per client × capability × target:

```
client	capability	id	target	verbs	caps
agent	fs	notes	~/Documents/notes	list,stat,read,write,mkdir,remove,rename
agent	events	calendar	-	list	days<=14
```

Edit it in place and send the agent `SIGHUP` (`launchctl kill HUP gui/$(id -u)/is.ars.zeugwart`). A root may not be
`/`, `$HOME` or an ancestor of it, anything under `~/Library` except `~/Library/Mobile Documents/<container>`, nor
`~/.ssh`, `~/.claude`, `~/.config`, the keychains or the agent's own state; roots are spelled as real paths (no symlinks).

A write root can carry `max_root_bytes=<size>` (for example `50GiB`): the broker measures the root when it opens and
refuses an `fs.write` that would take it past the number (counted in disk blocks of 4096 bytes, so a one byte file costs a
block), so that one client cannot fill the volume that also holds the audit log. Without the cap a root has no budget, and the measuring walk of a large root makes start and reload slower
(`docs/spec.md`, FS-020).

On the Mac: sockets at `~/Library/Application Support/<bundle id>/clients/<client>/sock`, the audit log and the
agent's log under `~/Library/Logs/<bundle id>/`, the CLI at `~/.local/bin/zeugwart-cli`.

## Use

```
zeugwart-cli ping                                  # exit 1 if the agent does not answer within 2 s
zeugwart-cli fs ls notes
zeugwart-cli fs put draft.md notes:inbox/draft.md
zeugwart-cli mirror ~/notes notes --delete --exclude .git
zeugwart-cli events list --days 2
zeugwart-cli reminders list --due 7 --skip-repeating
zeugwart-cli reminders add --title 'Return the parcel #12' --match '#12' --leave 52.52,13.40,200
zeugwart-cli reminders completed --since "$(date -v-1d +%Y-%m-%dT%H:%M:%S%z)"
zeugwart-cli audit tail 20
```

The intended caller pattern: try the broker, and on any non-zero exit run the path you had before, and record which
one ran. That is how the first deployment switched four jobs without a day of breakage (`docs/spec.md`, appendix A).

## Tests

`swift test` (unit tests and the grep gates) and `scripts/trace.sh` run anywhere with Xcode 26. The acceptance
scripts `tests/T*.sh` run against an installed, registered agent; they add a `test` client with a scratch root under
`/private/tmp` and restore your table afterwards. T0 and T7 read the TCC database read-only and need a Terminal with
Full Disk Access; T2 needs root and a second local user; T3a and T6 take their targets as settings (see each header).

## Licence

Apache-2.0, see `LICENSE` and `NOTICE`.
