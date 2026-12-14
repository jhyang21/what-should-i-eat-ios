#if DEBUG
import Testing
@testable import WSIEFeatures

/// The shell's own rules (docs/app-spec.md 2.1 and 3.2): Decide opens on
/// the first-launch card while the data layer's intro flag is unset (D11),
/// and "Delete everything" ends in one of three outcomes, each with its own
/// words: deleted; nothing removed (the wipe threw); deleted, restart
/// needed (the rebuild threw).
@MainActor
struct AppShellTests {
    struct WipeFailed: Error {}
    typealias RebuildFailed = ShellFixtures.RebuildFailed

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

    @Test func aWipeRebuildsAndBringsTheCardBack() throws {
        let deps = try FeatureDependencies.fixture()
        let rebuilt = try FeatureDependencies.fixture(FixtureParts())
        let shell = AppShell(deps: deps, rebuildAfterWipe: { old in
            old.replacingInstallBound(
                places: rebuilt.places, placeLookup: rebuilt.placeLookup, telemetry: rebuilt.telemetry)
        })
        let before = shell.decide
        #expect(before.stateName == "home")
        shell.router.present(.settings)
        #expect(shell.hooks.deleteEverything() == .deleted)
        #expect(!shell.restartNeeded)
        #expect(shell.router.sheet == nil)
        #expect(shell.decide !== before)
        #expect(shell.decide.stateName == "home(firstLaunch)")
        #expect(shell.deps.telemetry as AnyObject === rebuilt.telemetry as AnyObject)
        #expect(shell.events.mealsChanged == 1)
    }

    /// The wipe runs in one transaction, so a throw removed nothing:
    /// Settings says so, and nothing else changes.
    @Test func aWipeThatThrowsRemovesNothingAndSaysSo() throws {
        let deps = try FeatureDependencies.fixture()
        var rebuilds = 0
        let shell = AppShell(
            deps: deps,
            rebuildAfterWipe: { rebuilds += 1; return $0 },
            wipe: { _ in throw WipeFailed() })
        let before = shell.decide
        let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: shell.hooks)
        settings.confirming = .deleteEverything
        try settings.confirm()
        #expect(settings.stateName == "delete failed, nothing was removed")
        #expect(rebuilds == 0)
        #expect(!shell.restartNeeded)
        #expect(shell.decide === before)
        #expect(shell.events.mealsChanged == 0)
        #expect(try deps.store.settings.introDone())
    }

    /// The wipe went through, so the old models hold data that is gone:
    /// every sheet closes and the restart screen alone shows, until a
    /// rebuild succeeds.
    @Test func aRebuildThatThrowsShowsOnlyTheRestartScreen() throws {
        let deps = try FeatureDependencies.fixture()
        var failing = true
        let shell = AppShell(deps: deps, rebuildAfterWipe: { old in
            if failing { throw RebuildFailed() }
            return old
        })
        shell.router.present(.settings)
        let settings = SettingsModel(deps: deps, router: shell.router, events: shell.events, env: shell.hooks)
        settings.confirming = .deleteEverything
        try settings.confirm()
        #expect(!settings.deleteFailed)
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
}
#endif
