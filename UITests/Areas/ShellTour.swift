extension TourID {
    /// Mirrors `ShellID` in WSIEFeatures/Shell/LaunchFailureView.swift;
    /// `scripts/lint_design.py` checks the pairs match. Feature pages end
    /// on `TourID.end`, which `FeatureTourID.end` mirrors.
    enum Shell {
        static let launchFailure = "shell.launchFailure"
        static let unknownFixture = "shell.unknownFixture"
    }
}
