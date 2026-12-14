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
    /// Step 8's location service; a wipe builds step 9 again over it.
    private let location: any LocationProviding
    /// Steps 5, 8 (Yelp), 9 and 10 hold the install id; `rebuildAfterWipe`
    /// replaces them, so they are vars.
    private var installID: InstallID
    private var telemetry: TelemetryClient
    /// Step 10's queue store; `rebuildAfterWipe` hands over to its
    /// successor.
    private var telemetryStore: DataTelemetryQueueStore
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
        let installID = try Self.installID(store)
        // 6: a nil config is allowed; Yelp fails `.notConfigured` and Apple
        // answers.
        let config = EdgeConfig(infoDictionary: Bundle.main.infoDictionary)
        let transport = URLSessionTransport()
        let reachability = NetworkReachability()
        // 7
        let attestor = Self.attestor(config: config, transport: transport)
        // 8 to 10, then 11 in `init`.
        let location = CoreLocationService()
        let telemetryStore = DataTelemetryQueueStore(store)
        let live = Self.installBound(
            installID: installID, store: store, config: config, transport: transport,
            reachability: reachability, attestor: attestor, location: location, telemetryStore: telemetryStore)
        let deps = FeatureDependencies(
            catalogue: catalogue, engine: engine, store: store, knownDishIDs: knownDishIDs,
            places: live.places, placeLookup: live.placeLookup, location: location, directions: SystemURLOpener(),
            telemetry: live.telemetry, clock: .system, timeZone: .current,
            seed: { UInt64.random(in: .min ... .max) })
        return AppEnvironment(
            deps: deps, store: store, config: config, transport: transport, reachability: reachability,
            attestor: attestor, location: location, installID: installID, telemetry: live.telemetry,
            telemetryStore: telemetryStore)
    }

    private init(
        deps: FeatureDependencies, store: DataStore, config: EdgeConfig?, transport: URLSessionTransport,
        reachability: NetworkReachability, attestor: any AppAttesting, location: any LocationProviding,
        installID: InstallID, telemetry: TelemetryClient, telemetryStore: DataTelemetryQueueStore
    ) {
        self.store = store
        self.config = config
        self.transport = transport
        self.reachability = reachability
        self.attestor = attestor
        self.location = location
        self.installID = installID
        self.telemetry = telemetry
        self.telemetryStore = telemetryStore
        // 11. The rebuild closure reaches `self` weakly once `shell` is set.
        var rebuild: (FeatureDependencies) throws -> FeatureDependencies = { $0 }
        self.shell = AppShell(deps: deps, rebuildAfterWipe: { try rebuild($0) })
        rebuild = { [weak self] current in try self?.rebuildAfterWipe(from: current) ?? current }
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

    /// When the app goes to the background: the session snapshot first
    /// (2.5), then telemetry.
    func didEnterBackground() {
        shell.didEnterBackground()
        let telemetry = telemetry
        Task { await telemetry.flush() }
    }

    /// "Delete everything" gave the store a new install id. Before the
    /// read that can throw, it retires the old queue store (`successor()`,
    /// at once, so nothing the old client holds is sent or reaches the new
    /// one) and starts turning the old client off. If the new id cannot be
    /// read, it throws and the shell shows the restart screen (3.2), with
    /// telemetry off. Otherwise it builds steps 5, 8 (Yelp and the place
    /// lookup), 9 and 10 again from the shell's current dependencies, the
    /// new client over the successor, and attests with the new id.
    private func rebuildAfterWipe(from old: FeatureDependencies) throws -> FeatureDependencies {
        telemetryStore = telemetryStore.successor()
        let oldTelemetry = telemetry
        Task { await oldTelemetry.setEnabled(false) }
        installID = try Self.installID(store)
        let live = Self.installBound(
            installID: installID, store: store, config: config, transport: transport,
            reachability: reachability, attestor: attestor, location: location, telemetryStore: telemetryStore)
        telemetry = live.telemetry
        let attestor = attestor, installID = installID
        Task { await attestor.prepare(installID: installID) }
        return old.replacingInstallBound(
            places: live.places, placeLookup: live.placeLookup, telemetry: live.telemetry)
    }

    /// Step 5. The store is the only source of the install id (D13). A
    /// failed read throws, so launch shows the failure screen (D7). The
    /// data layer keeps only ids that pass the check `InstallID` makes, so
    /// a refused one is a bug.
    private static func installID(_ store: DataStore) throws -> InstallID {
        let stored = try store.settings.installId()
        guard let id = InstallID(stored) else {
            preconditionFailure(
                "InstallID refused the data layer's id; see InstallIDTests.theDataLayersIdIsOneTheServerTakes")
        }
        return id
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
        reachability: NetworkReachability, attestor: any AppAttesting, location: any LocationProviding,
        telemetryStore: DataTelemetryQueueStore
    ) -> (places: RestaurantSearchCoordinator, placeLookup: any PlaceLookup, telemetry: TelemetryClient) {
        // 8. G3 part 2: services PR 2b swaps `NoPlaceLookup()` for the live
        // lookup over the cache step 9 shares (docs/app-spec.md, 6.3).
        let placeLookup = NoPlaceLookup()
        let yelp = YelpEdgeProvider(config: config, installID: installID, transport: transport, attestor: attestor)
        // 9
        let places = RestaurantSearchCoordinator(
            providers: [yelp, AppleSearchProvider()],
            location: location,
            geocoder: MapKitGeocoder(),
            reachability: reachability,
            cache: PlaceCache())
        // 10
        let telemetry = TelemetryClient(
            config: config, installID: installID, appVersion: AppVersion.current(),
            transport: transport, reachability: reachability,
            enabled: (try? store.settings.telemetryEnabled()) ?? false,
            store: telemetryStore)
        return (places, placeLookup, telemetry)
    }
}
