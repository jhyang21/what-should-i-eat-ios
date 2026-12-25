import Foundation

/// Proof that a `wsie_nearby` search came from a real install.
///
/// Grace mode on the phone: nothing here throws. A device that cannot
/// attest, a key Apple refused, a registration that has not finished: each
/// returns no headers and the search goes out unattested. The server
/// decides what an unattested call is worth (`WSIE_ATTEST_MODE=grace`
/// serves it).
public protocol AppAttesting: Sendable {
    /// Makes and registers a key if none is registered (`NoAppAttest` makes
    /// none, and may delete an old one). The app shell calls it once at
    /// launch, off the search path; it may take as long as Apple and the
    /// server take, and searches meanwhile go out without headers.
    func prepare(installID: InstallID) async

    /// `x-wsie-key-id` and `x-wsie-assertion` for one search, or `[:]`. Never
    /// registers and never waits on the network.
    ///
    /// - Parameter body: the exact bytes that will be sent. The assertion
    ///   signs them, so the caller must not re-encode afterwards.
    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String]

    /// Drops the stored key, for when the server refused it in a search
    /// under `installID`. The next `prepare` for that install after the
    /// back-off makes and registers a fresh one.
    func invalidate(installID: InstallID) async
    /// Clears everything stored, as best effort, for "Delete everything".
    /// The stored state carries its install's tag, so a clear that fails
    /// still never lets the old key sign for the new install (app spec
    /// 2.1, "Install-bound state").
    func forget() async
}

/// No attestation, and no request: tests, previews, the UI tour, the
/// simulator, and a build whose Yelp switch is off (app spec 2.1).
public struct NoAppAttest: AppAttesting {
    /// Deletes a key an earlier build may have left; nil touches no store.
    private let clear: (@Sendable () -> Void)?

    public init() { clear = nil }

    /// For a build that never attests on a phone where an earlier one did:
    /// launch (`prepare`) and "Delete everything" (`forget`) call `clear`.
    /// The app gives `clearKeychain`; a test gives one that touches no
    /// Keychain.
    public init(clearing clear: @escaping @Sendable () -> Void) { self.clear = clear }

    /// Deletes the stored key id, a local Keychain call that blocks.
    public static func clearKeychain() { AttestStateSlot(KeychainAttestStateStore()).clear() }

    /// Public so the composition root's test can tell which one it got.
    public var clearsStoredKey: Bool { clear != nil }

    public func prepare(installID: InstallID) async { clear?() }
    public func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] { [:] }
    public func invalidate(installID: InstallID) async {}
    public func forget() async { clear?() }
}

enum AttestHeaders {
    static let keyID = "x-wsie-key-id"
    static let assertion = "x-wsie-assertion"
}
