import Observation
import SwiftUI

/// What `RootScene` shows from: the dependencies, the router, the store
/// events and the Decide model (docs/app-spec.md, 2.1, step 11). One per
/// launch, or one per fixture.
@Observable
public final class AppShell {
    /// Replaced by `rebuildAfterWipe`; everything else lives as long as
    /// the shell.
    private(set) var deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    private(set) var decide: DecideModel
    /// True after a wipe whose rebuild threw: the data is gone, so
    /// `RootScene` shows only the restart screen, never the old models
    /// (docs/app-spec.md, 3.2).
    private(set) var restartNeeded = false
    @ObservationIgnored private let rebuild: (FeatureDependencies) throws -> FeatureDependencies
    /// `DataStore.deleteEverything()`; tests give one that throws.
    @ObservationIgnored private let wipe: (DataStore) throws -> Void

    /// - Parameter rebuildAfterWipe: the composition root's rebuild after
    ///   "Delete everything" (steps 5, 8, 9 and 10 of 2.1). It gets the
    ///   current dependencies and returns the new ones, or throws when the
    ///   store cannot give the new install id.
    public convenience init(
        deps: FeatureDependencies,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies
    ) {
        self.init(deps: deps, rebuildAfterWipe: rebuildAfterWipe, wipe: { try $0.deleteEverything() })
    }

    init(
        deps: FeatureDependencies,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies,
        wipe: @escaping (DataStore) throws -> Void
    ) {
        let router = AppRouter()
        let events = StoreEvents()
        self.deps = deps
        self.router = router
        self.events = events
        self.rebuild = rebuildAfterWipe
        self.wipe = wipe
        self.decide = DecideArea.makeModel(deps: deps, router: router, events: events)
    }

    /// When the app goes to the background (docs/app-spec.md 2.1): Decide
    /// saves its session snapshot, so a relaunch can restore it (2.5).
    public func didEnterBackground() {
        // The old model's session is from before the wipe (the store's
        // wipe_seq would refuse it anyway).
        guard !restartNeeded else { return }
        decide.saveSnapshot()
    }

    /// The hooks Settings gets.
    var hooks: ShellHooks {
        ShellHooks { [weak self] in self?.deleteEverything() ?? .nothingRemoved }
    }

    /// "Delete everything" (docs/app-spec.md, 3.2): the wipe, then the
    /// rebuild. Once the wipe has gone through, every sheet and the cover
    /// close, since their models hold the old dependencies, and the store
    /// events go up.
    private func deleteEverything() -> WipeOutcome {
        do {
            try wipe(deps.store)
        } catch {
            return .nothingRemoved
        }
        router.dismissSheet()
        router.closeNearby()
        events.tasteErased += 1
        events.restrictionsChanged += 1
        events.mealsChanged += 1
        return rebuildAfterWipe()
    }

    /// New dependencies, and a Decide model on them, since the old one
    /// holds the old install's telemetry. If the root's rebuild throws,
    /// the restart screen takes the root.
    private func rebuildAfterWipe() -> WipeOutcome {
        do {
            deps = try rebuild(deps)
        } catch {
            restartNeeded = true
            return .deletedRestartNeeded
        }
        decide = DecideArea.makeModel(deps: deps, router: router, events: events)
        restartNeeded = false
        return .deleted
    }

    /// "Try again" on the restart screen.
    func retryRebuild() {
        _ = rebuildAfterWipe()
    }

    #if DEBUG
    /// For fixtures: a sheet's or the cover's content, built by the fixture
    /// from a model it checked, shown in place of the area's own while the
    /// router's route is `route` (docs/app-spec.md, 4.1). The screenshot is
    /// then the real presentation over Decide.
    struct FixtureContent<Route: Equatable> {
        let route: Route
        let view: AnyView
    }

    @ObservationIgnored private(set) var fixtureSheet: FixtureContent<AppSheet>?
    @ObservationIgnored private(set) var fixtureCover: FixtureContent<NearbyRoute.ID>?

    /// For fixtures: a shell on `deps` whose Decide model is at home, with
    /// no rebuild after a wipe.
    convenience init(fixture deps: FeatureDependencies) {
        self.init(deps: deps, rebuildAfterWipe: { $0 }, wipe: { try $0.deleteEverything() })
    }

    /// Opens `sheet` over Decide with `content` in it.
    func present(_ sheet: AppSheet, fixture content: some View) {
        fixtureSheet = FixtureContent(route: sheet, view: AnyView(content))
        router.present(sheet)
    }

    /// Opens the Nearby cover on `route` with `content` in it.
    func openNearby(_ route: NearbyRoute, fixture content: some View) {
        fixtureCover = FixtureContent(route: route.id, view: AnyView(content))
        router.openNearby(route)
    }
    #endif
}
