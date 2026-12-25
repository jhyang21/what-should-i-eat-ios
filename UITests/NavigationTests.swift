import XCTest

/// Opens and closes every sheet and the Nearby cover from the Decide home
/// (docs/app-spec.md, 6.1, item 5), by the buttons a person taps.
final class NavigationTests: XCTestCase {
    /// How long a sheet or the cover may take to show. Owner: app shell;
    /// raised only if a CI run shows a slower presentation.
    static let timeout: TimeInterval = 10

    @MainActor
    func testEverySheetAndTheCoverOpenAndClose() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [TourID.fixtureArgument, "decide-home"]
        app.launch()
        expect(TourID.Decide.home, in: app)

        tap("Meals", in: app, then: TourID.Meals.saved)
        tap("Close", in: app, then: TourID.Decide.home)

        tap("Settings", in: app, then: TourID.Settings.home)
        tap("Acknowledgements", in: app, then: TourID.Settings.acknowledgements)
        tap("Close", in: app, then: TourID.Settings.home)
        tap("Restrictions", in: app, then: TourID.Settings.restrictions)
        tap("Close", in: app, then: TourID.Decide.home)

        tap(TourID.Decide.justTellMe, in: app, then: TourID.Decide.reveal)
        tap(TourID.Decide.havingThis, in: app, then: TourID.Nearby.results)
        tap("Type a place", in: app, then: TourID.Nearby.typePlace)
        tap("Close", in: app, then: TourID.Nearby.results)
        tap("Close", in: app, then: TourID.Decide.reveal)
        // The reveal takes a tap again once the cover has gone.
        tap(TourID.Decide.havingThis, in: app, then: TourID.Nearby.results)
        tap("Close", in: app, then: TourID.Decide.reveal)
    }

    /// Taps the one button labelled `button`, then waits for `id`. A screen
    /// behind a sheet is out of the tree, so "Close" names one button.
    @MainActor
    private func tap(_ button: String, in app: XCUIApplication, then id: String) {
        let target = app.buttons[button]
        XCTAssertTrue(target.waitForExistence(timeout: Self.timeout), "no \(button) button")
        target.tap()
        expect(id, in: app)
    }

    @MainActor
    private func expect(_ id: String, in app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)[id].waitForExistence(timeout: Self.timeout), "\(id) never appeared")
    }
}
