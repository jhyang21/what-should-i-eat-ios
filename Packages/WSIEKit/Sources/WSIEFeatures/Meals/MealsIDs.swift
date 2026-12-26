/// Meals' accessibility identifiers. `UITests/Areas/MealsTour.swift`
/// mirrors them as `TourID.Meals`; `scripts/lint_design.py` checks the
/// pairs match.
nonisolated enum MealsID {
    static let saved = "meals.saved"
    static let history = "meals.history"
    /// The way out of the Meals sheet.
    static let close = "meals.close"
}
