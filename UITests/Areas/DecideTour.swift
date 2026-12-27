import TourAudit

extension TourID {
    /// Mirrors `DecideID` in WSIEFeatures/Decide/DecideIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch A.
    enum Decide {
        static let home = "decide.home"
        static let firstLaunch = "decide.firstLaunch"
        static let question = "decide.question"
        static let reveal = "reveal.dish"
        static let noDishes = "decide.noDishes"
        static let justTellMe = "decide.justTellMe"
        static let havingThis = AuditPolicy.primaryID("reveal.havingThis")
        static let meals = "decide.meals"
        static let settings = "decide.settings"
    }
}
