# Security

## Reporting

Use GitHub's private vulnerability reporting on this repository. Do not open a public issue for a vulnerability.
There is no bounty. Reports get a best-effort response with no service-level promise; Zeugwart is a personal tool
maintained by one person and published without a release process yet.

Do not put real paths from your home directory, your signing identity or your client table into a report; a
reproduction with a scratch root under `/private/tmp` is enough for every class below.

## Scope

- The agent and the CLI (`Sources/`), as built by `scripts/build-bundle.sh` and installed by `scripts/install.sh`.
- The client table format and the path rules (`docs/spec.md`).

Out of scope: macOS itself (TCC, launchd, SMAppService), the callers that use the CLI, and anything a process running
as the same user can already do without the broker.

## What the design relies on

- **The socket's owner is the identity.** Each client has its own socket in a `0700` directory; the agent refuses a
  peer whose uid is not its own. Any process of the same user can therefore act as any client: this is accepted for
  now and stated in the spec (accepted risk A1). A per-client code-signature check is the planned upgrade.
- **Roots are open directory descriptors.** Every operation is `openat` with `O_NOFOLLOW_ANY` from the root's
  descriptor, and decisions are made on the opened descriptor (`fstat`, device and inode), never on path strings.
- **The client table is trusted.** A process of the same user that edits `clients.tsv` and sends `SIGHUP` widens the
  roots (accepted risk A2). Roots above `$HOME`, `$HOME` itself, `~/.ssh`, `~/.config`, the keychains and the agent's
  own state are refused at start.
- **The audit log is written before the act and fails closed.** It lives outside every root, so a client cannot edit
  it through the broker; a process of the same user can (accepted risk A5). Rotation caps it at 128 MiB.
- **No execute verb, no TCP listener, no Full Disk Access.**

## Before an announced release

The owner decided that three things come before the first announced release: the per-client code-signature check, a
written threat model, and this disclosure process exercised once. None of them is done yet; see
`docs/decisions/`.

## Known limitations

The accepted risks A1 to A7 in `docs/spec.md` are known; please do not report them as new findings. The security
review of 2026-10-12 (`docs/reviews/2026-10-12-security-review.md`) lists what was found and fixed then.
