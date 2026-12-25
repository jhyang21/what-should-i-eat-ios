// STAND-IN for the Keychain store cut with AppAttestClient.swift, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about the Keychain store cut with AppAttestClient.swift: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

// For `NoAppAttest.clearKeychain()`. The real slot takes any `AttestStateStoring`; no compiled code names that protocol.
struct KeychainAttestStateStore {}

struct AttestStateSlot {
    init(_ store: KeychainAttestStateStore) {}
    func clear() {}
}
