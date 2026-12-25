import CryptoKit
import Foundation
import WSIEData

/// The anonymous install ID both edge functions take: a lowercase UUID with
/// no prefix. The server stores only an HMAC of it.
///
/// The data layer's id (`SettingsRepository.installId()`) is the only source
/// (app spec D13): a second store would let telemetry from before a wipe
/// join up with after. So there is no maker here, and `check-hygiene.py`
/// keeps second stores out.
public struct InstallID: Sendable, Hashable, CustomStringConvertible {
    public let value: String

    /// Nil unless `value` is a lowercase UUID, the only shape the server
    /// takes. The data layer keeps only ids that pass the same check, so
    /// nil cannot happen for `SettingsRepository.installId()`.
    public init?(_ value: String) {
        guard TextShape.isLowerHexUUID(value) else { return nil }
        self.value = value
    }

    public var description: String { value }
}

/// A one-way tag of an install id, for state kept between launches that
/// belongs to one install (app spec 2.1, "Install-bound state"). Such state
/// carries the tag of the install that wrote it, and a reader drops state
/// whose tag is not the current install's, or that has none (written by an
/// older build). A hash, never the id: some of that state outlives "Delete
/// everything" and even an uninstall (the Keychain), and must not hold an
/// id the wipe removed. The tag alone does not make that state anonymous:
/// the attest item also keeps the old `keyID`, which the server can map to
/// the old install. It is never sent under another install. A `prepare`
/// under the new install replaces it, but `prepare` does nothing with no
/// edge config or where App Attest is unsupported, so after a failed clear
/// the old `keyID` can stay in the Keychain. (A build with Yelp off tries
/// the clear again at each launch, `NoAppAttest.clearingStoredKey()`.)
struct InstallTag: Codable, Hashable, Sendable {
    let value: String

    init(_ id: InstallID) {
        value = SHA256.hash(data: Data("wsie-install-tag|\(id.value)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}
