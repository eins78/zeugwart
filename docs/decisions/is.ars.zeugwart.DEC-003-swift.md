# is.ars.zeugwart.DEC-003 — Swift, under five conditions

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** The broker parses untrusted input from every client, shares a client table and an
  audit log across connections, and must never leak, double-close or reuse a file descriptor. Its
  first non-file capabilities (EventKit, `SMAppService`, later `SecCode` and Apple Events) are Apple
  APIs. The owner leaned to Swift because the program is Apple-specific, and asked whether current
  Swift with its newest language features and compiler flags reaches parity with Rust on the
  guarantees that matter here. The design note [`../design/language.md`](../design/language.md)
  answers that with measured probes.
- **Decision:** The owner decided on Swift, under five conditions that are rules for the code base:
  1. Swift 6 language mode (compile-time data-race checking).
  2. Strict memory safety (SE-0458) with all warnings treated as errors (SE-0443).
  3. One noncopyable descriptor type, `OwnedFD: ~Copyable`, owns every file descriptor; a raw
     `Int32` never leaves it except where a C call takes ownership.
  4. Grep gates in the test suite confine every `unsafe` construct to the module `ZeugwartSys`, keep
     path-string file APIs out of the code, and refuse discard-or-trap shortcuts on request paths.
  5. Blocking syscalls stay off Swift's cooperative thread pool; each connection has its own thread.

  The package settings, the forbidden flags and the gates are in the design note, §6.1 to §6.5.
- **Alternatives considered:**
  - Rust (`rustix`, `OwnedFd`, `#![forbid(unsafe_code)]`, `objc2-*` bindings for the Apple APIs).
  - Swift for the Apple-facing parts and Rust for the file broker, as two bundles (two identities, two
    grant sets).
- **Consequences / accepted cost:** Swift's library layer has no owned-descriptor type, so the project
  writes and tests its own. Strict memory safety marks unsafe constructs but does not forbid them and
  does not see `@unchecked Sendable`; the gates do both, so the guarantee depends on the gates running
  in every test pass. Swift's `Span` types are unavailable below macOS 26, so buffers are `[UInt8]` and
  `Data`. Rust would have given safe descriptor-relative syscalls without project code; every Apple API
  would have been an `unsafe` binding instead.
- **Evidence:** Probes measured on 2026-10-12 (Swift 6.2.4, Rust 1.99.0), listed in the design note
  §2: use after consume and data races refused at compile time, unmarked unsafe calls flagged and
  turned into errors, integer overflow traps in `-O` builds. In the code base: `tests/gates.sh` (run
  by the unit suite `GateTests`) and the compile-fail sources under `tests/compile-fail/`
  (consume twice, copy after consume, implicit copy), plus `OwnedFDTests`.
- **Supersedes:** none
