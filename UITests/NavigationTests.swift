import XCTest

/// Opens and closes every sheet, the Nearby cover and the pages over
/// Settings' home from the Decide home (docs/app-spec.md, 6.1, item 5), by
/// the buttons a person taps.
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

        tap(TourID.Decide.meals, in: app, then: TourID.Meals.saved)
        tap(TourID.Meals.close, in: app, then: TourID.Decide.home)

        tap(TourID.Decide.settings, in: app, then: TourID.Settings.home)
        tap(TourID.Settings.openReset, in: app, then: TourID.Settings.confirm)
        tap(TourID.Settings.close, in: app, then: TourID.Settings.home)
        tap(TourID.Settings.openShared, in: app, then: TourID.Settings.shared)
        tap(TourID.Settings.close, in: app, then: TourID.Settings.home)
        tap(TourID.Settings.openAcknowledgements, in: app, then: TourID.Settings.acknowledgements)
        tap(TourID.Settings.close, in: app, then: TourID.Settings.home)
        tap(TourID.Settings.editRestrictions, in: app, then: TourID.Settings.restrictions)
        tap(TourID.Settings.close, in: app, then: TourID.Settings.home)
        tap(TourID.Settings.close, in: app, then: TourID.Decide.home)

        tap(TourID.Decide.justTellMe, in: app, then: TourID.Decide.reveal)
        tap(TourID.Decide.havingThis, in: app, then: TourID.Nearby.results)
        tap(TourID.Nearby.changePlace, in: app, then: TourID.Nearby.typePlace)
        tap(TourID.Nearby.close, in: app, then: TourID.Nearby.results)
        tap(TourID.Nearby.close, in: app, then: TourID.Decide.reveal)
        tap(TourID.Decide.havingThis, in: app, then: TourID.Nearby.results)
        tap(TourID.Nearby.close, in: app, then: TourID.Decide.reveal)
    }

    /// Taps the one button whose id is `button`, then waits for `id`. A
    /// screen behind a sheet or a covering page is out of the tree, so an
    /// area's `close` names one button.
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
