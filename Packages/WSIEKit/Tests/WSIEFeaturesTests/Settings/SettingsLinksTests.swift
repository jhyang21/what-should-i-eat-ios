import Foundation
import Testing
@testable import WSIEFeatures

/// Which text in the store's URL files Settings turns into a link. That
/// both files reach the app is `AppEnvironmentTests`'; that a TestFlight
/// build holds real addresses is `scripts/ci/check_store_links.py`'s.
nonisolated struct SettingsLinksTests {
    @Test func anHTTPSAddressWithItsLineEndIsALink() {
        #expect(SettingsLinks.page("https://example.com/privacy\n") == URL(string: "https://example.com/privacy"))
    }

    @Test(arguments: [
        "",
        "PLACEHOLDER-OWNER: privacy policy URL.\n",
        "http://example.com/privacy",
        "https://",
        "example.com/privacy",
        "https://example.com/privacy (draft)",
    ])
    func anythingElseIsNoLink(text: String) {
        #expect(SettingsLinks.page(text) == nil)
    }

    /// The package's test bundle ships neither file.
    @Test func aBundleWithoutTheFilesGivesNoLinks() {
        #expect(SettingsLinks.read(from: Bundle(for: Here.self)) == SettingsLinks(privacyPolicy: nil, support: nil))
    }

    private final class Here {}
}
