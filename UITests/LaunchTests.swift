import XCTest

final class LaunchTests: XCTestCase {
    @MainActor
    func testAppLaunchesToRootView() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["What Should I Eat?"].waitForExistence(timeout: 10))
    }
}
