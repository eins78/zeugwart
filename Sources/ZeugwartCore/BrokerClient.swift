// The client side of the socket: one request in flight per connection (is.ars.zeugwart.WIRE-005).
import ZeugwartSys
public import SystemPackage
import Synchronization
import Foundation

public enum ClientError: Error, CustomStringConvertible, Sendable {
    case connect(String, Errno)
    case transport(Errno)
    case closed
    case malformed(String)
    case rpc(code: Int, message: String, errno: Int?)

    public var description: String {
        switch self {
        case .connect(let path, let e): "cannot connect to \(path): \(e)"
        case .transport(let e): "transport error: \(e)"
        case .closed: "the broker closed the connection"
        case .malformed(let why): "malformed response: \(why)"
        case .rpc(let code, let message, _): "broker error \(code): \(message)"
        }
    }

    public var rpcCode: Int? {
        if case .rpc(let code, _, _) = self { return code }
        return nil
    }
}

public final class BrokerClient: Sendable {
    private let connection: Connection
    private let counter = Mutex<Int>(0)
    public let socketPath: String
    /// Milliseconds to wait for a response line; -1 waits forever.
    public let timeoutMs: Int32

    private struct RawError: Decodable {
        let code: Int
        let message: String
        let data: JSONValue?
    }

    private struct RawResponse: Decodable {
        let id: JSONValue?
        let result: JSONValue?
        let error: RawError?
    }

    private struct Outgoing: Encodable {
        let jsonrpc = "2.0"
        let id: Int
        let method: String
        let params: JSONValue?
    }

    public init(socketPath: String, timeoutMs: Int32 = -1) throws(ClientError) {
        self.socketPath = socketPath
        self.timeoutMs = timeoutMs
        do { connection = try Connection.connect(path: socketPath) } catch {
            throw ClientError.connect(socketPath, error)
        }
    }

    /// Connects like `init`, but retries every 0.25 s for up to `waitMs` while the socket does not exist yet
    /// or refuses the connection: right after `register` the agent is still loading its client table, and its
    /// first Files & Folders prompts can hold it there (is.ars.zeugwart.CLI-009). `onWait` runs once, before
    /// the first retry. Any other failure, or the same one after `waitMs`, is thrown as `init` throws it.
    public static func waitingForSocket(_ socketPath: String, timeoutMs: Int32, waitMs: Int,
                                        onWait: () -> Void = {}) throws(ClientError) -> BrokerClient {
        let deadline = ContinuousClock.now + .milliseconds(waitMs)
        var waited = false
        while true {
            do { return try BrokerClient(socketPath: socketPath, timeoutMs: timeoutMs) } catch {
                guard case .connect(_, let e) = error, e == .noSuchFileOrDirectory || e == .connectionRefused,
                      ContinuousClock.now < deadline else { throw error }
                if !waited { onWait(); waited = true }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    public func call(_ method: String, _ params: JSONValue? = nil) throws(ClientError) -> JSONValue {
        let id = counter.withLock { c in
            c += 1
            return c
        }
        let line = JSONLine.encode(Outgoing(id: id, method: method, params: params))
        do { try connection.writeLine(line) } catch { throw ClientError.transport(error) }
        let reply: [UInt8]?
        do { reply = try connection.readLine(maxBytes: 96 * 1024 * 1024, timeoutMs: timeoutMs) } catch {
            throw ClientError.transport(error)
        }
        guard let reply else { throw ClientError.closed }
        let decoded: RawResponse
        do { decoded = try JSONLine.decode(RawResponse.self, from: reply) } catch {
            throw ClientError.malformed(error.message)
        }
        if let e = decoded.error {
            throw ClientError.rpc(code: e.code, message: e.message, errno: e.data?["errno"]?.intValue)
        }
        guard decoded.id?.intValue == id else { throw ClientError.malformed("response id mismatch") }
        return decoded.result ?? .null
    }
}
