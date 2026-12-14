// AF_UNIX stream sockets (is.ars.zeugwart.WIRE-001) and the peer credential (is.ars.zeugwart.AUTH-002). The broker binds one
// socket per client; the CLI connects to one. Lines are newline-delimited UTF-8.
import Darwin
public import SystemPackage
import Synchronization

public enum UnixSocket {
    /// sun_path holds 104 bytes including the terminator.
    public static let maximumPathLength = 103

    fileprivate static func address(for path: String) throws(Errno) -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= maximumPathLength, !bytes.contains(0) else {
            throw Errno(rawValue: ENAMETOOLONG)
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
#if compiler(>=6.4)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() {
                unsafe raw[i] = b
            }
            unsafe raw[bytes.count] = 0
        }
#else
        unsafe withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() {
                unsafe raw[i] = b
            }
            unsafe raw[bytes.count] = 0
        }
#endif
        return addr
    }

    fileprivate static func newSocket() throws(Errno) -> OwnedFD {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Errno(rawValue: errno) }
        let owned = OwnedFD(takingOwnershipOf: fd)
        _ = owned.withRaw { (d: Int32) -> Int32 in fcntl(d, F_SETFD, FD_CLOEXEC) }
        try noSignalOnClosedPeer(owned)
        return owned
    }

    /// A write to a connection whose peer has gone fails with EPIPE instead of raising SIGPIPE,
    /// whose default action ends the process (is.ars.zeugwart.WIRE-016). Set on every socket, the
    /// accepted ones included; a socket without it is not used.
    fileprivate static func noSignalOnClosedPeer(_ fd: borrowing OwnedFD) throws(Errno) {
        var one: Int32 = 1
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            unsafe setsockopt(d, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    fileprivate static func withSockaddr<R>(_ addr: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
#if compiler(>=6.4)
        return withUnsafePointer(to: &addr) { p in
            unsafe p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                unsafe body(sa, len)
            }
        }
#else
        return unsafe withUnsafePointer(to: &addr) { p in
            unsafe p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                unsafe body(sa, len)
            }
        }
#endif
    }
}

/// A bound, listening socket. Stale socket files from a crash are unlinked before bind (is.ars.zeugwart.WIRE-002).
public final class ListeningSocket: Sendable {
    private let fd: OwnedFD
    public let path: String

    private init(fd: consuming OwnedFD, path: String) {
        self.fd = fd
        self.path = path
    }

    public static func bind(path: String, backlog: Int32 = 16) throws(Errno) -> ListeningSocket {
        var addr = try UnixSocket.address(for: path)
        let fd = try UnixSocket.newSocket()
        Paths.removeSocketFile(absolutePath: path)
        let bound = fd.withRaw { (d: Int32) -> Int32 in
            unsafe UnixSocket.withSockaddr(&addr) { sa, len in
                unsafe Darwin.bind(d, sa, len)
            }
        }
        guard bound == 0 else { throw Errno(rawValue: errno) }
        do { try Paths.setSocketFileMode(absolutePath: path, mode: 0o600) } catch {
            Paths.removeSocketFile(absolutePath: path)
            throw error
        }
        let listening = fd.withRaw { (d: Int32) -> Int32 in listen(d, backlog) }
        guard listening == 0 else { throw Errno(rawValue: errno) }
        return ListeningSocket(fd: fd, path: path)
    }

    /// `Errno.connectionAbort` when the peer hung up before the accept finished: setting
    /// SO_NOSIGPIPE on such a socket fails with EINVAL, and there is nothing to serve or report.
    public func accept() throws(Errno) -> Connection {
        while true {
            let c = fd.withRaw { (d: Int32) -> Int32 in
                Darwin.accept(d, nil, nil)
            }
            if c >= 0 {
                let owned = OwnedFD(takingOwnershipOf: c)
                _ = owned.withRaw { (d: Int32) -> Int32 in fcntl(d, F_SETFD, FD_CLOEXEC) }
                do { try UnixSocket.noSignalOnClosedPeer(owned) } catch {
                    throw error == .invalidArgument ? Errno.connectionAbort : error
                }
                return Connection(fd: owned)
            }
            let e = Errno(rawValue: errno)
            if e != .interrupted { throw e }
        }
    }

    /// Waits until at least one of `sockets` has a pending connection; returns their indices.
    /// A negative timeout waits forever. An empty result means the timeout passed.
    public static func readyToAccept(_ sockets: [ListeningSocket], timeoutMs: Int32) throws(Errno) -> [Int] {
        var pollers: [pollfd] = []
        for s in sockets {
            let raw = s.fd.withRaw { (d: Int32) -> Int32 in d }   // the number stays inside this function
            pollers.append(pollfd(fd: raw, events: Int16(POLLIN), revents: 0))
        }
#if compiler(>=6.4)
        let rc = pollers.withUnsafeMutableBufferPointer { buf in
            unsafe poll(buf.baseAddress, nfds_t(buf.count), timeoutMs)
        }
#else
        let rc = unsafe pollers.withUnsafeMutableBufferPointer { buf in
            unsafe poll(buf.baseAddress, nfds_t(buf.count), timeoutMs)
        }
#endif
        if rc < 0 {
            let e = Errno(rawValue: errno)
            if e == .interrupted { return [] }
            throw e
        }
        var ready: [Int] = []
        for (i, p) in pollers.enumerated() where (p.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
            ready.append(i)
        }
        return ready
    }

    /// Unlinks the socket file (clean exit, is.ars.zeugwart.WIRE-003).
    public func unlinkPath() {
        Paths.removeSocketFile(absolutePath: path)
    }
}

/// One accepted or dialled connection, used by one thread at a time. The read buffer sits
/// behind a Mutex so the class is Sendable without an unchecked conformance.
public final class Connection: Sendable {
    private let fd: OwnedFD
    private let pending = Mutex<Pending>(Pending())

    /// Bytes read but not yet returned, and how far they are known to hold no newline: each read
    /// searches only the new bytes. A search from the start after every read cost time quadratic
    /// in the line, minutes of CPU for one 96 MiB line (deep run 3, is.ars.zeugwart.WIRE-019).
    private struct Pending {
        var bytes: [UInt8] = []
        var scanned = 0
    }

    fileprivate init(fd: consuming OwnedFD) {
        self.fd = fd
    }

    public static func connect(path: String) throws(Errno) -> Connection {
        var addr = try UnixSocket.address(for: path)
        let fd = try UnixSocket.newSocket()
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            unsafe UnixSocket.withSockaddr(&addr) { sa, len in
                unsafe Darwin.connect(d, sa, len)
            }
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
        return Connection(fd: fd)
    }

    /// The uid of the process at the other end, from the kernel (LOCAL_PEERCRED), never from the request.
    public func peerUID() throws(Errno) -> UInt32 {
        var cred = xucred()
        var len = socklen_t(MemoryLayout<xucred>.size)
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            unsafe getsockopt(d, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
        guard cred.cr_version == UInt32(XUCRED_VERSION) else { throw Errno.notSupported }
        return UInt32(cred.cr_uid)
    }

    /// One line without its newline, or nil at end of stream (an unterminated tail is dropped). `timeoutMs` < 0 waits forever;
    /// otherwise a line not complete within `timeoutMs` of the call throws `Errno.timedOut`. The
    /// deadline is fixed at the call: a wait that restarted on every byte let a client trickle one
    /// byte per timeout and hold a growing buffer for good (deep run 3, is.ars.zeugwart.WIRE-020).
    public func readLine(maxBytes: Int, timeoutMs: Int32) throws(Errno) -> [UInt8]? {
        let deadline = Connection.deadline(timeoutMs)
        while true {
            let line: [UInt8]? = pending.withLock { p in
                if let nl = p.bytes[p.scanned...].firstIndex(of: 0x0A) {
                    let line = Array(p.bytes[..<nl])
                    p.bytes.removeSubrange(...nl)
                    p.scanned = 0
                    return line
                }
                p.scanned = p.bytes.count
                return nil
            }
            if let line { return line }
            let overLimit = pending.withLock { $0.bytes.count > maxBytes }
            if overLimit { throw Errno.outOfRange }

            if let deadline {
                try wait(for: POLLIN, timeoutMs: try Connection.remainingMs(until: deadline))
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = fd.withRaw { (d: Int32) -> Int in
#if compiler(>=6.4)
                return chunk.withUnsafeMutableBytes { raw in
                    unsafe Darwin.read(d, raw.baseAddress, raw.count)
                }
#else
                return unsafe chunk.withUnsafeMutableBytes { raw in
                    unsafe Darwin.read(d, raw.baseAddress, raw.count)
                }
#endif
            }
            if n < 0 {
                let e = Errno(rawValue: errno)
                if e == .interrupted || e == .wouldBlock { continue }
                throw e
            }
            if n == 0 {
                // Bytes after the last line feed are not a line: a request or a reply is complete with its newline
                // (is.ars.zeugwart.WIRE-023).
                pending.withLock { $0 = Pending() }
                return nil
            }
            pending.withLock { $0.bytes.append(contentsOf: chunk[..<n]) }
        }
    }

    private func setNonBlocking(_ on: Bool) throws(Errno) {
        let rc = fd.withRaw { (d: Int32) -> Int32 in
            let flags = fcntl(d, F_GETFL)
            guard flags >= 0 else { return -1 }
            return fcntl(d, F_SETFL, on ? flags | O_NONBLOCK : flags & ~O_NONBLOCK)
        }
        guard rc == 0 else { throw Errno(rawValue: errno) }
    }

    /// Waits until the socket is ready for `events` (POLLIN or POLLOUT), at most `timeoutMs`.
    private func wait(for events: Int32, timeoutMs: Int32) throws(Errno) {
        var p = fd.withRaw { (d: Int32) -> pollfd in pollfd(fd: d, events: Int16(events), revents: 0) }
#if compiler(>=6.4)
        let rc = withUnsafeMutablePointer(to: &p) { ptr in
            unsafe poll(ptr, 1, timeoutMs)
        }
#else
        let rc = unsafe withUnsafeMutablePointer(to: &p) { ptr in
            unsafe poll(ptr, 1, timeoutMs)
        }
#endif
        if rc == 0 { throw Errno.timedOut }
        if rc < 0 {
            let e = Errno(rawValue: errno)
            if e != .interrupted { throw e }
        }
    }

    /// The deadline `timeoutMs` from now, or nil for no deadline (a negative timeout).
    private static func deadline(_ timeoutMs: Int32) -> UInt64? {
        timeoutMs < 0 ? nil : Clock.monotonicNs() + UInt64(timeoutMs) * 1_000_000
    }

    /// Milliseconds left until `deadline`, at least 1; `Errno.timedOut` once it has passed.
    private static func remainingMs(until deadline: UInt64) throws(Errno) -> Int32 {
        let now = Clock.monotonicNs()
        guard now < deadline else { throw Errno.timedOut }
        return Int32(clamping: max(1, (deadline - now) / 1_000_000))
    }

    /// Writes the line and its newline. With `timeoutMs` ≥ 0 the whole line must be taken by the
    /// peer within that time, else `Errno.timedOut`: a client that sends requests and never reads
    /// the answers held a connection thread and its answer in memory for good (deep run 3,
    /// is.ars.zeugwart.WIRE-020). With a deadline the socket is non-blocking for the call and the
    /// waits between writes are polls for the time left: a blocking write under SO_SNDTIMEO restarted
    /// its wait each time the peer took some bytes, so a client reading in drips held the answer 24
    /// times past the deadline (deep run 4). `MSG_DONTWAIT` is not honoured by send(2) here.
    public func writeLine(_ bytes: [UInt8], timeoutMs: Int32 = -1) throws(Errno) {
        var out = bytes
        out.append(0x0A)
        try writeBytes(out, timeoutMs: timeoutMs)
    }

    /// Writes `out` as it is, no newline added, under the deadline rules of `writeLine`.
    public func writeBytes(_ out: [UInt8], timeoutMs: Int32 = -1) throws(Errno) {
        let deadline = Connection.deadline(timeoutMs)
        if deadline != nil { try setNonBlocking(true) }
        defer { if deadline != nil { do { try setNonBlocking(false) } catch {} } }   // fcntl on an open descriptor
        var written = 0
        while written < out.count {
            if let deadline { try wait(for: POLLOUT, timeoutMs: try Connection.remainingMs(until: deadline)) }
            let n = fd.withRaw { (d: Int32) -> Int in
#if compiler(>=6.4)
                return out.withUnsafeBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + written }
                    return unsafe Darwin.write(d, at, out.count - written)
                }
#else
                return unsafe out.withUnsafeBytes { raw in
                    let at = unsafe raw.baseAddress.map { unsafe $0 + written }
                    return unsafe Darwin.write(d, at, out.count - written)
                }
#endif
            }
            if n >= 0 {
                written += n
            } else {
                let e = Errno(rawValue: errno)
                // EAGAIN only while non-blocking: the next poll waits for room or the deadline.
                if e == .interrupted || (e == .wouldBlock && deadline != nil) { continue }
                throw e
            }
        }
    }
}
