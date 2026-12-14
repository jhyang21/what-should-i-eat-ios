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
