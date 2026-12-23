#if DEBUG
import SwiftUI

/// The shell's own screen states: the launch failure screen (D7) and the
/// restart screen after a wipe whose rebuild threw (3.2). Every screen
/// state gets a tour entry (CLAUDE.md, Design).
enum ShellFixtures {
    struct RebuildFailed: Error {}

    static let all: [FeatureFixture] = [
        FeatureFixture("shell-launch-failure") {
            AnyView(LaunchFailureView(retry: {}))
        },
        // The real wipe on the fixture store, then a rebuild that throws.
        FeatureFixture("shell-restart-needed") {
            let shell = AppShell(
                deps: try FeatureDependencies.fixture(), stopSending: {}, resumeSending: {},
                setTelemetrySending: { _ in }, rebuildAfterWipe: { _ in throw RebuildFailed() })
            let outcome = await shell.hooks.deleteEverything()
            guard outcome == .deletedRestartNeeded, shell.restartNeeded else {
                throw FixtureMissedState(wanted: "deletedRestartNeeded", got: "\(outcome)")
            }
            return AnyView(RootScene(shell: shell))
        },
    ]
}
#endif
