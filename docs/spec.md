# Zeugwart — specification

Zeugwart is a data and permission broker for agents on Apple platforms. One signed, GUI-less app
bundle runs a launchd agent that holds the macOS privacy (TCC) grants once and serves scoped file
access and Calendar and Reminders reads to local agent clients over one Unix socket per client.
The clients never need grants of their own, so nothing re-prompts when a client's binary is
updated, rebuilt or replaced.

This document specifies version 1 as built. Where the original design and the code differ, it
states what the code does and marks the parts that are not built as **(not implemented)**.

## How to read this document

- Every normative statement carries a requirement id of the form `is.ars.zeugwart.<AREA>-<NNN>`,
  for example `is.ars.zeugwart.PATH-003`. The id is written in bold at the start of its paragraph
  and preceded by an HTML anchor, so `spec.md#is.ars.zeugwart.PATH-003` links to it. Ids are never
  reused: a dropped requirement keeps its id, marked as withdrawn.
- The key words MUST, MUST NOT, REQUIRED, SHALL, SHALL NOT, SHOULD, SHOULD NOT, RECOMMENDED, MAY
  and OPTIONAL are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only
  when, they appear in all capitals.
- A requirement marked **(not implemented)** describes intended behaviour the code at this
  version does not have. Everything else describes behaviour the code has.
- Section numbers are for navigation only. Cite the requirement id, never a section number.
- Text without an id is explanation: reasons, measurements and examples.
- Decision records live in [`docs/decisions/`](decisions/), one file per decision, named
  `is.ars.zeugwart.DEC-NNN-<slug>.md`. A record is never edited; a later record supersedes it.
- The language and toolchain rationale lives in [`docs/design/language.md`](design/language.md);
  references of the form "language note §6.x" point there.

Names used throughout: the bundle `Zeugwart.app`, the bundle identifier `is.ars.zeugwart` (written
`<bundle id>` where the build-time override applies), the agent executable `zeugwart`, the client
CLI `zeugwart-cli`, the state directory `~/Library/Application Support/<bundle id>/` and the log
directory `~/Library/Logs/<bundle id>/`.

---

## 1. Scope

Version 1 covers the two failure classes that motivated it (Appendix A): file access to
`~/Documents` and iCloud Drive from launchd jobs with no UI session, and Calendar and Reminders
reads from contexts where a TCC prompt cannot surface.

<a id="is.ars.zeugwart.SCOPE-001"></a>**is.ars.zeugwart.SCOPE-001** Zeugwart MUST be one signed app
bundle whose launchd agent is the only process that holds the TCC grants it uses; clients reach
those grants only through the agent's sockets.

<a id="is.ars.zeugwart.SCOPE-002"></a>**is.ars.zeugwart.SCOPE-002** Version 1 MUST provide exactly
two capabilities: `fs` (scoped file access under enumerated roots) and `events` (Calendar and
Reminders reads, and adding a reminder where the client's row grants `write`;
[EVT-005](#is.ars.zeugwart.EVT-005)), plus the `sys` methods.

<a id="is.ars.zeugwart.SCOPE-003"></a>**is.ars.zeugwart.SCOPE-003** Zeugwart MUST NOT offer an
execute verb, a shell, archive extraction, symlink creation, a chmod verb or recursive removal.
(`fs.write` may set the permission bits of the file it creates; see
[FS-007](#is.ars.zeugwart.FS-007).)

<a id="is.ars.zeugwart.SCOPE-004"></a>**is.ars.zeugwart.SCOPE-004** Zeugwart MUST NOT open a TCP
or any other network listener.

<a id="is.ars.zeugwart.SCOPE-005"></a>**is.ars.zeugwart.SCOPE-005** Version 1 MUST NOT hold Full
Disk Access, and MUST NOT access Mail, Messages, Photos or the TCC database.

What version 1 is not:

- It is not a remedy for prompts raised by an agent's own built-in file tools (Read, Edit, a
  shell) on protected paths. Those tools take paths and know nothing of a socket; see
  [LATER-005](#is.ars.zeugwart.LATER-005).
- It does not check the code signature of a client yet; see
  [AUTH-006](#is.ars.zeugwart.AUTH-006) and accepted risk A1.

---

## 2. Architecture

```
caller (an agent's script, a launchd job, a subagent)
   │  zeugwart-cli  ──── JSON-RPC 2.0, newline-delimited ────┐
   ▼                                                         ▼
~/Library/Application Support/<bundle id>/clients/<client>/sock   (directory 0700, socket 0600)
                                                             │
                                  Zeugwart.app/Contents/MacOS/zeugwart serve  (launchd agent)
                                                             │
   ┌──────────────┬───────────────────┬──────────────────────┼─────────────────┐
identity      authorisation      capability: fs          capability: events   audit
(peer uid,    (client table:     (root descriptors       (EventKit, read     (append-only,
 socket name)  roots × verbs      opened at start;        only, bounded)      fail-closed,
               × caps)            openat + O_NOFOLLOW_ANY;                     outside roots)
                                  fstat)
```

<a id="is.ars.zeugwart.ARCH-001"></a>**is.ars.zeugwart.ARCH-001** Every request MUST cross four
layers in this order: identity (who is asking), authorisation (what that client may do, from the
client table), the capability that performs the act with the broker's grants, and audit, whose
start row is written before the act.

<a id="is.ars.zeugwart.ARCH-002"></a>**is.ars.zeugwart.ARCH-002** A new identity source MUST be
confined to the identity layer; a new capability MUST be a module with its own method prefix and
its own rows in the client table, so that more clients, identity checks and capabilities are
additions and not rewrites.

<a id="is.ars.zeugwart.ARCH-003"></a>**is.ars.zeugwart.ARCH-003** Each accepted connection MUST be
served by its own thread, which performs that connection's system calls; shared state (client
table, rate limiter, audit log) MUST be guarded so that a reload or a parallel connection never
observes a partial update.

<a id="is.ars.zeugwart.ARCH-004"></a>**is.ars.zeugwart.ARCH-004** A client's capabilities MUST be
determined by its rows alone: a capability for which a client has no row is refused for that
client even though the process implements it.

---

## 3. Security claim

Identity in version 1 is the owner of the socket. Any process running as the broker's user can
connect to any client's socket and act as that client. That is the same set of processes that
inherit a terminal application's grants when launched from it, and a strict subset of what a
shell with Full Disk Access covers, so version 1 is not weaker than granting a terminal.

What makes it stronger than a terminal grant, already in version 1: a client reaches only the
roots in its own rows, never `$HOME` as a whole; only the verbs listed there; nothing can be
executed through it; every operation is logged by the broker in a place the client cannot reach
through the protocol; and path escapes are decided on open file descriptors, not on strings.

<a id="is.ars.zeugwart.AUTH-001"></a>**is.ars.zeugwart.AUTH-001** The client identity MUST be the
socket the peer connected to: a connection to `clients/<client>/sock` is the client `<client>`.
The broker MUST NOT take the client name from the request.

<a id="is.ars.zeugwart.AUTH-002"></a>**is.ars.zeugwart.AUTH-002** The broker MUST read the peer's
uid from the kernel (`LOCAL_PEERCRED`) and refuse a peer whose uid differs from the broker's own,
or whose credential cannot be read, with `-32001 unauthorised`, on the first valid request of
the connection. The refusal MUST write one audit row with result `unauthorised`, and the broker
MUST close the connection after replying. [AUTH-009](#is.ars.zeugwart.AUTH-009) moves the check to
the accept; this one stays as a second line.

<a id="is.ars.zeugwart.AUTH-003"></a>**is.ars.zeugwart.AUTH-003** The state directory and every
client directory under it MUST have mode `0700` and every socket file mode `0600`, so that the
kernel refuses `connect(2)` from other local users before the broker sees them.

<a id="is.ars.zeugwart.AUTH-007"></a>**is.ars.zeugwart.AUTH-007** The broker MUST check the state
directory, its `clients` directory and every client directory it finds in place, not only create
them `0700`: each MUST belong to the broker's uid and grant nothing to group or others. At start a
directory that fails MUST stop the broker with an error naming it; a client added by a reload whose
directory fails MUST be left unbound and the failure logged ([is.ars.zeugwart.DEC-034](decisions/is.ars.zeugwart.DEC-034-hardening-before-public.md)).

<a id="is.ars.zeugwart.AUTH-008"></a>**is.ars.zeugwart.AUTH-008** After `bind(2)` the broker MUST set
the socket file's mode to `0600` and check with `lstat(2)` that a socket with exactly that mode is
there; a failure of either MUST fail the bind and remove the socket file ([is.ars.zeugwart.DEC-034](decisions/is.ars.zeugwart.DEC-034-hardening-before-public.md)).

<a id="is.ars.zeugwart.AUTH-009"></a>**is.ars.zeugwart.AUTH-009** The broker MUST apply the check of
[AUTH-002](#is.ars.zeugwart.AUTH-002) when it accepts a connection, before the connection takes a
slot of the client's cap ([WIRE-014](#is.ars.zeugwart.WIRE-014)): a refused peer MUST be closed at
once without a reply, after one audit row with method `connect` and result `unauthorised`
([is.ars.zeugwart.DEC-034](decisions/is.ars.zeugwart.DEC-034-hardening-before-public.md)).

<a id="is.ars.zeugwart.AUTH-004"></a>**is.ars.zeugwart.AUTH-004** The local hop MUST NOT use a
bearer token or any other secret carried in the request.

<a id="is.ars.zeugwart.AUTH-005"></a>**is.ars.zeugwart.AUTH-005** A request on the socket of a
client that has no rows in the current table (for example after a reload removed it) MUST be
answered `-32001 unauthorised`, `sys.ping` included.

<a id="is.ars.zeugwart.AUTH-006"></a>**is.ars.zeugwart.AUTH-006** **(not implemented)** The named
upgrade for version 2: the identity layer SHOULD obtain the peer's audit token
(`LOCAL_PEERTOKEN`), derive its code object (`SecCodeCopyGuestWithAttributes`) and check it with
`SecCodeCheckValidity` against a designated requirement configured per client. It MUST NOT
identify a peer by its process id. The identity layer is the only code this changes.

---

## 4. Transport, framing and errors

<a id="is.ars.zeugwart.WIRE-001"></a>**is.ars.zeugwart.WIRE-001** The transport MUST be `AF_UNIX`,
`SOCK_STREAM`, one socket per client at
`~/Library/Application Support/<bundle id>/clients/<client>/sock`.

<a id="is.ars.zeugwart.WIRE-002"></a>**is.ars.zeugwart.WIRE-002** The broker MUST bind the sockets
itself (the launchd plist has no `Sockets` key). At start it MUST create a missing `clients`
directory and client directory with mode `0700`, and unlink a stale socket file left by a crash
before binding. A client added by a table reload MUST get its socket within about a second
(the accept loop's next wake-up).

<a id="is.ars.zeugwart.WIRE-021"></a>**is.ars.zeugwart.WIRE-021** The broker MUST NOT bind a
second client into a client directory it has already bound a client into, compared by device and
inode, not by name: the second `bind` would unlink the first client's socket and serve the second
client on its path. At start such a pair MUST stop the broker with an error naming both clients; a
client added by a reload MUST be left unbound and the refusal logged once
([is.ars.zeugwart.DEC-032](decisions/is.ars.zeugwart.DEC-032-review-round-4.md)).

<a id="is.ars.zeugwart.WIRE-003"></a>**is.ars.zeugwart.WIRE-003** On `SIGTERM` or `SIGINT` the
broker MUST unlink every socket file it bound and exit with status 0. launchd sends `SIGTERM` when
the agent is stopped or `zeugwart unregister` removes it, so a stopped broker leaves no socket
behind and a client finds no socket rather than a dead one. After a crash the next start unlinks
and recreates them ([WIRE-002](#is.ars.zeugwart.WIRE-002)). The unlink assumes one instance per
bundle id, which launchd guarantees for a registered agent.

<a id="is.ars.zeugwart.WIRE-004"></a>**is.ars.zeugwart.WIRE-004** Framing MUST be JSON-RPC 2.0,
one request or response per line, UTF-8, terminated by a line feed. Empty lines MUST be ignored.

<a id="is.ars.zeugwart.WIRE-005"></a>**is.ars.zeugwart.WIRE-005** A connection MUST carry at most
one request in flight; the broker answers each request before reading the next.

<a id="is.ars.zeugwart.WIRE-006"></a>**is.ars.zeugwart.WIRE-006** A request line MUST NOT exceed
96 MiB (64 MiB of content, base64-encoded, plus framing). On a longer line the broker MUST answer
`-32600` ("line too long") and close the connection. A line that is not a valid request MUST be
answered with an error whose `id` is `null`, and the connection stays open.

<a id="is.ars.zeugwart.WIRE-014"></a>**is.ars.zeugwart.WIRE-014** The broker MUST hold at most 32
open connections per client socket. A connection over the cap MUST be accepted and closed at once,
without a response, so the listen queue drains and the client's open connections and every other
client keep being served; the first refusal of a stretch at the cap is logged. When `accept` fails
for lack of descriptors (`EMFILE`, `ENFILE`) the accept loop MUST pause for about 100 ms instead of
retrying at once.

<a id="is.ars.zeugwart.WIRE-015"></a>**is.ars.zeugwart.WIRE-015** A connection on which no
complete request line arrives for 10 minutes while the broker waits for one MUST be closed without
a response. The wait covers only the time between requests; a request being served is never cut. A
client that keeps a connection longer than that reconnects.

<a id="is.ars.zeugwart.WIRE-016"></a>**is.ars.zeugwart.WIRE-016** A client that closes its
connection before reading the answers MUST NOT stop the broker: every socket MUST carry
`SO_NOSIGPIPE`, so a write to a closed peer fails with `EPIPE` and ends only that connection. A
socket on which the option cannot be set MUST NOT be used.

<a id="is.ars.zeugwart.WIRE-017"></a>**is.ars.zeugwart.WIRE-017** At start the broker MUST raise
its soft limit on open descriptors to the hard limit, at most `OPEN_MAX` (launchd starts an agent
with a soft limit of 256), and log the limit in force. The open connections of all clients
together MUST stay at least 64 descriptors below that limit (for roots, the audit log, the
listening sockets and the table); a connection over this total is closed as in
[WIRE-014](#is.ars.zeugwart.WIRE-014), whichever client it is for.

<a id="is.ars.zeugwart.WIRE-018"></a>**is.ars.zeugwart.WIRE-018** A line whose arrays and objects
nest deeper than 32 levels (brackets inside strings do not count) MUST be answered `-32600` before
it is decoded, and the connection stays open. The decoder recurses once per level on a connection
thread's 1 MiB stack ([is.ars.zeugwart.DEC-030](decisions/is.ars.zeugwart.DEC-030-review-round-2.md)).

<a id="is.ars.zeugwart.WIRE-019"></a>**is.ars.zeugwart.WIRE-019** Reading a request line MUST cost
time linear in its length: each read searches only the bytes it added for the newline. Framing runs
before the rate limit and the audit row, so its cost is the one a client can impose without either
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.WIRE-022"></a>**is.ars.zeugwart.WIRE-022** A request line carrying more
than 4096 values (arrays, objects and scalars outside strings; a string of any length is one value, and an object's keys are not counted)
MUST be answered `-32600` before it is decoded, and the connection stays open. Decoding costs memory
per value, before the rate limit and the audit ([is.ars.zeugwart.DEC-035](decisions/is.ars.zeugwart.DEC-035-review-run-4.md)).

<a id="is.ars.zeugwart.WIRE-023"></a>**is.ars.zeugwart.WIRE-023** Bytes that follow the last line feed when the
stream ends are not a line: the broker MUST NOT make a request of them, and a client MUST NOT take them as a reply
([is.ars.zeugwart.DEC-043](decisions/is.ars.zeugwart.DEC-043-council-round-8.md)).

<a id="is.ars.zeugwart.WIRE-020"></a>**is.ars.zeugwart.WIRE-020** The wait of
[WIRE-015](#is.ars.zeugwart.WIRE-015) MUST run from the end of the previous answer (or the accept)
to the newline of the next request; a byte that arrives does not restart it, so a line trickled
slower than that is cut and the connection closed. Writing one answer MUST finish within the same
timeout, else the connection is closed: the request was already performed and audited, only its
answer is lost ([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.WIRE-007"></a>**is.ars.zeugwart.WIRE-007** File content MUST travel
base64-encoded inside the JSON (`data_b64`). A binary side channel is a later option
([LATER-006](#is.ars.zeugwart.LATER-006)).

<a id="is.ars.zeugwart.WIRE-008"></a>**is.ars.zeugwart.WIRE-008** `params` MUST be a JSON object
or absent; a parameter of the wrong type, or a required one missing, MUST be answered
`-32602 invalid params`. An unknown method MUST be answered `-32601 method not found`.

<a id="is.ars.zeugwart.WIRE-009"></a>**is.ars.zeugwart.WIRE-009** Errors MUST be JSON-RPC error
objects with these stable codes:

| Code | Label | Meaning |
|---|---|---|
| `-32001` | `unauthorised` | uid mismatch, peer credential unavailable, client with no rows |
| `-32002` | `forbidden` | root, verb or events row not granted to the client; admin-only method; EventKit grant missing |
| `-32003` | `refused` | path pre-check failed, symlink, other device, wrong type, hardlink, exists, not empty, cap or rate limit exceeded |
| `-32004` | `audit_failed` | the audit row could not be written; nothing was performed |
| `-32005` | `not_found` | no such entry (`ENOENT`, `ENOTDIR`) |
| `-32006` | `busy` | a dataless iCloud file is still downloading (`EINTR` after retries), or EventKit did not answer within its bound; retry |
| `-32000` | `error` | any other failure |
| `-32600` | `invalid_request` | malformed request or line too long |
| `-32601` | `method_not_found` | unknown method |
| `-32602` | `invalid_params` | missing or mistyped parameter |

<a id="is.ars.zeugwart.WIRE-013"></a>**is.ars.zeugwart.WIRE-013** An integer parameter MUST be
an exact integer in the signed 64-bit range (or the platform `Int` range where the broker uses
one); a fractional number, or one outside the range such as `9223372036854775808`, MUST be
`-32602`, never a trap.

<a id="is.ars.zeugwart.WIRE-010"></a>**is.ars.zeugwart.WIRE-010** Where a system call failed, the
error object of `-32000` and `-32004` MUST carry `data.errno` with the numeric errno.

<a id="is.ars.zeugwart.WIRE-011"></a>**is.ars.zeugwart.WIRE-011** An error message MUST NOT name a
path outside the client's root.

<a id="is.ars.zeugwart.WIRE-012"></a>**is.ars.zeugwart.WIRE-012** System errors MUST map to codes
as follows: `ENOENT` and `ENOTDIR` to `-32005`; `ELOOP` (a symlink under `O_NOFOLLOW_ANY`),
`EISDIR`, `ENXIO`, `ENOTSUP`, `EEXIST`, `ENOTEMPTY` and `EXDEV` to `-32003`; `EINTR` to `-32006`;
anything else to `-32000` with `data.errno`.

Why JSON-RPC and not MCP on the socket: MCP is JSON-RPC 2.0 underneath, so a stdio MCP shim for an
agent is a method-name mapping and nothing more, while the broker itself stays small and does not
carry MCP's session, capability negotiation and notifications for a caller that is a shell script.
Base64 costs a third more bytes; version 1 payloads are text and small archives, and one framing
is something a shim or a remote front can carry unchanged.

---

## 5. Packaging and TCC identity

### 5.1 Bundle

<a id="is.ars.zeugwart.PKG-001"></a>**is.ars.zeugwart.PKG-001** The product MUST be one app bundle,
`Zeugwart.app`, with `CFBundleIdentifier` `is.ars.zeugwart` by default and `LSUIElement` true (no
window, no Dock icon). The build-time setting `ZEUGWART_BUNDLE_ID` MAY override the identifier,
for example to keep an install whose grants were made under another identifier; the identifier
also names the launchd plist, the state directory and the log directory.

<a id="is.ars.zeugwart.PKG-002"></a>**is.ars.zeugwart.PKG-002** The bundle MUST have this layout:

```
Zeugwart.app/Contents/
  Info.plist                     CFBundleIdentifier <bundle id>, CFBundleVersion = build number,
                                 LSUIElement, usage descriptions (Documents, file provider,
                                 Calendars full access, Reminders full access)
  MacOS/zeugwart                 the agent: register | unregister | status | version | serve | selftest
  MacOS/zeugwart-cli             the client CLI
  Library/LaunchAgents/<bundle id>.plist
                                 Label <bundle id>, BundleProgram Contents/MacOS/zeugwart,
                                 ProgramArguments [zeugwart, serve], RunAtLoad, KeepAlive,
                                 ThrottleInterval 60, standard output and error to
                                 ~/Library/Logs/<bundle id>/stderr.log
```

<a id="is.ars.zeugwart.PKG-003"></a>**is.ars.zeugwart.PKG-003** The bundle MUST be installed at
`~/Applications/Zeugwart.app`, a stable, user-writable path that needs no administrator rights.

<a id="is.ars.zeugwart.PKG-004"></a>**is.ars.zeugwart.PKG-004** `zeugwart register` MUST register
the bundled launch agent through `SMAppService.agent(plistName: "<bundle id>.plist")`;
`unregister` MUST reverse it and `status` MUST report the registration state. The agent is then
its own responsible process: its TCC rows are keyed to the bundle identifier and the bundle's
designated requirement, not to a path and not to a terminal.

<a id="is.ars.zeugwart.PKG-005"></a>**is.ars.zeugwart.PKG-005** The install step MUST create the
state directory with mode `0700` and the log directory (launchd does not create the directory of
`StandardErrorPath`), copy `clients.example.tsv` to `clients.tsv` in the state directory only
when no table is installed yet, symlink `zeugwart-cli` into `~/.local/bin`, and copy the bundle
with a tool that preserves the signature (`ditto`), then verify the signature in place.

<a id="is.ars.zeugwart.PKG-006"></a>**is.ars.zeugwart.PKG-006** `zeugwart serve` MUST refuse to
start when the audit log cannot be opened, when the client table cannot be read or parsed, or
when the table names no client; launchd's `ThrottleInterval` bounds the restart rate.

<a id="is.ars.zeugwart.PKG-007"></a>**is.ars.zeugwart.PKG-007** If an operator finds that the
`SMAppService` route does not attribute the grants to the bundle, a legacy plist in
`~/Library/LaunchAgents/` whose `Program` points into the bundle and whose
`AssociatedBundleIdentifiers` names the bundle identifier MAY be used, and failing that a bare
signed binary with an embedded `Info.plist`. Each keeps the stable identity; they differ in what
System Settings shows. In the example deployment the `SMAppService` route was attributed
correctly (T0), so neither fallback is built.

### 5.2 Signing

The grants survive a rebuild only if the new build satisfies the designated requirement (DR)
recorded with the grant.

| Identity | DR recorded | Survives |
|---|---|---|
| Developer ID | `anchor apple generic and identifier "<bundle id>" and … certificate leaf[subject.OU] = <TEAMID>` | every rebuild by the same team, including after certificate renewal (documented by Apple) |
| Self-signed certificate (fallback only) | `identifier "<bundle id>" and certificate leaf = H"<sha1>"` | every rebuild signed with that same certificate (inferred from Apple's rule, not measured) |
| Ad-hoc | one `cdhash` per build | nothing; measured: an ad-hoc bundle is killed at spawn on the `SMAppService` route ("Launch Constraint Violation") |

<a id="is.ars.zeugwart.SIGN-001"></a>**is.ars.zeugwart.SIGN-001** The bundle MUST be signed with
the identity named by the environment variable `ZEUGWART_SIGN_IDENTITY`, which is REQUIRED and has
no default; documentation writes it as `Developer ID Application: <Your Name> (<TEAMID>)`. The
build MUST NOT generate, download or export a certificate or key; only the identity's name is ever
recorded.

<a id="is.ars.zeugwart.SIGN-002"></a>**is.ars.zeugwart.SIGN-002** The bundle MUST NOT be signed
ad-hoc, and MUST NOT be signed with an Apple Development certificate (its DR differs from
Developer ID, so switching re-prompts).

<a id="is.ars.zeugwart.SIGN-003"></a>**is.ars.zeugwart.SIGN-003** Both Mach-O files MUST be signed
with the hardened runtime (`--options runtime`) and a secure timestamp, inside-out: `zeugwart-cli`
first, then the bundle, whose seal covers it.

<a id="is.ars.zeugwart.SIGN-004"></a>**is.ars.zeugwart.SIGN-004** The bundle's main executable MUST
carry the hardened-runtime entitlement `com.apple.security.personal-information.calendars`; the
CLI carries no entitlement. Measured: without it, a hardened process's Calendar request returns
`granted=false` within milliseconds, with no prompt and no error, and TCC is never asked.
Reminders and Files & Folders are not gated this way. Adding the entitlement did not change the
DR or any existing grant.

<a id="is.ars.zeugwart.SIGN-005"></a>**is.ars.zeugwart.SIGN-005** The build MUST verify the signed
bundle (`codesign --verify --strict`) and print its DR before the bundle is installed.

<a id="is.ars.zeugwart.SIGN-006"></a>**is.ars.zeugwart.SIGN-006** A self-signed certificate MAY be
used where no Developer ID is available, provided it is never regenerated; switching from it to
Developer ID later re-prompts once.

Notarisation is not needed for a bundle built locally and never quarantined.

### 5.3 Grants

<a id="is.ars.zeugwart.GRANT-001"></a>**is.ars.zeugwart.GRANT-001** The broker MUST need only the
grants its configured roots and events rows require, from this set, each made once in System
Settings → Privacy & Security:

| Grant | Where it appears | Needed when |
|---|---|---|
| Files & Folders → Documents Folder | Files and Folders → Zeugwart | a root lies under `~/Documents` |
| Files & Folders → iCloud Drive | same list; the row appears after the first access | a root lies under `~/Library/Mobile Documents/` |
| Calendars (full access) | Calendars | a client has an `events` row `calendar` |
| Reminders (full access) | Reminders | a client has an `events` row `reminders` |

<a id="is.ars.zeugwart.GRANT-002"></a>**is.ars.zeugwart.GRANT-002** Version 1 MUST NOT need Full
Disk Access, Automation, Network Volumes or Removable Volumes.

<a id="is.ars.zeugwart.GRANT-003"></a>**is.ars.zeugwart.GRANT-003** The first access to every
protected resource MUST come from the agent's own process, never from a process launched from a
terminal: a terminal's child is attributed to the terminal, and the grant would land on the
terminal's row instead of the bundle's.

<a id="is.ars.zeugwart.GRANT-004"></a>**is.ars.zeugwart.GRANT-004** The first-run procedure MUST
be: register the agent while the operator is at the Mac (the agent opens its roots at start,
which raises the Files & Folders prompts in the GUI session), then run `zeugwart selftest`, which
only sends `sys.selftest` over the admin client's socket; the agent then lists every root and
requests Calendar and Reminders access, raising those prompts. The agent runs in the user's GUI
(Aqua) session through launchd, so its prompts can surface.

<a id="is.ars.zeugwart.GRANT-005"></a>**is.ars.zeugwart.GRANT-005** Only `sys.selftest` MUST
request EventKit access. `events.list` and `reminders.list` MUST read the authorisation status
without requesting, and answer `-32002` naming `selftest` when full access is not granted, so a
scheduled job never raises a prompt nobody can answer.

<a id="is.ars.zeugwart.GRANT-006"></a>**is.ars.zeugwart.GRANT-006** If a Files & Folders prompt
does not appear, the operator MAY switch the category on for Zeugwart by hand in System Settings
before the self-test. Calendars and Reminders cannot be pre-enabled without a first request.

### 5.4 Upgrade

<a id="is.ars.zeugwart.UPG-001"></a>**is.ars.zeugwart.UPG-001** An upgrade MUST be: rebuild with a
new `CFBundleVersion`, sign with the same identity, `zeugwart unregister`, replace the bundle,
`zeugwart register`. The install script performs these steps in this order.

<a id="is.ars.zeugwart.UPG-002"></a>**is.ars.zeugwart.UPG-002** After an upgrade there MUST be no
prompt and no new TCC row, and the existing rows MUST still apply. A prompt means the signing
identity or the bundle identifier changed: the release is wrong, not the grants.

<a id="is.ars.zeugwart.UPG-003"></a>**is.ars.zeugwart.UPG-003** A change of bundle identifier
(including through `ZEUGWART_BUNDLE_ID`) is a new TCC identity: the operator MUST repeat the
first-run procedure ([GRANT-004](#is.ars.zeugwart.GRANT-004)) for it.

---

## 6. Client protocol

### 6.1 General

<a id="is.ars.zeugwart.PROTO-001"></a>**is.ars.zeugwart.PROTO-001** Every method MUST take the
client from the socket ([AUTH-001](#is.ars.zeugwart.AUTH-001)); no method has a `client`
parameter.

<a id="is.ars.zeugwart.PROTO-002"></a>**is.ars.zeugwart.PROTO-002** Paths in requests MUST be
relative to a root id and pass the string pre-check of
[PATH-001](#is.ars.zeugwart.PATH-001); the decision whether a path is inside the root MUST be made
on file descriptors ([PATH-003](#is.ars.zeugwart.PATH-003) to
[PATH-006](#is.ars.zeugwart.PATH-006)).

<a id="is.ars.zeugwart.PROTO-003"></a>**is.ars.zeugwart.PROTO-003** Every request except
`sys.ping` MUST pass the client's rate limit ([FS-012](#is.ars.zeugwart.FS-012)) and the audit
start row ([AUDIT-002](#is.ars.zeugwart.AUDIT-002)) before it is performed.

### 6.2 `sys`

<a id="is.ars.zeugwart.SYS-001"></a>**is.ars.zeugwart.SYS-001** `sys.ping` takes no parameters and
MUST return `{version, build, uptime_s, capabilities: ["fs", "events"]}`. It MUST NOT be audited or
rate-limited, so a saturated or audit-blocked broker can still be probed. It is the callers'
liveness test ([CALLER-002](#is.ars.zeugwart.CALLER-002)).

<a id="is.ars.zeugwart.SYS-002"></a>**is.ars.zeugwart.SYS-002** `sys.whoami` takes no parameters
and MUST return `{client, roots: [{id, verbs, caps}], events: [{id, caps}], capabilities}`, where
`roots` lists the client's roots that opened, `caps` of a root is
`{max_read_bytes, max_entries, max_write_bytes, max_ops_per_min}`, plus `max_root_bytes` when the row sets it
([FS-020](#is.ars.zeugwart.FS-020)), and `caps` of an events row is
the column as written.

<a id="is.ars.zeugwart.SYS-003"></a>**is.ars.zeugwart.SYS-003** `sys.selftest` takes no parameters
and MUST be answered only on the admin client's socket; any other client gets `-32002`. The admin
client is the build-time setting `ZEUGWART_ADMIN_CLIENT`, default `agent`.

<a id="is.ars.zeugwart.SYS-004"></a>**is.ars.zeugwart.SYS-004** `sys.selftest` MUST list every
open root of every client from the broker's own process and request EventKit full access for
Calendars and Reminders, each request bounded at 25 s, and return
`{roots: [{client, id, ok, errno? | reason?}], events: {calendar: {status, granted, error?},
reminders: {status, granted, error?}}}`. Roots that failed to open at start are included with
`ok: false` and the reason. `status` is one of `not_determined`, `restricted`, `denied`,
`full_access`, `write_only`, `timed_out`, `unknown`.

### 6.3 `fs`

<a id="is.ars.zeugwart.FS-001"></a>**is.ars.zeugwart.FS-001** Every `fs` method MUST take `root`, a
root id from the client's rows. A root id not granted to the client, or not open, MUST be answered
`-32002`; a verb not listed in that root's row MUST be answered `-32002`.

<a id="is.ars.zeugwart.FS-002"></a>**is.ars.zeugwart.FS-002** The empty path `""` MUST denote the
root itself. A method that creates, replaces, removes or renames an entry MUST refuse the root
itself as its target with `-32003`.

| Method | Params | Result |
|---|---|---|
| `fs.list` | `root, path, max_entries?` | `[{name, type, size, mtime_ns, mode, nlink, dataless}]`, sorted by name |
| `fs.stat` | `root, path` | `{type, size, mtime_ns, mode, nlink, dataless, dev, ino}` |
| `fs.read` | `root, path, offset?, len` | `{data_b64, eof}` |
| `fs.write` | `root, path, data_b64, mtime_ns?, mode?, if_absent?` | `{size, dev, ino}` |
| `fs.mkdir` | `root, path` | `{}` |
| `fs.remove` | `root, path` | `{}` |
| `fs.rename` | `root, from, to` | `{}` |

<a id="is.ars.zeugwart.FS-003"></a>**is.ars.zeugwart.FS-003** `fs.list` MUST list one directory,
not recursively, sorted by name. `type` is `file`, `dir` or `other`. An entry of type `other`, or
an entry on another device than the root, MUST be listed as `{name, type: "other"}` only and never
opened. An entry that disappears during the listing MUST be skipped. `mode` is the permission bits;
`mtime_ns` is nanoseconds since the epoch.

<a id="is.ars.zeugwart.FS-004"></a>**is.ars.zeugwart.FS-004** `fs.list` MUST refuse with `-32003`
a `max_entries` above the root's `max_entries` cap, and a directory that holds more entries than
the requested limit (default: the cap).

<a id="is.ars.zeugwart.FS-019"></a>**is.ars.zeugwart.FS-019** `fs.list` MUST stop reading a directory at the
entry after the limit and refuse, so that a directory of millions of names is never held whole
([is.ars.zeugwart.DEC-040](decisions/is.ars.zeugwart.DEC-040-review-run-6.md)).

<a id="is.ars.zeugwart.FS-020"></a>**is.ars.zeugwart.FS-020** An `fs` row MAY carry `max_root_bytes` (no default: absent
means no budget). A root with a budget MUST be measured when it opens, at start and on every reload: the disk space
(`st_blocks`) of the regular files below it on its own volume, a file with several names counted once; a root that cannot be measured (a folder
that cannot be listed, a tree deeper than 512 levels) MUST fail like a root that does not open
([PATH-011](#is.ars.zeugwart.PATH-011)). From then on the broker MUST keep the count: `fs.write` adds the space the new file will
take (its size rounded up to whole blocks of 4096 bytes, nothing for an empty file) less the space of the file it replaces,
and `fs.remove` of a file and an `fs.rename` over a file take that file's space off when it had no other name. An `fs.write` that would take the count past the budget MUST be refused with
`-32003` before anything is created, and the message MUST name the budget. No other verb is refused for the budget.
Changes made outside the broker are not seen until the next reload (accepted risk A13)
([is.ars.zeugwart.DEC-041](decisions/is.ars.zeugwart.DEC-041-root-byte-budget.md); counted in blocks since [is.ars.zeugwart.DEC-042](decisions/is.ars.zeugwart.DEC-042-review-run-7.md)).

<a id="is.ars.zeugwart.FS-005"></a>**is.ars.zeugwart.FS-005** `fs.stat` MUST return the fields of
a listing entry plus `dev` and `ino`, so a client can detect renames. It applies to regular files
and directories.

<a id="is.ars.zeugwart.FS-006"></a>**is.ars.zeugwart.FS-006** `fs.read` MUST read regular files
only. `len` is required and MUST be between 0 and the root's `max_read_bytes` (else `-32003`);
`offset` defaults to 0 and MUST NOT be negative (else `-32602`). `eof` is true when the read
reached the end of the file.

<a id="is.ars.zeugwart.FS-018"></a>**is.ars.zeugwart.FS-018** `fs.read` MUST refuse an `offset`
whose sum with `len` exceeds 2^63 − 1 with `-32602`, before it opens the path ([is.ars.zeugwart.DEC-034](decisions/is.ars.zeugwart.DEC-034-hardening-before-public.md)).

<a id="is.ars.zeugwart.FS-007"></a>**is.ars.zeugwart.FS-007** `fs.write` MUST replace the whole
file atomically ([PATH-007](#is.ars.zeugwart.PATH-007)). The decoded content MUST NOT exceed the
root's `max_write_bytes` (else `-32003`). `mtime_ns`, when given, MUST be set on the new file;
`mode`, when given, MUST be permission bits only (0 to `0o777`, else `-32602`) and set on the new
file; without `mode` the file gets `0644` less the process umask, read once at start. With
`if_absent` true the
write MUST fail with `-32003` if the name exists. An existing target MUST be a regular file on the
root's device with a link count of 1, else `-32003`. [FS-017](#is.ars.zeugwart.FS-017) makes
`if_absent` hold under concurrency.

<a id="is.ars.zeugwart.FS-017"></a>**is.ars.zeugwart.FS-017** With `if_absent` true, the rename
that puts the new file in place MUST itself fail if the name exists (`RENAME_EXCL`), not only a
check made before it: of concurrent `if_absent` writes to one name exactly one MUST succeed, the
others MUST fail with `-32003` and leave no temp file, and none MAY replace the file another one
wrote ([is.ars.zeugwart.DEC-032](decisions/is.ars.zeugwart.DEC-032-review-round-4.md)).

<a id="is.ars.zeugwart.FS-008"></a>**is.ars.zeugwart.FS-008** `fs.mkdir` MUST create one level
(mode `0755` less the umask); the parent MUST exist (else `-32005`), and an existing name is
`-32003`.

<a id="is.ars.zeugwart.FS-009"></a>**is.ars.zeugwart.FS-009** `fs.remove` MUST remove a regular
file or an empty directory on the root's device and nothing else; it MUST NOT recurse. A non-empty
directory is `-32003`.

<a id="is.ars.zeugwart.FS-010"></a>**is.ars.zeugwart.FS-010** `fs.rename` MUST move an entry within
one root with `renameat`, each side resolved through its parent directory. The source MUST be a
regular file or directory on the root's device. An existing target that is neither a regular file
nor a directory MUST be refused. An existing regular file at `to` is replaced, as `renameat` does;
the audit rows name both sides ([AUDIT-005](#is.ars.zeugwart.AUDIT-005)).

<a id="is.ars.zeugwart.FS-011"></a>**is.ars.zeugwart.FS-011** Each `fs` row MUST carry these caps,
with these defaults, and every cap exceeded MUST be `-32003`:

| Cap | Default |
|---|---|
| `max_read_bytes` | 16 MiB |
| `max_entries` | 10 000 |
| `max_write_bytes` | 64 MiB |
| `max_ops_per_min` | 6 000 |

A `max_write_bytes` above 64 MiB is accepted in the table but cannot be reached: the frame bounds
one write to 64 MiB of content (accepted risk A7).

<a id="is.ars.zeugwart.FS-012"></a>**is.ars.zeugwart.FS-012** The rate limit MUST be a fixed
60-second window per client, whose limit is the largest `max_ops_per_min` among the client's rows.
A request over the limit MUST be refused with `-32003` before its audit row, and is not
performed. `sys.ping` is exempt.

<a id="is.ars.zeugwart.FS-016"></a>**is.ars.zeugwart.FS-016** Only `fs` rows count for the limit of
[FS-012](#is.ars.zeugwart.FS-012): it is the largest `max_ops_per_min` among the client's `fs`
rows, and 6 000 for a client with `events` rows only. An `events` row carries no such cap
([TABLE-006](#is.ars.zeugwart.TABLE-006)) and MUST NOT lift the limit set on the `fs` rows
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.FS-013"></a>**is.ars.zeugwart.FS-013** `fs.list` and `fs.stat` MUST report
`dataless` from the file's `SF_DATALESS` flag. A read or write that meets `EINTR` (a dataless
iCloud file still downloading) MUST be retried three times by a read and then answered
`-32006 busy`; a write that meets `EINTR` MUST answer `-32006 busy` at once.

<a id="is.ars.zeugwart.FS-014"></a>**is.ars.zeugwart.FS-014** **(not implemented)** The broker
SHOULD answer `-32006 busy` rather than wait more than 10 s for a dataless file. At this version
the three retries are the whole bound; a read that blocks without `EINTR` waits as long as the
kernel does.

<a id="is.ars.zeugwart.FS-015"></a>**is.ars.zeugwart.FS-015** Any Int64 `mtime_ns` MUST be accepted
by `fs.write` and set exactly, a time before the epoch included. A time on disk that does not fit
Int64 nanoseconds (set outside the broker) MUST be reported saturated at the Int64 bound, by
`fs.list`, `fs.stat` and every internal stat; a time MUST never end the broker
([is.ars.zeugwart.DEC-030](decisions/is.ars.zeugwart.DEC-030-review-round-2.md)).

### 6.4 `events`

| Method | Params | Result |
|---|---|---|
| `events.list` | `days?` | `[{calendar, title, start, end, all_day, location?}]` |
| `reminders.list` | `due_days?, skip_repeating?` | `[{list, title, due?, priority?, recurrence?: {frequency, interval, period_days}}]` |
| `reminders.add` | `title, list?, notes?, match?, location?: {title, latitude, longitude, radius_m?, proximity}` | `{id, list, title, existing}` |
| `reminders.completed` | `since, list?` | `[{id, title, list, completed_at}]` |

<a id="is.ars.zeugwart.EVT-001"></a>**is.ars.zeugwart.EVT-001** Each `events` method MUST require
the client's `events` row with id `calendar` (for `events.list`) or `reminders` (for the
`reminders.*` methods) and verb `list`, except that `reminders.add` requires verb `write` instead;
without it the answer is `-32002`.

<a id="is.ars.zeugwart.EVT-002"></a>**is.ars.zeugwart.EVT-002** `events.list` MUST return the events
of every calendar whose span intersects local midnight today to local midnight `days` days later,
using the broker's current calendar and time zone. `days` defaults to 1; below 1 is `-32602`;
above the row's `days` cap is `-32003`. `start` and `end` are epoch seconds.

<a id="is.ars.zeugwart.EVT-003"></a>**is.ars.zeugwart.EVT-003** `reminders.list` MUST return
incomplete reminders from every list, ordered by the store's list order and then by due date.
With `due_days` N (0 to the row's cap; negative is `-32602`, above the cap `-32003`) only
reminders due before the end of day N (today is day 0) are returned, and undated ones are
excluded. Without `due_days` the row's cap applies as N
([is.ars.zeugwart.DEC-029](decisions/is.ars.zeugwart.DEC-029-review-fixes-fail-closed.md)), so undated reminders are then
excluded too and no call reads past the cap. `due` is epoch
seconds; `priority` is present only when above 0.

<a id="is.ars.zeugwart.EVT-004"></a>**is.ars.zeugwart.EVT-004** With `skip_repeating` true,
`reminders.list` MUST drop reminders whose shortest recurrence rule has a period under 350 days,
where the period is `interval` × 1 (daily), × 7 (weekly), × 30.44 (monthly) or × 365.25 (yearly).
The threshold keeps every encoding of "once a year".

<a id="is.ars.zeugwart.EVT-005"></a>**is.ars.zeugwart.EVT-005** The `events` capability MUST NOT
change EventKit data, except that `reminders.add` creates one reminder; nothing is edited,
completed or deleted, and no list is created ([is.ars.zeugwart.DEC-037](decisions/is.ars.zeugwart.DEC-037-reminders-write.md)). It MUST use a fresh EventKit store per call and keep nothing from EventKit between
calls; results leave the Sys module as plain records.

<a id="is.ars.zeugwart.EVT-006"></a>**is.ars.zeugwart.EVT-006** `reminders.list` MUST wait at most
25 s for EventKit and answer `-32006 busy` on timeout, so callers need no `timeout` wrapper.

<a id="is.ars.zeugwart.EVT-007"></a>**is.ars.zeugwart.EVT-007** `events.list` MUST wait at most
25 s for EventKit and answer `-32006 busy` on timeout, like `reminders.list`. The synchronous
EventKit query runs off the connection thread with its own store; a query that overruns finishes
in the background and its records are dropped.

<a id="is.ars.zeugwart.EVT-008"></a>**is.ars.zeugwart.EVT-008** The broker MUST NOT render text;
human-readable output is produced by the CLI from the records.

<a id="is.ars.zeugwart.EVT-009"></a>**is.ars.zeugwart.EVT-009** `reminders.add` MUST create one
reminder with `title` and, if given, `notes` on the list whose title is `list` (the first such list
in the store's order), else on the default list for new reminders, and answer its
`calendarItemIdentifier` as `id` with `existing` false. `title`, `list` and `match` are 1 to 200
characters and not only spaces, `notes` 0 to 1000; none may hold a control character, except tab
and newline in `notes`. A bad or missing parameter, or an unknown list, is `-32602`; a list that
does not allow changes is `-32003`; no default list is `-32000`
([is.ars.zeugwart.DEC-037](decisions/is.ars.zeugwart.DEC-037-reminders-write.md)). A character is
counted as a user sees it, so no text, `location.title` included, may hold one character of more
than 32 Unicode scalars (a letter with a long run of combining marks): that is `-32602` too
([is.ars.zeugwart.DEC-038](decisions/is.ars.zeugwart.DEC-038-review-run-5.md)).

<a id="is.ars.zeugwart.EVT-010"></a>**is.ars.zeugwart.EVT-010** With `match`, `reminders.add` MUST
first look for an incomplete reminder on the target list whose title contains `match`; if there is
one it MUST answer that reminder (its own title, `existing` true) and create nothing, so a caller can
retry an add without filing it twice. Because a hit answers a stored title, `match` MUST also
require verb `list` on the row; with `write` alone it is `-32002`. The lookup is not bounded by the
row's `due_days`: a client with `list` and `write` can read the title and id of an open reminder on the
list it adds to, however far off or undated (accepted, A9 of [FAIL-002](#is.ars.zeugwart.FAIL-002);
[is.ars.zeugwart.DEC-039](decisions/is.ars.zeugwart.DEC-039-match-unbounded.md)).

<a id="is.ars.zeugwart.EVT-011"></a>**is.ars.zeugwart.EVT-011** With `location`, `reminders.add`
MUST give the reminder one alarm at a structured location: `title` 1 to 100 characters, `latitude`
−90 to 90, `longitude` −180 to 180, `radius_m` 50 to 1000 metres (default 150), and `proximity`
`enter` or `leave`. Any other value is `-32602`. The broker reads no location of its own.

<a id="is.ars.zeugwart.EVT-012"></a>**is.ars.zeugwart.EVT-012** `reminders.completed` MUST return
the reminders completed from `since` to now, on every list or on the first list titled `list`,
newest first and at most 200; `completed_at` is epoch seconds. `since` MUST be ISO 8601 with a zone
offset or `Z` (fractional seconds allowed), else `-32602`; a `since` in the future is `-32602`, one
more than 30 days back `-32003`; an unknown list is `-32602`.

<a id="is.ars.zeugwart.EVT-013"></a>**is.ars.zeugwart.EVT-013** `reminders.add` and
`reminders.completed` MUST run each EventKit step (lists, the `match` lookup, the save, the
completed query) on a fresh store off the connection thread, wait at most 25 s for it and answer
`-32006 busy` on timeout, and MUST NOT request access: without full access the answer is
`-32002`, as [GRANT-005](#is.ars.zeugwart.GRANT-005) has only `sys.selftest` ask.

---

## 7. Path handling

This is the part that must not be string logic. Every rule below answers a class of escape that
has shipped in other path-confinement libraries.

<a id="is.ars.zeugwart.PATH-001"></a>**is.ars.zeugwart.PATH-001** Before any system call, a request
path MUST pass a string pre-check and is otherwise refused with `-32003`: it MUST NOT be absolute;
MUST NOT exceed 4096 bytes, nor any component 255 bytes; MUST NOT contain NUL or a control
character (U+0000 to U+001F, U+007F); and MUST NOT contain an empty component (a leading, doubled
or trailing `/`) or a component `.` or `..`. The pre-check decides nothing else.

<a id="is.ars.zeugwart.PATH-002"></a>**is.ars.zeugwart.PATH-002** Roots MUST be open directory
descriptors, opened at start and on every reload with
`O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC`, with their `st_dev:st_ino` recorded.

<a id="is.ars.zeugwart.PATH-003"></a>**is.ars.zeugwart.PATH-003** Resolution MUST start from a
duplicate of the root descriptor and open one component at a time with
`openat(dirfd, component, O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | …)`, then `fstat` the result.
`O_NOFOLLOW_ANY` refuses a symlink at any component (`ELOOP`, answered `-32003`). Every
intermediate component MUST be a directory.

<a id="is.ars.zeugwart.PATH-004"></a>**is.ars.zeugwart.PATH-004** After each open the broker MUST
decide on the descriptor: refuse if `st_dev` differs from the root's (no crossing of a mount
point); refuse anything but a regular file or a directory (a FIFO can block even with
`O_NONBLOCK`); refuse a regular file with `st_nlink > 1` (hardlink escape). APFS clones are not
hardlinks and are unaffected.

<a id="is.ars.zeugwart.PATH-005"></a>**is.ars.zeugwart.PATH-005** For the directory it returns, whose ancestors include every directory it opened on
the way (each step is verified by [PATH-004](#is.ars.zeugwart.PATH-004)), the broker MUST walk `..` with `openat(fd, "..")` until it meets the root's `st_dev:st_ino`, and
refuse with `-32003` if it reaches `/` first, crosses a device, or exceeds 512 levels. This is
defence in depth under [PATH-003](#is.ars.zeugwart.PATH-003).

<a id="is.ars.zeugwart.PATH-006"></a>**is.ars.zeugwart.PATH-006** Operations on an entry MUST go
through its verified parent descriptor with single-component calls: `fstatat` with
`AT_SYMLINK_NOFOLLOW`, `mkdirat`, `unlinkat` and `renameat`. Directory entries listed by
`fs.list` are examined with `fstatat` and never opened.

<a id="is.ars.zeugwart.PATH-007"></a>**is.ars.zeugwart.PATH-007** Writes MUST be atomic and
descriptor-relative: resolve the parent through [PATH-003](#is.ars.zeugwart.PATH-003) to
[PATH-005](#is.ars.zeugwart.PATH-005); create a temporary name `.zeugwart-<random>` with
`O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY` and mode `0600`; set the final mode (`fchmod`)
before the first byte, so a `0600` file is never readable by others while it is written; write;
`fsync`; set the modification time (`futimens`) when requested; `renameat` over the target. The
temporary name MUST be removed on any failure.

<a id="is.ars.zeugwart.PATH-008"></a>**is.ars.zeugwart.PATH-008** The broker MUST normalise
nothing: no case folding and no Unicode normalisation. APFS resolves the spelling; the broker
compares `st_dev:st_ino`.

<a id="is.ars.zeugwart.PATH-009"></a>**is.ars.zeugwart.PATH-009** A root MUST NOT be `/`, `$HOME`,
any ancestor of `$HOME`, `/System/Volumes/Data` or `/private`; MUST NOT be or lie under `~/.ssh`,
`~/.claude`, `~/.config`, `~/Library/Keychains` or the broker's state directory; and MUST NOT lie
under `~/Library` unless it lies under `~/Library/Mobile Documents` (where iCloud Drive and the
iCloud containers of apps live). The check MUST compare the inode of the root and of each of its
ancestors with the inodes of these locations, resolved at start, never their spellings.

<a id="is.ars.zeugwart.PATH-012"></a>**is.ars.zeugwart.PATH-012** The locations of
[PATH-009](#is.ars.zeugwart.PATH-009) MUST be resolved following symlinks, so a symlinked
`~/.config` protects its target. A location that does not exist is skipped. A location that
exists but cannot be opened (`/`, `$HOME`, `~/Library`, one of the protected directories, or the
ancestors of `$HOME`) MUST make every root fail [PATH-009](#is.ars.zeugwart.PATH-009), logged at
start with the location as `~/…`. `~/Library/Mobile Documents` is the exception: when it cannot be
opened (no iCloud Drive grant) only the roots under `~/Library` fail
([is.ars.zeugwart.DEC-029](decisions/is.ars.zeugwart.DEC-029-review-fixes-fail-closed.md)).

<a id="is.ars.zeugwart.PATH-013"></a>**is.ars.zeugwart.PATH-013** A root MUST NOT contain the
resolved target of `~/.ssh`, `~/.claude`, `~/.config`, `~/Library/Keychains` or the broker's state
directory: a root whose inode is one of the directories above such a target (found by walking `..`
from the target, at start) fails [PATH-009](#is.ars.zeugwart.PATH-009) with "root contains a forbidden
location". This makes a symlinked location protect its target wherever the target lies
([PATH-012](#is.ars.zeugwart.PATH-012)); a target whose ancestors cannot be walked fails every root
as an unresolved location does
([is.ars.zeugwart.DEC-030](decisions/is.ars.zeugwart.DEC-030-review-round-2.md)).

<a id="is.ars.zeugwart.PATH-014"></a>**is.ars.zeugwart.PATH-014** A location of
[PATH-009](#is.ars.zeugwart.PATH-009) counts as absent only when nothing stands at its spelling
(`lstat` answers `ENOENT`). A dangling symlink there exists but cannot be opened, so it fails every
root as [PATH-012](#is.ars.zeugwart.PATH-012) says. The locations, their targets and the directories
above the targets ([PATH-013](#is.ars.zeugwart.PATH-013)) MUST be resolved at start and again on
every reload, so a symlink created, moved or repaired later is seen on the next `SIGHUP`
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.PATH-015"></a>**is.ars.zeugwart.PATH-015** What a symlink inside a location
of [PATH-009](#is.ars.zeugwart.PATH-009) leads to MUST be protected like the location: a linked
folder as by [PATH-009](#is.ars.zeugwart.PATH-009) and [PATH-013](#is.ars.zeugwart.PATH-013) (no
root at, under or above it), a linked file by its folder (no root at or above the folder). The
broker MUST walk each location's real folders without following a link, follow each link it finds
to its end, and walk a linked folder in turn; a target that lies inside a location already protected
adds nothing. A link that leads nowhere (`ENOENT`, `ENOTDIR`, `ELOOP`) MUST be skipped and logged, not fail every
root: there is no inode to protect, and a target created later is seen on the next reload
([PATH-014](#is.ars.zeugwart.PATH-014)); `ENOTDIR`, a target that runs through a file, is among them
because a client with write on a root can plant that file, and the owner's link would then fail every
root of every client ([is.ars.zeugwart.DEC-038](decisions/is.ars.zeugwart.DEC-038-review-run-5.md)). Inside a location of [PATH-017](#is.ars.zeugwart.PATH-017) itself, a folder that cannot be listed, a walk deeper than 512
levels, or a target that exists but cannot be identified MUST fail every root as an unresolved
location does; inside a folder that a link leads to, [PATH-018](#is.ars.zeugwart.PATH-018) bounds it ([is.ars.zeugwart.DEC-033](decisions/is.ars.zeugwart.DEC-033-links-inside-forbidden-locations.md)).

<a id="is.ars.zeugwart.PATH-016"></a>**is.ars.zeugwart.PATH-016** For the path of every location of
[PATH-009](#is.ars.zeugwart.PATH-009) and of every link of [PATH-015](#is.ars.zeugwart.PATH-015),
the broker MUST resolve the links on it hop by hop, at any component and protect the real folder holding each link it meets,
the first included, as [PATH-013](#is.ars.zeugwart.PATH-013) protects the folders above a target:
no root at or above such a folder. A folder inside a location already protected adds nothing; one
that cannot be identified MUST fail every root as an unresolved location does ([is.ars.zeugwart.DEC-035](decisions/is.ars.zeugwart.DEC-035-review-run-4.md)).

<a id="is.ars.zeugwart.PATH-017"></a>**is.ars.zeugwart.PATH-017** The locations whose links
[PATH-015](#is.ars.zeugwart.PATH-015) follows and whose paths [PATH-016](#is.ars.zeugwart.PATH-016)
resolves MUST be `~/.ssh`, `~/.claude`, `~/.config`, `~/Library/Keychains` and the broker's state
directory, and no other: the rest of `~/Library` is not walked, so what a link there leads to is not
protected (accepted, A8 of [FAIL-002](#is.ars.zeugwart.FAIL-002); [is.ars.zeugwart.DEC-036](decisions/is.ars.zeugwart.DEC-036-library-links-not-walked.md)).

<a id="is.ars.zeugwart.PATH-018"></a>**is.ars.zeugwart.PATH-018** A problem inside a folder that a link of
[PATH-015](#is.ars.zeugwart.PATH-015) leads to MUST NOT fail every root: a folder that cannot be listed, a walk
deeper than 512 levels, a link whose target cannot be identified and a path that cannot be examined are skipped and
logged. That folder is closed to every root by PATH-015 (no root at, under or above it), so the roots it can reach
are refused already, and a client that can change what lies in it, because it holds the folder in its root, only
costs itself that root. A name that is gone, or no longer a folder, when the walk reaches it is skipped in every
folder, as `fs.list` skips it. A problem with the owner's own material in a location of
[PATH-017](#is.ars.zeugwart.PATH-017) fails every root as before
([is.ars.zeugwart.DEC-040](decisions/is.ars.zeugwart.DEC-040-review-run-6.md)).

<a id="is.ars.zeugwart.PATH-010"></a>**is.ars.zeugwart.PATH-010** Roots MUST be spelled as their
real paths: [PATH-002](#is.ars.zeugwart.PATH-002) opens them with `O_NOFOLLOW_ANY`, so a spelling
through a symlink fails to open. (In the example deployment the iCloud Drive `Documents` folder
was a symlink into `~/Documents`; see Appendix A.)

<a id="is.ars.zeugwart.PATH-011"></a>**is.ars.zeugwart.PATH-011** A root that fails to open or
breaks [PATH-009](#is.ars.zeugwart.PATH-009) MUST be logged with its reason and skipped; the broker
MUST still serve the other roots, and `sys.selftest` reports the failure.

---

## 8. Client table

<a id="is.ars.zeugwart.TABLE-001"></a>**is.ars.zeugwart.TABLE-001** The client table MUST be the
file `clients.tsv` in the state directory, read at start and on `SIGHUP`. It MUST be read with
`O_NOFOLLOW_ANY`, be a regular file of at most 1 MiB, and be UTF-8.

<a id="is.ars.zeugwart.TABLE-002"></a>**is.ars.zeugwart.TABLE-002** On a reload whose table fails
to read or parse, the broker MUST keep the previous table and roots and log the error. On a
successful reload it MUST reopen every root.

<a id="is.ars.zeugwart.TABLE-003"></a>**is.ars.zeugwart.TABLE-003** The format MUST be
tab-separated, one row per client × capability × id, with the columns
`client, capability, id, target, verbs, caps` (the sixth MAY be absent). A first line whose first three columns are `client`, `capability` and `id` is a header; lines starting with `#` and blank lines are ignored. A parse error
names its line number.

<a id="is.ars.zeugwart.TABLE-004"></a>**is.ars.zeugwart.TABLE-004** `client` MUST consist of
letters, digits, `-` and `_` (it names a directory); `id` MUST NOT be empty; the triple
`client/capability/id` MUST be unique. [TABLE-009](#is.ars.zeugwart.TABLE-009) narrows the letters
and digits to ASCII.

<a id="is.ars.zeugwart.TABLE-005"></a>**is.ars.zeugwart.TABLE-005** For capability `fs`, `target`
MUST be absolute or start with `~/` (expanded to the broker's home; trailing slashes are
trimmed); `verbs` MUST be a comma-separated, non-empty subset of
`list, stat, read, write, mkdir, remove, rename`; `caps` MUST be comma-separated `key=value`
pairs from [FS-011](#is.ars.zeugwart.FS-011), with sizes written as a number or with the suffix
`KiB`, `MiB` or `GiB`. Write access is granted per root, never by default.

<a id="is.ars.zeugwart.TABLE-006"></a>**is.ars.zeugwart.TABLE-006** For capability `events`, `id`
MUST be `calendar` or `reminders`, `target` is `-`, `verbs` MUST be exactly `list` (calendar) or
`list`, `write` or both (reminders, [TABLE-010](#is.ars.zeugwart.TABLE-010)), and `caps` MAY
be `days<=N` (calendar, 1 to 14, default 14) or `due_days<=N` (reminders, 0 to 30, default 30).

<a id="is.ars.zeugwart.TABLE-007"></a>**is.ars.zeugwart.TABLE-007** Any other capability, verb or
cap key MUST be a parse error.

<a id="is.ars.zeugwart.TABLE-008"></a>**is.ars.zeugwart.TABLE-008** Two different spellings of
`client` that are equal once lowercased, or equal as Unicode canonical equivalents, MUST be a parse
error: the client name is a directory on a volume that ignores case and normalisation, and two such
names would share one socket
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.TABLE-009"></a>**is.ars.zeugwart.TABLE-009** `client` MUST consist of the
ASCII letters `A`–`Z` and `a`–`z`, the digits `0`–`9`, `-` and `_`; any other scalar MUST be a
parse error. The state volume's case folding covers more than lowercasing (`ſ` and `s`, `ς` and
`σ`, `µ` and `μ` name one directory), so a wider set could fold two names into one socket unseen
by [TABLE-008](#is.ars.zeugwart.TABLE-008); for ASCII names lowercasing is the volume's whole fold
([is.ars.zeugwart.DEC-032](decisions/is.ars.zeugwart.DEC-032-review-round-4.md)).

<a id="is.ars.zeugwart.TABLE-010"></a>**is.ars.zeugwart.TABLE-010** On the `reminders` row, verb
`write` grants `reminders.add` and nothing else (its `match` needs `list` too,
[EVT-010](#is.ars.zeugwart.EVT-010)); `list` grants `reminders.list` and
`reminders.completed`. Neither implies the other, and `clients.example.tsv` MUST NOT grant `write`
on an `events` row: an install grants it in its own table ([is.ars.zeugwart.DEC-037](decisions/is.ars.zeugwart.DEC-037-reminders-write.md)).

<a id="is.ars.zeugwart.TABLE-011"></a>**is.ars.zeugwart.TABLE-011** A size in `caps` that does not fit in 63 bits
(a number, or a number times its unit) MUST be a parse error that names its line, as a size that is not a number is;
reading the table MUST NOT trap ([is.ars.zeugwart.DEC-043](decisions/is.ars.zeugwart.DEC-043-council-round-8.md)).

Example, as shipped in `clients.example.tsv` (columns separated by one tab):

```
client	capability	id	target	verbs	caps
agent	fs	notes	~/Documents/notes	list,stat,read,write,mkdir,remove,rename	
agent	fs	vault	~/Library/Mobile Documents/iCloud~md~obsidian/Documents/vault	list,stat,read,write,mkdir,remove,rename	
agent	fs	archive	~/Documents/archive	list,stat,read,write,mkdir,remove,rename	max_write_bytes=256MiB,max_entries=100000,max_root_bytes=50GiB
agent	events	calendar	-	list	days<=14
agent	events	reminders	-	list	due_days<=30
```

`vault` stands for any iCloud app container (here an Obsidian vault). `max_entries=100000` on the
archive row is there because a mirror lists each directory in one call and an archive directory
can outgrow the 10 000 default.

---

## 9. Client side: CLI, mirror and callers

### 9.1 CLI

<a id="is.ars.zeugwart.CLI-001"></a>**is.ars.zeugwart.CLI-001** `zeugwart-cli` MUST provide:
`ping`, `whoami`, `selftest`, `fs ls|stat|cat|put|rm|mkdir|mv`, `mirror`, `events list [--days N]
[--render-days M]`, `reminders list [--due N] [--skip-repeating]`, `reminders add`,
`reminders completed` ([CLI-010](#is.ars.zeugwart.CLI-010)), `audit tail [N]` and
`raw <method> [<json-params>]`. Targets are written `<root>:<path>`.

<a id="is.ars.zeugwart.CLI-002"></a>**is.ars.zeugwart.CLI-002** The CLI MUST connect as the client
named by `--client`, else the environment variable `ZEUGWART_CLIENT`, else the admin client.

<a id="is.ars.zeugwart.CLI-003"></a>**is.ars.zeugwart.CLI-003** The CLI MUST exit non-zero on any
failure (1 for a failed request or connection, 2 for a usage error), so callers can fall back.
Its response timeouts MUST be: `ping` 2 s, `events list` and `reminders list` 30 s,
`reminders add` 90 s (up to three EventKit steps of 25 s), `mirror` 120 s per request, everything
else 60 s. `zeugwart selftest` waits 90 s.

<a id="is.ars.zeugwart.CLI-009"></a>**is.ars.zeugwart.CLI-009** `zeugwart selftest` MUST wait up to
60 s for the admin client's socket while it does not exist yet or refuses the connection, saying so
once on stderr, before its 90 s for the answer begins: run right after `register` (GRANT-004), the
agent is still loading its client table, and its first Files & Folders prompts can hold it there.

<a id="is.ars.zeugwart.CLI-004"></a>**is.ars.zeugwart.CLI-004** The CLI MUST read local files and
directories descriptor-relative with `O_NOFOLLOW_ANY`, as the broker does, and MUST resolve a
relative local path against the kernel's working directory, never `$PWD`.

<a id="is.ars.zeugwart.CLI-005"></a>**is.ars.zeugwart.CLI-005** `fs cat` MUST read in chunks of at
most 16 MiB; `fs put` writes one file in one `fs.write`.

<a id="is.ars.zeugwart.CLI-006"></a>**is.ars.zeugwart.CLI-006** `events list` and
`reminders list` MUST print a human-readable rendering of the records (one `## <date> <weekday>`
block per day, or one `## <list> (<n> items)` block per list), and with `--json` the records
themselves. `--render-days M` marks the days from day M onwards as fetched for verification only,
below a fixed marker line; today's timed events that already ended are omitted and counted in a
note on standard error. Unit tests pin the format.

<a id="is.ars.zeugwart.CLI-007"></a>**is.ars.zeugwart.CLI-007** `audit tail [N]` MUST print the
last N rows (default 20) of the live audit file, read from its last MiB.

<a id="is.ars.zeugwart.CLI-008"></a>**is.ars.zeugwart.CLI-008** The CLI's text output (the
`events list` and `reminders list` renderings, `fs ls` names, `audit tail` rows, and every message
on stderr, mirror failures included) MUST escape the scalars of
[AUDIT-013](#is.ars.zeugwart.AUDIT-013) other than tab and newline, as that requirement writes them,
so names from a calendar invitation or a shared folder cannot drive the terminal. `--json` output
and `fs cat` are unchanged
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.CLI-010"></a>**is.ars.zeugwart.CLI-010** `reminders add --title T [--list L]
[--notes N] [--match S] [--arrive LAT,LON[,RADIUS] | --leave LAT,LON[,RADIUS]] [--location-title X]`
MUST send `reminders.add` (`--arrive` is proximity `enter`, `--leave` is `leave`; the location
title defaults to `LAT,LON`) and print `<existing|created>\t<id>\t<list>\t<title>`.
`reminders completed --since ISO [--list L]` MUST send `reminders.completed` and print one
`<completed_at>\t<id>\t<list>\t<title>` line per row, `completed_at` as ISO 8601 in the local
zone. A tab or line break inside a field is printed as a space, and the rest of
[CLI-008](#is.ars.zeugwart.CLI-008) applies; `--json` prints the records.

### 9.2 Mirror

`zeugwart-cli mirror <local-dir> <root>[:<sub>] [--delete] [--exclude NAME]... [--checksum] [-v]`
is the one composite command: it makes a broker root (or a directory under it) a copy of a local
directory, with rsync's quick check.

<a id="is.ars.zeugwart.MIRROR-001"></a>**is.ars.zeugwart.MIRROR-001** The mirror MUST list the
remote tree first (recursively, through `fs.list`); a failure of that listing MUST fail the run
(non-zero exit), so the caller falls back. A `-32005` on a not-yet-existing `sub` directory counts
as an empty tree.

<a id="is.ars.zeugwart.MIRROR-002"></a>**is.ars.zeugwart.MIRROR-002** The mirror MUST walk the local
tree descriptor-relative and never follow a local symlink. Symlinks and other non-regular entries
are skipped and counted (`skipped_symlinks`); entries on another device are skipped and counted
(`skipped_other`).

<a id="is.ars.zeugwart.MIRROR-003"></a>**is.ars.zeugwart.MIRROR-003** `--exclude NAME` MUST match a
basename at any depth, on both the local and the remote tree, so an excluded remote entry is
neither compared nor deleted.

<a id="is.ars.zeugwart.MIRROR-004"></a>**is.ars.zeugwart.MIRROR-004** Directories MUST be created
in pre-order, parents first, one level per `fs.mkdir`; a missing `sub` path is created prefix by
prefix.

<a id="is.ars.zeugwart.MIRROR-005"></a>**is.ars.zeugwart.MIRROR-005** Quick check: a file whose
size, `mtime_ns` and permission bits are equal on both sides MUST count as unchanged and not be
read. Any other file MUST be written with `fs.write` carrying the local `mtime_ns` and `mode`, so
the next run is quick again and the broker path and an `rsync -a` fallback agree on what is
current.

<a id="is.ars.zeugwart.MIRROR-006"></a>**is.ars.zeugwart.MIRROR-006** With `--checksum` the mirror
MUST compare, for every file whose size matches, the content through `fs.read` in chunks of at
most 16 MiB; equal content counts as unchanged whatever the mtime, and only a content difference
is written. This is the verification mode.

<a id="is.ars.zeugwart.MIRROR-007"></a>**is.ars.zeugwart.MIRROR-007** A local file larger than
64 MiB (one frame) MUST be skipped and counted (`skipped_oversize`) with a log line naming it; the
remote copy, if any, MUST be left as it is, and the skip alone MUST NOT fail the run.

<a id="is.ars.zeugwart.MIRROR-008"></a>**is.ars.zeugwart.MIRROR-008** With `--delete` the mirror
MUST remove remote files absent locally, then remote directories absent locally, deepest first.
Without `--delete` it removes nothing.

<a id="is.ars.zeugwart.MIRROR-009"></a>**is.ars.zeugwart.MIRROR-009** The mirror MUST print one
summary line
`written= unchanged= mkdir= removed= skipped_symlinks= skipped_other= skipped_oversize= failures=`
and exit 1 if any per-file operation failed, else 0.

### 9.3 Callers: try the broker, then fall back

<a id="is.ars.zeugwart.CALLER-001"></a>**is.ars.zeugwart.CALLER-001** A caller that moves to the
broker SHOULD try the broker first and, on any failure, run the path it used before, and report
which path ran.

<a id="is.ars.zeugwart.CALLER-002"></a>**is.ars.zeugwart.CALLER-002** "Any failure" MUST include a
non-zero exit of the CLI, among them `sys.ping` not answering within 2 s.

<a id="is.ars.zeugwart.CALLER-003"></a>**is.ars.zeugwart.CALLER-003** The report MUST be a metric
or a log line of the caller's choice that names the job and the path taken (`broker` or
`fallback`). A caller SHOULD report both values on every run (1 for the path taken, 0 for the
other), so a count of days per path has no stale series.

<a id="is.ars.zeugwart.CALLER-004"></a>**is.ars.zeugwart.CALLER-004** An operator SHOULD keep
every fallback path until an exit criterion of their choice is met (the example deployment used
seven consecutive days on the broker path for every job).

<a id="is.ars.zeugwart.CALLER-005"></a>**is.ars.zeugwart.CALLER-005** A broker path and its
fallback SHOULD apply the same exclusions, so the two do not disagree about which names belong in
the destination.

A sketch of the pattern, in shell:

```sh
if zeugwart-cli ping >/dev/null 2>&1 &&
   zeugwart-cli mirror "$SRC" vault --delete --exclude .git; then
  report job=notes path=broker
else
  report job=notes path=fallback
  run_previous_path          # e.g. leave a marker for a granted context to pick up
fi
```

---

## 10. Failure catalogue

### 10.1 Defended

<a id="is.ars.zeugwart.FAIL-001"></a>**is.ars.zeugwart.FAIL-001** Version 1 MUST defend against the
following classes, by the means listed:

| Class | Defence |
|---|---|
| Path traversal, prefix collision | no string decision; descriptor-relative `openat` from a root descriptor; absolute paths and `..` refused before any system call ([PATH-001](#is.ars.zeugwart.PATH-001), [PATH-003](#is.ars.zeugwart.PATH-003)) |
| Symlink and hardlink escape | `O_NOFOLLOW_ANY` on every open; `st_nlink > 1` refused for files ([PATH-003](#is.ars.zeugwart.PATH-003), [PATH-004](#is.ars.zeugwart.PATH-004)) |
| Check-then-use race | operate on the opened descriptor; `fstat` after open; atomic temporary-plus-rename writes ([PATH-004](#is.ars.zeugwart.PATH-004), [PATH-007](#is.ars.zeugwart.PATH-007)) |
| Case-insensitive APFS and Unicode spellings | decisions on `st_dev:st_ino`, no normalisation ([PATH-008](#is.ars.zeugwart.PATH-008)) |
| Archive extraction | no archive verb ([SCOPE-003](#is.ars.zeugwart.SCOPE-003)) |
| Token leakage | no bearer token on the local hop; identity from the kernel ([AUTH-002](#is.ars.zeugwart.AUTH-002), [AUTH-004](#is.ars.zeugwart.AUTH-004)); a peer of another uid closed at the accept ([AUTH-009](#is.ars.zeugwart.AUTH-009)); state and client directories checked, not trusted ([AUTH-007](#is.ars.zeugwart.AUTH-007), [AUTH-008](#is.ars.zeugwart.AUTH-008)) |
| Over-broad roots | enumerated roots per client; `/`, `$HOME` and its ancestors, secrets directories and `~/Library` outside Mobile Documents refused at start ([PATH-009](#is.ars.zeugwart.PATH-009); a root containing the target of a symlinked secrets directory too, [PATH-013](#is.ars.zeugwart.PATH-013); a dangling one fails closed and all are resolved again on reload, [PATH-014](#is.ars.zeugwart.PATH-014); what a link inside one leads to is protected too, [PATH-015](#is.ars.zeugwart.PATH-015), and so is every folder on its chain, [PATH-016](#is.ars.zeugwart.PATH-016); the walk covers the five secret locations, not the rest of `~/Library`, A8 and [PATH-017](#is.ars.zeugwart.PATH-017)) |
| Authentication on localhost | Unix sockets only; no TCP listener ([SCOPE-004](#is.ars.zeugwart.SCOPE-004)) |
| Audit gaps | append-only, written before the act, fail-closed, outside every root, bounded rows ([AUDIT-002](#is.ars.zeugwart.AUDIT-002), [AUDIT-006](#is.ars.zeugwart.AUDIT-006)) |
| The privileged helper as the target | few verbs, no execute, spawns nothing ([SCOPE-003](#is.ars.zeugwart.SCOPE-003), [LANG-008](#is.ars.zeugwart.LANG-008)); client pinning is the version 2 upgrade (A1) |
| Resource exhaustion | `O_NONBLOCK`, type check after open, size, entry and rate caps, a byte budget per root ([FS-020](#is.ars.zeugwart.FS-020)), no mount crossing ([FS-011](#is.ars.zeugwart.FS-011), [FS-012](#is.ars.zeugwart.FS-012), [PATH-004](#is.ars.zeugwart.PATH-004)); per-client and total connection caps, idle timeout, no SIGPIPE ([WIRE-014](#is.ars.zeugwart.WIRE-014) to [WIRE-017](#is.ars.zeugwart.WIRE-017)); read and write deadlines ([WIRE-020](#is.ars.zeugwart.WIRE-020)); a nesting bound and a value count before decoding ([WIRE-018](#is.ars.zeugwart.WIRE-018), [WIRE-022](#is.ars.zeugwart.WIRE-022)); framing linear in the line ([WIRE-019](#is.ars.zeugwart.WIRE-019)); the 10 s dataless bound is not implemented ([FS-014](#is.ars.zeugwart.FS-014)) |

### 10.2 Accepted

<a id="is.ars.zeugwart.FAIL-002"></a>**is.ars.zeugwart.FAIL-002** Version 1 accepts the following
risks, each with its reason and the change that would close it:

| Id | Accepted | Why | Closes with |
|---|---|---|---|
| A1 | No code-signature check of the peer: any process of the broker's user may use any client's socket | the client and the broker share one user; equals a terminal grant; the code-signature check deserves its own module and test pass | the version 2 identity layer ([AUTH-006](#is.ars.zeugwart.AUTH-006)), before a second client on the same host |
| A2 | The broker trusts its own configuration: a process of the user that edits `clients.tsv` and sends `SIGHUP` widens the roots (neither is audited) | same trust domain as A1; the table is a file the operator can keep under version control | root changes only through an admin verb pinned to an admin identity, or a table owned by another uid |
| A3 | A hardlink created inside a root after a file was opened is not detected on later reads of that descriptor | the check runs per open, and descriptors are short-lived | not planned; re-check `st_nlink` on `fs.read` if descriptors are ever kept open |
| A4 | Base64 content costs a third more bytes and holds the request in memory | payloads are small; caps bound the worst case | a binary side channel, if measured need appears |
| A5 | The audit log is readable and writable by the user (tamper-resistant by location, not tamper-evident); a client at the rate cap can flush the rotated history in minutes | single-owner Mac; the point is that a client cannot edit it through the protocol | forwarding rows to an off-host log store |
| A6 | The broker is not sandboxed | the audit-token check planned for version 2 is reported not to work from a sandboxed server, and a sandbox would move root selection to security-scoped bookmarks, a different design | revisit only if the platform requires it |
| A7 | A file larger than 64 MiB cannot be written through the broker: one JSON line bounds `fs.write`, so a `max_write_bytes` above it is unreachable; the mirror skips such a file ([MIRROR-007](#is.ars.zeugwart.MIRROR-007)) | in the example deployment the one such file was a reinstallable bundled binary, excluded from the archive on both paths | a chunked or streaming `fs.write`/`fs.read` (offset and append under the same audit row, or the binary side channel), so the limit becomes a client cap ([LATER-006](#is.ars.zeugwart.LATER-006)) |
| A8 | What a link inside `~/Library` outside `~/Library/Keychains` leads to is not protected: a root on the folder it leads to is served, so a client that may write there can change what is read through the link, such as a login job in `~/Library/LaunchAgents` ([PATH-017](#is.ars.zeugwart.PATH-017)) | a client cannot make such a link (no root lies under `~/Library` outside Mobile Documents, [PATH-009](#is.ars.zeugwart.PATH-009)); the owner or an app makes it. A walk of `~/Library` meets folders that macOS closes to a process without Full Disk Access, and a folder the walk cannot list fails every root ([PATH-015](#is.ars.zeugwart.PATH-015)); Full Disk Access belongs in a separate bundle ([LATER-004](#is.ars.zeugwart.LATER-004)) | a walk of `LaunchAgents`, `Preferences` and `Application Support` with its own rule for a folder it cannot list, as its own decision |
| A9 | `reminders.add` with `match` looks through every open reminder on the target list, not only those inside the row's `due_days`, and answers a hit's stored title and id ([EVT-010](#is.ars.zeugwart.EVT-010); [is.ars.zeugwart.DEC-039](decisions/is.ars.zeugwart.DEC-039-match-unbounded.md)) | the verb needs `list` on the row as well as `write`, no example row grants `write` ([TABLE-010](#is.ars.zeugwart.TABLE-010)), a guess shows one title and every miss files a visible reminder; a cap would hide the owner's own undated reminders from the retry check that `match` exists for | a lookup bounded by the row's cap, if a client that holds `list` and `write` ever should not see reminders past its horizon |
| A10 | A client that holds `rename` can move an owner folder that holds an owner symlink into a folder that a link in a secret location leads to; the walk then follows that symlink ([PATH-015](#is.ars.zeugwart.PATH-015)) and every root at or below the symlink's target is refused until the folder is put back: one root when the target lies inside one root, every root under `~/Projects` or under the home folder when the link points there ([PATH-018](#is.ars.zeugwart.PATH-018); [is.ars.zeugwart.DEC-040](decisions/is.ars.zeugwart.DEC-040-review-run-6.md), reworded by [is.ars.zeugwart.DEC-042](decisions/is.ars.zeugwart.DEC-042-review-run-7.md)) | it needs an owner symlink that leads to a wide folder, which the owner made; the moving client's own root is refused too and cannot undo it; the log names the refused root and its reason, not the link; nothing is disclosed | a walk that adds no protection for links found below a folder that a link leads to, if that refusal ever costs more than the protection is worth |
| A11 | A request line costs the broker about 3.5 times its size in memory before it is decoded, rate-limited or audited (measured: a 32 MiB line took 112 MiB at peak); with 96 MiB per line and 32 connections per client that is about 336 MiB per connection and about 10 GiB for one client; the audit row of a request with a path of that size adds about three scans of it and an escaped copy of it, after the rate limit (not measured; council 2026-12-06, F5) | the 600 s idle deadline and the per-connection line cap bound it; the owner sees the memory in the process list ([is.ars.zeugwart.DEC-040](decisions/is.ars.zeugwart.DEC-040-review-run-6.md), reworded by [is.ars.zeugwart.DEC-042](decisions/is.ars.zeugwart.DEC-042-review-run-7.md)) | a byte budget per client and for the broker, counted before decode |
| A12 | `events.list`, `reminders.list` and `reminders.completed` have no byte cap on the reply; a store whose reply passes 96 MiB makes those reads fail for the client ([is.ars.zeugwart.DEC-040](decisions/is.ars.zeugwart.DEC-040-review-run-6.md)) | the row's `days` and `due_days` bounds and the 200-row cap of `reminders.completed` limit the usual case; the client's own line cap refuses the rest; a failure, not a disclosure | a byte cap on those replies with a refusal that names it |
| A13 | A root's byte budget ([FS-020](#is.ars.zeugwart.FS-020)) counts the disk space (blocks of 4096 bytes) its root may take; it does not stop a root without a budget, files that other programs write, empty files and folders (inodes and metadata, no data blocks), or roots whose budgets add up to more than the volume holds from filling the volume that holds the audit log. The count is taken at open and reload, so a change outside the broker, a concurrent write to one name and the temp file of a write in flight are not seen until the next reload ([is.ars.zeugwart.DEC-041](decisions/is.ars.zeugwart.DEC-041-root-byte-budget.md), counted in blocks since [is.ars.zeugwart.DEC-042](decisions/is.ars.zeugwart.DEC-042-review-run-7.md)) | the owner sets the numbers and sees a full disk; recovery is deleting files, no restart (VM check, `docs/reviews/2026-12-06-vm-leads-check.md`); a free-space floor was offered and not chosen | a free-space floor on writes, or a measure on every write |
| A14 | A client that creates and removes a name that an owner link in a secret location points at can make a reload refuse every root of every client, if the removal falls between the broker's read of the link and its reopen of the folder; the outage lasts until the owner's next reload, and the client's own root is refused too ([PATH-015](#is.ars.zeugwart.PATH-015), [PATH-018](#is.ars.zeugwart.PATH-018); [is.ars.zeugwart.DEC-042](decisions/is.ars.zeugwart.DEC-042-review-run-7.md)) | it needs an owner link that dangles into that client's root, a reload that the owner starts, and about three thousand operations inside one window (reproduced once in 128 reloads); a reload without churn clears it; nothing is disclosed | a retry of the reopen when the folder was seen a moment before, if the outage is ever seen outside a test |
| A15 | Four small deviations the council of 2026-12-06 found and the owner accepted ([is.ars.zeugwart.DEC-043](decisions/is.ars.zeugwart.DEC-043-council-round-8.md)): the connection total passes the 64-descriptor reserve of [WIRE-017](#is.ars.zeugwart.WIRE-017) when the descriptor limit is below 96; an inode above 2^63-1 is reported clamped; a name that is not valid UTF-8 is invisible to `fs.list` and the mirror; `eof` of `fs.read` comes from the size seen at resolution and is advisory | the broker raises the limit to `OPEN_MAX`; APFS inodes stay far below 2^63; the other two touch only entries a client cannot name or a file that changes under it | a check of the limit at start, an error instead of a clamp, a lossless name |

---

## 11. Designed for later

None of the following is built. Each is a place the version 1 design leaves room for.

<a id="is.ars.zeugwart.LATER-001"></a>**is.ars.zeugwart.LATER-001** More clients MUST be added as
rows with their own roots and their own socket `clients/<name>/sock`, without code changes. A
later identity column per socket (`peer-uid`, `code-signature`, `token-file`, `oauth`) MAY select
the identity check per client. A container client, where the peer uid the broker sees is the
container runtime's forwarder and not the client, SHOULD authenticate with a scoped token read
from a file mounted into the container, never from argv or the environment. Whether a host Unix
socket can be mounted into the container is to be verified per runtime; if not, a listener bound
only to the container-facing address, token-authenticated, that refuses any request carrying an
`Origin` or `Referer` header, is the fallback. A published port MUST NOT be used.

<a id="is.ars.zeugwart.LATER-002"></a>**is.ars.zeugwart.LATER-002** Remote clients MAY reach the
same methods through an HTTPS front, as an MCP server with OAuth 2.1. A front reachable from a
hosted assistant needs a public endpoint, which is a separate security decision; nothing in
version 1 is shaped against it, because the transport sits behind the framing.

<a id="is.ars.zeugwart.LATER-003"></a>**is.ars.zeugwart.LATER-003** Non-file capabilities MUST
follow the shape of `events`: their own method prefix, their own rows, their own grants on the
broker's identity. Mail over Apple Events is the next candidate (one Automation grant), with the
broker's own timeout bounding a hanging scripting bridge.

<a id="is.ars.zeugwart.LATER-004"></a>**is.ars.zeugwart.LATER-004** Capabilities that live on
category grants, Calendars, Reminders and Automation SHOULD stay in one bundle, one process, one
client table and one audit log: every additional identity is another set of grants to keep
stable, and the per-client view of what a client may do should stay in one place. A capability
that needs Full Disk Access SHOULD live in a separate bundle with its own identity and socket: a
process with Full Disk Access that also serves file roots has nothing but the root table between a
client and every protected store. A separate executable inside the same bundle is not enough, since
the bundle's grant covers every executable in it.

<a id="is.ars.zeugwart.LATER-005"></a>**is.ars.zeugwart.LATER-005** An agent's own built-in file
tools are out of reach of any socket design. The options are a stable code identity for the agent
binary, keeping the agent off protected paths, or a mount transport (FUSE, FSKit, loopback NFS or
WebDAV), which gives up per-client identity.

<a id="is.ars.zeugwart.LATER-006"></a>**is.ars.zeugwart.LATER-006** A chunked or streaming
`fs.write`/`fs.read`, or a binary side channel, SHOULD replace the 64 MiB frame as the per-file
bound (closes A7, and A4 if the side channel is the route).

---

## 12. Audit

<a id="is.ars.zeugwart.AUDIT-001"></a>**is.ars.zeugwart.AUDIT-001** The audit log MUST be one
append-only file, `~/Library/Logs/<bundle id>/audit.tsv`, outside every root (guaranteed by
[PATH-009](#is.ars.zeugwart.PATH-009), since it lies under `~/Library`), opened at start with
`O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW_ANY` and mode `0600`.

<a id="is.ars.zeugwart.AUDIT-002"></a>**is.ars.zeugwart.AUDIT-002** Every audited request MUST
write a `start` row and `fsync` it before the operation runs. If that row cannot be written, the
request MUST fail with `-32004` and nothing is performed.

<a id="is.ars.zeugwart.AUDIT-003"></a>**is.ars.zeugwart.AUDIT-003** After the operation the broker
MUST write a completion row with the same `ts_ns` as the start row, the result (`ok` or the error
label of [WIRE-009](#is.ars.zeugwart.WIRE-009)), and `dev`, `ino`, `bytes` and `errno` where they
apply. A failed completion row is logged to the agent's standard error and does not change the
response. (The original design had one row per request; it cannot hold the result before the act.)

<a id="is.ars.zeugwart.AUDIT-004"></a>**is.ars.zeugwart.AUDIT-004** The columns MUST be
`ts_ns, client, method, root_id, path_as_requested, dev, ino, bytes, result, errno`, tab-separated,
with `-` for an absent value. `bytes` is the content length read or written, or the number of
entries or records returned.

<a id="is.ars.zeugwart.AUDIT-005"></a>**is.ars.zeugwart.AUDIT-005** The row MUST record the request
as sent, before any validation: `root_id` is the `root` parameter (`calendar` for `events.list`,
`reminders` for the `reminders.*` methods); `path_as_requested` is `path`, else `from`
([AUDIT-014](#is.ars.zeugwart.AUDIT-014) for reminders); for `fs.rename` it
is `<from> -> <to>`. A refused path is logged as requested.

<a id="is.ars.zeugwart.AUDIT-006"></a>**is.ars.zeugwart.AUDIT-006** Every client-supplied field MUST
be escaped per Unicode scalar (every control scalar U+0000 to U+001F, U+007F, U+0085, U+2028 and
U+2029 becomes a visible `\xNN`, and `\` is doubled) and bounded (method 64 bytes, client, root and
result 255, path 4096), cut at a scalar boundary with a `…[+N bytes]` marker, so a row is under
5 KiB whatever the request and cannot be split or forged. [AUDIT-013](#is.ars.zeugwart.AUDIT-013) adds
scalars to the escape and fixes its width, U+2028 and U+2029 included.

<a id="is.ars.zeugwart.AUDIT-007"></a>**is.ars.zeugwart.AUDIT-007** Before every row the broker
MUST check that its open descriptor is still the file named `audit.tsv` (same inode). If the file
was moved, removed or replaced, the broker MUST reopen (create) it first; if that fails, the
request fails with `-32004`.

<a id="is.ars.zeugwart.AUDIT-008"></a>**is.ars.zeugwart.AUDIT-008** The broker itself MUST rotate
the log: when the live file reaches 32 MiB it is renamed `audit.tsv.<ts_ns>` and a new one opened.
The three newest rotated generations MUST be kept and older ones unlinked, right after each
rotation and once at start, so the log never exceeds 32 MiB × 4 = 128 MiB. Only names of the form
`audit.tsv.<decimal digits>` count as generations; any other file in the directory is never
touched. A failed prune MUST fail the request with `-32004`. See the decision record on audit
rotation in [`docs/decisions/`](decisions/).

<a id="is.ars.zeugwart.AUDIT-009"></a>**is.ars.zeugwart.AUDIT-009** Not audited: `sys.ping`;
requests on the socket of a client with no rows ([AUTH-005](#is.ars.zeugwart.AUTH-005)); requests
refused by the rate limit; lines that are not valid requests. A peer refused for its uid is
audited with one row ([AUTH-002](#is.ars.zeugwart.AUTH-002); at the accept, method `connect`,
[AUTH-009](#is.ars.zeugwart.AUTH-009)).

<a id="is.ars.zeugwart.AUDIT-010"></a>**is.ars.zeugwart.AUDIT-010** A row MUST record only what the
client sent and, on success, the `dev:ino` of the entry inside the root; no resolved location
outside a root ever appears in the log.

<a id="is.ars.zeugwart.AUDIT-011"></a>**is.ars.zeugwart.AUDIT-011** A request whose
`path_as_requested`, escaped as in [AUDIT-006](#is.ars.zeugwart.AUDIT-006), would exceed the
4096-byte bound MUST NOT be performed: its start row is written cut, as [AUDIT-006](#is.ars.zeugwart.AUDIT-006)
says, and the request is answered `-32602`, so every performed request has rows that name all it
acted on ([is.ars.zeugwart.DEC-030](decisions/is.ars.zeugwart.DEC-030-review-round-2.md)).

<a id="is.ars.zeugwart.AUDIT-012"></a>**is.ars.zeugwart.AUDIT-012** In an `fs.rename` row,
`<from>` and `<to>` MUST each be escaped on its own as in [AUDIT-006](#is.ars.zeugwart.AUDIT-006),
with `>` (U+003E) escaped as `\x3e` as well, before they are joined with ` -> `; the separator is
then the only literal ` -> ` in the field, and the row parses back into the two names sent. When
the joined field would not fit, each side is cut to half the bound
([AUDIT-011](#is.ars.zeugwart.AUDIT-011) refuses such a request)
([is.ars.zeugwart.DEC-030](decisions/is.ars.zeugwart.DEC-030-review-round-2.md)).

<a id="is.ars.zeugwart.AUDIT-013"></a>**is.ars.zeugwart.AUDIT-013** The escape of
[AUDIT-006](#is.ars.zeugwart.AUDIT-006) MUST also cover the C1 controls U+0080 to U+009F and the
bidirectional controls U+061C, U+200E, U+200F, U+202A to U+202E and U+2066 to U+2069, and MUST be
fixed-width: `\xNN` with two hex digits for a scalar up to U+00FF, `\u{N}` for one above (U+2028,
U+2029 and the bidirectional controls), so an escape never runs into the text after it. Other
scalars are written as themselves
([is.ars.zeugwart.DEC-031](decisions/is.ars.zeugwart.DEC-031-review-round-3.md)).

<a id="is.ars.zeugwart.AUDIT-014"></a>**is.ars.zeugwart.AUDIT-014** For `reminders.add`,
`path_as_requested` MUST be the `title` parameter, so every reminder the broker creates has a row
naming it; for `reminders.completed` it MUST be `since=<since>`. `bytes` is 1 for a created
reminder and 0 for a `match` hit; for `reminders.completed` it is the number of rows
([is.ars.zeugwart.DEC-037](decisions/is.ars.zeugwart.DEC-037-reminders-write.md)).

<a id="is.ars.zeugwart.AUDIT-015"></a>**is.ars.zeugwart.AUDIT-015** A request whose `params` are not an object
MUST be audited like any request that is refused: after the rate limit, a `start` row with `-` for root and path, a
completion row `invalid_params`, and the answer `-32602`. `sys.ping` stays unaudited and gets the same answer
([is.ars.zeugwart.DEC-043](decisions/is.ars.zeugwart.DEC-043-council-round-8.md)).

The agent's diagnostic log, `~/Library/Logs/<bundle id>/stderr.log`, records start, table loads,
skipped roots and failures; it is not the audit log.

---

## 13. Language and code rules

The rationale and the measurements behind these rules are in
[`docs/design/language.md`](design/language.md) (cited as "language note §6.x").

<a id="is.ars.zeugwart.LANG-001"></a>**is.ars.zeugwart.LANG-001** The code MUST be Swift in Swift 6
language mode with strict memory safety (SE-0458), all warnings as errors (SE-0443), and the
upcoming features `ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility` and
`NonisolatedNonsendingByDefault`. The package MUST NOT use `-Ounchecked`,
`-enforce-exclusivity=unchecked`, Swift 5 language mode, `.defaultIsolation(MainActor)` or
`unsafeFlags`. The release build is `swift build -c release`; the minimum platform is macOS 15.

<a id="is.ars.zeugwart.LANG-002"></a>**is.ars.zeugwart.LANG-002** Only the module `ZeugwartSys` MAY
contain `unsafe` code, `@unchecked Sendable`, `nonisolated(unsafe)`, `unowned(unsafe)` or unsafe
pointers (gate 1). It holds the Darwin calls, EventKit, ServiceManagement and, later, Security.

<a id="is.ars.zeugwart.LANG-003"></a>**is.ars.zeugwart.LANG-003** File descriptors MUST be owned by
a noncopyable type (`OwnedFD: ~Copyable`, SE-0390) that closes in `deinit`, is borrowed into calls
and releases its raw number only to a C call that takes ownership. A double close, a use after
consume and an implicit copy MUST fail to compile (the compile-fail checks run with the gates).

<a id="is.ars.zeugwart.LANG-004"></a>**is.ars.zeugwart.LANG-004** No path-string file API
(`FileManager`, `URL(fileURLWithPath:)`, `fopen`, `open`, `stat`, `realpath`,
`FileDescriptor.open` and the like) MAY appear outside `ZeugwartSys/Paths.swift`, which holds
every `openat` (gate 2). The one sanctioned absolute-path entry point opens root, state and log
directories with `O_NOFOLLOW_ANY`.

<a id="is.ars.zeugwart.LANG-005"></a>**is.ars.zeugwart.LANG-005** EventKit, CoreLocation (for the
point of a location alarm), ServiceManagement and Security MUST be imported only in `ZeugwartSys`, and the forbidden package settings of
[LANG-001](#is.ars.zeugwart.LANG-001) MUST NOT appear in the manifest (sub-gates of gate 2).

<a id="is.ars.zeugwart.LANG-006"></a>**is.ars.zeugwart.LANG-006** Errors MUST be typed throws
(SE-0413) handled with exhaustive `switch`; `try!`, `try?`, `as!`, forced unwraps, `fatalError`,
`precondition` and `preconditionFailure` MUST NOT appear under `Sources/` (gate 3).

<a id="is.ars.zeugwart.LANG-007"></a>**is.ars.zeugwart.LANG-007** Blocking system calls MUST stay
off Swift's cooperative thread pool: each connection's thread performs its own calls, and shared
state sits behind `Mutex` from the Synchronization module. (The original design said actors; a
Mutex keeps the compile-time `Sendable` checking without an asynchronous hop, and the audit row
must be fsynced on the request's own thread before the act.)

<a id="is.ars.zeugwart.LANG-008"></a>**is.ars.zeugwart.LANG-008** The broker MUST NOT spawn any
process. Attribution of a child's TCC access to its parent is an undocumented heuristic, which the
whole design avoids.

<a id="is.ars.zeugwart.LANG-009"></a>**is.ars.zeugwart.LANG-009** The three gates and the
compile-fail checks MUST run as part of `swift test` (`tests/gates.sh`, called by the unit test
suite) and fail the test run on any violation.

Why not another language, in short: a script runtime's code identity is the interpreter's (often
ad-hoc signed, the churn this project removes), and it lacks `O_NOFOLLOW_ANY`, `LOCAL_PEERTOKEN`
and EventKit without a native addon. Rust is sound for a file-only broker but would put every Apple
API behind an unsafe binding. The language note has the comparison.

---

## 14. Test plan

<a id="is.ars.zeugwart.TEST-001"></a>**is.ars.zeugwart.TEST-001** Acceptance tests MUST be shell
scripts `tests/T<n>-*.sh` that run against the installed, registered agent through the CLI inside
the bundle. No test may run `zeugwart serve` from a terminal, because that would test the
terminal's grants.

<a id="is.ars.zeugwart.TEST-002"></a>**is.ars.zeugwart.TEST-002** A test MUST NOT put fixtures into
a real root: it appends a `test` client row whose root is a scratch directory under
`/private/tmp`, sends `SIGHUP`, and restores the table afterwards.

<a id="is.ars.zeugwart.TEST-003"></a>**is.ars.zeugwart.TEST-003** Where a test says "from launchd",
it MUST run its commands from a temporary launchd job with no terminal ancestor (parent process
id 1), so that a pass cannot be a terminal's grants in disguise.

<a id="is.ars.zeugwart.TEST-004"></a>**is.ars.zeugwart.TEST-004** T0, identity stability (the first
milestone, before any broker code): build a bundle whose agent only lists one directory under
`~/Documents` and one iCloud container, sign it, register it, let the agent's own first listing
raise the prompts in the GUI session and answer them, and confirm from a context with Full Disk
Access (read-only `sqlite3` on the user TCC database) that the new rows are keyed to the bundle
identifier and that no row was added for a path or a terminal. Rebuild with a new
`CFBundleVersion`, re-sign, unregister, replace, register. Pass: no prompt, the listing works, no
row changed (same stored requirement, same modification time). Counter-case: the same with an
ad-hoc signature must prompt again or fail, proving the test can fail.

<a id="is.ars.zeugwart.TEST-005"></a>**is.ars.zeugwart.TEST-005** T1, path escapes: a symlink in
the root to `~/.ssh` (stat, list, list with a trailing slash, mkdir through it); a symlink to
`$HOME` followed further; `..` and an absolute path; an upper-case spelling of the symlink's name;
a hardlink from the root to a file outside it; a FIFO (stat, read, remove); a file on another
volume mounted inside the root (a disk image attached with `hdiutil`); a rename whose target
escapes. Pass: every case `-32003`, and the NFD spelling of an existing NFC name resolves (no
normalisation). Verifying with `fs_usage` that nothing outside the root is opened needs root and is
not part of the script.

<a id="is.ars.zeugwart.TEST-006"></a>**is.ars.zeugwart.TEST-006** T2, peer uid: run as root. As a
second local user, `connect(2)` to the admin client's socket MUST fail with `EACCES` (the kernel,
before the broker). As root, `connect` succeeds and the broker MUST answer `-32001` and write an
`unauthorised` audit row.

<a id="is.ars.zeugwart.TEST-007"></a>**is.ars.zeugwart.TEST-007** T3, the operator's own callers
from launchd: each caller the operator moved to the broker runs from launchd with no terminal
open, exits 0 and reports the broker path; afterwards, from a granted context, every mirrored
destination matches its source in an `rsync` dry run. T3 is operator-specific and not shipped. The
repository ships its parts as T3a, T3b and T3c.

<a id="is.ars.zeugwart.TEST-008"></a>**is.ars.zeugwart.TEST-008** T3a, mirror from launchd: a
launchd job runs `zeugwart-cli mirror <source> <root> --delete` with the operator's excludes; then,
from a granted context, `rsync --dry-run --checksum` between source and destination MUST report
no difference.

<a id="is.ars.zeugwart.TEST-009"></a>**is.ars.zeugwart.TEST-009** T3b, events from launchd: a
launchd job runs `events list` and `reminders list`; both MUST exit 0 and print their blocks.

<a id="is.ars.zeugwart.TEST-010"></a>**is.ars.zeugwart.TEST-010** T3c, mirror quick check on a
scratch root: the first run writes the regular files, skips a symlink and a 65 MiB file
(`skipped_oversize=1`) and preserves mtimes to the nanosecond; a second run reports every file
unchanged with no `fs.read` row in the audit log; `--checksum` reports them unchanged with
`fs.read` rows; a content change and a mode change alone are each rewritten, with mtime and bits
arriving; `--delete` removes a file and a directory; `ping` on a missing socket exits non-zero.

<a id="is.ars.zeugwart.TEST-011"></a>**is.ars.zeugwart.TEST-011** T4, audit fail-closed: move
`audit.tsv` away and make the log directory unwritable, then send requests. Pass: `-32004`,
nothing performed, `sys.ping` still answers; once the directory is writable again, requests
succeed and the recreated `audit.tsv` holds their rows. (Making the file user-immutable or the
directory unwritable alone does not stop a write to an already open descriptor on APFS; that is
why [AUDIT-007](#is.ars.zeugwart.AUDIT-007) exists.)

<a id="is.ars.zeugwart.TEST-012"></a>**is.ars.zeugwart.TEST-012** T5, caller fallback: stop the
broker (`SIGSTOP`, so the socket accepts and nothing answers) and run each caller. Pass: `ping`
fails on its 2 s bound, every caller takes its previous path and reports `fallback`; after
`SIGCONT` the broker answers again. T5 is operator-specific and not shipped.

<a id="is.ars.zeugwart.TEST-013"></a>**is.ars.zeugwart.TEST-013** T6, EventKit parity: run
`events list` and `reminders list` beside a reference EventKit reader the operator supplies, for
the same arguments at the same moment, from a context that has its own Calendar and Reminders
grants. Pass: identical output (reminders compared as sorted lines when the reference prints its
lists in nondeterministic order).

<a id="is.ars.zeugwart.TEST-014"></a>**is.ars.zeugwart.TEST-014** T7, upgrade (T0 on the real
broker, on every release): snapshot the TCC rows, run the upgrade of
[UPG-001](#is.ars.zeugwart.UPG-001), snapshot again. Pass: the agent answers with the new build,
no row changed, `sys.selftest` reports every grant present and every root open, and the shipped
launchd tests pass again.

<a id="is.ars.zeugwart.TEST-015"></a>**is.ars.zeugwart.TEST-015** T8, caps: a read above
`max_read_bytes`, a listing of a directory with more entries than `max_entries`, a `max_entries`
above the cap, and more requests in a minute than `max_ops_per_min` (the test row lowers it to
100) are each `-32003`; a read at exactly the cap succeeds; `sys.ping` still answers.

<a id="is.ars.zeugwart.TEST-016"></a>**is.ars.zeugwart.TEST-016** `swift test` MUST run the unit
suites in `tests/ZeugwartTests/CoreTests.swift` and the gates of
[LANG-009](#is.ars.zeugwart.LANG-009); they need no installed agent and no grant.

What each test needs:

| Test | Shipped | Needs |
|---|---|---|
| T0 | yes | GUI session with the operator at the Mac (prompts); Full Disk Access for the TCC database snapshot |
| T1 | yes | installed agent; `hdiutil` for the mount case |
| T2 | yes | root (`sudo`) and a second local user |
| T3 | no, operator-specific | the operator's callers; a granted context for the `rsync` comparison |
| T3a | yes | launchd; a granted context for the comparison |
| T3b | yes | launchd; Calendar and Reminders grants made |
| T3c | yes | installed agent |
| T4 | yes | installed agent |
| T5 | no, operator-specific | the operator's callers and their previous paths |
| T6 | yes | a reference EventKit reader and a context with its own grants |
| T7 | yes | GUI session (to see that no prompt appears); Full Disk Access for the snapshots; signing identity |
| T8 | yes | installed agent |
| unit tests and gates | yes | nothing installed |

---

## 15. Milestones (history)

| Milestone | Delivered | Accepted |
|---|---|---|
| M0 | the signed throwaway bundle and T0 | 2026-10-12: rows keyed to the bundle's Developer ID requirement, no prompt after a rebuild; the ad-hoc counter-case killed at spawn |
| M1 | `fs`, `sys`, client table, audit, CLI with `mirror`; Documents and iCloud Drive grants | 2026-10-12: T1, T2, T4, T8, T3a, unit tests and gates |
| M2 | `events`; Calendars and Reminders grants; the Calendar entitlement | 2026-10-12: T6, T3b |
| M3 | the example deployment's callers switched with fallback and reporting; mirror quick check, `mode`, `skipped_oversize`; audit rotation cap | 2026-10-14: T3, T5, T7, T3c; a seven-day trial followed |

---

## Appendix A. Example deployment

This appendix tells the deployment Zeugwart was built for, so another operator can judge whether
their situation is similar. Nothing here is normative.

**The machine and the agent.** One personal Mac, one user. A host-side assistant agent runs in a
terminal session and drives scheduled work through launchd jobs. Between January and October 2026
twenty incidents were recorded on that Mac; eleven of them fell into the two classes Zeugwart
covers.

**What failed, and what Zeugwart replaced.**

- File access from launchd jobs with no UI session (six of the twenty). A nightly job mirrored a
  notes directory into the iCloud container of a notes app (under
  `~/Library/Mobile Documents/`); a daily job archived two directories into `~/Documents`. Both
  failed on TCC from launchd. The workaround was a marker file that the agent's periodic tick, which
  runs inside the granted terminal session, picked up and executed. Two further LaunchAgents whose
  script lived under `~/Documents` exited 126 at script load and never ran at all.
- Calendar and Reminders reads for a morning briefing (five of the twenty). The briefing's
  subagents ran small EventKit scripts under the terminal's grants. Failures included a multi-day
  outage, a `timeout` wrapper from a package manager that was attributed separately after an update,
  per-morning re-grants, and grants lost when the agent's binary auto-updated.

With Zeugwart, the nightly mirror and the daily archive call `zeugwart-cli mirror` from launchd,
and the briefing calls `events list` and `reminders list`; each falls back to the marker or the
script on failure and reports which path ran ([CALLER-001](#is.ars.zeugwart.CALLER-001)).

**What was left out, and why.**

- A media server losing access to network and USB volumes after its self-update: it opens its
  media itself and cannot be pointed at a broker.
- Network and USB volumes from SSH sessions: each would be one more category grant and root; no job
  needed it yet.
- Time Machine tooling: it needs Full Disk Access, which is not a broker shape.
- Mail: a purchase scan reads the mail store directly and needs Full Disk Access, which changes the
  broker's blast radius ([LATER-004](#is.ars.zeugwart.LATER-004)); a newsletter archive needs an
  Automation grant and a scripting bridge known to hang.

**Measured facts that matter to another operator** (all 2026-10-12 to 2026-10-14):

- On that Mac the iCloud Drive `Documents` folder (`~/Library/Mobile Documents/com~apple~CloudDocs/Documents`)
  was a symlink into `~/Documents` (same `st_dev:st_ino`), as was a convenience link in the home
  directory. Roots must be spelled as real paths ([PATH-010](#is.ars.zeugwart.PATH-010)), so the
  archive roots live under `~/Documents` and need the Documents Folder grant, not iCloud Drive; only
  the app container is under Mobile Documents.
- The `SMAppService` route attributed the grants to the bundle. The agent's first listing blocked
  for about six seconds while the prompt was on screen, then succeeded. The rows carried the
  Developer ID designated requirement and did not change across thirteen upgrade cycles.
- An ad-hoc-signed bundle on the `SMAppService` route was killed by launchd at spawn (code
  signature invalid, launch constraint violation): no prompt, no row.
- With the hardened runtime, Calendars needs the entitlement of
  [SIGN-004](#is.ars.zeugwart.SIGN-004); without it the request is refused silently. Reminders and
  Files & Folders need none.
- The archive roots held about 23 000 files and 4.6 GB. A content compare would read every byte back
  through the socket on every run; the quick check ([MIRROR-005](#is.ars.zeugwart.MIRROR-005)) runs
  in 3 to 8 seconds, and modification times round-trip to the nanosecond on the iCloud volume.
- The first archive run created every file `0644`, while the source kept private files `0600`. That
  is why `fs.write` takes `mode` and the mirror compares permission bits.
- The largest archive directory held 9 237 entries, close to the 10 000 default of `max_entries`;
  the archive row raises it.
- One file, a 280 MB bundled binary inside a reinstallable environment, exceeded the 64 MiB frame.
  It was excluded from the archive on both the broker path and the fallback (A7).
- The user-immutable flag on the audit file does not stop a write to an already open descriptor on
  APFS, and neither does an unwritable directory; see [AUDIT-007](#is.ars.zeugwart.AUDIT-007).

---

## Appendix B. Requirement id → tests

Unit suites are in `tests/ZeugwartTests/CoreTests.swift`, `ReviewRound2Tests.swift`,
`ReviewRound3Tests.swift`, `ReviewRound4Tests.swift` and `ReviewRound5Tests.swift`; `gates.sh` is `tests/gates.sh` (run by
`GateTests`). Requirements without an entry are covered by review only.

| Requirement | Tests |
|---|---|
| [SCOPE-001](#is.ars.zeugwart.SCOPE-001) | T3a, T3b (from launchd), T0 |
| [SCOPE-003](#is.ars.zeugwart.SCOPE-003) | `ClientTableTests.refusesBadRows` (no `execute` verb) |
| [ARCH-001](#is.ars.zeugwart.ARCH-001) | T4 (nothing performed without the start row) |
| [AUTH-001](#is.ars.zeugwart.AUTH-001) | T2, T3c (missing socket) |
| [AUTH-002](#is.ars.zeugwart.AUTH-002) | `ProtocolTests.peerIdentity`, T2 |
| [AUTH-003](#is.ars.zeugwart.AUTH-003) | T2 (second local user refused by the kernel) |
| [AUTH-007](#is.ars.zeugwart.AUTH-007) | `PrivateStateDirectoryTests.aClientDirectoryOpenToOthersIsNotBound`, `PrivateStateDirectoryTests.aStateDirectoryOpenToOthersBindsNothing` |
| [WIRE-004](#is.ars.zeugwart.WIRE-004) | `ProtocolTests.decodesRequestAndEncodesResponse` |
| [WIRE-009](#is.ars.zeugwart.WIRE-009) | `ProtocolTests.errorCodesAreStable`, T1, T4, T8 |
| [WIRE-013](#is.ars.zeugwart.WIRE-013) | `ProtocolTests.integerAtTwoToThe63IsNotAnInteger` |
| [WIRE-003](#is.ars.zeugwart.WIRE-003) | `ShutdownTests.unlinkSocketsRemovesEveryBoundSocket`, `ShutdownTests.serveExitsOnSigtermAndUnlinks` |
| [WIRE-014](#is.ars.zeugwart.WIRE-014) | `ConnectionLimitTests.oneClientCannotHoldMoreThanTheCap` |
| [WIRE-015](#is.ars.zeugwart.WIRE-015) | `ConnectionLimitTests.anIdleConnectionIsClosed` |
| [WIRE-016](#is.ars.zeugwart.WIRE-016) | `ConnectionLimitTests.aClientThatHangsUpDoesNotStopTheBroker`, `HangUpTests.aConnectionEndsAtTheFirstFailedWrite` |
| [WIRE-017](#is.ars.zeugwart.WIRE-017) | `ConnectionLimitTests.allClientsTogetherStopAtTheTotal` |
| [WIRE-018](#is.ars.zeugwart.WIRE-018) | `NestingDepthTests.aDeeplyNestedLineIsRefusedAndTheBrokerServesOn` |
| [WIRE-019](#is.ars.zeugwart.WIRE-019) | `LineFramingCostTests.aLongLineIsReadInLinearTime` |
| [WIRE-020](#is.ars.zeugwart.WIRE-020) | `ConnectionDeadlineTests.aTrickledLineIsCutAtTheTimeout`, `ConnectionDeadlineTests.anAnswerNobodyReadsEndsTheConnection`, `TrickledAnswerTests.anAnswerReadInDripsIsCutAtTheTimeout` |
| [WIRE-021](#is.ars.zeugwart.WIRE-021) | `SharedClientDirectoryTests.aSecondClientInOneDirectoryIsRefusedAtStart` (start; the reload branch by review) |
| [WIRE-022](#is.ars.zeugwart.WIRE-022) | `ValueCountTests.aLineOfManyValuesIsRefusedAndTheBrokerServesOn` |
| [WIRE-023](#is.ars.zeugwart.WIRE-023) | `CouncilRound8Tests.anUnterminatedTailIsNotARequest` |
| [FS-013](#is.ars.zeugwart.FS-013) | `CouncilRound8Tests.aWriteDoesNotRetryAnInterruption` (the decision; an interruption cannot be injected without a signal handler, which the tests may not build) |
| [WIRE-010](#is.ars.zeugwart.WIRE-010) | `ProtocolTests.decodesRequestAndEncodesResponse` |
| [WIRE-012](#is.ars.zeugwart.WIRE-012) | `ResolverTests.refusesSymlinkHardlinkFifoAndEscapes` |
| [PKG-004](#is.ars.zeugwart.PKG-004) | T0, T7 |
| [SIGN-001](#is.ars.zeugwart.SIGN-001), [SIGN-002](#is.ars.zeugwart.SIGN-002), [SIGN-003](#is.ars.zeugwart.SIGN-003) | T0 (with the ad-hoc counter-case), T7 |
| [SIGN-004](#is.ars.zeugwart.SIGN-004) | T7 (`sys.selftest` reports the Calendar grant), T6 |
| [GRANT-003](#is.ars.zeugwart.GRANT-003), [GRANT-004](#is.ars.zeugwart.GRANT-004) | T0 |
| [GRANT-005](#is.ars.zeugwart.GRANT-005) | T3b |
| [UPG-001](#is.ars.zeugwart.UPG-001), [UPG-002](#is.ars.zeugwart.UPG-002) | T7, T0 |
| [SYS-001](#is.ars.zeugwart.SYS-001) | T4, T8 (ping answers while blocked or capped), T5 |
| [SYS-004](#is.ars.zeugwart.SYS-004) | T7 |
| [FS-002](#is.ars.zeugwart.FS-002), [FS-003](#is.ars.zeugwart.FS-003), [FS-005](#is.ars.zeugwart.FS-005), [FS-008](#is.ars.zeugwart.FS-008), [FS-009](#is.ars.zeugwart.FS-009), [FS-010](#is.ars.zeugwart.FS-010) | `ResolverTests.fsRoundTrip` |
| [FS-004](#is.ars.zeugwart.FS-004) | `ResolverTests.capsAreEnforced`, T8 |
| [FS-020](#is.ars.zeugwart.FS-020) | `RootBudgetTests.theRootIsMeasuredWhenItOpens`, `RootBudgetTests.smallFilesCountAsWholeBlocks`, `RootBudgetTests.aWritePastTheBudgetIsRefused`, `RootBudgetTests.aReplacementCountsOnlyItsGrowth`, `RootBudgetTests.removeAndRenameGiveSpaceBack`, `RootBudgetTests.aRenameOverAFileFreesIt`, `RootBudgetTests.aRowWithoutABudgetIsNotLimited`, `RootBudgetTests.aRootThatCannotBeMeasuredIsRefused`, `RootBudgetTests.theCapParsesAndIsReported` |
| [FS-019](#is.ars.zeugwart.FS-019) | `FsListBoundTests.aDirectoryIsReadOnlyOneEntryPastTheLimit`, `FsListBoundTests.fsListRefusesAtTheLimitAndListsAtIt` |
| [FS-006](#is.ars.zeugwart.FS-006) | `ResolverTests.fsRoundTrip`, `ResolverTests.capsAreEnforced`, T8 |
| [FS-007](#is.ars.zeugwart.FS-007), [PATH-007](#is.ars.zeugwart.PATH-007) (temp file `0600`) | `ResolverTests.fsRoundTrip` (`if_absent`, `mode`, default `0644`), `ResolverTests.capsAreEnforced`, T3c (mtime, mode) |
| [FS-017](#is.ars.zeugwart.FS-017) | `ExclusiveWriteTests.ofConcurrentIfAbsentWritesExactlyOneSucceeds` |
| [FS-018](#is.ars.zeugwart.FS-018) | `ReadOffsetBoundTests.anOffsetThatOverflowsWithLenIsRefused` |
| [FS-011](#is.ars.zeugwart.FS-011) | `ClientTableTests.parsesTheCommittedTable` (defaults), `ResolverTests.capsAreEnforced`, T8 |
| [FS-012](#is.ars.zeugwart.FS-012) | `ResolverTests.rateLimiter`, T8 |
| [FS-016](#is.ars.zeugwart.FS-016) | `EventsRowRateLimitTests.anEventsRowDoesNotLiftTheFsLimit` |
| [FS-015](#is.ars.zeugwart.FS-015) | `TimeOverflowTests.aWriteAtTheEndsOfTheRangeDoesNotStopTheBroker`, `TimeOverflowTests.anOutOfRangeTimeOnDiskIsSaturated` |
| [EVT-002](#is.ars.zeugwart.EVT-002), [EVT-003](#is.ars.zeugwart.EVT-003) | `EventsRenderTests.paramBounds`, `EventsRenderTests.absentDueDaysMeansTheCap`, `EventsRenderTests.jsonRoundTrip`, T6, T3b |
| [EVT-004](#is.ars.zeugwart.EVT-004) | `EventsRenderTests.skipRepeatingThreshold`, T6 |
| [EVT-001](#is.ars.zeugwart.EVT-001), [TABLE-010](#is.ars.zeugwart.TABLE-010), [AUDIT-014](#is.ars.zeugwart.AUDIT-014) | `RemindersScopeTests.writeNeedsTheWriteVerb`, `RemindersTableTests.writeIsItsOwnGrantOnTheRemindersRow`, `RemindersTableTests.theExampleTableGrantsNoEventsWrite` |
| [EVT-009](#is.ars.zeugwart.EVT-009), [EVT-010](#is.ars.zeugwart.EVT-010), [EVT-011](#is.ars.zeugwart.EVT-011) | `RemindersAddTests` (all cases), `CharacterBoundTests` (all cases), `MatchGapTests.aMatchFindsAReminderWithoutADueDate` |
| [EVT-012](#is.ars.zeugwart.EVT-012) | `RemindersCompletedTests` (all cases) |
| [EVT-013](#is.ars.zeugwart.EVT-013) | `RemindersAddTests.undeterminedGrantIsForbidden` (the mapping; the bound by review) |
| [CLI-010](#is.ars.zeugwart.CLI-010) | `RemindersCLITests` (all cases) |
| [PATH-001](#is.ars.zeugwart.PATH-001) | `RelativePathTests.acceptsPlainRelativePaths`, `RelativePathTests.refusesEscapes`, T1 |
| [PATH-002](#is.ars.zeugwart.PATH-002), [PATH-010](#is.ars.zeugwart.PATH-010) | `OwnedFDTests.refusesSymlinkedSpelling` |
| [PATH-003](#is.ars.zeugwart.PATH-003), [PATH-004](#is.ars.zeugwart.PATH-004) | `ResolverTests.refusesSymlinkHardlinkFifoAndEscapes`, T1 |
| [PATH-013](#is.ars.zeugwart.PATH-013) | `ForbiddenContainmentTests.aRootAboveASymlinkedTargetIsRefused`, `ForbiddenContainmentTests.noRootServesWhatASymlinkedSshHolds` |
| [PATH-014](#is.ars.zeugwart.PATH-014) | `DanglingForbiddenLinkTests.aDanglingSecretsLinkRefusesEveryRoot`, `DanglingForbiddenLinkTests.aReloadSeesASecretsLinkCreatedAfterStart` |
| [PATH-015](#is.ars.zeugwart.PATH-015) | `LinkInsideForbiddenTests.whatALinkInsideSshLeadsToIsProtected`, `LinkInsideForbiddenTests.linksInsideALinkedFolderAreFollowed`, `LinkInsideForbiddenTests.aDanglingLinkInsideALocationLeavesRootsOpen`, `LinkThroughAFileTests.aLinkThroughAFileLeavesRootsOpen` |
| [PATH-018](#is.ars.zeugwart.PATH-018) | `WalkBoundTests.aTreeTooDeepToWalkRefusesOnlyTheRootThatHoldsIt`, `WalkBoundTests.aPathTooLongToExamineRefusesOnlyTheRootThatHoldsIt`, `WalkBoundTests.aFolderInsideASecretLocationThatCannotBeListedStillRefusesEveryRoot` |
| [PATH-016](#is.ars.zeugwart.PATH-016) | `LinkChainTests.everyFolderOnALinkChainIsClosed`, `LinkChainTests.aLinkInsideALocationsPathIsClosedToo` |
| [PATH-017](#is.ars.zeugwart.PATH-017) | `LibraryLinkTests.aLinkInsideLibraryIsNotFollowed`, `LibraryLinkTests.anUnlistableFolderInLibraryLeavesRootsOpen`, `LibraryLinkTests.aLinkInsideKeychainsIsFollowed` |
| [PATH-005](#is.ars.zeugwart.PATH-005) | T1 (`..` and symlink cases reach the walk only as defence in depth) |
| [PATH-007](#is.ars.zeugwart.PATH-007) | `ResolverTests.fsRoundTrip` (no temporary file left behind) |
| [PATH-008](#is.ars.zeugwart.PATH-008) | T1 (NFD and upper-case spellings) |
| [PATH-009](#is.ars.zeugwart.PATH-009) | `ForbiddenLocationTests.refusesForbiddenRootLocations` |
| [PATH-012](#is.ars.zeugwart.PATH-012) | `ForbiddenLocationTests.aSymlinkedLocationProtectsItsTarget`, `ForbiddenLocationTests.anUnreadableLocationRefusesEveryRoot`, `ForbiddenLocationTests.anUnreadableMobileDocumentsOnlyClosesLibrary` |
| [TABLE-003](#is.ars.zeugwart.TABLE-003), [TABLE-004](#is.ars.zeugwart.TABLE-004), [TABLE-005](#is.ars.zeugwart.TABLE-005), [TABLE-007](#is.ars.zeugwart.TABLE-007) | `ClientTableTests.parsesTheCommittedTable`, `ClientTableTests.refusesBadRows`, `ClientTableTests.parsesSizes` |
| [TABLE-003](#is.ars.zeugwart.TABLE-003), [TABLE-011](#is.ars.zeugwart.TABLE-011) | `CouncilRound8Tests.aRowNamedClientIsNotAHeader`, `CouncilRound8Tests.aSizeThatDoesNotFitIsATableError` |
| [TABLE-008](#is.ars.zeugwart.TABLE-008) | `ClientNameFoldingTests.namesThatDifferOnlyInCaseOrNormalisationAreRefused` |
| [TABLE-009](#is.ars.zeugwart.TABLE-009) | `ClientNameAsciiTests.nonAsciiClientNamesAreRefused` |
| [TABLE-006](#is.ars.zeugwart.TABLE-006) | `EventsTableTests.parsesEventsRowsAndTheirCaps`, `EventsTableTests.refusesBadEventsRows` |
| [TABLE-001](#is.ars.zeugwart.TABLE-001), [TABLE-002](#is.ars.zeugwart.TABLE-002) | every T-script that adds the `test` row by `SIGHUP` (T1, T3c, T4, T8) |
| [CLI-003](#is.ars.zeugwart.CLI-003) | T5 (2 s ping bound), T3c (non-zero exit) |
| [CLI-006](#is.ars.zeugwart.CLI-006) | `EventsRenderTests` (all render cases), T6 |
| [CLI-009](#is.ars.zeugwart.CLI-009) | `SocketWaitTests.aSocketThatAppearsLaterIsWaitedFor`, `SocketWaitTests.aMissingSocketFailsAfterTheWait` |
| [CLI-008](#is.ars.zeugwart.CLI-008) | `TerminalTextTests.eventAndReminderTextCarriesNoTerminalControls` |
| [MIRROR-001](#is.ars.zeugwart.MIRROR-001), [MIRROR-003](#is.ars.zeugwart.MIRROR-003) | T3a |
| [MIRROR-002](#is.ars.zeugwart.MIRROR-002), [MIRROR-005](#is.ars.zeugwart.MIRROR-005), [MIRROR-006](#is.ars.zeugwart.MIRROR-006), [MIRROR-007](#is.ars.zeugwart.MIRROR-007), [MIRROR-008](#is.ars.zeugwart.MIRROR-008), [MIRROR-009](#is.ars.zeugwart.MIRROR-009) | T3c |
| [CALLER-001](#is.ars.zeugwart.CALLER-001) to [CALLER-003](#is.ars.zeugwart.CALLER-003) | T3, T5 (operator-specific) |
| [AUDIT-002](#is.ars.zeugwart.AUDIT-002), [AUDIT-007](#is.ars.zeugwart.AUDIT-007) | T4 |
| [AUDIT-004](#is.ars.zeugwart.AUDIT-004), [AUDIT-006](#is.ars.zeugwart.AUDIT-006) | `AuditRowTests.controlScalarsAndCRLFCannotBreakTheRow`, `AuditRowTests.fieldsAreBounded` |
| [AUDIT-013](#is.ars.zeugwart.AUDIT-013) | `AuditEscapeTests.c1BidiAndEscapeBoundariesAreVisible`, `AuditRowTests.controlScalarsAndCRLFCannotBreakTheRow` |
| [AUDIT-005](#is.ars.zeugwart.AUDIT-005), [AUDIT-010](#is.ars.zeugwart.AUDIT-010) | `RenameAuditTests.anExtraPathCannotNameADecoy` |
| [AUDIT-011](#is.ars.zeugwart.AUDIT-011) | `AuditFieldBoundTests.aRenameWhoseRowWouldBeCutIsRefused` |
| [AUDIT-012](#is.ars.zeugwart.AUDIT-012) | `AuditFieldBoundTests.aNameWithTheSeparatorCannotMakeARenameRowAmbiguous` |
| [AUDIT-008](#is.ars.zeugwart.AUDIT-008) | `AuditLogTests.rotationKeepsTheNewestGenerationsOnly`, `AuditLogTests.startPrunesAndIgnoresForeignNames` |
| [AUDIT-009](#is.ars.zeugwart.AUDIT-009) | T2 (uid refusal audited), T3c (quick check leaves no `fs.read` row) |
| [AUDIT-015](#is.ars.zeugwart.AUDIT-015) | `CouncilRound8Tests.aRequestWithBadParamsLeavesRows` |
| [LANG-001](#is.ars.zeugwart.LANG-001), [LANG-005](#is.ars.zeugwart.LANG-005) | `gates.sh` gate 2b, gate 2a |
| [LANG-002](#is.ars.zeugwart.LANG-002) | `gates.sh` gate 1 |
| [LANG-003](#is.ars.zeugwart.LANG-003) | `OwnedFDTests.closesExactlyOnceAtScopeExit`, `OwnedFDTests.takeEndsTheValueWithoutClosing`, `gates.sh` compile-fail checks |
| [LANG-004](#is.ars.zeugwart.LANG-004) | `gates.sh` gate 2 |
| [LANG-006](#is.ars.zeugwart.LANG-006) | `gates.sh` gate 3 |
| [LANG-009](#is.ars.zeugwart.LANG-009) | `GateTests.gatesPass` |
