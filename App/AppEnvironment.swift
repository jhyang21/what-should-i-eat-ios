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
    /// Step 6's read of the build's Yelp switch; a rebuild keeps it.
    private let asksYelp: Bool
    private let transport: URLSessionTransport
    private let reachability: NetworkReachability
    /// Internal so the hosted tests can check what the Yelp switch chose.
    let attestor: any AppAttesting
    /// Step 5's read; the app-hosted tests give one that fails on cue.
    private let readInstallID: @MainActor (DataStore) throws -> InstallID
    /// The attest clear of the wipe whose rebuild has not yet gone through.
    /// A rebuild that throws keeps it, so "Try again" waits for the same
    /// clear rather than starting a second one that could run after the new
    /// registration began.
    private var attestClear: Task<Void, Never>?
    /// Step 8's location service; a wipe builds step 9 again over it.
    private let location: any LocationProviding
    /// Everything that carries the install id; `rebuildAfterWipe` replaces
    /// it.
    private(set) var senders: InstallBound
    /// Step 10's queue store; `rebuildAfterWipe` hands over to its
    /// successor.
    private var telemetryStore: DataTelemetryQueueStore
    /// "Off" for data sharing that the store could not keep; every client
    /// starts from it (app-spec 2.1, "The data-sharing switch").
    private let sharingOff: SharingOffMarker
    /// What the attest work and the launch's telemetry send run at.
    private let backgroundPriority: TaskPriority
    private var startedLaunchWork = false

    /// Throws when step 1 or step 3 fails; the caller shows the launch
    /// failure screen (D7) and never deletes the store's file. The app
    /// passes no arguments, so the store opens at its default place. The
    /// app-hosted tests pass a store file of their own (the default place
    /// refuses to open under them, `HostedTests`), and may pass an attestor
    /// and a step 5 read to drive the wipe, and an Info.plist for step 6.
    /// The data-sharing marker is on the standard defaults, and
    /// `clearAttestKey` deletes from the Keychain, unless the caller passes
    /// its own; the hosted tests must pass both.
    /// They also pass a higher `backgroundPriority`: on a busy CI runner a
    /// `.utility` task can start too late for the test that waits for it.
    static func live(
        storeURL: URL? = nil,
        attestor: (any AppAttesting)? = nil,
        clearAttestKey: (@Sendable () -> Void)? = nil,
        readInstallID: (@MainActor (DataStore) throws -> InstallID)? = nil,
        sharingOff: SharingOffMarker? = nil,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        backgroundPriority: TaskPriority = .utility
    ) throws -> AppEnvironment {
        #if DEBUG
        if storeURL == nil || sharingOff == nil || clearAttestKey == nil, HostedTests.areRunning {
            throw HostedTests.DefaultStoreRefused()
        }
        #endif
        let readInstallID: @MainActor (DataStore) throws -> InstallID = readInstallID ?? Self.installID
        // 1, 2
        let catalogue = try Catalogue.bundled()
        let engine = Engine(catalogue: catalogue)
        // 3
        let store = try DataStore.onDisk(url: storeURL, config: engine.config)
        // 4
        let knownDishIDs = KnownDishIDs(catalogue.dishes.map(\.id))
        // 5
        let installID = try readInstallID(store)
        // 6: a nil config is allowed; Yelp fails `.notConfigured` and Apple
        // answers.
        let config = EdgeConfig(infoDictionary: infoDictionary)
        let asksYelp = Self.asksYelp(infoDictionary)
        let transport = URLSessionTransport()
        let reachability = NetworkReachability()
        // 7
        let attestor = attestor ?? Self.attestor(
            config: config, asksYelp: asksYelp, transport: transport,
            clearKey: clearAttestKey ?? NoAppAttest.clearKeychain)
        // 8 to 10, then 11 in `init`.
        let location = CoreLocationService()
        let telemetryStore = DataTelemetryQueueStore(store)
        let sharingOff = sharingOff ?? SharingOffMarker(defaults: .standard)
        let senders = Self.installBound(
            installID: installID, store: store, config: config, asksYelp: asksYelp, transport: transport,
            reachability: reachability, attestor: attestor, location: location, telemetryStore: telemetryStore,
            sharingOff: sharingOff, backgroundPriority: backgroundPriority)
        let deps = FeatureDependencies(
            catalogue: catalogue, engine: engine, store: store, knownDishIDs: knownDishIDs,
            places: senders.places, placeLookup: senders.placeLookup, location: location, directions: SystemURLOpener(),
            map: .mapKit, telemetry: senders.telemetry, clock: .system, timeZone: .current,
            seed: { UInt64.random(in: .min ... .max) })
        return AppEnvironment(
            deps: deps, store: store, config: config, asksYelp: asksYelp, transport: transport,
            reachability: reachability, attestor: attestor, readInstallID: readInstallID, location: location,
            senders: senders, telemetryStore: telemetryStore, sharingOff: sharingOff,
            backgroundPriority: backgroundPriority)
    }

    private init(
        deps: FeatureDependencies, store: DataStore, config: EdgeConfig?, asksYelp: Bool,
        transport: URLSessionTransport, reachability: NetworkReachability, attestor: any AppAttesting,
        readInstallID: @escaping @MainActor (DataStore) throws -> InstallID, location: any LocationProviding,
        senders: InstallBound, telemetryStore: DataTelemetryQueueStore, sharingOff: SharingOffMarker,
        backgroundPriority: TaskPriority
    ) {
        self.store = store
        self.config = config
        self.asksYelp = asksYelp
        self.transport = transport
        self.reachability = reachability
        self.attestor = attestor
        self.readInstallID = readInstallID
        self.location = location
        self.senders = senders
        self.telemetryStore = telemetryStore
        self.sharingOff = sharingOff
        self.backgroundPriority = backgroundPriority
        // 11. The wipe steps reach `self` weakly, through `ref`, once
        // `shell` is set. A main-actor closure is Sendable, so it captures
        // a constant reference, not a local var.
        let ref = WeakEnvironment()
        self.shell = AppShell(
            deps: deps,
            stopSending: { await ref.environment?.senders.stopSending() },
            resumeSending: { await ref.environment?.resumeSending() },
            // The current client: after a rebuild, the new install's.
            setTelemetrySending: { on in await ref.environment?.senders.telemetry.setEnabled(on) },
            rebuildAfterWipe: { current in try ref.environment?.rebuildAfterWipe(from: current) ?? current },
            sharingOff: sharingOff)
        ref.environment = self
    }

    /// After the first frame: an "off" the store could not keep is written
    /// again (`AppShell.retrySharingOff`), then, in order: make the attest
    /// key ready, send telemetry. Detached, so none of it holds the main
    /// actor. The attest step is its own task, so "Delete everything" can
    /// cancel it (`InstallBound.stopSending`). Expired taste events go at
    /// each live session start (`DataStore.startSession`), not here.
    func afterFirstFrame() {
        guard !startedLaunchWork else { return }
        startedLaunchWork = true
        retrySharingOff()
        let telemetry = senders.telemetry
        let attest = senders.attest.start(after: nil)
        Task.detached(priority: backgroundPriority) {
            await attest.value
            await telemetry.flush()
        }
    }

    /// After a wipe that threw: the same id, so every sender goes back as
    /// it was, telemetry to the person's setting.
    private func resumeSending() async {
        await senders.resumeSending(telemetryEnabled: sharingOff.telemetryEnabled(store))
    }

    /// Each return to the foreground: an "off" the store could not keep is
    /// written again. The task is for the hosted tests.
    @discardableResult
    func didBecomeActive() -> Task<Void, Never> {
        retrySharingOff()
    }

    @discardableResult
    private func retrySharingOff() -> Task<Void, Never> {
        Task { [shell] in await shell.retrySharingOff() }
    }

    /// When the app goes to the background: the session snapshot first
    /// (2.5), then telemetry.
    func didEnterBackground() {
        shell.didEnterBackground()
        let telemetry = senders.telemetry
        Task { await telemetry.flush() }
    }

    /// "Delete everything" gave the store a new install id; the old
    /// senders stopped before the wipe (`stopSending`). It clears what
    /// outlives the wipe, as best effort: before the read that can throw,
    /// it retires the old queue store (`successor()`, which clears the
    /// row); and it starts the wipe's one attest clear (`attestClear`),
    /// which the new registration waits for. The guard is not these clears but the
    /// install tag both stores carry: state of another install is dropped
    /// on load (app-spec 2.1, "Install-bound state"). If the new id cannot
    /// be read, it throws and the shell shows the restart screen (3.2),
    /// with every sender still stopped. Otherwise it builds everything
    /// install-bound again from the shell's current dependencies, the new
    /// client over the successor, and attests with the new id after the
    /// clear.
    private func rebuildAfterWipe(from old: FeatureDependencies) throws -> FeatureDependencies {
        telemetryStore = telemetryStore.successor()
        // The attestor runs one registration at a time, so the clear waits
        // for the cancelled one, and the new one for the clear.
        let cleared: Task<Void, Never>
        if let attestClear {
            cleared = attestClear
        } else {
            let stopped = senders.attest.task, attestor = attestor
            cleared = Task.detached(priority: backgroundPriority) {
                await stopped?.value
                await attestor.forget()
            }
            attestClear = cleared
        }
        let installID = try readInstallID(store)
        attestClear = nil
        senders = Self.installBound(
            installID: installID, store: store, config: config, asksYelp: asksYelp, transport: transport,
            reachability: reachability, attestor: attestor, location: location, telemetryStore: telemetryStore,
            sharingOff: sharingOff, backgroundPriority: backgroundPriority)
        senders.attest.start(after: cleared)
        return old.replacingInstallBound(
            places: senders.places, placeLookup: senders.placeLookup, telemetry: senders.telemetry)
    }

    /// Step 5. The store is the only source of the install id (D13). A
    /// failed read throws, so launch shows the failure screen (D7). The
    /// data layer keeps only ids that pass the check `InstallID` makes, so
    /// a refused one is a bug.
    static func installID(_ store: DataStore) throws -> InstallID {
        let stored = try store.settings.installId()
        guard let id = InstallID(stored) else {
            preconditionFailure(
                "InstallID refused the data layer's id; see InstallIDTests.theDataLayersIdIsOneTheServerTakes")
        }
        return id
    }

    /// Step 6: the build's Yelp switch, set in `Config/App.xcconfig` alone
    /// (app-spec 2.1, "The Yelp switch"). Only "YES" is on: a missing or
    /// unexpanded value sends nothing to Yelp.
    static func asksYelp(_ infoDictionary: [String: Any]?) -> Bool {
        infoDictionary?["YelpProviderEnabled"] as? String == "YES"
    }

    /// Step 7: App Attest on a device; the simulator has none. Only Yelp's
    /// requests carry its headers, so with the switch off nothing registers
    /// and a key an earlier build left goes.
    private static func attestor(
        config: EdgeConfig?, asksYelp: Bool, transport: URLSessionTransport, clearKey: @escaping @Sendable () -> Void
    ) -> any AppAttesting {
        guard asksYelp else { return NoAppAttest(clearing: clearKey) }
        #if targetEnvironment(simulator)
        return NoAppAttest()
        #else
        return AppAttestClient(config: config, transport: transport)
        #endif
    }

    /// Steps 8 to 10, and step 7's registration: the objects that hold the
    /// install id.
    private static func installBound(
        installID: InstallID, store: DataStore, config: EdgeConfig?, asksYelp: Bool,
        transport: URLSessionTransport, reachability: NetworkReachability,
        attestor: any AppAttesting, location: any LocationProviding,
        telemetryStore: DataTelemetryQueueStore, sharingOff: SharingOffMarker,
        backgroundPriority: TaskPriority
    ) -> InstallBound {
        // 8. The lookup by ref and step 9's search share one cache and one
        // search mark (docs/app-spec.md, 6.3): a place a search showed
        // needs no lookup, and a search goes ahead of lookups.
        // Yelp goes first in both, or, with the switch off, in neither.
        var lookups: [any ProviderPlaceLookup] = [ApplePlaceLookup()]
        var searches: [any RestaurantProvider] = [AppleSearchProvider()]
        if asksYelp {
            let yelp = YelpEdgeProvider(
                config: config, installID: installID, transport: transport, attestor: attestor)
            lookups.insert(yelp, at: 0)
            searches.insert(yelp, at: 0)
        }
        let cache = PlaceCache()
        let activity = SearchActivity()
        let placeLookup = LivePlaceLookup(providers: lookups, cache: cache, activity: activity)
        // 9
        let places = RestaurantSearchCoordinator(
            providers: searches,
            location: location,
            geocoder: MapKitGeocoder(),
            reachability: reachability,
            cache: cache,
            activity: activity)
        // 10
        let telemetry = TelemetryClient(
            config: config, installID: installID, appVersion: AppVersion.current(),
            transport: transport, reachability: reachability,
            enabled: sharingOff.telemetryEnabled(store),
            store: telemetryStore)
        return InstallBound(
            places: places, placeLookup: placeLookup, telemetry: telemetry,
            attest: AttestRegistration(attestor: attestor, installID: installID, priority: backgroundPriority))
    }
}

/// Every sender the root builds that carries the install id. "Delete
/// everything" promises that none starts a request under the old id once
/// the wipe begins (docs/app-spec.md 2.1).
@MainActor
struct InstallBound {
    let places: RestaurantSearchCoordinator
    let placeLookup: LivePlaceLookup
    let telemetry: TelemetryClient
    let attest: AttestRegistration

    /// Who stops each field when "Delete everything" begins, by field
    /// name; app-spec 2.1 says how. `AppEnvironmentTests` fails on a field
    /// missing here and on a `.root` field `stopSending()` leaves running.
    static let stopOnDelete: [String: DeleteStop] = [
        "telemetry": .root,
        "attest": .root,
        "placeLookup": .root,
        "places": .nearbyModel,
    ]

    /// Returns once every `.root` sender is off. Telemetry's switch stops
    /// a flush under way; a cancelled registration sends nothing; the
    /// lookup cancels its asks and returns once each has ended, so none
    /// sends after it (app-spec 2.1 says why that cannot hang).
    func stopSending() async {
        attest.stop()
        await telemetry.setEnabled(false)
        await placeLookup.stop()
    }

    /// After a wipe that threw: the same id, so telemetry goes back to the
    /// person's setting (its queue was dropped when it went off), the
    /// registration starts again and lookups may ask again.
    func resumeSending(telemetryEnabled: Bool) async {
        attest.resume()
        await telemetry.setEnabled(telemetryEnabled)
        await placeLookup.restart()
    }

    #if DEBUG
    /// For each `.root` field, whether it is stopped.
    func stopStates() async -> [String: Bool] {
        [
            "telemetry": !(await telemetry.isEnabled),
            "attest": attest.task?.isCancelled ?? attest.isStopped,
            "placeLookup": await placeLookup.isStopped,
        ]
    }
    #endif
}

/// Who stops an install-bound sender on delete: the root, or the area
/// model that runs it. Each area's tests check its own stop (app-spec 5),
/// since only the model knows its requests.
enum DeleteStop {
    case root
    /// Branch B's `NearbyModel`.
    case nearbyModel
}

/// Step 7's registration of one install id, as a task "Delete everything"
/// can cancel. `AppAttestClient` starts no request once its task is
/// cancelled.
@MainActor
final class AttestRegistration {
    private let attestor: any AppAttesting
    private let installID: InstallID
    private let priority: TaskPriority
    private(set) var task: Task<Void, Never>?
    private(set) var isStopped = false

    init(attestor: any AppAttesting, installID: InstallID, priority: TaskPriority) {
        self.attestor = attestor
        self.installID = installID
        self.priority = priority
    }

    /// Registers once `earlier` has ended; at most one run at a time.
    @discardableResult
    func start(after earlier: Task<Void, Never>?) -> Task<Void, Never> {
        if let task { return task }
        let attestor = attestor, installID = installID
        let run = Task.detached(priority: priority) {
            await earlier?.value
            await attestor.prepare(installID: installID)
        }
        if isStopped { run.cancel() }
        task = run
        return run
    }

    func stop() {
        isStopped = true
        task?.cancel()
    }

    /// A new run, after the stopped one ends.
    func resume() {
        guard isStopped else { return }
        isStopped = false
        let stopped = task
        task = nil
        start(after: stopped)
    }
}

/// The root as the shell's wipe steps see it: weak, so the shell (which
/// the root owns) does not keep the root alive.
@MainActor
private final class WeakEnvironment {
    weak var environment: AppEnvironment?
}

#if DEBUG
/// The app-hosted tests run inside the app, on the simulator's one copy of
/// the app's store, defaults and Keychain. Under them,
/// `AppEnvironment.live()` without a store file, a data-sharing marker and
/// an attest key clear of the test's own throws, so no test (and no path
/// such as `Launch.attempt()`) reads or writes that store, its telemetry
/// row, the app's marker or its Keychain item. App-spec 2.1 states the
/// limit on a device.
enum HostedTests {
    struct DefaultStoreRefused: Error {}

    /// True in the process that hosts the app tests, from its start, so the
    /// host app's own launch is refused too. The scheme's test action sets
    /// the variable (`project.yml`); Xcode gives it to a test host and to a
    /// UI test's runner, not to the app a UI test launches.
    static let areRunning = ProcessInfo.processInfo.environment["WSIE_HOSTED_TESTS"] == "YES"
}
#endif
