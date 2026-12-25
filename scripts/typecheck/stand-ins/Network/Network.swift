// STAND-IN for Network, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about Network: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

import Foundation
public struct NWPath: Sendable { public enum Status: Sendable { case satisfied, unsatisfied, requiresConnection }; public let status = Status.satisfied }
public final class NWPathMonitor: @unchecked Sendable {
    public var pathUpdateHandler: (@Sendable (NWPath) -> Void)?
    public init() {}
    public func start(queue: DispatchQueue) {}
    public func cancel() {}
}
