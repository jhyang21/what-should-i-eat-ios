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
    /// The way out in the top row of every Settings screen, whatever its
    /// word: Close, Cancel or Back.
    static let close = "settings.close"
    /// Opens the Restrictions sheet.
    static let editRestrictions = "settings.editRestrictions"
    /// Opens the acknowledgements sheet.
    static let openAcknowledgements = "settings.openAcknowledgements"
    /// Opens the Delete everything confirmation.
    static let openDelete = "settings.openDelete"
    /// Opens the Reset taste confirmation.
    static let openReset = "settings.openReset"
    /// Opens "What's shared".
    static let openShared = "settings.openShared"
}
