import Foundation
import Synchronization
import Testing
import WSIEData
import WSIEFeatures
import WSIEServices
@testable import WhatShouldIEat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppEnvironmentTests {
    /// The live build order over a store file of the test's own, in a new
    /// folder, so the tests never read or write the host app's store.
    static func live(
        attestor: (any AppAttesting)? = nil,
        readInstallID: (@MainActor (DataStore) throws -> InstallID)? = nil
    ) throws -> AppEnvironment {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "AppEnvironmentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try AppEnvironment.live(
            storeURL: folder.appending(path: "store.sqlite"), attestor: attestor, readInstallID: readInstallID)
    }

    /// Under the app-hosted tests the app's default store refuses to open,
    /// by every path that would open it.
    @Test func theDefaultStoreRefusesToOpenUnderTests() {
        #expect(throws: HostedTests.DefaultStoreRefused.self) { try AppEnvironment.live() }
        // `atStart()` calls `attempt()` here: no fixture argument.
        if case .failed = Launch.atStart() {} else {
            Issue.record("Launch.atStart() built the live app over the default store")
        }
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
        let registration = AttestRegistration(attestor: attestor, installID: Self.installID)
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
        let registration = AttestRegistration(attestor: attestor, installID: Self.installID)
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
        let registration = AttestRegistration(attestor: attestor, installID: Self.installID)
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
    private let log = Mutex<(steps: [String], ids: [InstallID])>(([], []))

    var steps: [String] { log.withLock { $0.steps } }
    /// The install id of each `prepare`, in order.
    var preparedIDs: [InstallID] { log.withLock { $0.ids } }

    /// Returns once `step` is logged (`Wait.until`).
    func reached(_ step: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await Wait.until("attestor step \(step)", sourceLocation: sourceLocation) { self.steps.contains(step) }
    }

    func prepare(installID: InstallID) async {
        log.withLock {
            $0.steps.append("prepare")
            $0.ids.append(installID)
        }
        await gate.wait()
        log.withLock { $0.steps.append("prepared") }
    }

    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] { [:] }

    func invalidate(installID: InstallID) async {}

    func forget() async {
        log.withLock { $0.steps.append("forget") }
        await forgetGate.wait()
        log.withLock { $0.steps.append("forgotten") }
    }
}
