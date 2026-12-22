import Observation
import SwiftUI
import WSIEData
import WSIEDesign

/// How an area model gets the session-snapshot epoch it saves under
/// (docs/app-spec.md, 2.5, "Epoch"). The shell hands each model its own;
/// once "Delete everything" has run, a reader handed out before it throws
/// `SessionSnapshotRepository.SaveError.staleEpoch` for ever.
typealias SnapshotEpochReader = @MainActor () throws -> SessionSnapshotRepository.Epoch

/// What `RootScene` shows from: the dependencies, the router, the store
/// events, the haptics player and the Decide model (docs/app-spec.md, 2.1,
/// step 11). One per launch, or one per fixture.
@Observable
public final class AppShell {
    /// Replaced by `rebuildAfterWipe`; everything else lives as long as
    /// the shell.
    private(set) var deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    private(set) var decide: DecideModel
    /// The one haptics player; `RootScene` hosts it for every area
    /// (docs/app-spec.md, 3.2). Silent unless the app's init made it.
    let haptics: WSIEHaptics
    /// True after a wipe whose rebuild threw: the data is gone, so
    /// `RootScene` shows only the restart screen, never the old models
    /// (docs/app-spec.md, 3.2).
    private(set) var restartNeeded = false
    @ObservationIgnored private let stopSending: @MainActor () async -> Void
    @ObservationIgnored private let resumeSending: @MainActor () async -> Void
    @ObservationIgnored private let setTelemetrySending: @MainActor (Bool) async -> Void
    @ObservationIgnored private let rebuild: (FeatureDependencies) throws -> FeatureDependencies
    /// `DataStore.deleteEverything()`; tests give one that throws.
    @ObservationIgnored private let wipe: (DataStore) throws -> Void
    /// `SettingsRepository.setTelemetryEnabled(_:)`; tests give one that
    /// throws.
    @ObservationIgnored private let writeTelemetrySetting: (DataStore, Bool) throws -> Void
    /// "Off" the store could not keep (2.1, "The data-sharing switch").
    @ObservationIgnored private let sharingOff: SharingOffMarker
    /// Hands out the epoch readers (2.5, "Epoch").
    @ObservationIgnored private let epochs: SnapshotEpochs
    /// The delete under way, which a second call joins.
    @ObservationIgnored private var deleting: Task<WipeOutcome, Never>?
    /// The last delete or data-sharing switch to start. Each one waits for
    /// the one before, so they run in the order they came (app-spec 2.1,
    /// "The data-sharing switch").
    @ObservationIgnored private var lastInLine: Task<Void, Never>?
    /// The cover that is open, for Nearby's slot (2.5); nil while closed.
    @ObservationIgnored private var openCover: OpenCover?

    private struct OpenCover {
        let routeId: NearbyRoute.ID
        /// The reader handed out when the cover opened.
        let readEpoch: SnapshotEpochReader
        /// The value last saved, or restored at launch.
        var saved: NearbySaved?
    }

    /// The composition root's part in "Delete everything" and the
    /// data-sharing switch (docs/app-spec.md, 2.1 and 3.2):
    /// - Parameters:
    ///   - stopSending: turns off every client that sends under the install
    ///     id, and returns once none of them can start a request.
    ///   - resumeSending: after a wipe that threw, puts those clients back
    ///     as the person's settings say.
    ///   - setTelemetrySending: turns the live telemetry client on or off
    ///     (`TelemetryClient.setEnabled(_:)`); off drops its queue. The
    ///     shell writes the setting itself.
    ///   - rebuildAfterWipe: steps 5, 8, 9 and 10 of 2.1 again, and step
    ///     7's registration for the new id. It gets the
    ///     current dependencies and returns the new ones, or throws when
    ///     the store cannot give the new install id.
    ///   - sharingOff: the marker the root's clients start from
    ///     (`SharingOffMarker.telemetryEnabled(_:)`).
    ///
    /// This is the app's shell, the only one whose haptics play; fixtures
    /// and tests use `init(fixture:)` or the internal init.
    public convenience init(
        deps: FeatureDependencies,
        stopSending: @escaping @MainActor () async -> Void,
        resumeSending: @escaping @MainActor () async -> Void,
        setTelemetrySending: @escaping @MainActor (Bool) async -> Void,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies,
        sharingOff: SharingOffMarker
    ) {
        self.init(
            deps: deps, stopSending: stopSending, resumeSending: resumeSending,
            setTelemetrySending: setTelemetrySending, rebuildAfterWipe: rebuildAfterWipe,
            wipe: { try $0.deleteEverything() }, sharingOff: sharingOff, playsHaptics: true)
    }

    init(
        deps: FeatureDependencies,
        stopSending: @escaping @MainActor () async -> Void,
        resumeSending: @escaping @MainActor () async -> Void,
        setTelemetrySending: @escaping @MainActor (Bool) async -> Void,
        rebuildAfterWipe: @escaping (FeatureDependencies) throws -> FeatureDependencies,
        wipe: @escaping (DataStore) throws -> Void,
        writeTelemetrySetting: @escaping (DataStore, Bool) throws -> Void = {
            try $0.settings.setTelemetryEnabled($1)
        },
        restoredRoute: @MainActor (DecideModel, NearbyRoute.ID) -> NearbyRoute? = { $0.restoredRoute(for: $1) },
        readEpoch: @escaping (DataStore) throws -> SessionSnapshotRepository.Epoch = {
            try $0.sessionSnapshot.epoch()
        },
        sharingOff: SharingOffMarker = SharingOffMarker(),
        playsHaptics: Bool = false
    ) {
        let router = AppRouter()
        let events = StoreEvents()
        self.deps = deps
        self.router = router
        self.events = events
        self.stopSending = stopSending
        self.resumeSending = resumeSending
        self.setTelemetrySending = setTelemetrySending
        self.rebuild = rebuildAfterWipe
        self.wipe = wipe
        self.writeTelemetrySetting = writeTelemetrySetting
        self.sharingOff = sharingOff
        self.haptics = WSIEHaptics(isEnabled: playsHaptics)
        let epochs = SnapshotEpochs(read: readEpoch)
        self.epochs = epochs
        self.decide = DecideArea.makeModel(
            deps: deps, router: router, events: events, readEpoch: epochs.reader(on: deps.store))
        router.nearbyChanged = { [weak self] route in self?.nearbyMoved(to: route) }
        restoreNearby(restoredRoute)
    }

    // MARK: Nearby's slot (docs/app-spec.md, 2.5)

    /// What `NearbyArea.cover` starts from: the value last saved for
    /// `route`, or restored at launch.
    func nearbySaved(for route: NearbyRoute) -> NearbySaved? {
        openCover?.routeId == route.id ? openCover?.saved : nil
    }

    /// Nearby's `save`: keeps `saved` for the open cover, under the epoch
    /// its reader gives. A cover that has closed saves nothing, and after
    /// "Delete everything" its reader refuses.
    func saveNearby(_ saved: NearbySaved, for route: NearbyRoute) {
        guard let open = openCover, open.routeId == route.id else { return }
        openCover?.saved = saved
        guard let epoch = try? open.readEpoch(), let data = try? NearbySlot(route: route, saved: saved).encoded()
        else { return }
        // A save that fails leaves the last one; the slot is a convenience.
        try? deps.store.sessionSnapshot.saveNearby(data, epoch: epoch, mark: route.historyMark)
    }

    /// The cover opened, closed or moved to another route. Each new cover
    /// starts with an empty slot; a closed one leaves none. Every path to
    /// a sheet closes the cover first (`AppRouter.present`), so a
    /// restriction change, a taste erase or a wipe always finds the slot
    /// gone, and so does a new session, which starts from Decide.
    private func nearbyMoved(to route: NearbyRoute?) {
        // `restoreNearby` sets `openCover` before it opens the cover; this
        // keeps the slot it restored.
        if let route, openCover?.routeId == route.id { return }
        openCover = route.map { OpenCover(routeId: $0.id, readEpoch: epochs.reader(on: deps.store)) }
        try? deps.store.sessionSnapshot.clearNearby()
    }

    /// At launch: reopens the cover over Decide's restored reveal when the
    /// slot is from this build's version and that reveal is the one it was
    /// saved over (same history entry, session and dish); else drops it.
    private func restoreNearby(_ restoredRoute: @MainActor (DecideModel, NearbyRoute.ID) -> NearbyRoute?) {
        let snapshots = deps.store.sessionSnapshot
        guard let data = try? snapshots.loadNearby() else { return }
        guard let slot = NearbySlot.decoded(data), let route = restoredRoute(decide, slot.historyEntryId),
              slot.belongs(to: route)
        else {
            try? snapshots.clearNearby()
            return
        }
        openCover = OpenCover(routeId: route.id, readEpoch: epochs.reader(on: deps.store), saved: slot.saved)
        router.openNearby(route)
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
        ShellHooks(
            deleteEverything: { [weak self] in await self?.deleteEverything() ?? .nothingRemoved },
            setTelemetryEnabled: { [weak self] on in try await self?.setTelemetryEnabled(on) },
            telemetryEnabled: { [weak self] in self?.telemetryEnabled() ?? false })
    }

    /// Data sharing as Settings shows it: off while an "off" waits for the
    /// store (2.1, "The data-sharing switch").
    func telemetryEnabled() -> Bool {
        sharingOff.telemetryEnabled(deps.store)
    }

    /// "Delete everything" (docs/app-spec.md, 3.2): one at a time. A call
    /// while one runs starts nothing; it waits for that one and returns its
    /// outcome. `runDelete` lets go of the task as it returns, so a call
    /// that comes once the delete is over starts its own, even before the
    /// first caller has resumed. A new delete waits for the switches that
    /// came before it.
    private func deleteEverything() async -> WipeOutcome {
        if let deleting { return await deleting.value }
        let before = lastInLine
        let run = Task {
            await before?.value
            return await self.runDelete()
        }
        deleting = run
        lastInLine = Task { _ = await run.value }
        return await run.value
    }

    /// The data-sharing switch (docs/app-spec.md, 2.1, "The data-sharing
    /// switch"), the one way to change the setting: it runs after every
    /// delete and switch that came before it, so the last choice wins and
    /// a delete never runs beside it.
    private func setTelemetryEnabled(_ on: Bool) async throws {
        let before = lastInLine
        let run = Task {
            await before?.value
            try await self.applyTelemetry(on)
        }
        lastInLine = Task { _ = await run.result }
        try await run.value
    }

    /// Sending goes off before the write and on only after it, so a write
    /// that throws never leaves the client sending against the choice. A
    /// failed write of "off" still holds: the marker keeps it, and the
    /// call returns. A failed write of "on" throws and changes nothing.
    /// With the restart screen up there is no live client (the old one is
    /// stopped for good), so only the setting changes; the next rebuild's
    /// client reads it.
    private func applyTelemetry(_ on: Bool) async throws {
        let live = !restartNeeded
        if !on, live { await setTelemetrySending(false) }
        do {
            try writeTelemetrySetting(deps.store, on)
        } catch {
            guard !on else { throw error }
            sharingOff.set()
            return
        }
        sharingOff.clear()
        if on, live { await setTelemetrySending(true) }
    }

    /// At launch and on each return to the foreground: an "off" the store
    /// could not keep is written again, in line with the deletes and
    /// switches, and the marker goes once the store holds it. A write that
    /// throws again keeps the marker for the next try. The marker is read
    /// in line, so a retry behind a switch sees that switch's outcome.
    public func retrySharingOff() async {
        let before = lastInLine
        let run = Task {
            await before?.value
            self.writePendingOff()
        }
        lastInLine = run
        await run.value
    }

    private func writePendingOff() {
        guard sharingOff.isSet, (try? writeTelemetrySetting(deps.store, false)) != nil else { return }
        sharingOff.clear()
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
        // In the same step as the wipe, so no reader from before it can
        // read the new install's epoch, even if the rebuild throws.
        epochs.endGeneration()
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

    /// The data-sharing switch as Settings runs it, so
    /// `AppEnvironmentTests` can check which client the root turns.
    public func setTelemetryEnabledForTests(_ on: Bool) async throws {
        try await setTelemetryEnabled(on)
    }

    /// Data sharing as Settings shows it, so `AppEnvironmentTests` can
    /// check the marker's part.
    public func telemetryEnabledForTests() -> Bool {
        telemetryEnabled()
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
        decide = DecideArea.makeModel(deps: deps, router: router, events: events, readEpoch: epochs.reader(on: deps.store))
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
    /// no rebuild after a wipe. The data-sharing switch reaches `client`,
    /// which keeps each call. It calls the internal init, so its haptics
    /// stay silent; only the app's init plays them.
    convenience init(fixture deps: FeatureDependencies, client: FixtureTelemetrySwitch = FixtureTelemetrySwitch()) {
        self.init(
            deps: deps, stopSending: {}, resumeSending: {}, setTelemetrySending: { client.calls.append($0) },
            rebuildAfterWipe: { $0 }, wipe: { try $0.deleteEverything() })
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

#if DEBUG
/// The fixture shell's telemetry client switch: it sends nothing and keeps
/// what the shell asked of it, in order.
final class FixtureTelemetrySwitch {
    var calls: [Bool] = []
}
#endif

/// The epoch readers of one shell (docs/app-spec.md, 2.5, "Epoch"). Every
/// reader of a generation shares one cached epoch. Handing out a reader
/// reads it if none is cached, so the epoch is pinned at launch, or at the
/// rebuild after a wipe, before any later save; a read that throws leaves
/// it empty, and the next call tries again. `endGeneration()`, called once
/// the wipe has gone through, empties it and makes every reader handed out
/// before throw `staleEpoch` for ever, so a replaced model never takes the
/// new install's epoch.
private final class SnapshotEpochs {
    private let read: (DataStore) throws -> SessionSnapshotRepository.Epoch
    private var generation = 0
    private var cached: SessionSnapshotRepository.Epoch?

    init(read: @escaping (DataStore) throws -> SessionSnapshotRepository.Epoch) {
        self.read = read
    }

    /// A reader on `store`, the shell's store when it hands the reader out.
    func reader(on store: DataStore) -> SnapshotEpochReader {
        _ = try? epoch(store)
        let issued = generation
        return { [weak self] in
            guard let self, self.generation == issued else { throw SessionSnapshotRepository.SaveError.staleEpoch }
            return try self.epoch(store)
        }
    }

    func endGeneration() {
        generation += 1
        cached = nil
    }

    private func epoch(_ store: DataStore) throws -> SessionSnapshotRepository.Epoch {
        if let cached { return cached }
        let epoch = try read(store)
        cached = epoch
        return epoch
    }
}
