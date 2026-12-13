#if DEBUG
import SwiftUI

/// The shell's own screen states: the launch failure screen (D7). Not in
/// 4.2's table, which lists the areas' states; every screen state gets a
/// tour entry (CLAUDE.md, Design).
enum ShellFixtures {
    static let all: [FeatureFixture] = [
        FeatureFixture("shell-launch-failure") {
            AnyView(LaunchFailureView(retry: {}))
        },
    ]
}
#endif
