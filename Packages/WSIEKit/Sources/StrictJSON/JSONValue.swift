import Foundation

/// A parsed JSON document that keeps what the lint needs and `JSONDecoder`
/// hides: object key order, the raw number text (so 3 and 3.0 differ), and
/// the exact shape of malformed input. The lint reads dish files through this
/// type so a bad field becomes an error line, never a crash.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    /// Strings and keys compare scalar by scalar, never by canonical
    /// equivalence (`ScalarText`).
    public static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        case let (.string(x), .string(y)): return x.unicodeScalars.elementsEqual(y.unicodeScalars)
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.0.unicodeScalars.elementsEqual($1.0.unicodeScalars) && $0.1 == $1.1 }
        default: return false
        }
    }

    public func hash(into h: inout Hasher) {
        switch self {
        case .null: h.combine(0)
        case let .bool(x): h.combine(x)
        case let .number(x): h.combine(x)
        case let .string(x): h.combine(ScalarText(x))
        case let .array(x): h.combine(x)
        case let .object(x):
            for (k, v) in x { h.combine(ScalarText(k)); h.combine(v) }
        }
    }

    // MARK: Access

    public subscript(key: String) -> JSONValue? {
        if case let .object(pairs) = self {
            return pairs.first(where: { $0.0.unicodeScalars.elementsEqual(key.unicodeScalars) })?.1
        }
        return nil
    }

    public var objectKeys: [String]? {
        if case let .object(pairs) = self { return pairs.map(\.0) }
        return nil
    }

    public var string: String? {
        if case let .string(s) = self { return s }
        return nil
    }

    public var array: [JSONValue]? {
        if case let .array(a) = self { return a }
        return nil
    }

    public var isObject: Bool {
        if case .object = self { return true }
        return false
    }

    /// Any number; nil for booleans and everything else.
    public var number: Double? {
        if case let .number(raw) = self { return Double(raw) }
        return nil
    }

    /// A whole number written without a fraction or exponent.
    public var int: Int? {
        if case let .number(raw) = self, !raw.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
            return Int(raw)
        }
        return nil
    }

    /// A list made only of strings, else nil.
    public var stringList: [String]? {
        guard let a = array else { return nil }
        var out: [String] = []
        for v in a {
            guard let s = v.string else { return nil }
            out.append(s)
        }
        return out
    }

    // MARK: Parse

    public struct ParseError: Error, CustomStringConvertible {
        public let offset: Int
        public let reason: String
        public var description: String { "JSON error at byte \(offset): \(reason)" }
    }

    /// Throws on a repeated key. Keys repeat when `String ==` says so, unlike
    /// `==` on two values: a `String`-keyed dictionary, which `plain` and
    /// `JSONDecoder` give, holds canonically equivalent keys as one.
    public static func parse(_ data: Data) throws -> JSONValue {
        var p = Parser(bytes: Array(data))
        p.skipSpace()
        if p.bytes.starts(with: [0xEF, 0xBB, 0xBF]) { p.i = 3 }
        let v = try p.value(depth: 0)
        p.skipSpace()
        guard p.i == p.bytes.count else { throw ParseError(offset: p.i, reason: "trailing text") }
        return v
    }

    public static func parse(_ text: String) throws -> JSONValue {
        try parse(Data(text.utf8))
    }

    /// Reads a file of this repo into `T`: `parse` first, so a repeated key
    /// throws, then `JSONDecoder` on the same bytes. `JSONDecoder` alone keeps
    /// one of the two values and says nothing (`RepoJSONReadTests`).
    package static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        _ = try parse(data)
        return try JSONDecoder().decode(type, from: data)
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        func fail(_ reason: String) -> ParseError { ParseError(offset: i, reason: reason) }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 64 else { throw fail("nested too deep") }
            skipSpace()
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var pairs: [(String, JSONValue)] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                while true {
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                    let k = try string()
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                    i += 1
                    let v = try value(depth: depth + 1)
                    if pairs.contains(where: { $0.0 == k }) { throw fail("duplicate key \"\(k)\"") }
                    pairs.append((k, v))
                    skipSpace()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
                    throw fail("expected ',' or '}'")
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [JSONValue] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw fail("expected ',' or ']'")
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                try literal("true"); return .bool(true)
            case UInt8(ascii: "f"):
                try literal("false"); return .bool(false)
            case UInt8(ascii: "n"):
                try literal("null"); return .null
            default:
                return .number(try number())
            }
        }

        mutating func literal(_ word: String) throws {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<(i + w.count)]) == w else { throw fail("bad literal") }
            i += w.count
        }

        mutating func number() throws -> String {
            let start = i
            func digits() -> Int {
                let s = i
                while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 { i += 1 }
                return i - s
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
            let lead = i
            guard digits() > 0 else { throw fail("bad number") }
            if bytes[lead] == 0x30, i - lead > 1 { throw fail("leading zero") }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard digits() > 0 else { throw fail("bad fraction") }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard digits() > 0 else { throw fail("bad exponent") }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count else { throw fail("bad \\u escape") }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[i]
                let d: UInt32
                switch c {
                case 0x30...0x39: d = UInt32(c - 0x30)
                case 0x41...0x46: d = UInt32(c - 0x41 + 10)
                case 0x61...0x66: d = UInt32(c - 0x61 + 10)
                default: throw fail("bad \\u escape")
                }
                v = v * 16 + d
                i += 1
            }
            return v
        }

        mutating func string() throws -> String {
            i += 1  // opening quote
            var out: [UInt8] = []
            while true {
                guard i < bytes.count else { throw fail("unterminated string") }
                let c = bytes[i]
                if c == UInt8(ascii: "\"") { i += 1; break }
                if c < 0x20 { throw fail("control character in string") }
                if c != UInt8(ascii: "\\") { out.append(c); i += 1; continue }
                i += 1
                guard i < bytes.count else { throw fail("unterminated escape") }
                let e = bytes[i]
                i += 1
                switch e {
                case UInt8(ascii: "\""): out.append(0x22)
                case UInt8(ascii: "\\"): out.append(0x5C)
                case UInt8(ascii: "/"): out.append(0x2F)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    var code = try hex4()
                    if (0xD800..<0xDC00).contains(code) {
                        guard i + 6 <= bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") else {
                            throw fail("lone surrogate")
                        }
                        i += 2
                        let low = try hex4()
                        guard (0xDC00..<0xE000).contains(low) else { throw fail("bad surrogate pair") }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw fail("bad code point") }
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default:
                    throw fail("bad escape")
                }
            }
            // Not String(bytes:encoding:): Foundation drops a leading U+FEFF
            // there. A round trip finds bytes that are not UTF-8.
            let s = String(decoding: out, as: UTF8.self)
            guard s.utf8.elementsEqual(out) else { throw fail("invalid UTF-8") }
            return s
        }
    }

    // MARK: Plain values

    /// The value as plain Swift values: `[String: Any]`, `[Any]`, `String`,
    /// `Bool`, `Int` (a number with no point or exponent), `Double` or
    /// `NSNull`. Every string keeps its scalars as written, which
    /// `JSONSerialization` does not promise (it can drop a string's leading
    /// U+FEFF), so test tables that hold exact text read through this.
    package var plain: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(b): return b
        case let .number(raw): return int ?? Double(raw)!
        case let .string(s): return s
        case let .array(a): return a.map(\.plain)
        case let .object(pairs):
            var o: [String: Any] = [:]
            for (k, v) in pairs { o[k] = v.plain }
            return o
        }
    }

    /// The reverse of `plain`, object keys sorted. Throws on any other type.
    package init(plain x: Any) throws {
        switch x {
        case is NSNull: self = .null
        case let b as Bool where type(of: x) == Bool.self: self = .bool(b)
        case let i as Int where type(of: x) == Int.self: self = .number(String(i))
        case let d as Double where type(of: x) == Double.self && d.isFinite: self = .number("\(d)")
        case let s as String: self = .string(s)
        case let a as [Any]: self = try .array(a.map { try JSONValue(plain: $0) })
        case let o as [String: Any]:
            self = try .object(o.keys.sorted().map { ($0, try JSONValue(plain: o[$0]!)) })
        default:
            throw ParseError(offset: 0, reason: "no JSON form for a \(type(of: x))")
        }
    }

    // MARK: Write

    /// Compact JSON with object keys in their stored order and numbers as
    /// written. Output depends only on the value, so it is the same on every
    /// platform.
    public func serialized() -> String {
        var out = ""
        write(to: &out)
        return out
    }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .number(raw): out += raw
        case let .string(s): JSONValue.writeString(s, to: &out)
        case let .array(a):
            out += "["
            for (n, v) in a.enumerated() {
                if n > 0 { out += "," }
                v.write(to: &out)
            }
            out += "]"
        case let .object(pairs):
            out += "{"
            for (n, (k, v)) in pairs.enumerated() {
                if n > 0 { out += "," }
                JSONValue.writeString(k, to: &out)
                out += ":"
                v.write(to: &out)
            }
            out += "}"
        }
    }

    static func writeString(_ s: String, to out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 {
                    let h = String(u.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - h.count) + h
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
    }
}
