#if DEBUG
import Foundation
import Synchronization
import Testing
import WSIEData
import WSIEDesign
import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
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

        struct WriteFailed: Error {}

        /// Turns a test gives a queued call to show that it does not run yet:
        /// each awaits a detached task, so main-actor jobs queued before it get
        /// a turn. A best-effort early catch, not the proof: too few turns
        /// cannot fail a correct shell, and each test's final check of the
        /// log's order is what proves the order: the held step's end is
        /// logged (a client's "sent" entry, or the wipe after a held stop), and
        /// so is each queued call's work (a client switch, or the setting
        /// writes), so a call that ran beside the held step lands before that
        /// end. Do not raise it to make the catch "sure". Owner: this suite;
        /// removed if the shell gains a way to show that a call is queued.
        static let settleTurns = 10

        /// A shell whose wipe steps and client switches write to `log`; `stop`
        /// runs inside the stop step, `client` inside the client switch,
        /// `write` is the setting's write and `marker` the data-sharing marker.
        private func makeShell(
            _ deps: FeatureDependencies,
            log: StepLog,
            stop: @escaping @MainActor () async -> Void = {},
            client: @escaping @MainActor (Bool) async -> Void = { _ in },
            rebuild: @escaping (FeatureDependencies) throws -> FeatureDependencies = { $0 },
            wipe: @escaping (DataStore) throws -> Void = { try $0.deleteEverything() },
            write: @escaping (DataStore, Bool) throws -> Void = { try $0.settings.setTelemetryEnabled($1) },
            marker: SharingOffMarker = SharingOffMarker()
        ) -> AppShell {
            AppShell(
                deps: deps,
                stopSending: {
                    log.steps.append("stop")
                    await stop()
                },
                resumeSending: { log.steps.append("resume") },
                setTelemetrySending: { on in
                    log.steps.append(on ? "sending on" : "sending off")
                    await client(on)
                },
                rebuildAfterWipe: { old in
                    log.steps.append("rebuild")
                    return try rebuild(old)
                },
                wipe: { store in
                    log.steps.append("wipe")
                    try wipe(store)
                },
                writeTelemetrySetting: write,
                sharingOff: marker)
        }

        /// The setting's write, logged to `log` (pass the shell's step log to
        /// get one order for both); the next `fails` writes throw.
        @MainActor
        final class SettingWrites {
            var fails = 0
            let log: StepLog

            init(log: StepLog = StepLog()) {
                self.log = log
            }

            func write(_ store: DataStore, _ on: Bool) throws {
                log.steps.append(on ? "write on" : "write off")
                if fails > 0 {
                    fails -= 1
                    throw WriteFailed()
                }
                try store.settings.setTelemetryEnabled(on)
            }
        }

        /// A client that could send (configured and online) over `transport`
        /// and the store's queue row, on or off as the stored setting says, as
        /// the root builds it (`AppEnvironment.installBound`, step 10).
        private func storedTelemetry(_ deps: FeatureDependencies, transport: HeldTransport) throws -> TelemetryClient {
            TelemetryClient(
                config: try #require(EdgeConfig(baseURL: try #require(URL(string: "https://example.invalid")),
                                                anonKey: "test-anon-key")),
                installID: try #require(InstallID(FixtureParts.installId)),
                appVersion: "1.0",
                transport: transport,
                reachability: FixedReachability(online: true),
                clock: FixedClock(HeldTransport.phoneNow),
                enabled: try deps.store.settings.telemetryEnabled(),
                store: DataTelemetryQueueStore(deps.store))
        }

        /// `storedTelemetry` with data sharing turned on first (a fresh store
        /// has it off) and one event queued.
        private func liveTelemetry(_ deps: FeatureDependencies, transport: HeldTransport) async throws -> TelemetryClient {
            try deps.store.settings.setTelemetryEnabled(true)
            let telemetry = try storedTelemetry(deps, transport: transport)
            telemetry.record(try #require(TelemetryEvent(.sessionStarted, at: HeldTransport.phoneNow)))
            #expect(await telemetry.queuedCount == 1)
            return telemetry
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
            #expect(try before.readEpoch() == deps.store.sessionSnapshot.epoch(), "a failed wipe ended the readers")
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
            let env = ShellHooks(
                deleteEverything: {
                    calls.steps.append("delete")
                    return await hooks.deleteEverything()
                },
                setTelemetryEnabled: hooks.setTelemetryEnabled,
                telemetryEnabled: hooks.telemetryEnabled)
            let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: env)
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
            defer { gate.open() }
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
            let mark = try deps.store.startSession(timeZone: .gmt, seed: 0).mark
            let entry = try deps.store.history.record(dishId: dish.id, sessionId: sessionId, mode: .guided)
            shell.router.openNearby(NearbyRoute(dish: dish, qualifiers: [], entry: entry, sessionId: sessionId, mode: .guided,
                                                historyMark: mark))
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
            let deps = try FeatureDependencies.fixture()
            let telemetry = try await liveTelemetry(deps, transport: transport)
            let flush = Task { await telemetry.flush() }
            await transport.waitUntilStarted()

            let log = StepLog()
            let shell = AppShell(
                deps: deps,
                stopSending: {
                    await telemetry.setEnabled(false)
                    log.steps.append("stopped")
                },
                resumeSending: {},
                setTelemetrySending: { _ in },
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

        /// A wipe that throws turns telemetry off and on again under the same
        /// id. The request out meanwhile gets a 400 that would resend its
        /// batch; the events from before the delete are gone, so nothing goes.
        @Test func aWipeThatThrowsLeavesTheFlushUnderWayNothingToResend() async throws {
            let transport = HeldTransport()
            let deps = try FeatureDependencies.fixture()
            let telemetry = try await liveTelemetry(deps, transport: transport)
            let flush = Task { await telemetry.flush() }
            await transport.waitUntilStarted()

            let shell = AppShell(
                deps: deps,
                stopSending: { await telemetry.setEnabled(false) },
                resumeSending: { await telemetry.setEnabled(true) },
                setTelemetrySending: { _ in },
                rebuildAfterWipe: { $0 },
                wipe: { _ in throw WipeFailed() })
            #expect(await shell.hooks.deleteEverything() == .nothingRemoved)
            #expect(await telemetry.isEnabled)
            transport.release()
            #expect(await flush.value == .nothingToSend)
            #expect(transport.callCount == 1, "events from before the delete went out again")
        }

        // The data-sharing switch (app-spec 2.1, "The data-sharing switch").

        /// Consent first (Guideline 5.1.1(ii)): with the settings of a fresh
        /// store, no event is kept and no request, which would carry the
        /// install id, goes out. Once the user turns the switch on, the same
        /// client sends, so the silence before was the switch's doing.
        @Test func withTheDefaultSettingsNothingIsKeptOrSent() async throws {
            let deps = try FeatureDependencies.fixture()
            let transport = HeldTransport()
            // Nothing waits: a client that wrongly sends fails on the count.
            transport.release()
            let telemetry = try storedTelemetry(deps, transport: transport)
            let event = try #require(TelemetryEvent(.sessionStarted, at: HeldTransport.phoneNow))
            telemetry.record(event)
            #expect(await telemetry.queuedCount == 0)
            #expect(try deps.store.settings.telemetryQueue() == nil)
            #expect(await telemetry.flush() == .disabled)
            #expect(transport.callCount == 0, "a request went out before the user turned data sharing on")

            let shell = makeShell(deps, log: StepLog(), client: { await telemetry.setEnabled($0) })
            try await shell.hooks.setTelemetryEnabled(true)
            #expect(await telemetry.queuedCount == 0, "an event from before the switch was kept")
            telemetry.record(event)
            await telemetry.flush()
            #expect(transport.callCount >= 1, "the client could not send, so the check above proves nothing")
        }

        /// Off: nothing queued is left, in memory or in the store's row, the
        /// next event is not kept, and a flush sends nothing. On again: nothing
        /// from before comes back; new events queue and go out.
        @Test func dataSharingOffEmptiesTheQueueAndOnSendsOnlyNewEvents() async throws {
            let deps = try FeatureDependencies.fixture()
            let transport = HeldTransport()
            let telemetry = try await liveTelemetry(deps, transport: transport)
            #expect(try deps.store.settings.telemetryQueue() != nil)
            let log = StepLog()
            let shell = makeShell(deps, log: log, client: { await telemetry.setEnabled($0) })
            let event = try #require(TelemetryEvent(.sessionStarted, at: HeldTransport.phoneNow))

            try await shell.hooks.setTelemetryEnabled(false)
            #expect(try !deps.store.settings.telemetryEnabled())
            #expect(await telemetry.queuedCount == 0)
            #expect(try deps.store.settings.telemetryQueue() == nil)
            telemetry.record(event)
            #expect(await telemetry.queuedCount == 0)
            #expect(await telemetry.flush() == .disabled)
            #expect(transport.callCount == 0)

            try await shell.hooks.setTelemetryEnabled(true)
            #expect(try deps.store.settings.telemetryEnabled())
            #expect(await telemetry.queuedCount == 0, "events from before the switch came back")
            telemetry.record(event)
            #expect(await telemetry.queuedCount == 1)
            let flush = Task { await telemetry.flush() }
            await transport.waitUntilStarted()
            transport.release()
            _ = await flush.value
            #expect(transport.callCount >= 1, "sending did not resume")
            #expect(log.steps == ["sending off", "sending on"])
        }

        /// Off while a flush has a request out: the switch does not wait for
        /// the request, the queue is empty at once, and the batch after the
        /// held one never goes out.
        @Test func dataSharingOffStopsAFlushUnderWay() async throws {
            let deps = try FeatureDependencies.fixture()
            let transport = HeldTransport()
            let telemetry = try await liveTelemetry(deps, transport: transport)
            let event = try #require(TelemetryEvent(.sessionStarted, at: HeldTransport.phoneNow))
            // One full batch more, so the flush has a second request to make.
            for _ in 0..<TelemetryClient.batchSize { telemetry.record(event) }
            let flush = Task { await telemetry.flush() }
            await transport.waitUntilStarted()

            let shell = makeShell(deps, log: StepLog(), client: { await telemetry.setEnabled($0) })
            try await shell.hooks.setTelemetryEnabled(false)
            #expect(await telemetry.queuedCount == 0)
            #expect(try deps.store.settings.telemetryQueue() == nil)
            transport.release()
            #expect(await flush.value == .disabled)
            #expect(transport.callCount == 1, "a request started after data sharing went off")
            #expect(try deps.store.settings.telemetryQueue() == nil, "the ended flush saved the queue again")
        }

        /// Off goes to the client before the write. A write that throws still
        /// holds the choice: the marker keeps "off", the call returns, and
        /// Settings shows sharing off (app-spec 2.1, "The data-sharing
        /// switch").
        @Test func aFailedWriteOfOffSetsTheMarkerAndReturns() async throws {
            let deps = try FeatureDependencies.fixture()
            try deps.store.settings.setTelemetryEnabled(true)
            let log = StepLog()
            let marker = SharingOffMarker()
            let shell = makeShell(deps, log: log, write: { _, _ in throw WriteFailed() }, marker: marker)
            try await shell.hooks.setTelemetryEnabled(false)
            #expect(log.steps == ["sending off"])
            #expect(marker.isSet)
            #expect(try deps.store.settings.telemetryEnabled(), "the test's write should not reach the store")
            #expect(!shell.hooks.telemetryEnabled(), "Settings shows the store's on, not the person's off")
        }

        /// On goes to the client only after the write, so a write that throws
        /// leaves sending off, and the marker as it was: a waiting "off" still
        /// holds.
        @Test(arguments: [false, true])
        func aFailedWriteOfOnLeavesTheClientAndTheMarker(_ markerSet: Bool) async throws {
            let deps = try FeatureDependencies.fixture()
            try deps.store.settings.setTelemetryEnabled(markerSet)
            let log = StepLog()
            let marker = SharingOffMarker()
            if markerSet { marker.set() }
            let shell = makeShell(deps, log: log, write: { _, _ in throw WriteFailed() }, marker: marker)
            await #expect(throws: WriteFailed.self) { try await shell.hooks.setTelemetryEnabled(true) }
            #expect(log.steps.isEmpty, "the client went on although the write threw")
            #expect(marker.isSet == markerSet)
            #expect(!shell.hooks.telemetryEnabled())
        }

        /// A write that goes through clears the marker: the store holds the
        /// choice again, whichever it is.
        @Test(arguments: [false, true])
        func aWriteThatGoesThroughClearsTheMarker(_ on: Bool) async throws {
            let deps = try FeatureDependencies.fixture()
            // The other value, so the stored one at the end was written.
            try deps.store.settings.setTelemetryEnabled(!on)
            let marker = SharingOffMarker()
            marker.set()
            let shell = makeShell(deps, log: StepLog(), marker: marker)
            try await shell.hooks.setTelemetryEnabled(on)
            #expect(!marker.isSet)
            #expect(try deps.store.settings.telemetryEnabled() == on)
            #expect(shell.hooks.telemetryEnabled() == on)
        }

        /// The retry writes "off" while the marker is set, keeps the marker
        /// while the write throws, and clears it once the store takes "off".
        /// It never turns the client (already off), and with no marker it
        /// writes nothing.
        @Test func theRetryClearsTheMarkerOnceTheStoreHoldsOff() async throws {
            let deps = try FeatureDependencies.fixture()
            // On, so the stored "off" at the end is the retry's.
            try deps.store.settings.setTelemetryEnabled(true)
            let log = StepLog()
            let writes = SettingWrites()
            // The switch's write, then the first retry's.
            writes.fails = 2
            let marker = SharingOffMarker()
            let shell = makeShell(deps, log: log, write: { try writes.write($0, $1) }, marker: marker)
            try await shell.hooks.setTelemetryEnabled(false)
            await shell.retrySharingOff()
            #expect(marker.isSet, "a retry that threw cleared the marker")
            #expect(try deps.store.settings.telemetryEnabled())

            await shell.retrySharingOff()
            #expect(!marker.isSet)
            #expect(try !deps.store.settings.telemetryEnabled())
            await shell.retrySharingOff()
            #expect(writes.log.steps == ["write off", "write off", "write off"])
            #expect(log.steps == ["sending off"])
            #expect(!shell.hooks.telemetryEnabled())
        }

        /// A retry runs in line behind the switches before it. One queued
        /// behind a switch to on finds the marker gone and writes nothing, so
        /// it never stores "off" under a client that sends. The delete holds
        /// the line open while the switch and the retry queue behind it.
        @Test func aRetryBehindASwitchToOnWritesNothing() async throws {
            let deps = try FeatureDependencies.fixture()
            let log = StepLog()
            let calls = StepLog()
            let gate = Gate()
            defer { gate.open() }
            let writes = SettingWrites(log: log)
            let marker = SharingOffMarker()
            marker.set()
            let shell = makeShell(
                deps, log: log, stop: { await gate.wait() }, write: { try writes.write($0, $1) }, marker: marker)
            let hooks = shell.hooks
            let delete = Task { await hooks.deleteEverything() }
            try await log.reached("stop")
            let change = Task {
                calls.steps.append("switch")
                try await hooks.setTelemetryEnabled(true)
            }
            try await calls.reached("switch")
            let retry = Task {
                calls.steps.append("retry")
                await shell.retrySharingOff()
            }
            try await calls.reached("retry")
            for _ in 0..<Self.settleTurns { await Task.detached {}.value }
            #expect(log.steps == ["stop"], "the switch or the retry ran beside the delete")
            gate.open()
            #expect(await delete.value == .deleted)
            try await change.value
            await retry.value
            #expect(!marker.isSet)
            #expect(try deps.store.settings.telemetryEnabled())
            // A retry that ran beside the delete or ahead of the switch found
            // the marker set and logs a "write off" before "write on".
            #expect(log.steps == ["stop", "wipe", "rebuild", "write on", "sending on"])
        }

        /// A retry queued behind a switch to off whose write throws reads the
        /// marker only when its turn comes, so it writes "off" again.
        @Test func aRetryBehindAFailingSwitchToOffWritesItAgain() async throws {
            let deps = try FeatureDependencies.fixture()
            // On, so the stored "off" at the end is the retry's.
            try deps.store.settings.setTelemetryEnabled(true)
            let log = StepLog()
            let calls = StepLog()
            let gate = Gate()
            defer { gate.open() }
            let writes = SettingWrites(log: log)
            writes.fails = 1
            let marker = SharingOffMarker()
            let shell = makeShell(
                deps, log: log, stop: { await gate.wait() }, write: { try writes.write($0, $1) }, marker: marker)
            let hooks = shell.hooks
            let delete = Task { await hooks.deleteEverything() }
            try await log.reached("stop")
            let change = Task {
                calls.steps.append("switch")
                try await hooks.setTelemetryEnabled(false)
            }
            try await calls.reached("switch")
            let retry = Task {
                calls.steps.append("retry")
                await shell.retrySharingOff()
            }
            try await calls.reached("retry")
            for _ in 0..<Self.settleTurns { await Task.detached {}.value }
            #expect(log.steps == ["stop"], "the switch or the retry ran beside the delete")
            gate.open()
            #expect(await delete.value == .deleted)
            try await change.value
            await retry.value
            #expect(!marker.isSet)
            #expect(try !deps.store.settings.telemetryEnabled())
            // A retry that ran ahead of the switch found no marker and wrote
            // nothing, so the second "write off" is missing.
            #expect(log.steps == ["stop", "wipe", "rebuild", "sending off", "write off", "write off"])
        }

        /// "Delete everything" leaves data sharing as it was: the effective
        /// value, so a set marker stays set and sharing stays off, whatever
        /// the wipe's outcome.
        @Test(arguments: DeleteEnd.allCases)
        func aWipeKeepsAWaitingOff(_ end: DeleteEnd) async throws {
            let deps = try FeatureDependencies.fixture()
            // On, so only the marker keeps sharing off.
            try deps.store.settings.setTelemetryEnabled(true)
            let marker = SharingOffMarker()
            marker.set()
            let shell = makeShell(
                deps, log: StepLog(),
                rebuild: { old in
                    if end == .restartNeeded { throw RebuildFailed() }
                    return old
                },
                wipe: { store in
                    if end == .nothingRemoved { throw WipeFailed() }
                    try store.deleteEverything()
                },
                marker: marker)
            _ = await shell.hooks.deleteEverything()
            #expect(marker.isSet)
            #expect(try deps.store.settings.telemetryEnabled(), "the wipe wrote the setting")
            #expect(!shell.hooks.telemetryEnabled())
        }

        enum DeleteEnd: CaseIterable, Sendable {
            case deleted, nothingRemoved, restartNeeded
        }

        /// A switch while a delete runs waits for it, then applies to the
        /// install that is current then. The wipe keeps the setting, so the
        /// choice holds whatever the outcome. With the restart screen up there
        /// is no live client: only the setting changes, and the old client is
        /// never turned.
        @Test(arguments: DeleteEnd.allCases, [false, true])
        func aSwitchDuringADeleteAppliesAfterIt(_ end: DeleteEnd, _ on: Bool) async throws {
            let deps = try FeatureDependencies.fixture()
            try deps.store.settings.setTelemetryEnabled(!on)
            let log = StepLog()
            let calls = StepLog()
            let gate = Gate()
            defer { gate.open() }
            let shell = makeShell(
                deps, log: log, stop: { await gate.wait() },
                rebuild: { old in
                    if end == .restartNeeded { throw RebuildFailed() }
                    return old
                },
                wipe: { store in
                    if end == .nothingRemoved { throw WipeFailed() }
                    try store.deleteEverything()
                })
            let hooks = shell.hooks
            let delete = Task { await hooks.deleteEverything() }
            try await log.reached("stop")
            let change = Task {
                calls.steps.append("switch")
                try await hooks.setTelemetryEnabled(on)
            }
            try await calls.reached("switch")
            for _ in 0..<Self.settleTurns { await Task.detached {}.value }
            #expect(log.steps == ["stop"], "the switch ran beside the delete")
            gate.open()
            _ = await delete.value
            try await change.value
            let client = on ? "sending on" : "sending off"
            let expected: [String] = switch end {
            case .deleted: ["stop", "wipe", "rebuild", client]
            case .nothingRemoved: ["stop", "wipe", "resume", client]
            case .restartNeeded: ["stop", "wipe", "rebuild"]
            }
            #expect(log.steps == expected)
            #expect(try deps.store.settings.telemetryEnabled() == on)
        }

        /// A delete that comes while a switch runs waits for it, so the stop
        /// step never runs beside a client being turned on.
        @Test func aDeleteDuringASwitchWaitsForIt() async throws {
            let deps = try FeatureDependencies.fixture()
            let log = StepLog()
            let calls = StepLog()
            let gate = Gate()
            defer { gate.open() }
            // The held switch logs its end, so a call that ran beside it logs
            // before that end and the final order check fails.
            let shell = makeShell(deps, log: log, client: { on in
                await gate.wait()
                log.steps.append(on ? "sent on" : "sent off")
            })
            let hooks = shell.hooks
            let change = Task { try await hooks.setTelemetryEnabled(true) }
            try await log.reached("sending on")
            let delete = Task {
                calls.steps.append("delete")
                return await hooks.deleteEverything()
            }
            try await calls.reached("delete")
            for _ in 0..<Self.settleTurns { await Task.detached {}.value }
            #expect(log.steps == ["sending on"], "the delete started beside the switch")
            gate.open()
            try await change.value
            #expect(await delete.value == .deleted)
            #expect(log.steps == ["sending on", "sent on", "stop", "wipe", "rebuild"])
        }

        /// Switches run one after another in the order they came, so the last
        /// choice is the one that stays.
        @Test func rapidSwitchesRunInOrderAndTheLastWins() async throws {
            let deps = try FeatureDependencies.fixture()
            // On, so the stored "off" at the end must have been written.
            try deps.store.settings.setTelemetryEnabled(true)
            let log = StepLog()
            let calls = StepLog()
            let gate = Gate()
            defer { gate.open() }
            // The held switch logs its end, so a call that ran beside it logs
            // before that end and the final order check fails.
            let shell = makeShell(deps, log: log, client: { on in
                await gate.wait()
                log.steps.append(on ? "sent on" : "sent off")
            })
            let hooks = shell.hooks
            let first = Task { try await hooks.setTelemetryEnabled(false) }
            try await log.reached("sending off")
            var later: [Task<Void, Error>] = []
            for on in [true, false] {
                later.append(Task {
                    calls.steps.append("switch \(on)")
                    try await hooks.setTelemetryEnabled(on)
                })
                try await calls.reached("switch \(on)")
            }
            for _ in 0..<Self.settleTurns { await Task.detached {}.value }
            #expect(log.steps == ["sending off"], "a later switch ran beside the first")
            gate.open()
            try await first.value
            for run in later { try await run.value }
            #expect(log.steps == ["sending off", "sent off", "sending on", "sent on", "sending off", "sent off"])
            #expect(try !deps.store.settings.telemetryEnabled())
        }

        /// The fixture shell's client switch keeps each call, and the setting
        /// follows the switch.
        @Test func theFixtureClientSwitchRecordsEachCall() async throws {
            let deps = try FeatureDependencies.fixture()
            let client = FixtureTelemetrySwitch()
            let shell = AppShell(fixture: deps, client: client)
            try await shell.hooks.setTelemetryEnabled(false)
            try await shell.hooks.setTelemetryEnabled(true)
            #expect(client.calls == [false, true])
            #expect(try deps.store.settings.telemetryEnabled())
        }

        /// The app's shell plays haptics; a fixture shell records them but
        /// stays silent, so tours and tests never buzz (3.2, "Haptics").
        @Test func onlyTheLiveShellPlaysHaptics() throws {
            let live = AppShell(
                deps: try FeatureDependencies.fixture(), stopSending: {}, resumeSending: {},
                setTelemetrySending: { _ in }, rebuildAfterWipe: { $0 }, sharingOff: SharingOffMarker())
            let fixture = AppShell(fixture: try FeatureDependencies.fixture())
            for shell in [live, fixture] { shell.haptics.play(.answerPicked) }
            #expect(live.haptics.tick == 1)
            #expect(fixture.haptics.tick == 0)
        }

        struct EpochReadFailed: Error {}

        /// A shell whose epoch reads go to `log`; the first one, at launch,
        /// throws.
        private func shellWhoseFirstEpochReadFails(
            _ deps: FeatureDependencies, log: StepLog,
            rebuild: @escaping (FeatureDependencies) throws -> FeatureDependencies = { $0 }
        ) -> AppShell {
            AppShell(
                deps: deps, stopSending: {}, resumeSending: {}, setTelemetrySending: { _ in },
                rebuildAfterWipe: rebuild, wipe: { try $0.deleteEverything() },
                readEpoch: { store in
                    log.steps.append("read")
                    if log.steps.count == 1 { throw EpochReadFailed() }
                    return try store.sessionSnapshot.epoch()
                })
        }

        /// One failed read costs nothing past itself: the next call reads
        /// again, and the good read is kept for every reader of the install,
        /// the Nearby cover's included (2.5, "Epoch").
        @Test func aFailedEpochReadIsTriedAgainAndThenKept() throws {
            let deps = try FeatureDependencies.fixture()
            let log = StepLog()
            let shell = shellWhoseFirstEpochReadFails(deps, log: log)
            #expect(log.steps == ["read"])
            #expect(try shell.decide.readEpoch() == deps.store.sessionSnapshot.epoch())
            #expect(log.steps == ["read", "read"])
            let dish = deps.catalogue.dishes[0]
            let sessionId = NearbySlotTests.sessionId
            let mark = try deps.store.startSession(timeZone: .gmt, seed: 0).mark
            let entry = try deps.store.history.record(dishId: dish.id, sessionId: sessionId, mode: .guided)
            let route = NearbyRoute(dish: dish, qualifiers: [], entry: entry, sessionId: sessionId, mode: .guided,
                                    historyMark: mark)
            shell.router.openNearby(route)
            shell.saveNearby(NearbySaved(typedOrigin: nil), for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() != nil)
            #expect(log.steps == ["read", "read"], "the kept epoch was read again")
        }

        enum AfterTheWipe: CaseIterable, Sendable { case rebuilt, restartNeeded }

        /// A model whose launch read failed and that reads again only after
        /// "Delete everything" gets `staleEpoch`, never the new install's
        /// epoch, whether the rebuild went through or threw. The model built
        /// after the wipe, at once or on "Try again", gets the new epoch
        /// (2.5, "Epoch").
        @Test(arguments: AfterTheWipe.allCases)
        func aReaderFromBeforeAWipeNeverYieldsTheNewEpoch(_ end: AfterTheWipe) async throws {
            let deps = try FeatureDependencies.fixture()
            let reads = StepLog()
            let rebuilds = StepLog()
            let shell = shellWhoseFirstEpochReadFails(deps, log: reads, rebuild: { old in
                rebuilds.steps.append("rebuild")
                if end == .restartNeeded, rebuilds.steps.count == 1 { throw RebuildFailed() }
                return old
            })
            let before = shell.decide
            #expect(reads.steps == ["read"], "the launch read did not run or did not fail")
            let old = try deps.store.sessionSnapshot.epoch()
            #expect(await shell.hooks.deleteEverything() == (end == .rebuilt ? .deleted : .deletedRestartNeeded))
            #expect(throws: SessionSnapshotRepository.SaveError.staleEpoch) { try before.readEpoch() }
            if end == .restartNeeded { shell.retryRebuild() }
            #expect(!shell.restartNeeded)
            let new = try shell.decide.readEpoch()
            #expect(new == (try deps.store.sessionSnapshot.epoch()))
            #expect(new != old)
            #expect(throws: SessionSnapshotRepository.SaveError.staleEpoch) { try before.readEpoch() }
        }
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
