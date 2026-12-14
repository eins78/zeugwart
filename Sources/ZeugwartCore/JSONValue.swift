// A small JSON model for JSON-RPC params and results. Codable, Sendable, no Foundation types leak.
import Foundation

public enum JSONValue: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case integer(Int64)          // kept apart from Double so nanosecond timestamps and inodes stay exact
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    private static func attempt<T: Decodable>(_ c: any SingleValueDecodingContainer, _ type: T.Type) -> T? {
        do { return try c.decode(type) } catch { return nil }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = JSONValue.attempt(c, Bool.self) {
            self = .bool(b)
        } else if let i = JSONValue.attempt(c, Int64.self) {
            self = .integer(i)
        } else if let n = JSONValue.attempt(c, Double.self) {
            self = .number(n)
        } else if let s = JSONValue.attempt(c, String.self) {
            self = .string(s)
        } else if let a = JSONValue.attempt(c, [JSONValue].self) {
            self = .array(a)
        } else if let o = JSONValue.attempt(c, [String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a JSON value")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .integer(let i): try c.encode(i)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    // MARK: Accessors

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .integer(let i): return Int(exactly: i)
        // `exactly:` and not a range check: Double(Int.max) rounds up to 2^63, so `n <= Double(Int.max)`
        // let 9223372036854775808 through and Int(n) trapped (a client could crash the agent).
        case .number(let n): return Int(exactly: n)
        default: return nil
        }
    }

    public var int64Value: Int64? {
        switch self {
        case .integer(let i): return i
        case .number(let n): return Int64(exactly: n)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    public static func int(_ v: Int) -> JSONValue { .integer(Int64(v)) }
    public static func int64(_ v: Int64) -> JSONValue { .integer(v) }
    public static func uint64(_ v: UInt64) -> JSONValue { .integer(Int64(clamping: v)) }
}

/// Encodes and decodes one line. Decoding failures are reported as `BrokerError.invalidRequest`.
public enum JSONLine {
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func encode<T: Encodable>(_ value: T) -> [UInt8] {
        // Encoding a value built from JSONValue and strings cannot fail; an unexpected failure
        // becomes a minimal error line rather than a trap (gate 3).
        do {
            return Array(try encoder().encode(value))
        } catch {
            return Array(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32000,"message":"encode failed"}}"#.utf8)
        }
    }

    /// The deepest nesting of arrays and objects a line may carry (is.ars.zeugwart.WIRE-018). A request
    /// needs four levels; the decoder and encoder recurse per level on a connection thread's
    /// 1 MiB stack, and a debug build overflowed it at about 470 levels (deep review 2026-10-20).
    public static let maxDepth = 32

    /// The most values a line may carry, arrays and objects included; a string of any length is one
    /// (is.ars.zeugwart.WIRE-022). A request carries a few dozen. The decoder builds one value per
    /// scalar, 60 to 130 times the line's size in memory, before the rate limit and the audit: an
    /// 8 MiB ping cost about 500 MiB (deep run 4).
    public static let maxValues = 4096

    /// Why a request line must not reach the decoder, or nil: arrays and objects nested deeper than
    /// `maxDepth`, or more than `maxValues` values (counted as `[`, `{` and `,` outside strings,
    /// plus one). Malformed input is left to the decoder. Replies (BrokerClient) carry more values
    /// and are bounded by the broker's caps instead.
    static func requestRefusal(of bytes: [UInt8]) -> String? {
        guard depth(of: bytes, limit: maxDepth) != nil else { return "nested deeper than \(maxDepth) levels" }
        var values = 1
        var inString = false, escaped = false
        for b in bytes {
            if inString {
                if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                continue
            }
            switch b {
            case 0x22: inString = true
            case 0x2C, 0x5B, 0x7B:
                values += 1
                if values > maxValues { return "more than \(maxValues) values" }
            default: break
            }
        }
        return nil
    }

    /// The nesting depth of `bytes`, counting `[` and `{` outside strings, or nil as soon as it
    /// passes `limit`. Malformed input is left to the decoder.
    static func depth(of bytes: [UInt8], limit: Int) -> Int? {
        var depth = 0, deepest = 0
        var inString = false, escaped = false
        for b in bytes {
            if inString {
                if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                continue
            }
            switch b {
            case 0x22: inString = true
            case 0x5B, 0x7B:
                depth += 1
                if depth > limit { return nil }
                deepest = max(deepest, depth)
            case 0x5D, 0x7D: depth -= 1
            default: break
            }
        }
        return deepest
    }

    /// A request line from a client (is.ars.zeugwart.WIRE-018, is.ars.zeugwart.WIRE-022).
    public static func decodeRequest<T: Decodable>(_ type: T.Type, from bytes: [UInt8]) throws(BrokerError) -> T {
        if let why = requestRefusal(of: bytes) { throw BrokerError.invalidRequest(why) }
        return try decode(type, from: bytes)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from bytes: [UInt8]) throws(BrokerError) -> T {
        guard depth(of: bytes, limit: maxDepth) != nil else {
            throw BrokerError.invalidRequest("nested deeper than \(maxDepth) levels")
        }
        do {
            return try JSONDecoder().decode(type, from: Data(bytes))
        } catch {
            throw BrokerError.invalidRequest("malformed JSON: \(error.localizedDescription)")
        }
    }
}
