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
        expectTheEraseActionsLastInTheDataGroup(in: app)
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

    /// The data group's order (DesignDoc.md, section 3, item 6).
    @MainActor
    private func expectTheEraseActionsLastInTheDataGroup(in app: XCUIApplication) {
        let deleteEverything = app.buttons[TourID.Settings.openDelete]
        XCTAssertTrue(deleteEverything.waitForExistence(timeout: Self.timeout), "no \(TourID.Settings.openDelete) button")
        let shared = app.buttons[TourID.Settings.openShared].frame
        let reset = app.buttons[TourID.Settings.openReset].frame
        let delete = deleteEverything.frame
        let links = app.buttons[TourID.Settings.openAcknowledgements].frame
        XCTAssertLessThanOrEqual(shared.maxY, reset.minY, "Reset taste is not under the data switch")
        XCTAssertLessThanOrEqual(reset.maxY, delete.minY, "Delete everything is not under Reset taste")
        XCTAssertLessThanOrEqual(delete.maxY, links.minY, "Delete everything is not above Acknowledgements")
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
