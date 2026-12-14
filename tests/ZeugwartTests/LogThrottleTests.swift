// Found while diagnosing the CI failure on main 22509fe (2026-11-13): the suite fails on the code before its fix.
import Testing
@testable import ZeugwartCore

@Suite struct LogThrottleClockTests {
    /// The throttle of the connection lines read the clock before it took its lock, so a thread that read
    /// first could take the lock second and hand it a time before the last line's. `now - lastNs` on UInt64
    /// then trapped and ended the broker; two connections of one client that fail at once could do it.
    @Test func aTimeBeforeTheLastLineIsInsideTheInterval() {
        var all: [String: Broker.Quiet] = [:]
        #expect(Broker.admitLine(&all, key: "write c", now: 5_000_000_000) == 0)
        #expect(Broker.admitLine(&all, key: "write c", now: 4_999_999_000) == nil)
        #expect(Broker.admitLine(&all, key: "write c", now: 65_000_000_000) == 1)
        #expect(Broker.admitLine(&all, key: "credential c", now: 4_999_999_000) == 0)
    }
}
