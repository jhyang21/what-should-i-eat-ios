import Observation
import SwiftUI
import WSIEData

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
    @ObservationIgnored private let stopSending: @MainActor () async -> Void
    @ObservationIgnored private let resumeSending: @MainActor () async -> Void
    @ObservationIgnored private let rebuild: (FeatureDependencies) throws -> FeatureDependencies
    /// `DataStore.deleteEverything()`; tests give one that throws.
    @ObservationIgnored private let wipe: (DataStore) throws -> Void
    /// The delete under way, which a second call joins.
    @ObservationIgnored private var deleting: Task<WipeOutcome, Never>?

    /// The composition root's part in "Delete everything" (docs/app-spec.md,
    /// 2.1 and 3.2):
    /// - Parameters:
    ///   - stopSending: turns off every client that sends under the install
    ///     id, and returns once none of them can start a request.
    ///   - resumeSending: after a wipe that threw, puts those clients back
    ///     as the person's settings say.
    ///   - rebuildAfterWipe: steps 5, 8, 9 and 10 of 2.1 again, and step
    ///     7's registration for the new id. It gets the
    ///     current dependencies and returns the new ones, or throws when
    ///     the store cannot give the new install id.
    public convenience init(
        deps: FeatureDependencies,
        stopSending: @escaping @MainActor () async -> Void,
        resumeSending: @escaping @MainActor () async -> Void,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies
    ) {
        self.init(
            deps: deps, stopSending: stopSending, resumeSending: resumeSending,
            rebuildAfterWipe: rebuildAfterWipe, wipe: { try $0.deleteEverything() })
    }

    init(
        deps: FeatureDependencies,
        stopSending: @escaping @MainActor () async -> Void,
        resumeSending: @escaping @MainActor () async -> Void,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies,
        wipe: @escaping (DataStore) throws -> Void
    ) {
        let router = AppRouter()
        let events = StoreEvents()
        self.deps = deps
        self.router = router
        self.events = events
        self.stopSending = stopSending
        self.resumeSending = resumeSending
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
        ShellHooks { [weak self] in await self?.deleteEverything() ?? .nothingRemoved }
    }

    /// "Delete everything" (docs/app-spec.md, 3.2): one at a time. A call
    /// while one runs starts nothing; it waits for that one and returns its
    /// outcome. `runDelete` lets go of the task as it returns, so a call
    /// that comes once the delete is over starts its own, even before the
    /// first caller has resumed.
    private func deleteEverything() async -> WipeOutcome {
        if let deleting { return await deleting.value }
        let run = Task { await self.runDelete() }
        deleting = run
        return await run.value
    }

    /// Sending stops, then the wipe, then the rebuild, so no request starts
    /// under the old install id once the wipe begins (2.1). Once the wipe
    /// has gone through, every sheet and the cover close, since their
    /// models hold the old dependencies, and the store events go up.
    private func runDelete() async -> WipeOutcome {
        defer { deleting = nil }
        await stopSending()
        do {
            try wipe(deps.store)
        } catch {
            await resumeSending()
            return .nothingRemoved
        }
        router.dismissSheet()
        router.closeNearby()
        events.tasteErased += 1
        events.restrictionsChanged += 1
        events.mealsChanged += 1
        return rebuildAfterWipe()
    }

    #if DEBUG
    /// The root's stop step alone, as the shell would run it, so
    /// `AppEnvironmentTests` can check the root's wiring without a wipe.
    public func stopSendingForTests() async {
        await stopSending()
    }

    /// "Delete everything" as Settings runs it, so `AppEnvironmentTests`
    /// can drive the root's rebuild. True if the restart screen shows.
    public func deleteEverythingForTests() async -> Bool {
        _ = await deleteEverything()
        return restartNeeded
    }

    /// "Try again" on the restart screen; true if it still shows.
    public func retryRebuildForTests() -> Bool {
        retryRebuild()
        return restartNeeded
    }
    #endif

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
        self.init(deps: deps, stopSending: {}, resumeSending: {}, rebuildAfterWipe: { $0 })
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
