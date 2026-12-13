import Foundation

/// The anonymous install ID both edge functions take: a lowercase UUID with
/// no prefix. The server stores only an HMAC of it.
///
/// The data layer's id (`SettingsRepository.installId()`) is the only source
/// (app spec D13): a second store would let telemetry from before a wipe
/// join up with after. `check-hygiene.py` keeps UserDefaults out.
public struct InstallID: Sendable, Hashable, CustomStringConvertible {
    public let value: String

    /// Nil unless `value` is a lowercase UUID, the only shape the server takes.
    public init?(_ value: String) {
        guard value.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/) != nil
        else { return nil }
        self.value = value
    }

    public static func generate() -> InstallID {
        // A lowercased UUID string always passes the check above.
        InstallID(UUID().uuidString.lowercased())!
    }

    public var description: String { value }
}
