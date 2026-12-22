extension TourID {
    /// Mirrors `MealsID` in WSIEFeatures/Meals/MealsIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch C.
    enum Meals {
        static let saved = "meals.saved"
        static let history = "meals.history"
        static let segment = "meals.segment"
    }
}
