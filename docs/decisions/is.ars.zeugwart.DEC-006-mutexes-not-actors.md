# is.ars.zeugwart.DEC-006 — Shared state behind Mutexes, not actors

- **Status:** accepted
- **Date:** 2026-10-12
- **Context:** The language note planned a dedicated thread per connection for the blocking syscalls
  and actors for the shared client table and audit log, reached from those threads through `Task`
  ([`../design/language.md`](../design/language.md) §6.5). In practice every request runs
  synchronously on its connection's thread, and the audit row must be written and `fsync`ed before
  the act on that same thread. Reaching an actor from a plain thread means an async hop onto the
  cooperative pool and a wait for it, for every request.
- **Decision:** Taken while building the first milestone. The client table, the rate limiter and the
  audit log sit behind `Mutex` from the Synchronization module. The thread-per-connection rule stays.
- **Alternatives considered:**
  - Actors as planned, with each connection thread blocking on a `Task` per audited request.
  - Serial dispatch queues per shared object.
- **Consequences / accepted cost:** `Mutex` gives the same compile-time `Sendable` checking as an actor
  in Swift 6 mode, without an async hop, and no `@unchecked Sendable` is needed (gate 1 would refuse it
  outside `ZeugwartSys`). Lock scopes must stay short and must not call into another locked object in
  the reverse order; with three independent objects and no nesting this is held by code review, not by
  the compiler.
- **Evidence:** the build passes in Swift 6 language mode with strict memory safety and warnings as
  errors; `tests/gates.sh` passes (no `@unchecked`, no `nonisolated(unsafe)` outside `ZeugwartSys`).
- **Supersedes:** the actor clause of the language note, §6.5 (design text, not a record).
