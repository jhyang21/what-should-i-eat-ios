import XCTest

final class LaunchTests: XCTestCase {
    /// How long the live launch may take to show Decide: the catalogue and
    /// the store load behind the launch screen (docs/app-spec.md, 2.1).
    /// Owner: app shell; raised only if a CI run shows a slower launch.
    static let launchTimeout: TimeInterval = 10

    /// With no fixture, the app builds `AppEnvironment.live()` and shows
    /// the Decide home (docs/app-spec.md, 6.1, item 1).
    @MainActor
    func testAppLaunchesToDecideHome() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)[TourID.Decide.home].waitForExistence(timeout: Self.launchTimeout))
    }
}
