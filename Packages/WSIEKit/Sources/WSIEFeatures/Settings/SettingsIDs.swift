/// Settings' accessibility identifiers. `UITests/Areas/SettingsTour.swift`
/// mirrors them as `TourID.Settings`; `scripts/lint_design.py` checks the
/// pairs match.
nonisolated enum SettingsID {
    static let home = "settings.home"
    static let confirm = "settings.confirm"
    static let restrictions = "settings.restrictions"
    static let customEntry = "settings.customEntry"
    static let acknowledgements = "settings.acknowledgements"
    static let shared = "settings.shared"
}
