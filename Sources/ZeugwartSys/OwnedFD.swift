// The one type (docs/design/language.md §6.4): a file descriptor that closes itself exactly once.
// Noncopyable, so a second close or a use after consume is a compile error (T1/T2 of the note,
// checked by tests/gates.sh). A raw Int32 never leaves it except through `take()`, used only
// where a C call takes ownership (fdopendir).
import Darwin
public import SystemPackage

public struct OwnedFD: ~Copyable, Sendable {
    private let raw: Int32

    /// Called only by this module, right after a syscall returned a fresh descriptor.
    public init(takingOwnershipOf raw: Int32) {
        self.raw = raw
    }

    deinit {
        _ = close(raw)
    }

    /// Borrow the descriptor for one call. The number must not escape the closure.
    public func withRaw<R, E: Error>(_ body: (Int32) throws(E) -> R) throws(E) -> R {
        try body(raw)
    }

    /// The one escape: hands the number to a C call that takes ownership, and ends this value.
    public consuming func take() -> Int32 {
        let r = raw
        discard self
        return r
    }

    /// A second descriptor for the same open file (dup). Used before fdopendir, which takes ownership.
    public func duplicate() throws(Errno) -> OwnedFD {
        let d = dup(raw)
        guard d >= 0 else { throw Errno(rawValue: errno) }
        return OwnedFD(takingOwnershipOf: d)
    }
}
