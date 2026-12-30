extension TourID {
    /// Mirrors `SettingsID` in WSIEFeatures/Settings/SettingsIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch D.
    enum Settings {
        static let home = "settings.home"
        static let confirm = "settings.confirm"
        static let restrictions = "settings.restrictions"
        static let customEntry = "settings.customEntry"
        static let acknowledgements = "settings.acknowledgements"
        static let shared = "settings.shared"
        static let close = "settings.close"
        static let editRestrictions = "settings.editRestrictions"
        static let openAcknowledgements = "settings.openAcknowledgements"
        static let openDelete = "settings.openDelete"
        static let openReset = "settings.openReset"
        static let openShared = "settings.openShared"
    }
}
