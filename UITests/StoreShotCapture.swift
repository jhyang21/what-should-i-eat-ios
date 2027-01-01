import TourAudit
import XCTest

/// Takes the App Store screenshots: the first screen of each row of
/// `StoreShots.json`, in light mode, at the default text size, in US
/// English. It audits nothing and judges no baseline; the tour does that for
/// the same states.
///
/// Runs only when the runner sees `WSIE_SHOTS_OUT`, a folder on the host for
/// one size's PNGs (scripts/screenshots/run_store_shots.sh), so the plain CI
/// test run skips it. The appearance and the status bar are set on the
/// simulator before the run.
final class StoreShotCapture: XCTestCase {
    private static let readyTimeout: TimeInterval = 20
    /// Set here, whatever the simulator holds: the shots are for the US
    /// English listing. "L" is the default text size.
    private static let listingArguments = [
        "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
    ]
    /// A screen is at rest once this many shots in a row, `restInterval`
    /// apart, hold the same bytes; after `maxShots` the test fails. Apple's
    /// map draws its tiles late, so the interval is longer than the tour's.
    /// A map that loads nothing also rests: a person looks at each shot
    /// before upload. Owner: release engineer; set again from the first
    /// Mac run.
    private static let restInterval: TimeInterval = 1
    private static let equalShots = 3
    private static let maxShots = 30

    @MainActor
    func testStoreShots() throws {
        guard let out = ProcessInfo.processInfo.environment["WSIE_SHOTS_OUT"], !out.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_WSIE_SHOTS_OUT to take the App Store screenshots.")
        }
        continueAfterFailure = true
        let folder = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shots = try StoreShots.decode(AuditTypes.bundled("StoreShots")).shots
        XCTAssertFalse(shots.isEmpty, "StoreShots.json lists no shot")
        for (index, shot) in shots.enumerated() {
            let state = try XCTUnwrap(TourRegistry.states.first { $0.name == shot.state }, "no tour state \(shot.state)")
            try XCTContext.runActivity(named: shot.state) { _ in
                try take(shot, state: state, to: folder.appendingPathComponent(shot.fileName(at: index)))
            }
        }
    }

    /// Writes no file for a screen that never appears, names Yelp or never
    /// rests, so `store_shots.py` reports the shot as missing too.
    @MainActor
    private func take(_ shot: StoreShot, state: TourState, to file: URL) throws {
        let app = XCUIApplication()
        app.launchArguments = [TourID.fixtureArgument, shot.fixture] + Self.listingArguments
        app.launch()
        defer { app.terminate() }
        guard app.descendants(matching: .any)[state.readyIdentifier].waitForExistence(timeout: Self.readyTimeout) else {
            XCTFail("\(shot.fixture): \(state.readyIdentifier) never appeared")
            return
        }
        state.check?(app)
        let texts = ScreenshotTour.elements(in: try app.snapshot())
            .flatMap { [$0.label, $0.value as? String ?? "", $0.identifier] }
        let yelp = texts.filter { $0.localizedCaseInsensitiveContains("yelp") }
        guard yelp.isEmpty else {
            XCTFail("\(shot.fixture) names Yelp: \(yelp)")
            return
        }
        guard let png = Self.atRest() else {
            XCTFail("\(shot.fixture): the screen still changed after \(Self.maxShots) shots")
            return
        }
        try png.write(to: file)
    }

    @MainActor
    private static func atRest() -> Data? {
        var last: Data?
        var equal = 0
        for _ in 0..<maxShots {
            let png = XCUIScreen.main.screenshot().pngRepresentation
            equal = png == last ? equal + 1 : 1
            if equal == equalShots { return png }
            last = png
            Thread.sleep(forTimeInterval: restInterval)
        }
        return nil
    }
}
