import Foundation
import Synchronization
import Testing
import WSIEFeatures
import WSIEServices
@testable import WhatShouldIEat

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppEnvironmentTests {
    /// The live build order over a store file of the test's own, in a new
    /// folder, so the tests never read or write the host app's store.
    static func live() throws -> AppEnvironment {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "AppEnvironmentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try AppEnvironment.live(storeURL: folder.appending(path: "store.sqlite"))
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
    /// root wired it, stops it.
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
    }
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
        while attestor.steps.isEmpty { await Task.yield() }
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
        while attestor.steps.isEmpty { await Task.yield() }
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
/// logs its end; two runs at once show as two starts in a row.
final class HeldAttestor: AppAttesting {
    let gate = Gate()
    private let log = Mutex<[String]>([])

    var steps: [String] { log.withLock { $0 } }

    func prepare(installID: InstallID) async {
        log.withLock { $0.append("prepare") }
        await gate.wait()
        log.withLock { $0.append("prepared") }
    }

    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] { [:] }

    func invalidate(installID: InstallID) async {}

    func forget() async {}
}
