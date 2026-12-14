// JSON-RPC 2.0 over newline-delimited UTF-8 (is.ars.zeugwart.WIRE-004), and the broker's error namespace.
public import SystemPackage

public struct Request: Decodable, Sendable {
    public let jsonrpc: String?
    public let id: JSONValue?
    public let method: String
    public let params: JSONValue?

    public init(id: JSONValue?, method: String, params: JSONValue?) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct Response: Encodable, Sendable {
    public let jsonrpc = "2.0"
    public let id: JSONValue
    public let result: JSONValue?
    public let error: ErrorObject?

    public struct ErrorObject: Encodable, Sendable {
        public let code: Int
        public let message: String
        public let data: JSONValue?
    }

    public init(id: JSONValue?, result: JSONValue) {
        self.id = id ?? .null
        self.result = result
        self.error = nil
    }

    public init(id: JSONValue?, error: BrokerError) {
        self.id = id ?? .null
        self.result = nil
        self.error = ErrorObject(code: error.code, message: error.message, data: error.data)
    }
}

/// Stable error codes (is.ars.zeugwart.WIRE-009, is.ars.zeugwart.WIRE-011). A refusal never names a path outside the client's root.
public enum BrokerError: Error, Sendable, Equatable {
    case unauthorised(String)           // -32001 unknown client, uid mismatch
    case forbidden(String)              // -32002 root or verb not granted
    case refused(String)                // -32003 path escape, type, device, hardlink, cap exceeded
    case auditFailed(Errno?)            // -32004
    case notFound                       // -32005
    case busy                           // -32006 dataless iCloud file still downloading
    case other(String, Errno?)          // -32000 with data.errno where a syscall failed
    case invalidRequest(String)         // -32600
    case methodNotFound(String)         // -32601
    case invalidParams(String)          // -32602

    public var code: Int {
        switch self {
        case .unauthorised: -32001
        case .forbidden: -32002
        case .refused: -32003
        case .auditFailed: -32004
        case .notFound: -32005
        case .busy: -32006
        case .other: -32000
        case .invalidRequest: -32600
        case .methodNotFound: -32601
        case .invalidParams: -32602
        }
    }

    public var message: String {
        switch self {
        case .unauthorised(let why): "unauthorised: \(why)"
        case .forbidden(let why): "forbidden: \(why)"
        case .refused(let why): "refused: \(why)"
        case .auditFailed(let e): "audit_failed" + (e.map { ": \($0)" } ?? "")
        case .notFound: "not_found"
        case .busy: "busy: file is being downloaded, retry"
        case .other(let why, let e): why + (e.map { ": \($0)" } ?? "")
        case .invalidRequest(let why): "invalid request: \(why)"
        case .methodNotFound(let m): "method not found: \(m)"
        case .invalidParams(let why): "invalid params: \(why)"
        }
    }

    public var data: JSONValue? {
        switch self {
        case .auditFailed(let e?), .other(_, let e?):
            .object(["errno": .int(Int(e.rawValue))])
        default:
            nil
        }
    }

    public var errnoValue: Int? {
        switch self {
        case .auditFailed(let e?), .other(_, let e?): Int(e.rawValue)
        default: nil
        }
    }

    /// Short label for the audit log.
    public var label: String {
        switch self {
        case .unauthorised: "unauthorised"
        case .forbidden: "forbidden"
        case .refused: "refused"
        case .auditFailed: "audit_failed"
        case .notFound: "not_found"
        case .busy: "busy"
        case .other: "error"
        case .invalidRequest: "invalid_request"
        case .methodNotFound: "method_not_found"
        case .invalidParams: "invalid_params"
        }
    }
}

/// Typed access to request params; every miss is `invalidParams`.
public struct Params: Sendable {
    private let object: [String: JSONValue]

    /// No parameters: what the audit row reads from a request whose `params` are refused.
    public init() { object = [:] }

    public init(_ value: JSONValue?) throws(BrokerError) {
        switch value {
        case nil, .null?: object = [:]
        case .object(let o)?: object = o
        default: throw BrokerError.invalidParams("params must be an object")
        }
    }

    public func string(_ key: String) throws(BrokerError) -> String {
        guard let s = object[key]?.stringValue else { throw BrokerError.invalidParams("\(key) must be a string") }
        return s
    }

    /// For the audit row: the value if it is a string, without failing the request here.
    public func stringIfPresent(_ key: String) -> String? {
        object[key]?.stringValue
    }

    public func optionalString(_ key: String) throws(BrokerError) -> String? {
        guard let v = object[key], v != .null else { return nil }
        guard let s = v.stringValue else { throw BrokerError.invalidParams("\(key) must be a string") }
        return s
    }

    public func int(_ key: String, default value: Int? = nil) throws(BrokerError) -> Int {
        guard let v = object[key], v != .null else {
            if let value { return value }
            throw BrokerError.invalidParams("\(key) is required")
        }
        guard let i = v.intValue else { throw BrokerError.invalidParams("\(key) must be an integer") }
        return i
    }

    public func optionalInt64(_ key: String) throws(BrokerError) -> Int64? {
        guard let v = object[key], v != .null else { return nil }
        guard let i = v.int64Value else { throw BrokerError.invalidParams("\(key) must be an integer") }
        return i
    }

    /// A finite number, integer or not (coordinates, radii).
    public func optionalDouble(_ key: String) throws(BrokerError) -> Double? {
        guard let v = object[key], v != .null else { return nil }
        let d: Double
        switch v {
        case .integer(let i): d = Double(i)
        case .number(let n): d = n
        default: throw BrokerError.invalidParams("\(key) must be a number")
        }
        guard d.isFinite else { throw BrokerError.invalidParams("\(key) must be a finite number") }
        return d
    }

    /// A nested object, read with the same typed accessors.
    public func optionalObject(_ key: String) throws(BrokerError) -> Params? {
        guard let v = object[key], v != .null else { return nil }
        guard case .object = v else { throw BrokerError.invalidParams("\(key) must be an object") }
        return try Params(v)
    }

    public func bool(_ key: String, default value: Bool) throws(BrokerError) -> Bool {
        guard let v = object[key], v != .null else { return value }
        guard let b = v.boolValue else { throw BrokerError.invalidParams("\(key) must be a boolean") }
        return b
    }
}
