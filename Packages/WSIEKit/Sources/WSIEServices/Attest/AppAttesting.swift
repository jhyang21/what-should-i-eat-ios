import Foundation

/// Proof that a `wsie_nearby` search came from a real install.
///
/// Grace mode on the phone: nothing here throws. A device that cannot
/// attest, a key Apple refused, a registration that never landed: each
/// returns no headers and the search goes out unattested. The server
/// decides what an unattested call is worth (`WSIE_ATTEST_MODE=grace`
/// serves it).
public protocol AppAttesting: Sendable {
    /// `x-wsie-key-id` and `x-wsie-assertion` for one search, or `[:]`.
    ///
    /// - Parameter body: the exact bytes that will be sent. The assertion
    ///   signs them, so the caller must not re-encode afterwards.
    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String]

    /// Drops the stored key, for when the server refused it. The next search
    /// generates and registers a fresh one.
    func invalidate() async
}

/// No attestation: tests, previews, the UI tour, and the simulator.
public struct NoAppAttest: AppAttesting {
    public init() {}
    public func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] { [:] }
    public func invalidate() async {}
}

enum AttestHeaders {
    static let keyID = "x-wsie-key-id"
    static let assertion = "x-wsie-assertion"
}
