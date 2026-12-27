extension TourID {
    /// Mirrors `NearbyID` in WSIEFeatures/Nearby/NearbyIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch B.
    enum Nearby {
        static let asking = "nearby.asking"
        static let searching = "nearby.searching"
        static let results = "nearby.results"
        static let empty = "nearby.empty"
        static let offline = "nearby.offline"
        static let locationNeeded = "nearby.locationNeeded"
        static let providerDown = "nearby.providerDown"
        static let typePlace = "nearby.typePlace"
        static let changePlace = "nearby.changePlace"
        static let close = "nearby.close"
    }
}
