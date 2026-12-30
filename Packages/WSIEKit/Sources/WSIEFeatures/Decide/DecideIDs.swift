/// Decide's accessibility identifiers. `UITests/Areas/DecideTour.swift`
/// mirrors them as `TourID.Decide`; `scripts/lint_design.py` checks the
/// pairs match.
nonisolated enum DecideID {
    static let home = "decide.home"
    static let firstLaunch = "decide.firstLaunch"
    static let question = "decide.question"
    static let reveal = "reveal.dish"
    static let noDishes = "decide.noDishes"
    /// The plate button on home. The question screen has a "Just tell me"
    /// too, so UI tests find this one by its id, not by its words.
    static let justTellMe = "decide.justTellMe"
    /// "I'm having this" on the reveal, the one way into Nearby.
    static let havingThis = "reveal.havingThis"
    /// Opens the Meals sheet.
    static let meals = "decide.meals"
    /// Opens the Settings sheet.
    static let settings = "decide.settings"
}
