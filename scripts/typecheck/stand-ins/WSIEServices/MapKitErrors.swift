// STAND-IN for the MapKit code cut from AppleSearchProvider.swift, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about the MapKit code cut from AppleSearchProvider.swift: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

enum MapKitErrors { static func failure(for error: any Error) -> (any Error)? { error } }
