# is.ars.zeugwart.DEC-034 — Hardening before public: private directories, checked socket mode, peers closed at accept, bounded read offset

- **Status:** accepted (the owner chose these four on the decision ballot of 2026-10-31, question ZW-12, and
  accepted the spec changes on 2026-11-13, question ZW-07: "zw merge go")
- **Date:** 2026-10-31
- **Context:** The confirm run of the security review of 2026-10-20 listed hardening notes that are not
  findings. Four touch the trust boundary, and the owner chose to fix them before the repository goes
  public.
- **Decision:**
  - The broker checks the state directory, `clients` and every client directory it finds in place:
    each must be its own and closed to group and others. Before, AUTH-003 relied on the installer: a
    0755 directory found in place was used as it was (is.ars.zeugwart.AUTH-007).
  - Setting the socket file to `0600` is checked: `chmod` failing, or `lstat` not showing a socket
    with exactly `0600`, fails the bind. Before, a failed `chmod` was ignored
    (is.ars.zeugwart.AUTH-008).
  - The peer check of AUTH-002 also runs at the accept, before the connection takes a slot: a peer of
    another uid is closed at once, after one audit row with method `connect`. Before, it held a slot
    of the client's cap until its first valid line or the idle timeout (is.ars.zeugwart.AUTH-009).
  - `fs.read` refuses `offset + len` above 2^63 − 1. Before, the sum was unchecked in the end-of-file
    test and the read loop: a trap on the request path for data that far into a file
    (is.ars.zeugwart.FS-018).
- **Alternatives considered:**
  - Repairing a directory's mode with `chmod 700` instead of refusing it; rejected: the broker cannot
    tell a mistake from a change someone made on purpose, and the error names the directory and the fix.
  - Binding under a `0177` umask so the socket is created `0600`; rejected: the umask is per process,
    and a client's `fs.mkdir` on another thread would get the narrowed mode for that moment.
  - Dropping AUTH-002's reply and its check on the first request; not done: the second check costs
    nothing and keeps the contract for any path that reaches `handle` another way.
- **Consequences / accepted cost:** An install whose state or client directory is open to others no
  longer starts until `chmod 700` is run on it (`install.sh` already creates it `0700`). A peer of
  another uid gets no error reply; it sees the connection close. Each refused connect writes one audit
  row, as each refused request did.
- **Evidence:** unit tests in `tests/ZeugwartTests/ReviewRound5Tests.swift`, each failing on the code
  before its fix: `PrivateStateDirectoryTests.aClientDirectoryOpenToOthersIsNotBound`,
  `PrivateStateDirectoryTests.aStateDirectoryOpenToOthersBindsNothing`,
  `ReadOffsetBoundTests.anOffsetThatOverflowsWithLenIsRefused`. AUTH-008 and AUTH-009 are covered by
  review only: a test cannot make `chmod` of its own socket fail, or connect as a second user without
  root (T2 covers the second user against an install).
