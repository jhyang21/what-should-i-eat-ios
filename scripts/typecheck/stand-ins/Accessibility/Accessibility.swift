// STAND-IN for Accessibility, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about Accessibility: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

public enum AccessibilityNotification { public struct Announcement { public init(_ s: String) {}; public func post() {} } }
