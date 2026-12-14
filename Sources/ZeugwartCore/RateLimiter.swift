// max_ops_per_min per client row (is.ars.zeugwart.FS-012): a fixed one-minute window. sys.ping is exempt so
// a saturated client can still be probed (T8).
import Synchronization

public final class RateLimiter: Sendable {
    private struct Window {
        var startedNs: Int64
        var count: Int
    }

    private let windows = Mutex<[String: Window]>([:])
    private static let windowNs: Int64 = 60_000_000_000

    public init() {}

    /// Returns false when the client has used up its minute.
    public func admit(client: String, limit: Int, nowNs: Int64) -> Bool {
        windows.withLock { table in
            var w = table[client] ?? Window(startedNs: nowNs, count: 0)
            if nowNs - w.startedNs >= RateLimiter.windowNs {
                w = Window(startedNs: nowNs, count: 0)
            }
            w.count += 1
            table[client] = w
            return w.count <= limit
        }
    }
}
