import Foundation

/// The anonymous install ID both edge functions take: a lowercase UUID with
/// no prefix. The server stores only an HMAC of it.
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

    static let defaultsKey = "wsie.installId"

    /// The stored ID, or a new one stored on first use. Lives in
    /// UserDefaults: it is not a secret, and deleting the app should reset it.
    public static func loadOrCreate(in defaults: UserDefaults = .standard) -> InstallID {
        if let stored = defaults.string(forKey: defaultsKey), let id = InstallID(stored) {
            return id
        }
        let id = generate()
        defaults.set(id.value, forKey: defaultsKey)
        return id
    }
}
