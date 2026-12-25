// STAND-IN for CryptoKit, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about CryptoKit: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

import Foundation
public enum SHA256 { public static func hash<D: DataProtocol>(data: D) -> [UInt8] { Array(data) } }
