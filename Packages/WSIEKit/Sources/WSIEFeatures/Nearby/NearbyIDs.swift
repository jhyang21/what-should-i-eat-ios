/// Nearby's accessibility identifiers. `UITests/Areas/NearbyTour.swift`
/// mirrors them as `TourID.Nearby`; `scripts/lint_design.py` checks the
/// pairs match.
nonisolated enum NearbyID {
    static let asking = "nearby.asking"
    static let searching = "nearby.searching"
    static let results = "nearby.results"
    static let empty = "nearby.empty"
    static let offline = "nearby.offline"
    static let locationNeeded = "nearby.locationNeeded"
    static let providerDown = "nearby.providerDown"
    static let typePlace = "nearby.typePlace"
    static let typePlaceField = "nearby.typePlaceField"
    static let removeRefinement = "nearby.removeRefinement"
    /// Opens the type-a-place sheet.
    static let changePlace = "nearby.changePlace"
    /// The way out of the cover, or of the sheet over it.
    static let close = "nearby.close"
}
