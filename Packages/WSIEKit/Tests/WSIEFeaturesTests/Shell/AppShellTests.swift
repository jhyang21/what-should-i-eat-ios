#if DEBUG
import Foundation
import Synchronization
import Testing
import WSIEData
import WSIEServices
@testable import WSIEFeatures

/// The shell's own rules (docs/app-spec.md 2.1 and 3.2): Decide opens on
/// the first-launch card while the data layer's intro flag is unset (D11),
/// and "Delete everything" stops sending before the wipe, then ends in one
/// of three outcomes, each with its own words: deleted; nothing removed
/// (the wipe threw); deleted, restart needed (the rebuild threw). The
/// time limit bounds the tests that hold a step open.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppShellTests {
    struct WipeFailed: Error {}
    typealias RebuildFailed = ShellFixtures.RebuildFailed

    /// Steps in the order they ran: the shell's wipe steps, or the calls a
    /// test makes.
    @MainActor
    final class StepLog {
        var steps: [String] = []

        /// Returns once `step` is logged (`Wait.until`).
        func reached(_ step: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await Wait.until("step \(step)", sourceLocation: sourceLocation) { await self.steps.contains(step) }
        }
    }

    /// A delete call the test queues from inside a wipe step.
    @MainActor
    final class LaterCall {
        var hooks: ShellHooks?
        var task: Task<WipeOutcome, Never>?
    }

    /// A one-way gate on the main actor: `wait()` returns once `open()`
    /// has run.
    @MainActor
    final class Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            for waiter in waiters { waiter.resume() }
            waiters.removeAll()
        }
    }

    /// A shell whose wipe steps write to `log`; `stop` runs inside the
    /// stop step.
    private func makeShell(
        _ deps: FeatureDependencies,
        log: StepLog,
        stop: @escaping @MainActor () async -> Void = {},
        rebuild: @escaping (FeatureDependencies) throws -> FeatureDependencies = { $0 },
        wipe: @escaping (DataStore) throws -> Void = { try $0.deleteEverything() }
    ) -> AppShell {
        AppShell(
            deps: deps,
            stopSending: {
                log.steps.append("stop")
                await stop()
            },
            resumeSending: { log.steps.append("resume") },
            rebuildAfterWipe: { old in
                log.steps.append("rebuild")
                return try rebuild(old)
            },
            wipe: { store in
                log.steps.append("wipe")
                try wipe(store)
            })
    }

    @Test func theFirstLaunchCardFollowsTheIntroFlag() throws {
        var parts = FixtureParts()
        parts.introDone = false
        let shell = AppShell(fixture: try FeatureDependencies.fixture(parts))
        #expect(shell.decide.stateName == "home(firstLaunch)")
        shell.decide.dismissIntro()
        #expect(try shell.deps.store.settings.introDone())
        #expect(shell.decide.stateName == "home")
        shell.decide.startOver()
        #expect(shell.decide.stateName == "home")
    }

    @Test func aWipeRebuildsAndBringsTheCardBack() async throws {
        let deps = try FeatureDependencies.fixture()
        let rebuilt = try FeatureDependencies.fixture(FixtureParts())
        let log = StepLog()
        let shell = makeShell(deps, log: log, rebuild: { old in
            old.replacingInstallBound(
                places: rebuilt.places, placeLookup: rebuilt.placeLookup, telemetry: rebuilt.telemetry)
        })
        let before = shell.decide
        #expect(before.stateName == "home")
        shell.router.present(.settings)
        #expect(await shell.hooks.deleteEverything() == .deleted)
        #expect(log.steps == ["stop", "wipe", "rebuild"])
        #expect(!shell.restartNeeded)
        #expect(shell.router.sheet == nil)
        #expect(shell.decide !== before)
        #expect(shell.decide.stateName == "home(firstLaunch)")
        #expect(shell.deps.telemetry as AnyObject === rebuilt.telemetry as AnyObject)
        #expect(shell.events.mealsChanged == 1)
    }

    /// The wipe runs in one transaction, so a throw removed nothing:
    /// sending resumes, Settings says so until the next confirmation, and
    /// nothing else changes.
    @Test func aWipeThatThrowsRemovesNothingAndSaysSo() async throws {
        let deps = try FeatureDependencies.fixture()
        let log = StepLog()
        let shell = makeShell(deps, log: log, wipe: { _ in throw WipeFailed() })
        let before = shell.decide
        let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: shell.hooks)
        settings.confirming = .deleteEverything
        try await settings.confirm()
        #expect(settings.deleteFailed)
        #expect(settings.stateName == "delete failed, nothing was removed")
        #expect(log.steps == ["stop", "wipe", "resume"])
        #expect(!shell.restartNeeded)
        #expect(shell.decide === before)
        #expect(shell.events.mealsChanged == 0)
        #expect(try deps.store.settings.introDone())
        // A new confirmation, then cancel: the failure is not shown again.
        settings.confirming = .deleteEverything
        settings.confirming = nil
        #expect(!settings.deleteFailed)
    }

    /// Settings leaves the confirmation before it awaits the delete, so a
    /// second tap on Confirm while sending stops starts no second wipe: it
    /// returns before the first delete's stop step ends, having asked the
    /// shell for nothing.
    @Test func aSecondConfirmDuringADeleteStartsNoSecondWipe() async throws {
        let deps = try FeatureDependencies.fixture()
        let log = StepLog()
        let calls = StepLog()
        let gate = Gate()
        defer { gate.open() }
        let shell = makeShell(deps, log: log, stop: { await gate.wait() })
        let hooks = shell.hooks
        let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: ShellHooks {
            calls.steps.append("delete")
            return await hooks.deleteEverything()
        })
        settings.confirming = .deleteEverything
        let first = Task { try await settings.confirm() }
        try await log.reached("stop")
        #expect(settings.confirming == nil)
        let second = Task {
            try await settings.confirm()
            calls.steps.append("second returned")
        }
        // A second confirm that asked for a delete logs it at once, then
        // joins the first and waits on `gate`.
        try await Wait.until("the second confirm returned or asked for a delete") {
            await calls.steps.count == 2
        }
        #expect(calls.steps == ["delete", "second returned"], "the second confirm asked the shell for a delete")
        gate.open()
        try await first.value
        try await second.value
        #expect(log.steps == ["stop", "wipe", "rebuild"])
    }

    /// The shell's own rule, whoever calls: a delete while one runs starts
    /// no second stop or wipe; it waits and gets the first one's outcome.
    /// All of it runs on the main actor, so once `calls` shows the second
    /// call, that call has run up to its first wait.
    @Test func aSecondDeleteJoinsTheOneUnderWay() async throws {
        let deps = try FeatureDependencies.fixture()
        let log = StepLog()
        let calls = StepLog()
        let gate = Gate()
        let shell = makeShell(deps, log: log, stop: { await gate.wait() })
        let hooks = shell.hooks
        let first = Task { await hooks.deleteEverything() }
        try await log.reached("stop")
        let second = Task {
            calls.steps.append("second")
            return await hooks.deleteEverything()
        }
        try await calls.reached("second")
        #expect(log.steps == ["stop"], "the second call started its own delete")
        gate.open()
        #expect(await first.value == .deleted)
        #expect(await second.value == .deleted)
        #expect(log.steps == ["stop", "wipe", "rebuild"])
    }

    /// A call queued in the delete's last step runs once the delete's task
    /// has ended, ahead of the first caller's resume (the main actor runs
    /// its jobs in the order they were queued). It must start a delete of
    /// its own, not take the finished one's outcome.
    @Test func aCallAfterTheDeleteEndedStartsItsOwn() async throws {
        let deps = try FeatureDependencies.fixture()
        let log = StepLog()
        let later = LaterCall()
        let shell = makeShell(deps, log: log, rebuild: { old in
            if later.task == nil, let hooks = later.hooks {
                later.task = Task { await hooks.deleteEverything() }
            }
            return old
        })
        later.hooks = shell.hooks
        #expect(await shell.hooks.deleteEverything() == .deleted)
        let second = try #require(later.task)
        #expect(await second.value == .deleted)
        #expect(log.steps == ["stop", "wipe", "rebuild", "stop", "wipe", "rebuild"])
    }

    /// One sheet or the cover at a time: Settings, and so a delete, never
    /// runs over Nearby, whose model stops its own search (2.1).
    @Test func aSheetClosesNearby() throws {
        let deps = try FeatureDependencies.fixture()
        let shell = AppShell(fixture: deps)
        let dish = try #require(deps.catalogue.dishes.first)
        let sessionId = "00000000-0000-4000-8000-0000000000b1"
        let entry = try deps.store.history.record(dishId: dish.id, sessionId: sessionId, mode: .guided)
        shell.router.openNearby(NearbyRoute(dish: dish, qualifiers: [], entry: entry, sessionId: sessionId, mode: .guided))
        #expect(shell.router.nearby != nil)
        shell.router.present(.settings)
        #expect(shell.router.nearby == nil)
        #expect(shell.router.sheet != nil)
    }

    /// The wipe went through, so the old models hold data that is gone:
    /// every sheet closes and the restart screen alone shows, until a
    /// rebuild succeeds. Sending stays off.
    @Test func aRebuildThatThrowsShowsOnlyTheRestartScreen() async throws {
        let deps = try FeatureDependencies.fixture()
        let log = StepLog()
        var failing = true
        let shell = makeShell(deps, log: log, rebuild: { old in
            if failing { throw RebuildFailed() }
            return old
        })
        shell.router.present(.settings)
        let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: shell.hooks)
        settings.confirming = .deleteEverything
        try await settings.confirm()
        #expect(!settings.deleteFailed)
        #expect(log.steps == ["stop", "wipe", "rebuild"])
        #expect(shell.restartNeeded)
        #expect(shell.router.sheet == nil)
        #expect(try !deps.store.settings.introDone())

        let before = shell.decide
        failing = false
        shell.retryRebuild()
        #expect(!shell.restartNeeded)
        #expect(shell.decide !== before)
        #expect(shell.decide.stateName == "home(firstLaunch)")
    }

    /// A real client with a request out and unanswered, its switch turned
    /// off by `stopSending` as the composition root does: the wipe begins
    /// only once the switch is off, and no request starts after. The
    /// request already sent completes.
    @Test func aWipeWaitsForTelemetryToStopAndNoSendStartsAfter() async throws {
        let transport = HeldTransport()
        let telemetry = TelemetryClient(
            config: try #require(EdgeConfig(baseURL: try #require(URL(string: "https://example.invalid")),
                                            anonKey: "test-anon-key")),
            installID: try #require(InstallID("abcdef12-3456-4789-8abc-def012345678")),
            appVersion: "1.0",
            transport: transport,
            reachability: FixedReachability(online: true),
            clock: FixedClock(HeldTransport.phoneNow),
            enabled: true)
        await telemetry.record(try #require(TelemetryEvent(.sessionStarted, at: HeldTransport.phoneNow)))
        let flush = Task { await telemetry.flush() }
        await transport.waitUntilStarted()

        let log = StepLog()
        let shell = AppShell(
            deps: try FeatureDependencies.fixture(),
            stopSending: {
                await telemetry.setEnabled(false)
                log.steps.append("stopped")
            },
            resumeSending: {},
            rebuildAfterWipe: { $0 },
            wipe: { store in
                log.steps.append("wipe")
                try store.deleteEverything()
            })
        #expect(await shell.hooks.deleteEverything() == .deleted)
        #expect(log.steps == ["stopped", "wipe"])
        transport.release()
        #expect(await flush.value == .disabled)
        #expect(transport.callCount == 1, "no request started after the wipe began")
    }
}

/// A `Transport` whose first request waits until `release()`. Every answer
/// is a 400 with a server `Date` an hour behind `phoneNow`, so a client
/// that kept going would resend at once with its times clamped to the
/// server's clock. `WSIEServicesTests` has its own, over a stub transport;
/// test targets cannot share sources.
final class HeldTransport: Transport {
    /// 2027-01-15 08:00 UTC, an hour past the answers' `Date`.
    static let phoneNow = Date(timeIntervalSince1970: 1_800_000_000)
    private static let serverDate = "Fri, 15 Jan 2027 07:00:00 GMT"

    private let started: AsyncStream<Void>
    private let startedSignal: AsyncStream<Void>.Continuation
    private let gate: AsyncStream<Void>
    private let gateSignal: AsyncStream<Void>.Continuation
    private let calls = Mutex(0)

    init() {
        let startedPair = AsyncStream<Void>.makeStream()
        started = startedPair.stream
        startedSignal = startedPair.continuation
        let gatePair = AsyncStream<Void>.makeStream()
        gate = gatePair.stream
        gateSignal = gatePair.continuation
    }

    /// Requests that reached `send`, the held one included.
    var callCount: Int { calls.withLock { $0 } }

    /// Returns once the first request has reached `send`.
    func waitUntilStarted() async {
        for await _ in started { return }
    }

    /// Lets the held request complete.
    func release() {
        gateSignal.finish()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let first = calls.withLock { count -> Bool in
            count += 1
            return count == 1
        }
        if first {
            startedSignal.yield()
            for await _ in gate {}
        }
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: ["Date": Self.serverDate])
        else { throw URLError(.badURL) }
        return (Data(#"{"error":"bad_request"}"#.utf8), response)
    }
}
#endif
