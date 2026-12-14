/// Identifiers of the shell's own screens, mirrored by `TourID.Shell` in
/// `UITests/Areas/ShellTour.swift`.
nonisolated enum ShellID {
    /// The launch failure screen's heading.
    static let launchFailure = "shell.launchFailure"
    /// The restart screen's heading, after a wipe whose rebuild threw.
    static let restartNeeded = "shell.restartNeeded"
    /// The screen for a fixture name no area lists. The tour never waits
    /// for it, so a typo fails on the state's own ready id.
    static let unknownFixture = "shell.unknownFixture"
}

/// Identifiers every feature screen shares with the screenshot tour.
/// `UITests/TourRegistry.swift` spells the same strings in `TourID`, and
/// `scripts/lint_design.py` checks they match.
nonisolated enum FeatureTourID {
    /// The last line of a screen. The tour scrolls to the bottom and checks
    /// this line is on screen and clear of the pinned bar (DesignDoc §10).
    static let end = "tour.end"
}
