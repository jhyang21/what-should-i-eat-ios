import DishCatalogue
import DishEngine
import Foundation
import WSIEData
import WSIEFeatures
import WSIEServices

/// The composition root (docs/app-spec.md, 2.1): the only place that builds
/// live objects. `live()` follows the numbered build order; each step needs
/// only earlier ones.
@MainActor
final class AppEnvironment {
    let shell: AppShell
    private let store: DataStore
    private let config: EdgeConfig?
    private let transport: URLSessionTransport
    private let reachability: NetworkReachability
    private let attestor: any AppAttesting
    /// Steps 5, 8 (Yelp), 9 and 10 hold the install id; `rebuildAfterWipe`
    /// replaces them, so they are vars.
    private var installID: InstallID
    private var telemetry: TelemetryClient
    private var startedLaunchWork = false

    /// Throws when step 1 or step 3 fails; the caller shows the launch
    /// failure screen (D7) and never deletes the store's file.
    static func live() throws -> AppEnvironment {
        // 1, 2
        let catalogue = try Catalogue.bundled()
        let engine = Engine(catalogue: catalogue)
        // 3
        let store = try DataStore.onDisk(config: engine.config)
        // 4
        let knownDishIDs = KnownDishIDs(catalogue.dishes.map(\.id))
        // 5
        let installID = Self.installID(store)
        // 6: a nil config is allowed; Yelp fails `.notConfigured` and Apple
        // answers.
        let config = EdgeConfig(infoDictionary: Bundle.main.infoDictionary)
        let transport = URLSessionTransport()
        let reachability = NetworkReachability()
        // 7
        let attestor = Self.attestor(config: config, transport: transport)
        // 8 to 10, then 11 in `init`.
        let location = CoreLocationService()
        let live = Self.installBound(
            installID: installID, store: store, config: config, transport: transport,
            reachability: reachability, attestor: attestor, location: location)
        let deps = FeatureDependencies(
            catalogue: catalogue, engine: engine, store: store, knownDishIDs: knownDishIDs,
            places: live.places, location: location, directions: SystemURLOpener(),
            telemetry: live.telemetry, clock: .system, timeZone: .current,
            seed: { UInt64.random(in: .min ... .max) })
        return AppEnvironment(
            deps: deps, store: store, config: config, transport: transport, reachability: reachability,
            attestor: attestor, installID: installID, telemetry: live.telemetry)
    }

    private init(
        deps: FeatureDependencies, store: DataStore, config: EdgeConfig?, transport: URLSessionTransport,
        reachability: NetworkReachability, attestor: any AppAttesting, installID: InstallID,
        telemetry: TelemetryClient
    ) {
        self.store = store
        self.config = config
        self.transport = transport
        self.reachability = reachability
        self.attestor = attestor
        self.installID = installID
        self.telemetry = telemetry
        // 11. The rebuild closure reaches `self` weakly once `shell` is set.
        var rebuild: (FeatureDependencies) -> FeatureDependencies = { $0 }
        self.shell = AppShell(deps: deps, rebuildAfterWipe: { rebuild($0) })
        rebuild = { [weak self] current in self?.rebuildAfterWipe(from: current) ?? current }
    }

    /// After the first frame, in order: prune expired taste events (PROGRESS:
    /// phase 8 owes the caller), make the attest key ready, send telemetry.
    /// Detached, so none of it holds the main actor.
    func afterFirstFrame() {
        guard !startedLaunchWork else { return }
        startedLaunchWork = true
        let store = store, attestor = attestor, installID = installID, telemetry = telemetry
        Task.detached(priority: .utility) {
            _ = try? store.events.pruneExpired()
            await attestor.prepare(installID: installID)
            await telemetry.flush()
        }
    }

    /// When the app goes to the background.
    func didEnterBackground() {
        // G4: save the session snapshot (2.5) first, once data PR 1 lands
        // the snapshot store.
        let telemetry = telemetry
        Task { await telemetry.flush() }
    }

    /// "Delete everything" gave the store a new install id. Turns the old
    /// telemetry client off (that clears its queue), then builds steps 5,
    /// 8 (Yelp), 9 and 10 again from the shell's current dependencies and
    /// attests with the new id.
    private func rebuildAfterWipe(from old: FeatureDependencies) -> FeatureDependencies {
        let oldTelemetry = telemetry
        installID = Self.installID(store)
        let live = Self.installBound(
            installID: installID, store: store, config: config, transport: transport,
            reachability: reachability, attestor: attestor, location: old.location)
        telemetry = live.telemetry
        let attestor = attestor, installID = installID
        Task {
            await oldTelemetry.setEnabled(false)
            await attestor.prepare(installID: installID)
        }
        return FeatureDependencies(
            catalogue: old.catalogue, engine: old.engine, store: old.store, knownDishIDs: old.knownDishIDs,
            places: live.places, location: old.location, directions: old.directions,
            telemetry: live.telemetry, clock: old.clock, timeZone: old.timeZone, seed: old.seed)
    }

    /// Step 5. The store is the only source of the install id (D13); a
    /// missing or bad one is a bug, so it asserts, then makes a new one.
    private static func installID(_ store: DataStore) -> InstallID {
        if let stored = try? store.settings.installId(), let id = InstallID(stored) { return id }
        assertionFailure("the store has no valid install id")
        return InstallID.generate()
    }

    /// Step 7: App Attest on a device; the simulator has none.
    private static func attestor(config: EdgeConfig?, transport: URLSessionTransport) -> any AppAttesting {
        #if targetEnvironment(simulator)
        NoAppAttest()
        #else
        AppAttestClient(config: config, transport: transport)
        #endif
    }

    /// Steps 8 to 10: the objects that hold the install id.
    private static func installBound(
        installID: InstallID, store: DataStore, config: EdgeConfig?, transport: URLSessionTransport,
        reachability: NetworkReachability, attestor: any AppAttesting, location: any LocationProviding
    ) -> (places: RestaurantSearchCoordinator, telemetry: TelemetryClient) {
        // 8. G3: the `PlaceLookup` (`NoPlaceLookup()`, then the live lookup
        // over this cache) joins here when services PR 2a lands it.
        let yelp = YelpEdgeProvider(config: config, installID: installID, transport: transport, attestor: attestor)
        // 9
        let places = RestaurantSearchCoordinator(
            providers: [yelp, AppleSearchProvider()],
            location: location,
            geocoder: MapKitGeocoder(),
            reachability: reachability,
            cache: PlaceCache())
        // 10. G2: the queue lives in memory until data PR 1 lands the
        // telemetry queue table and its adapter in WSIEFeatures/Shell.
        let telemetry = TelemetryClient(
            config: config, installID: installID, appVersion: AppVersion.current(),
            transport: transport, reachability: reachability,
            enabled: (try? store.settings.telemetryEnabled()) ?? false,
            store: InMemoryTelemetryQueueStore())
        return (places, telemetry)
    }
}
