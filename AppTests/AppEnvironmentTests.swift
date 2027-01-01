import Foundation
import Synchronization
import SwiftUI
import Testing
import UIKit
import WSIEData
import WSIEDesign
import WSIEFeatures
import WSIEServices
@testable import WhatShouldIEat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppEnvironmentTests {
    /// The live build order over a store file of the test's own, in a new
    /// folder, and a data-sharing marker on a defaults suite of its own, so
    /// the tests never read or write the host app's store, defaults or
    /// Keychain. The attest work runs at `priority`, not the app's `.utility`.
    static func live(
        storeURL: URL? = nil,
        attestor: (any AppAttesting)? = nil,
        clearAttestKey: @escaping @Sendable () -> Void = {},
        readInstallID: (@MainActor (DataStore) throws -> InstallID)? = nil,
        sharingOff: SharingOffMarker? = nil,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) throws -> AppEnvironment {
        try AppEnvironment.live(
            storeURL: storeURL ?? newStoreURL(), attestor: attestor, clearAttestKey: clearAttestKey,
            readInstallID: readInstallID,
            sharingOff: sharingOff ?? newMarker(), infoDictionary: infoDictionary,
            backgroundPriority: priority)
    }

    /// For work a test waits for: a busy CI runner can start `.utility`
    /// tasks seconds late, and `Wait.until` cannot raise a task's priority.
    /// `aRetriedRebuildClearsOnceBeforeTheNewRegistration` checks that the
    /// attest work started at it.
    nonisolated static let priority = TaskPriority.userInitiated

    static func newStoreURL() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "AppEnvironmentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "store.sqlite")
    }

    /// A marker on a new defaults suite; `pending` starts it set, as after
    /// a failed write of "off".
    static func newMarker(pending: Bool = false) throws -> SharingOffMarker {
        let defaults = try #require(UserDefaults(suiteName: "AppEnvironmentTests-\(UUID().uuidString)"))
        if pending { defaults.set(true, forKey: SharingOffMarker.key) }
        return SharingOffMarker(defaults: defaults)
    }

    /// Under the app-hosted tests the app's default store refuses to open,
    /// by every path that would open it.
    @Test func theDefaultStoreRefusesToOpenUnderTests() throws {
        #expect(throws: HostedTests.DefaultStoreRefused.self) { try AppEnvironment.live() }
        let storeURL = try Self.newStoreURL()
        #expect(throws: HostedTests.DefaultStoreRefused.self, "the host app's defaults") {
            try AppEnvironment.live(storeURL: storeURL, clearAttestKey: {})
        }
        let marker = try Self.newMarker()
        #expect(throws: HostedTests.DefaultStoreRefused.self, "the host app's Keychain") {
            try AppEnvironment.live(storeURL: storeURL, sharingOff: marker)
        }
        // `atStart()` calls `attempt()` here: no fixture argument.
        if case .failed = Launch.atStart() {} else {
            Issue.record("Launch.atStart() built the live app over the default store")
        }
    }

    /// The store's address files, which Settings makes its links from,
    /// reach the app (project.yml).
    @Test(arguments: ["privacy_url", "support_url"])
    func theAddressFilesReachTheApp(file: String) throws {
        let source = try #require(Bundle.main.url(forResource: file, withExtension: "txt"))
        #expect(try !String(contentsOf: source, encoding: .utf8).isEmpty)
    }

    /// The launch screen has the app's own background in light and in dark,
    /// so the first frame does not change color.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func theLaunchScreenHasTheAppsBackground(style: UIUserInterfaceStyle) throws {
        let launch = try #require(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        let name = try #require(launch["UIColorName"] as? String)
        let traits = UITraitCollection(userInterfaceStyle: style)
        let color = try #require(UIColor(named: name, in: .main, compatibleWith: traits))
        #expect(Self.bytes(color, traits) == Self.bytes(UIColor(WSIEColor.background), traits))
    }

    /// A color's red, green, blue and alpha under `traits`, each 0 to 255.
    static func bytes(_ color: UIColor, _ traits: UITraitCollection) -> [Int] {
        var (red, green, blue, alpha) = (CGFloat.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
        color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha].map { Int(($0 * 255).rounded()) }
    }

    /// The live build order (docs/app-spec.md, 2.1) runs to the end in the
    /// simulator: the bundled catalogue loads and the store opens.
    @Test func compositionRootBuilds() throws {
        let environment = try Self.live()
        _ = RootView(launch: .constant(.running(environment)))
    }

    /// "Delete everything" stops every sender of the install id before the
    /// wipe (app-spec 2.1). A sender added to `InstallBound` fails here
    /// until `stopOnDelete` names who stops it, and a `.root` one fails
    /// until `stopStates()` reports it and the shell's stop step, as the
    /// root wired it, stops it. After a wipe that threw,
    /// `InstallBound.resumeSending` puts every one back.
    @Test func stopSendingReachesEverySenderOfTheInstallID() async throws {
        let environment = try Self.live()
        let senders = environment.senders
        let fields = Set(Mirror(reflecting: senders).children.compactMap(\.label))
        #expect(fields == Set(InstallBound.stopOnDelete.keys))
        let rootStopped = Set(InstallBound.stopOnDelete.filter { $0.value == .root }.keys)
        #expect(Set(await senders.stopStates().keys) == rootStopped)

        // Running first, so the final `#expect` proves the stop.
        await senders.telemetry.setEnabled(true)
        #expect(await senders.stopStates().values.allSatisfy { !$0 })
        await environment.shell.stopSendingForTests()
        let states = await senders.stopStates()
        #expect(states.values.allSatisfy { $0 }, "still running: \(states.filter { !$0.value }.keys.sorted())")

        await senders.resumeSending(telemetryEnabled: true)
        let resumed = await senders.stopStates()
        #expect(resumed.values.allSatisfy { !$0 }, "still stopped: \(resumed.filter { $0.value }.keys.sorted())")
    }

    /// The root's search and its lookups by ref share one cache and one
    /// search mark (app spec 6.3): a place a search showed needs no lookup,
    /// and a lookup waits for a running search. `LivePlaceLookupTests`
    /// proves both over one shared pair; this proves the root builds one.
    @Test func theSearchAndTheLookupShareTheCacheAndTheSearchMark() throws {
        let senders = try Self.live().senders
        #expect(senders.places.cache === senders.placeLookup.cache)
        #expect(senders.places.activity === senders.placeLookup.activity)
    }

    /// The build's Yelp switch (app-spec 2.1) decides the search's sources
    /// and the lookup's, at launch and in the rebuild after a wipe. Only
    /// "YES" puts Yelp in. No server is set, so nothing here can reach one.
    @Test(arguments: ["YES", "NO", "", "yes", "$(YELP_PROVIDER_ENABLED)", nil] as [String?])
    func theYelpSwitchDecidesTheSourcesAndAppAttest(value: String?) async throws {
        var info: [String: Any] = [:]
        info["YelpProviderEnabled"] = value
        let clears = Mutex(0)
        let environment = try Self.live(clearAttestKey: { clears.withLock { $0 += 1 } }, infoDictionary: info)
        let expected: [PlaceSource] = value == "YES" ? [.yelp, .apple] : [.apple]
        #expect(environment.senders.places.sources == expected)
        #expect(environment.senders.placeLookup.sources == Set(expected))
        // Off: no App Attest, and an earlier build's key goes.
        #expect((environment.attestor as? NoAppAttest)?.clearsStoredKey == (value != "YES"))

        let launchSearch = environment.senders.places
        #expect(!(await environment.shell.deleteEverythingForTests()))
        #expect(environment.senders.places.cache !== launchSearch.cache, "the wipe rebuilt nothing")
        #expect(environment.senders.places.sources == expected, "after a wipe")
        #expect(environment.senders.placeLookup.sources == Set(expected), "after a wipe")
        // The wipe's clear, then the new registration's `prepare`.
        await environment.senders.attest.task?.value
        #expect(clears.withLock { $0 } == (value == "YES" ? 0 : 2))
    }

    /// A Yelp place saved by an earlier build, with the switch off: the
    /// lookup has no one to ask and throws `.notConfigured`, which a row
    /// shows as the dish only, with no error (app-spec 6.3).
    @Test func aSavedYelpPlaceIsNotAskedForWithYelpOff() async throws {
        let lookup = try Self.live(infoDictionary: ["YelpProviderEnabled": "NO"]).senders.placeLookup
        let saved = try PlaceRef(source: .yelp, id: "savedByAnEarlierBuild")
        await #expect(throws: ProviderFailure.notConfigured) { try await lookup.place(saved) }
    }

    /// `Config/App.xcconfig` reaches the built app: an unexpanded or lost
    /// value would read as off and hide that the switch does nothing.
    @Test func theYelpSwitchReachesTheBundle() throws {
        let value = try #require(Bundle.main.object(forInfoDictionaryKey: "YelpProviderEnabled") as? String)
        #expect(["YES", "NO"].contains(value))
    }

    /// The data-sharing switch reaches the client that sends now: the
    /// launch's, then, after a wipe, the new install's, which starts from
    /// the stored setting (the wipe keeps it). A fresh store starts off.
    @Test func theDataSharingSwitchTurnsTheCurrentClient() async throws {
        let environment = try Self.live()
        #expect(!(await environment.senders.telemetry.isEnabled), "data sharing is on before the user turned it on")
        try await environment.shell.setTelemetryEnabledForTests(true)
        #expect(await environment.senders.telemetry.isEnabled)

        // Wiped while on, then while off: a wipe that wrote either value
        // fails one of them.
        let launchClient = environment.senders.telemetry
        #expect(!(await environment.shell.deleteEverythingForTests()))
        #expect(environment.senders.telemetry !== launchClient)
        #expect(await environment.senders.telemetry.isEnabled, "the new client ignored the stored setting")
        try await environment.shell.setTelemetryEnabledForTests(false)
        #expect(!(await environment.senders.telemetry.isEnabled))
        #expect(!(await environment.shell.deleteEverythingForTests()))
        #expect(!(await environment.senders.telemetry.isEnabled), "the wipe turned data sharing on")
        try await environment.shell.setTelemetryEnabledForTests(true)
        #expect(await environment.senders.telemetry.isEnabled)
        #expect(!(await launchClient.isEnabled), "the switch turned the old install's client back on")
    }

    /// An "off" the store could not keep (app-spec 2.1, "The data-sharing
    /// switch"): with the marker set, the launch's client starts off
    /// though the store says on, and so does the client a wipe builds.
    /// The foreground retry writes "off" to the store and clears the
    /// marker; sharing stays off.
    @Test func theMarkerKeepsEveryClientOffUntilTheStoreHoldsOff() async throws {
        // The store says on before the launch, so only the marker keeps
        // the clients off.
        let storeURL = try Self.newStoreURL()
        try DataStore.onDisk(url: storeURL).settings.setTelemetryEnabled(true)
        let marker = try Self.newMarker(pending: true)
        #expect(marker.isSet)
        let environment = try Self.live(storeURL: storeURL, sharingOff: marker)
        #expect(!(await environment.senders.telemetry.isEnabled), "the launch's client ignored the marker")
        #expect(!environment.shell.telemetryEnabledForTests())

        #expect(!(await environment.shell.deleteEverythingForTests()))
        #expect(marker.isSet, "the wipe cleared the marker")
        #expect(!(await environment.senders.telemetry.isEnabled), "the new client ignored the marker")

        await environment.didBecomeActive().value
        #expect(!marker.isSet, "the retry left the marker")
        // Marker clear and sharing off: the store holds off.
        #expect(!environment.shell.telemetryEnabledForTests())
        #expect(!(await environment.senders.telemetry.isEnabled))
    }

    struct ReadFailed: Error {}

    /// "Delete everything" through the shell and the root's own
    /// `rebuildAfterWipe`, whose first id read throws, then "Try again".
    /// The wipe gets one attest clear: it waits for the stopped
    /// registration, and the new install's registration waits for it,
    /// across the retry.
    @Test func aRetriedRebuildClearsOnceBeforeTheNewRegistration() async throws {
        let attestor = HeldAttestor()
        // Read 1 is the launch's, read 2 the first rebuild's.
        let reads = IDReads()
        let environment = try Self.live(attestor: attestor, readInstallID: { store in
            reads.count += 1
            if reads.count == 2 { throw ReadFailed() }
            let id = try AppEnvironment.installID(store)
            reads.ids.append(id)
            return id
        })
        environment.senders.attest.start(after: nil)
        try await attestor.reached("prepare")

        #expect(await environment.shell.deleteEverythingForTests(), "the first rebuild should throw")
        #expect(!environment.shell.retryRebuildForTests())
        // The stopped registration is still in `prepare`.
        attestor.gate.open()
        try await attestor.reached("forget")
        for _ in 0..<AttestRegistrationTests.poolTurns { await Task.detached {}.value }
        #expect(attestor.steps == ["prepare", "prepared", "forget"],
                "a second clear, or the new registration, started before the clear ended")
        attestor.forgetGate.open()
        await environment.senders.attest.task?.value
        #expect(attestor.steps == ["prepare", "prepared", "forget", "forgotten", "prepare", "prepared"])
        // The old install's id, then the one the wipe gave.
        #expect(attestor.preparedIDs == reads.ids)
        #expect(Set(reads.ids).count == 2)
        #expect(attestor.priorities == [Self.priority, Self.priority, Self.priority])
    }

    /// Each wipe gets a clear of its own: once a rebuild has gone through,
    /// the next wipe does not reuse the last one's (finished) clear, so the
    /// third install registers only after a second `forget`.
    @Test func eachWipeClearsBeforeItsRegistration() async throws {
        let attestor = HeldAttestor()
        attestor.gate.open()
        attestor.forgetGate.open()
        let environment = try Self.live(attestor: attestor)
        environment.senders.attest.start(after: nil)
        await environment.senders.attest.task?.value

        for _ in 0..<2 {
            #expect(!(await environment.shell.deleteEverythingForTests()))
            await environment.senders.attest.task?.value
        }
        #expect(attestor.steps == [
            "prepare", "prepared",
            "forget", "forgotten", "prepare", "prepared",
            "forget", "forgotten", "prepare", "prepared",
        ])
        #expect(Set(attestor.preparedIDs).count == 3)
    }
}

/// The install ids a test's step 5 read gave, and how often it ran.
@MainActor
final class IDReads {
    var count = 0
    var ids: [InstallID] = []
}

/// `AttestRegistration` over an attestor whose `prepare` waits for `gate`:
/// a stop cancels the run under way, and the run after a resume starts
/// only once the stopped run has ended (app-spec 2.1).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AttestRegistrationTests {
    static let installID = InstallID("abcdef12-3456-4789-8abc-def012345678")!

    @Test func aStopCancelsTheRunUnderWay() async throws {
        let attestor = HeldAttestor()
        let registration = AttestRegistration(
            attestor: attestor, installID: Self.installID, priority: AppEnvironmentTests.priority)
        let run = registration.start(after: nil)
        try await attestor.reached("prepare")
        registration.stop()
        #expect(run.isCancelled)
        attestor.gate.open()
        await run.value
    }

    /// Turns of the shared task pool given, while the gate is shut, to a
    /// resumed run that skips the wait, so it reaches `prepare` before the
    /// check. A correct run never reaches it, whatever the count. Owner:
    /// this suite; removed if `AttestRegistration` gains a way to show that
    /// a run is waiting.
    static let poolTurns = 200

    @Test func aResumedRunWaitsForTheStoppedOne() async throws {
        let attestor = HeldAttestor()
        let registration = AttestRegistration(
            attestor: attestor, installID: Self.installID, priority: AppEnvironmentTests.priority)
        registration.start(after: nil)
        try await attestor.reached("prepare")
        // The stopped run stays inside `prepare` until the gate opens.
        registration.stop()
        registration.resume()
        let resumed = try #require(registration.task)
        for _ in 0..<Self.poolTurns { await Task.detached {}.value }
        #expect(attestor.steps == ["prepare"], "the resumed run began while the stopped one ran")
        attestor.gate.open()
        await resumed.value
        #expect(attestor.steps == ["prepare", "prepared", "prepare", "prepared"])
    }

    @Test func aStartAfterAStopIsCancelled() async {
        let attestor = HeldAttestor()
        let registration = AttestRegistration(
            attestor: attestor, installID: Self.installID, priority: AppEnvironmentTests.priority)
        registration.stop()
        let run = registration.start(after: nil)
        #expect(run.isCancelled)
        attestor.gate.open()
        await run.value
    }
}

/// A one-way gate: `wait()` returns once `open()` has run, at once if it
/// already has.
final class Gate: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

/// An attestor whose `prepare` logs its start, waits for `gate`, then
/// logs its end; two runs at once show as two starts in a row. `forget`
/// does the same with `forgetGate`.
final class HeldAttestor: AppAttesting {
    let gate = Gate()
    let forgetGate = Gate()
    private let log = Mutex<(steps: [String], ids: [InstallID], priorities: [TaskPriority?])>(([], [], []))

    var steps: [String] { log.withLock { $0.steps } }
    /// The install id of each `prepare`, in order.
    var preparedIDs: [InstallID] { log.withLock { $0.ids } }
    /// The priority each `prepare` and `forget` was started at; the base
    /// one, since an awaited task's current one may be raised.
    var priorities: [TaskPriority?] { log.withLock { $0.priorities } }

    /// Returns once `step` is logged (`Wait.until`).
    func reached(_ step: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await Wait.until("attestor step \(step)", sourceLocation: sourceLocation) { self.steps.contains(step) }
    }

    func prepare(installID: InstallID) async {
        let priority = Task.basePriority
        log.withLock {
            $0.priorities.append(priority)
            $0.steps.append("prepare")
            $0.ids.append(installID)
        }
        await gate.wait()
        log.withLock { $0.steps.append("prepared") }
    }

    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] { [:] }

    func invalidate(installID: InstallID) async {}

    func forget() async {
        let priority = Task.basePriority
        log.withLock {
            $0.priorities.append(priority)
            $0.steps.append("forget")
        }
        await forgetGate.wait()
        log.withLock { $0.steps.append("forgotten") }
    }
}
