// STAND-IN for os, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about os: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

public struct Logger: Sendable {
    public init(subsystem: String, category: String) {}
    public struct Privacy: Sendable { public static let `public` = Privacy(), `private` = Privacy() }
    public struct Message: ExpressibleByStringInterpolation {
        public init(stringLiteral v: String) {}
        public init(stringInterpolation s: I) {}
        public struct I: StringInterpolationProtocol {
            public init(literalCapacity: Int, interpolationCount: Int) {}
            public mutating func appendLiteral(_ l: String) {}
            public mutating func appendInterpolation<T>(_ v: @autoclosure () -> T, privacy: Privacy = .private) {}
        }
    }
    public func error(_ m: Message) {}; public func info(_ m: Message) {}; public func debug(_ m: Message) {}; public func notice(_ m: Message) {}; public func warning(_ m: Message) {}; public func fault(_ m: Message) {}
}
public struct OSLogType: Sendable { public static let error = Self(), fault = Self(), info = Self(), debug = Self(), `default` = Self() }
extension Logger { public func log(level: OSLogType, _ m: Message) {}; public func log(_ m: Message) {} }
