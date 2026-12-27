/// Meals' accessibility identifiers. `UITests/Areas/MealsTour.swift`
/// mirrors them as `TourID.Meals`; `scripts/lint_design.py` checks the
/// pairs match.
nonisolated enum MealsID {
    static let saved = "meals.saved"
    static let history = "meals.history"
    static let forget = "meals.forget"
    /// The Saved / History control; its segments are `meals.segment.1`
    /// and `meals.segment.2`.
    static let segment = "meals.segment"
    /// The way out of the Meals sheet, or of the sheet over it.
    static let close = "meals.close"
}
