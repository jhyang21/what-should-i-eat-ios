import Foundation

/// A small JSON writer with fixed key order. Numbers are integers only:
/// every Double leaves this tool as the hex of its bit pattern, so the
/// Python side reads back the exact value.
indirect enum J {
    case s(String)
    case i(Int64)
    case b(Bool)
    case null
    case a([J])
    case o([(String, J)])

    static func str(_ x: String?) -> J { x.map { .s($0) } ?? .null }
    static func int(_ x: Int) -> J { .i(Int64(x)) }
    /// A Double as the 16 hex digits of its IEEE 754 bit pattern.
    static func bits(_ x: Double) -> J { .s(hex(x)) }

    static func hex(_ x: Double) -> String {
        let s = String(x.bitPattern, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    func write(_ out: inout String) {
        switch self {
        case let .s(x): J.quote(x, &out)
        case let .i(x): out += String(x)
        case let .b(x): out += x ? "true" : "false"
        case .null: out += "null"
        case let .a(xs):
            out += "["
            for (k, x) in xs.enumerated() {
                if k > 0 { out += "," }
                x.write(&out)
            }
            out += "]"
        case let .o(kv):
            out += "{"
            for (k, (key, x)) in kv.enumerated() {
                if k > 0 { out += "," }
                J.quote(key, &out)
                out += ":"
                x.write(&out)
            }
            out += "}"
        }
    }

    var text: String {
        var s = ""
        write(&s)
        return s
    }

    static func quote(_ x: String, _ out: inout String) {
        out += "\""
        for u in x.unicodeScalars {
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
