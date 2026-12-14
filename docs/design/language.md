# Language: why Swift, and the rules that make it safe enough

Zeugwart is written in Swift. This note explains why Swift and not Rust, which guarantees the broker
depends on, what was measured to check that Swift delivers them, and the rules the code base follows
so that it keeps delivering them. The decision itself is is.ars.zeugwart.DEC-003
([`../decisions/`](../decisions/README.md)).

The note keeps its original section numbers (§1, §2, §3, §6 and §6.1 to §6.5), because comments in
the code cite them as "language note §6.x". The original §4 (signing and launchd do not depend on the
language) and §5 (the toolchain table) are folded into the toolchain paragraph below and the end of §2.

**Toolchain.** Measured on 2026-10-12 with Swift 6.2.4 / Xcode 26.3 / macOS 15.8.1 (target `arm64-apple-macosx15.0`, SwiftPM tools version 6.2), and with Rust
1.99.0 and Cargo 1.99.0 for the comparison. (The single-file probes ran earlier the same day on macOS
15.7, before an OS point update; the package settings were confirmed by building on 15.8.1.)

**Probe names.** The probes are called "probe T1" to "probe T6" below. They are a different series
from the acceptance scripts `tests/T0-*.sh` to `tests/T8-*.sh`. Probes T1 and T2 live on as the
compile-fail checks under `tests/compile-fail/` and the unit suite `OwnedFDTests`.

---

## 1. The guarantees this broker needs

Only these are compared. Anything else a language offers is noise for this decision.

| Id | Guarantee | Why the broker needs it |
|---|---|---|
| G1 | **Memory safety**: bounds-checked indexing, no use after free, no null dereference, in all code not explicitly marked unsafe | the broker parses untrusted JSON and base64 from every client; one out-of-bounds read can disclose another client's data |
| G2 | **Every unsafe construct explicitly marked and findable by grep**, so the review surface is a handful of lines | syscall and Apple-API bindings are confined to one module that can be reviewed on its own |
| G3 | **Data-race freedom at compile time**: the client table, root descriptors and audit log are shared across connections | an audit row written after the operation, or a root swapped mid-request, is exactly the failure the audit and path rules exist to prevent |
| G4 | **Ownership of file descriptors**: no leak, no double close, no use after close, never a raw integer passed around | a closed-and-reused descriptor number is a PID-reuse race in file form; a leaked root descriptor is a root the broker cannot drop |
| G5 | **Descriptor-relative path handling** with `O_NOFOLLOW_ANY`, and no path-string file API in the file capability | userland path resolvers keep shipping escapes; the broker lets the kernel decide, on descriptors and inodes |
| G6 | **Exhaustive error handling**: every failure is a value the caller must look at; no silent discard, no trapping shortcut on a request path | a swallowed `EINTR` on a dataless iCloud file is a silent data error; a trap on a bad request is a denial of service against every other client |
| G7 | **No undefined behaviour by default**, including integer overflow, and no build flag that removes runtime checks in release | the release binary is the one that holds the grants |

---

## 2. Guarantee by guarantee

What current Swift (6.2, Swift 6 language mode) gives, what Rust (1.99) gives, and where that leaves
the broker. "Measured" names a probe; bracketed keys point to the sources at the end.

| | Swift 6.2 | Rust 1.99 | Verdict for this broker |
|---|---|---|---|
| **G1 memory safety** | Safe by default: variables are initialised before use, memory is not accessed after deallocation, array indices are bounds-checked [S-book-mem]. Dangling references need `unowned(unsafe)` or an `Unsafe*` pointer; `unowned` traps. Bounds failures trap. | Safe by default through ownership and borrowing; `unsafe` for raw pointers; bounds failures panic. | **Parity.** Both fail loudly; neither silently reads out of bounds. |
| **G2 marking unsafe constructs** | Strict memory safety [SE-0458] warns on every use of an unsafe construct unless it is wrapped in an `unsafe` expression, the way `try` marks a throwing call. **Measured (probe T4):** flags `withCString` + `openat`, `&st` passed to `fstat`, every `Unsafe*Pointer` use; does not flag array indexing or arithmetic. With warnings as errors [SE-0443] the 12 warnings became 12 errors. **Measured (probe T6):** `unowned(unsafe)` and `nonisolated(unsafe)` are flagged; an `@unchecked Sendable` conformance is **not**, and SE-0458 does not list it. | `unsafe` blocks are required by the language; `#![forbid(unsafe_code)]` makes the lint a hard error for the whole crate, including `unsafe impl Send` [R-lint]. **Measured:** a probe crate builds under `forbid` because `rustix` wraps the syscalls. | **Parity with one gate.** Swift marks, Rust forbids. The broker wants "marked, and confined to one module", which in Swift is a grep in the test suite (§6.3 gate 1): `unsafe` only under `Sources/ZeugwartSys/`, `@unchecked Sendable` nowhere else. In Rust the same confinement is `#![forbid]` in every module but one. |
| **G3 data-race freedom** | Swift 6 language mode prevents data races at compile time [S-drs], through region-based isolation [SE-0414], `Sendable` [SE-0302] and global-variable checking [SE-0412]. **Measured (probe T3):** a class mutated from two `async let` tasks is a compile error ("sending 'c' risks causing data races"); the same file in Swift 5 mode compiles silently. Escape hatches: `@unchecked Sendable`, `nonisolated(unsafe)`. | `Send`/`Sync` auto traits checked at compile time; the escape hatch `unsafe impl Send` is forbidden by G2's lint. | **Parity**, given gate 1 on the two escape hatches. One structural caveat Rust does not have: Swift's cooperative thread pool must not be blocked, and `openat`/`read` on a dataless iCloud file can block. Syscalls therefore run on a thread per connection (§6.5). |
| **G4 descriptor ownership** | **Library: none.** `swift-system`'s `FileDescriptor` is a copyable `RawRepresentable` value with a public raw initialiser [SS-fd]; **measured:** copying it and closing both copies compiles, and the second `close` fails only at run time with `EBADF`. **Language: yes.** Noncopyable types [SE-0390] with `deinit`, `consuming`/`borrowing` parameters, noncopyable generics [SE-0427]. **Measured (probes T1, T2):** `struct OwnedFD: ~Copyable { deinit { close(raw) } }` compiles under all strict flags; a second `take()` is the compile error "'fd' consumed more than once", and a copy after a consume is refused. | `OwnedFd` closes on drop, `BorrowedFd<'fd>` cannot outlive it, constructing one from a raw number is `unsafe` (I/O safety); `rustix::fs::openat` returns `OwnedFd` [R-ownedfd]. **Measured:** use after move is E0382 at compile time. | **Parity after one type the project writes** (§6.4), with the rule that a raw `Int32` never leaves it except through `consuming func take()`, where a C call takes ownership. Rust has the type in `std`; Swift has the mechanism and not the type. |
| **G5 descriptor-relative paths** | Darwin's `openat`, `fstat`, `renameat` and `O_NOFOLLOW_ANY` are direct calls. **Measured (probe T1):** `openat(AT_FDCWD, "/tmp", O_RDONLY \| O_NOFOLLOW_ANY)` fails with `ELOOP` because `/tmp` is a symlink, and succeeds on `/private/tmp`; two `unsafe` marks per call site under strict mode. `swift-system` has no `openat` or `fstatat` wrapper and no `O_NOFOLLOW_ANY` option (only `.noFollow`) [SS-ops], and its `open` has an `UnsafePointer<CChar>` overload that a string literal selects. `FileManager` and `URL` are path-string APIs. | `rustix` exposes `openat` with `OFlags::NOFOLLOW_ANY` as safe calls returning `OwnedFd` [R-rustix]; **measured:** the probe got `ELOOP` on `/tmp`, no `unsafe` anywhere. `cap-std` is excluded (a userland resolver with a known escape). | **Parity at the syscall, Rust cleaner at the binding.** In Swift every open is a direct Darwin call inside `ZeugwartSys`, in one file; `swift-system`'s `open`, `FileManager`, `URL` and `fopen` are not used (§6.3 gate 2). The kernel flag and the inode comparison are the same in both languages. |
| **G6 exhaustive errors** | A throwing call must be marked `try`; typed throws [SE-0413] give a concrete error enum that a `switch` must cover. **Measured (probe T1):** `throws(FsError)` with a three-case `switch` and no `default` compiles with warnings as errors. Shortcuts that discard or trap: `try?`, `try!`, forced `!`, `as!`. | `Result<T, E>` is `#[must_use]`; `match` must be exhaustive. Shortcuts: `unwrap()`, `expect()`, indexing. | **Parity with the same gate on both sides.** Typed throws are Rust's `Result` shape. Neither compiler bans the shortcuts, so a gate does (§6.3 gate 3). A Swift trap kills the process and a Rust panic kills its thread; the broker treats both as unacceptable, so every request path returns an error value. |
| **G7 no UB by default, no unchecked release** | Safe Swift has no undefined behaviour; integer overflow traps by default [S-book-ops]. **Measured (probe T5):** a `-O` build of `x + 1` at `Int32.max` dies with a trap; `-Ounchecked` prints `-2147483648`. SE-0458 names `-Ounchecked` and `-enforce-exclusivity=unchecked` as the flags that disable checking. | Safe Rust has no UB [R-ub]. Overflow panics in debug builds only [R-ovf]; **measured:** the release build printed `-2147483648`, and panicked only after `overflow-checks = true` was set in `[profile.release]` [R-cargo]. | **Swift ahead by default; Rust equal with one Cargo line.** For the broker both are a build-setting rule: Swift never `-Ounchecked` (§6.2); Rust would always set `overflow-checks = true`. |

**Where Swift is weaker, and whether it matters here:** G4 (no owned-descriptor type in the library)
and G2 (marks instead of forbids, and blind to `@unchecked Sendable`). Both close with code the project
writes anyway: the descriptor type and a test that greps. Neither changes a security property once
closed. **Where Rust is weaker:** G7 by default, closed by one line; and every Apple API is an
`unsafe` binding (§3), which is the part of the broker that grows.

**Not usable at this deployment target:** `Span` and the nonescapable types [SE-0446, SE-0447] are
Swift 6.2 language features, but the standard-library types require macOS 26 at run time; the compiler
reports that `span` is only available in macOS 26.0 or newer against the macOS 15 target. Buffers are
`[UInt8]` and `Data`; the `unsafe` marks on `withUnsafeBufferPointer` stay inside `ZeugwartSys`.

**Signing, launchd and TCC do not depend on the language.** The designated requirement TCC records is
a property of the signature and the bundle id, not of the compiler that produced the Mach-O. A release
build links the Swift runtime from the operating system (Swift is ABI-stable and part of macOS since
Swift 5.0 [S-abi]), so the bundle holds one Mach-O per executable and no embedded dylibs to sign;
`swift-system` links statically.

---

## 3. The library layer

This is where the two languages differ most, and it is the part that grows as the broker gains
capabilities (Calendar, Reminders, later Mail and a code-signature check on the peer).

| Need | Swift | Rust | Note |
|---|---|---|---|
| EventKit (`events.list`, `reminders.list`) | native: `EKEventStore`, `requestFullAccessToEvents()`, `predicateForEvents`, async API | `objc2-event-kit`, generated bindings, `unsafe` at every call, completion blocks bridged by hand | Swift: a module; Rust: a module of `unsafe` plus block bridging |
| `SMAppService.agent(plistName:)` register and unregister | native, two calls [A-sm] | `objc2-service-management`, `unsafe` | Swift: trivial |
| Peer identity, v1: `getsockopt(SOL_LOCAL, LOCAL_PEERCRED)` | Darwin call with an `inout xucred` and a length pointer: `unsafe` at one site | `rustix` socket options, or a `libc` call that is `unsafe` | even |
| Peer identity, later: `LOCAL_PEERTOKEN` → `SecCodeCopyGuestWithAttributes` → `SecCodeCheckValidity` | `import Security`; a CF-typed API; the audit token passed as `Data` | `objc2-security`, `unsafe` throughout (the higher-level `security-framework` crate does not have these calls) | Swift: idiomatic |
| JSON-RPC framing | `Codable` + `JSONDecoder`, standard library | `serde_json` | even |
| Descriptor-relative file operations | Darwin direct, `unsafe` marks inside `ZeugwartSys` (G5) | `rustix`, safe | Rust cleaner, same syscalls |
| Mail over Apple Events (later) | `NSAppleScript` or ScriptingBridge, native | an `osascript` child process (which the broker forbids: a child's TCC attribution is undocumented), or `objc2-foundation` bridging | Swift only, in practice |

In Rust, the Apple surface would be the largest `unsafe` surface in the program. In Swift under strict
memory safety, the `unsafe` count is the handful of pointer-taking syscalls in one module (measured:
two marks per `openat` call site, one per `fstat`).

---

## 6. Recommendation and rules

**Swift, with the settings below.** Parity on G1 to G7 holds once five conditions are met:

1. Swift 6 language mode.
2. Strict memory safety with all warnings treated as errors.
3. One noncopyable descriptor type that the project writes itself (§6.4).
4. Grep gates in the test suite (§6.3).
5. Blocking syscalls kept off Swift's cooperative thread pool (§6.5).

With those, every Apple-side need of the broker is a plain Swift call where Rust would need an
`unsafe` binding. The safety comes from the design (descriptors, inodes, no execute verb, audit before
the act); the language decides how many `unsafe` lines the design costs, and here Swift costs fewer.
Rust stays a sound choice for a broker that only serves files; it is not the better one for a broker
whose next capabilities are EventKit, Apple Events and `SecCode`.

### 6.1 Package settings

Every target uses the same strict settings:

```swift
// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),                 // compile-time data-race safety
    .strictMemorySafety(),                   // SE-0458: every unsafe construct needs `unsafe`
    .treatAllWarnings(as: .error),           // SE-0443: the marks are errors, not noise
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),   // SE-0461
    // Not .defaultIsolation(MainActor): SE-0466 is for apps with a main thread; a daemon stays nonisolated.
]

let package = Package(
    name: "zeugwart",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-system", from: "1.5.0"),   // FilePath, Errno only
    ],
    targets: [
        // The ONLY module allowed to contain `unsafe`.
        .target(name: "ZeugwartSys",
                dependencies: [.product(name: "SystemPackage", package: "swift-system")],
                swiftSettings: strict),
        // Protocol, client table, path rules, audit, server, mirror. No unsafe, no path-string file API.
        .target(name: "ZeugwartCore", dependencies: ["ZeugwartSys"], swiftSettings: strict),
        .executableTarget(name: "zeugwart", dependencies: ["ZeugwartCore"], swiftSettings: strict),
        .executableTarget(name: "zeugwart-cli", dependencies: ["ZeugwartCore"], swiftSettings: strict),
        .testTarget(name: "ZeugwartTests", dependencies: ["ZeugwartCore"], swiftSettings: strict),
    ]
)
```

The release build is `swift build -c release` (which is `-O`); the bundle is then assembled and
signed with Developer ID and the hardened runtime (is.ars.zeugwart.DEC-002). SwiftPM 6.2 honours all
of these settings: a deliberately unmarked unsafe call produced the `StrictMemorySafety` error, which
proves the setting reached the compiler.

### 6.2 Forbidden, by name

- `-Ounchecked` (measured: overflow wraps silently).
- `-enforce-exclusivity=unchecked` or `=none` (named by SE-0458 as disabling memory safety).
- `-no-warnings-as-errors`.
- Swift 5 language mode (measured: the data race of probe T3 compiles without a word).
- `.defaultIsolation(MainActor)`.
- `unsafeFlags`.

For comparison, the Rust counterparts would have been `overflow-checks = true` in `[profile.release]`
and `#![forbid(unsafe_code)]` outside the one system module. Gate 2b (§6.3) keeps the Swift list out
of `Package.swift`.

### 6.3 The gates

`tests/gates.sh` runs as part of the unit tests (suite `GateTests`) and by hand, and fails on any
violation, printing every offending line.

1. **`unsafe` confinement.** The token `unsafe` (as expression or attribute), `@unchecked`,
   `nonisolated(unsafe)`, `unowned(unsafe)`, `Unsafe*Pointer`, `withUnsafe*`, `unsafeBitCast` and
   `unsafelyUnwrapped` appear only under `Sources/ZeugwartSys/`. Strict memory safety already makes an
   unmarked unsafe construct a compile error everywhere; the gate confines the marked ones and adds the
   three attributes SE-0458 does not cover.
2. **No path-string file API.** `FileManager`, `URL(fileURLWithPath`, `fopen`, `open(`, `stat(`,
   `realpath`, `FileDescriptor.open`, `opendir`, and the descriptor-relative calls themselves
   (`openat`, `fstatat`, `mkdirat`, `unlinkat`, `renameat`) appear only in
   `Sources/ZeugwartSys/Paths.swift`, the file that implements path resolution and whose every open
   carries `O_NOFOLLOW_ANY`. Its one entry point for absolute paths, `openDirectory(absolutePath:)`,
   may be called elsewhere, for roots and for the state and log directories.
   - **2a** (added while building): frameworks with grants of their own or non-`Sendable` object
     graphs (EventKit, ServiceManagement, Security) are imported only in `ZeugwartSys`.
   - **2b** (added while building): the forbidden settings of §6.2 never appear in `Package.swift`
     outside a comment.
3. **No discard or trap on a request path.** `try!`, `try?`, `as!`, `fatalError(`, `precondition(`,
   `preconditionFailure(` and a forced `!` do not appear under `Sources/`. Tests may use them on
   fixtures. Request handlers return typed errors.

The same script runs the **compile-fail checks** of the descriptor type: the sources under
`tests/compile-fail/` (consume twice, copy after consume, implicit copy) are compiled with the strict
flags against the built `ZeugwartSys` module and must be refused, each with its expected diagnostic.

### 6.4 The one type

Every file descriptor is owned by `OwnedFD` (`Sources/ZeugwartSys/OwnedFD.swift`):

```swift
public struct OwnedFD: ~Copyable, Sendable {
    private let raw: Int32

    /// Called only by ZeugwartSys, right after a syscall returned a fresh descriptor.
    public init(takingOwnershipOf raw: Int32) { self.raw = raw }

    deinit { _ = close(raw) }

    /// Borrow the descriptor for one call. The number must not escape the closure.
    public func withRaw<R, E: Error>(_ body: (Int32) throws(E) -> R) throws(E) -> R { try body(raw) }

    /// The one escape: hands the number to a C call that takes ownership, and ends this value.
    public consuming func take() -> Int32 { let r = raw; discard self; return r }

    /// A second descriptor for the same open file (dup), used before fdopendir, which takes ownership.
    public func duplicate() throws(Errno) -> OwnedFD { ... }
}
```

Being noncopyable [SE-0390], it cannot be duplicated by assignment, a second `close` cannot be written,
and a use after `take()` is a compile error. `swift-system`'s `FileDescriptor` is copyable and is not
used for ownership (measured: a double close compiles). Probes T1 and T2 (use after consume refused,
implicit copy refused, close on scope exit) are the compile-fail checks of §6.3 and the unit suite
`OwnedFDTests`.

### 6.5 Threads

`openat`, `read`, `write`, `fsync` and `renameat` on iCloud paths can block, for example while a
dataless file downloads. Swift concurrency's cooperative pool assumes forward progress, so the broker
does **not** run syscalls in `async` functions on that pool. Each connection gets a dedicated thread
that owns its `OwnedFD`s and performs the syscalls; the request is handled synchronously on that
thread, audit row first.

Two parts of the original plan changed while building, each with a record:

- The plan put the client table and the audit log in actors, reached from the connection threads
  through `Task`. They sit behind `Mutex` from the Synchronization module instead, which keeps the
  compile-time `Sendable` checking without an async hop for every request (is.ars.zeugwart.DEC-006).
- The plan bounded the wait on a dataless file to 10 s with a `poll`/`kevent` timeout on the
  descriptor, because a task cancellation cannot interrupt a blocking `open(2)`. That cap is not
  implemented yet; `fs.read` retries `EINTR` three times and then answers `busy`
  (is.ars.zeugwart.DEC-007).

The broker spawns no helper processes for any TCC-protected call: whether macOS attributes a child's
access to the parent is undocumented, and the whole design exists to avoid relying on it.

---

## Sources

Swift Evolution (status as of 2026-10-12, `swiftlang/swift-evolution`, branch `main`):

- [SE-0302] [`Sendable` and `@Sendable` closures](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0302-concurrent-value-and-concurrent-closures.md), implemented in Swift 5.7.
- [SE-0390] [Noncopyable structs and enums](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0390-noncopyable-structs-and-enums.md), Swift 5.9: `~Copyable`, `deinit`, `consuming`/`borrowing`, `discard self`.
- [SE-0412] [Strict concurrency for global variables](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0412-strict-concurrency-for-global-variables.md), Swift 5.10.
- [SE-0413] [Typed throws](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0413-typed-throws.md), Swift 6.0.
- [SE-0414] [Region based isolation](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0414-region-based-isolation.md), Swift 6.0.
- [SE-0427] [Noncopyable generics](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0427-noncopyable-generics.md), Swift 6.0.
- [SE-0443] [Precise control flags over compiler warnings](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0443-warning-control-flags.md), Swift 6.1.
- [SE-0446] [Nonescapable types](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0446-non-escapable.md) and [SE-0447] [Span](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0447-span-access-shared-contiguous-storage.md), Swift 6.2; standard-library types require macOS 26.
- [SE-0458] [Opt-in strict memory safety checking](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0458-strict-memory-safety.md), Swift 6.2.
- [SE-0461] [Run nonisolated async functions on the caller's actor by default](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0461-async-function-isolation.md), Swift 6.2.
- [SE-0466] [Control default actor isolation inference](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0466-control-default-actor-isolation.md), Swift 6.2.

Swift documentation and libraries:

- [S-book-mem] The Swift Programming Language, [Memory Safety](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/memorysafety/).
- [S-book-ops] The Swift Programming Language, [Basic Operators](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/basicoperators/) (overflow is detected and disallowed).
- [S-drs] Swift 6 migration guide, [Data Race Safety](https://www.swift.org/migration/documentation/swift-6-concurrency-migration-guide/dataracesafety/).
- [S-abi] swift.org, [ABI Stability and More](https://www.swift.org/blog/abi-stability-and-more/) (2019).
- [SS-fd] `swift-system`, [`FileDescriptor.swift`](https://github.com/apple/swift-system/blob/main/Sources/System/FileDescriptor.swift).
- [SS-ops] `swift-system`, [`FileOperations.swift`](https://github.com/apple/swift-system/blob/main/Sources/System/FileOperations.swift) (three `open` overloads, `OpenOptions.noFollow`, no `openat`).
- [A-sm] Apple, [`SMAppService`](https://developer.apple.com/documentation/servicemanagement/smappservice) and [`agent(plistName:)`](https://developer.apple.com/documentation/servicemanagement/smappservice/agent(plistname:)).

Rust:

- [R-lint] rustc book, [`unsafe_code` lint](https://doc.rust-lang.org/rustc/lints/listing/allowed-by-default.html#unsafe-code).
- [R-ub] Rust Reference, [Behavior considered undefined](https://doc.rust-lang.org/reference/behavior-considered-undefined.html).
- [R-ovf] Rust Reference, [Operator expressions: overflow](https://doc.rust-lang.org/reference/expressions/operator-expr.html#overflow).
- [R-cargo] Cargo Book, [Profiles](https://doc.rust-lang.org/cargo/reference/profiles.html) (the release profile has `overflow-checks = false`).
- [R-ownedfd] [RFC 3128, I/O safety](https://github.com/rust-lang/rfcs/blob/master/text/3128-io-safety.md) and [`std::os::fd::OwnedFd`](https://doc.rust-lang.org/std/os/fd/struct.OwnedFd.html).
- [R-rustix] [`rustix::fs::OFlags::NOFOLLOW_ANY`](https://docs.rs/rustix/latest/rustix/fs/struct.OFlags.html).
