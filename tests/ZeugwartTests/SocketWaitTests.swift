// First install on a real Mac (2026-11-02): `zeugwart selftest` run right after `register` failed with "cannot
// connect … No such file or directory"; the agent bound its socket a moment later.
import Testing
import Foundation
import ZeugwartSys
import SystemPackage
import Synchronization
@testable import ZeugwartCore

@Suite struct SocketWaitTests {
    /// is.ars.zeugwart.CLI-009: a socket bound 0.8 s after the client starts is waited for, and the wait is
    /// announced once.
    @Test func aSocketThatAppearsLaterIsWaitedFor() throws {
        let dir = try Fixture.make("socket-wait", "true")
        let path = dir + "/s"
        let held = Held()
        let binder = Thread {
            Thread.sleep(forTimeInterval: 0.8)
            do { held.set(try ListeningSocket.bind(path: path)) } catch {}
        }
        binder.start()
        var notices = 0
        let started = Date()
        let client = try BrokerClient.waitingForSocket(path, timeoutMs: 1_000, waitMs: 5_000, onWait: { notices += 1 })
        let seconds = Date().timeIntervalSince(started)
        #expect(client.socketPath == path)
        #expect(seconds >= 0.7 && seconds < 3, "connected after \(seconds) s")
        #expect(notices == 1)
        #expect(held.bound)
    }

    final class Held: Sendable {
        private let socket = Mutex<ListeningSocket?>(nil)
        func set(_ s: ListeningSocket) { socket.withLock { $0 = s } }
        var bound: Bool { socket.withLock { $0 != nil } }
    }

    /// is.ars.zeugwart.CLI-009: a socket that never appears fails with the connect error after the wait.
    @Test func aMissingSocketFailsAfterTheWait() throws {
        let dir = try Fixture.make("socket-missing", "true")
        let started = Date()
        var failure: ClientError?
        do { _ = try BrokerClient.waitingForSocket(dir + "/none", timeoutMs: 1_000, waitMs: 600) } catch { failure = error }
        let seconds = Date().timeIntervalSince(started)
        guard case .connect(_, let e)? = failure else { Issue.record("no connect error: \(String(describing: failure))"); return }
        #expect(e == .noSuchFileOrDirectory)
        #expect(seconds >= 0.5 && seconds < 2, "failed after \(seconds) s")
    }
}
