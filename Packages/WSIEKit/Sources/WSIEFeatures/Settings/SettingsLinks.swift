import Foundation

/// The two web pages Settings links to. Each address has one source, the
/// file App Store Connect takes it from (`fastlane/metadata/en-US/`);
/// project.yml copies both files into the app. A file that holds no https
/// address yet (its placeholder) gives nil, and Settings leaves that link
/// out. `scripts/ci/check_store_links.py` refuses a TestFlight build while
/// either is missing.
nonisolated struct SettingsLinks: Equatable, Sendable {
    let privacyPolicy: URL?
    let support: URL?

    /// The addresses this build ships, read once.
    static let shipped = read(from: .main)

    static func read(from bundle: Bundle) -> SettingsLinks {
        SettingsLinks(privacyPolicy: page(in: bundle, file: "privacy_url"),
                      support: page(in: bundle, file: "support_url"))
    }

    private static func page(in bundle: Bundle, file: String) -> URL? {
        guard let source = bundle.url(forResource: file, withExtension: "txt"),
              let text = try? String(contentsOf: source, encoding: .utf8)
        else { return nil }
        return page(text)
    }

    /// The address in a metadata file: its whole text, spaces and line ends
    /// around it aside, is one https URL with a host.
    static func page(_ text: String) -> URL? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.contains(where: \.isWhitespace), let url = URL(string: address),
              url.scheme == "https", url.host()?.isEmpty == false
        else { return nil }
        return url
    }
}
