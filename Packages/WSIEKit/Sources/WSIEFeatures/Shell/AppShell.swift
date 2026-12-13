import Observation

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
    @ObservationIgnored private let rebuild: () -> FeatureDependencies

    /// - Parameter rebuildAfterWipe: the composition root's rebuild after
    ///   "Delete everything" (steps 5, 8, 9 and 10 of 2.1). It returns the
    ///   new dependencies.
    public init(deps: FeatureDependencies, rebuildAfterWipe: @escaping () -> FeatureDependencies) {
        let router = AppRouter()
        let events = StoreEvents()
        self.deps = deps
        self.router = router
        self.events = events
        self.rebuild = rebuildAfterWipe
        self.decide = DecideArea.makeModel(deps: deps, router: router, events: events)
    }

    /// The hooks Settings gets.
    var hooks: ShellHooks {
        ShellHooks { [weak self] in self?.rebuildAfterWipe() }
    }

    /// After "Delete everything": new dependencies, and a Decide model on
    /// them, since the old one holds the old install's telemetry.
    private func rebuildAfterWipe() {
        deps = rebuild()
        decide = DecideArea.makeModel(deps: deps, router: router, events: events)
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
        self.init(deps: deps, rebuildAfterWipe: { deps })
    }

    /// For fixtures: a shell whose Decide model the fixture made, in the
    /// state its row of 4.2 names. `decide` must use this shell's router
    /// and events, so the fixture passes them in.
    init(deps: FeatureDependencies, router: AppRouter, events: StoreEvents, decide: DecideModel) {
        self.deps = deps
        self.router = router
        self.events = events
        self.rebuild = { deps }
        self.decide = decide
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
