# Security review, 2026-10-12 (after M2)

**Requested by:** the owner: review the repository with `/security-review`, fix findings in small changes, re-run the T-scripts that cover what changed, and record the findings here.
**Scope:** the whole repository after milestone M2 was accepted (build 12). The skill is diff-oriented and the tree was clean, so the discovery pass read every file under `Sources/`, `scripts/`, `tests/`, `bundle/`, `Package.swift` and the committed client table against the spec's threat model: the failure classes of is.ars.zeugwart.FAIL-001 and is.ars.zeugwart.FAIL-002 and the requirements on architecture (is.ars.zeugwart.ARCH-001), identity (is.ars.zeugwart.AUTH-002), the wire (is.ars.zeugwart.WIRE-009), paths (is.ars.zeugwart.PATH-003), the client table (is.ars.zeugwart.TABLE-001), the audit log (is.ars.zeugwart.AUDIT-001) and the language rules (is.ars.zeugwart.LANG-002).
**Method:** the skill's three steps: one discovery agent, one verification agent per candidate with the skill's false-positive rules, report only verdicts of 8/10 or above. Five candidates; two reported; three excluded but two of them fixed anyway because the fix was one line. Nothing was run against the live broker during discovery; the fixes were verified live afterwards.
**Outcome:** build 13 installed; TCC rows unchanged (upgrade cycle 9); T1, T4, T8, T6, T3b and 28 unit tests pass. The outcomes are recorded in is.ars.zeugwart.DEC-016; the owner's later decision on the audit rotation cap in is.ars.zeugwart.DEC-017.

## Reported findings

### 1. Audit history destruction through the protocol — Medium, confidence 8/10

`Sources/ZeugwartCore/Server.swift` (start row), `Sources/ZeugwartCore/Audit.swift` (rotation).

The start row copies `method`, `root` and `path`/`from` from the request before anything is validated (refused paths are logged as requested, by design). Nothing bounded those fields; a request line may be 96 MiB. `AuditLog` rotated at 64 MiB by renaming `audit.tsv` to a single `audit.tsv.1`, overwriting the previous generation. A client confined to the socket could therefore send `sys.whoami` with a 70 MiB `path` (whoami ignores params and succeeds), and two such requests pushed every earlier row out of both files, including the rows of its own earlier `fs.write` and `fs.remove`. The verifier downgraded High to Medium: rows cannot be forged this way, the flush is visible (both files hold the attacker's giant rows under its own client name), no access is gained, and accepted risk A5 of is.ars.zeugwart.FAIL-002 already concedes the log is only tamper-resistant by location. It still broke the promise that a client cannot edit the log through the protocol (is.ars.zeugwart.FAIL-002, A5), for exactly the client the promise is about.

**Fix:** every client-supplied field is bounded in `AuditRow.line` (method 64, root 255, path 4096 bytes, cut at a scalar boundary with an `…[+N bytes]` marker), so a row is under 5 KiB whatever the request. Rotation keeps every generation as `audit.tsv.<ts_ns>` and never overwrites; nothing is pruned. Destruction through the protocol is closed; the cost moved to disk growth: a hostile socket-only client at the rate cap can write on the order of 30 MiB of bounded rows per minute with no ceiling, where the old design capped the log at 128 MiB. **Owner decision (2026-10-14, is.ars.zeugwart.DEC-017):** a generation-count cap. Since build 14 the log rotates at 32 MiB and keeps the three newest rotated generations (`AuditLog.rotateAtBytes`, `AuditLog.keepGenerations`); older ones are unlinked right after each rotation and once at start, so the ceiling is 32 MiB × (3 + 1) = 128 MiB, the figure the two-slot design had. The per-field bounds and the `audit.tsv.<ts_ns>` names stay. Trade-off, stated plainly: a hostile client at the rate cap (6 000 requests a minute, two rows each, under 5 KiB a row, on the order of 30 MiB a minute) fills a generation in about a minute and pushes the oldest one out, so the whole history is gone after roughly four to five minutes of such traffic, where the unbounded design kept it. The cap buys a disk ceiling, not time; what it changes against the original finding is granularity (four files, not two) and that every bounded row of the flood stays visible under the attacker's client name while it runs. A prune that fails refuses the request like any other audit failure (`-32004`). Unit test `AuditLogTests` proves the count holds and the newest generations survive; T4 re-run on build 14.

### 2. Audit row forgery through CRLF — Low in v1, Medium for a socket-only client, confidence 9/10

`Sources/ZeugwartCore/Audit.swift`, `clean()`.

The cleaner mapped over `Character`s and replaced `"\t"`, `"\n"` and `"\r"`. In Swift `"\r\n"` is one extended grapheme cluster, equal to neither, so a CRLF in `path`, `from`, `root` or `method` passed through and wrote raw CR LF bytes into the TSV. The row is written before validation, so `fs.stat` with a path of `x.md\r\n<ts>\tagent\tfs.write\t…` left a fabricated line that `audit tail`, `awk -F'\t'` and the T2/T4 checks would read as a real row (the broker's own tail completes it). It adds rows; it cannot erase them, and the real request still produces its own rows under the real client name.

**Fix (with a defence-in-depth follow-up):** `clean` works per Unicode scalar: every control scalar (U+0000–U+001F, U+007F, U+0085, U+2028, U+2029) becomes a visible `\xNN` escape and `\` is doubled, so an attempt stays readable and cannot fake an escape. `RelativePath.components` also refuses control characters, so such a path is refused with `-32003`. Verified live on build 13: the forged request produced one 10-field row reading `x.md\xd\xa1\x9agent\x9fs.write…`, then `refused`.

## Excluded by the verifiers, two of them fixed anyway

### 3. A root above `$HOME` passes the forbidden-location check — hardening, 2/10 as a vulnerability

`Sources/ZeugwartCore/Roots.swift`. The check walks the root's ancestors, so a root under `~/.ssh` is refused, but a root ABOVE `$HOME` (the parent of `$HOME`, `/`, the data volume, or a target spelled `~/Documents/../..`) is not, and it contains every forbidden location. Reaching it needs an edit to the client table, which the spec trusts (accepted risk A2 of is.ars.zeugwart.FAIL-002), and the forbidden-location requirement (now is.ars.zeugwart.PATH-009) did not then promise this case; the "over-broad roots" defence of is.ars.zeugwart.FAIL-001 does. **Fixed:** a root whose inode is an ancestor of `$HOME`, `/System/Volumes/Data` or `/private` is refused at start ("root contains $HOME"); unit-tested on the fake home tree. The review recommended that the requirement say "nor any ancestor of `$HOME`"; is.ars.zeugwart.PATH-009 now does.

### 4. EventKit titles with newlines in the CLI's rendered text — data quality, 3/10

`EventsRender` appends titles, calendar names and list names raw (location is flattened). An invitation whose `SUMMARY` holds a line break could forge a `## day` header or the VERIFY-ONLY marker in the rendered text. The verifier excluded it: the reader is an LLM that a plain-text title can mislead just as well (the skill's exclusion 14), no boundary is crossed, and the CLI is a byte-for-byte port of the replaced calendar script, which has the same behaviour and is the fallback that a caller that reads the rendered text is compared against. **Not changed:** flattening titles would break the T6 parity that such a caller relies on. If wanted, change the script and the renderer together.

### 5. `fs.rename` audit row omits the destination — audit completeness, excluded by rule 17

The row carried `from` only; the completion row's `dev:ino` identifies the moved entry, not its new name. **Fixed:** both rows carry `from -> to`. Noted, not changed: `renameat` replaces an existing regular file at `to` without a row naming the replaced file; is.ars.zeugwart.FS-010 does not forbid the replace. A later change could refuse an existing target unless a flag says otherwise.

## Checked, no finding (from the discovery pass)

Every open is in `Paths.swift` with `O_NOFOLLOW_ANY|O_CLOEXEC`; `fstatat` with `AT_SYMLINK_NOFOLLOW`; `mkdirat`, `unlinkat`, `renameat` take single components. `Resolver` verifies kind and `st_dev` per component and walks `..` back to the root's inode; files are `fstat`ed after open with the nlink > 1 refusal; `fs.write` creates `O_CREAT|O_EXCL` with a random name in the verified parent. Peer uid from `LOCAL_PEERCRED` against `getuid()`, refused with an audited row; the client name is the socket directory, `[A-Za-z0-9_-]` only; root and verb lookup is per client; `sys.selftest` is admin-only. State dir 0700, client dirs 0700, sockets 0600 (T2). The start row is fsynced before the act; a reopen that fails is `-32004` with nothing performed (T4); a moved `audit.tsv` is detected by inode. `clients.tsv` is read `O_NOFOLLOW_ANY`, capped at 1 MiB, parse errors keep the old table, symlinked targets refused. Error messages never echo a path outside the root. Build and install scripts take only the owner's inputs; the launchd plist is sealed in the signed bundle. The mirror walks descriptor-relative, skips symlinks and other devices, and writes only through the broker's verbs.

Accepted by design (accepted risks A1, A2 and A5 of is.ars.zeugwart.FAIL-002), not findings: any process of the uid can use any client's socket, edit `clients.tsv` and send SIGHUP (not audited), or edit the log directly. The answers to those are v2 items: `LOCAL_PEERTOKEN`/`SecCode` per client (is.ars.zeugwart.AUTH-006), off-host audit forwarding.

## Tests re-run after the fixes (build 13)

| What | Result |
|---|---|
| `swift test` (28 tests: new `AuditRowTests` for CRLF, control scalars, backslash, field bounds; control characters in `RelativePathTests`; containers in `ForbiddenLocationTests`) | pass |
| gates | pass |
| T1 path escapes | pass |
| T4 audit fail-closed | pass |
| T8 caps | pass |
| T6 EventKit parity, T3b events from launchd | pass |
| TCC rows, build 12 → 13 | unchanged |
| live forgery (`fs.stat` with a CRLF payload) and a 10 KB path on `sys.whoami` | one escaped 10-field row each; the long path cut with `…[+N bytes]` |

Not re-run: T2 (needs root; the audit row format it reads is unchanged in shape: 10 tab-separated fields, `unauthorised` in field 9).
