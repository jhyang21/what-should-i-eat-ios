import DishCatalogue
import DishEngine
import SwiftUI
import WSIEDesign

/// Settings' seam: the only Settings code the shell calls
/// (docs/app-spec.md, 3.2). The signatures are the contract.
enum SettingsArea {
    static func sheet(deps: FeatureDependencies, router: AppRouter, events: StoreEvents, env: ShellHooks) -> some View {
        SettingsSheetView(model: SettingsModel(deps: deps, router: router, events: events, env: env), loads: true)
    }

    static func restrictions(entry: RestrictionsEntry, deps: FeatureDependencies, router: AppRouter,
                             events: StoreEvents) -> some View {
        RestrictionsSheet(model: RestrictionsModel(entry: entry, deps: deps, router: router, events: events), loads: true)
    }
}

// MARK: - Settings

/// The Settings sheet (DesignDoc.md, section 3, item 6): restrictions,
/// Reset taste, the data switch, Delete everything under it, and
/// acknowledgements. Reset taste and Delete everything each go through a
/// confirmation screen in the same sheet.
struct SettingsSheetView: View {
    @State var model: SettingsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                if let confirming = model.confirming {
                    SettingsConfirmationView(model: model, confirming: confirming)
                } else {
                    SettingsTopRow(title: "Settings", readyID: SettingsID.home, closeTitle: "Close") { model.close() }
                    if model.loaded {
                        SettingsHomeContent(model: model)
                    } else if model.loadFailed {
                        WSIEStateView(
                            title: "I can't read your settings.",
                            message: "Nothing changed. Try again.",
                            primary: WSIEStateAction("Try again") { model.load() }
                        )
                    }
                }
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .behindPresentation(model.sheet != nil)
        .sheet(item: $model.sheet) { _ in
            AcknowledgementsView(model: model)
                .wsieSheetChrome()
        }
        .onChange(of: model.failureCount) {
            // Each failure line is also spoken, a repeat included, since it
            // appears away from VoiceOver's focus. `WSIEAnnounce` comes from
            // the design PR (#40).
            if let failure = model.failure { WSIEAnnounce.post(SettingsHomeContent.words(for: failure)) }
        }
        .task {
            guard loads else { return }
            model.load()
        }
    }
}

/// A sheet's top row: the screen's title, carrying its ready id as the
/// first element below the status bar, and the way out. At accessibility
/// sizes the way out goes under the title.
struct SettingsTopRow: View {
    let title: String
    let readyID: String
    let closeTitle: String
    let close: () -> Void

    var body: some View {
        WSIEAdaptiveStack(verticalAlignment: .firstTextBaseline) {
            Text(title)
                .wsieText(WSIEType.title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(readyID)
            Spacer(minLength: 0)
            WSIETextButton(closeTitle, action: close)
        }
    }
}

/// A heading and one line under it, for each Settings group.
struct SettingsGroupHeading: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s1) {
            Text(title)
                .wsieText(WSIEType.headline)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings once the store has been read.
struct SettingsHomeContent: View {
    let model: SettingsModel

    var body: some View {
        if let failure = model.failure, !failure.isDataSwitch {
            SettingsIconLine(icon: WSIEIcon.caution, text: Self.words(for: failure), color: WSIEColor.caution)
        }
        VStack(alignment: .leading, spacing: WSIESpace.s3) {
            SettingsGroupHeading(
                title: "Restrictions",
                detail: model.restrictionSummary ?? "None set. I show every dish."
            )
            WSIESecondaryButton("Edit restrictions") { model.openRestrictions() }
        }
        VStack(alignment: .leading, spacing: WSIESpace.s3) {
            SettingsGroupHeading(
                title: "Taste",
                detail: "I learn from the dishes you pick and pass on. Reset to start fresh."
            )
            WSIESecondaryButton("Reset taste") { model.confirming = .resetTaste }
        }
        VStack(alignment: .leading, spacing: WSIESpace.s3) {
            SettingsGroupHeading(title: "Usage data", detail: Self.usageData)
            WSIEChip(WSIEChipItem(id: "usage", title: "Share usage data", isSelected: model.telemetryEnabled)) {
                Task { await model.setTelemetry(!model.telemetryEnabled) }
            }
            if let failure = model.failure, failure.isDataSwitch {
                SettingsIconLine(icon: WSIEIcon.caution, text: Self.words(for: failure), color: WSIEColor.caution)
            }
            WSIESecondaryButton("Delete everything") { model.confirming = .deleteEverything }
        }
        WSIETextButton("Acknowledgements") { model.sheet = .acknowledgements }
    }

    /// What sharing sends, by kind, and what it never sends. It must name
    /// every `TelemetryEventType` and every field `TelemetryEvent` and the
    /// batch carry (docs/app-spec.md, 5); `UsageDataCopyTests` ties it to
    /// the event types.
    static let usageData: String =
        "When this is on, I send: when you start picking, whether you answer questions or get a dish "
            + "right away, how many questions you answer, which dishes I show, which you pick, turn down "
            + "or ask to change, whether you finish the questions or leave them, whether places came from "
            + "Yelp or Apple Maps and how wide the search went, whether you open a place or get directions, "
            + "when you save or confirm a meal, how long steps take, the app version and a random id "
            + "made for this install. "
            + "I never send your name, your location, anything you type or the names of places."

    /// What Settings says after a failed action.
    static func words(for failure: SettingsFailure) -> String {
        switch failure {
        case .load: "I can't read your settings."
        case .resetTaste: "Reset failed. Your taste is as it was."
        case .dataSwitchOffNotSaved: "Sharing is off now, but I couldn't save that choice. Try again."
        case .dataSwitchOn: "I couldn't turn sharing on. Nothing changed. Try again."
        case .deleteNothingRemoved: "Delete failed. Nothing was removed."
        }
    }
}

/// Reset taste or Delete everything, waiting for Confirm.
struct SettingsConfirmationView: View {
    let model: SettingsModel
    let confirming: SettingsConfirmation

    var body: some View {
        SettingsTopRow(title: title, readyID: SettingsID.confirm, closeTitle: "Cancel") { model.confirming = nil }
        Text(message)
            .wsieText(WSIEType.body)
            .fixedSize(horizontal: false, vertical: true)
        WSIEPrimaryButton(action) {
            Task { await model.confirmTapped() }
        }
    }

    private var title: String {
        switch confirming {
        case .resetTaste: "Reset taste?"
        case .deleteEverything: "Delete everything?"
        }
    }

    private var message: String {
        switch confirming {
        case .resetTaste:
            "I'll forget the dishes you picked and passed on, and learn again from scratch. "
                + "Your restrictions, saved meals and history stay."
        case .deleteEverything:
            "This deletes your restrictions, saved meals, history and taste from this phone. "
                + "It can't be undone."
        }
    }

    private var action: String {
        switch confirming {
        case .resetTaste: "Reset taste"
        case .deleteEverything: "Delete everything"
        }
    }
}

/// The acknowledgements sheet: the font's licence and Yelp's terms.
struct AcknowledgementsView: View {
    let model: SettingsModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                SettingsTopRow(title: "Acknowledgements", readyID: SettingsID.acknowledgements, closeTitle: "Close") {
                    model.sheet = nil
                }
                SettingsGroupHeading(
                    title: "Bricolage Grotesque",
                    detail: "Copyright 2022 The Bricolage Grotesque Project Authors. "
                        + "Licensed under the SIL Open Font License, Version 1.1."
                )
                // PR #40 (design-gaps) adds `WSIEYelpArt.acknowledgement`;
                // this branch merges main after it lands.
                SettingsGroupHeading(title: "Yelp", detail: WSIEYelpArt.acknowledgement)
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Restrictions

/// The Restrictions sheet (docs/app-spec.md, 1.2): preset chips, custom
/// entries checked as typed (engine-spec, "Custom free-text entries",
/// step 7), and Save pinned at the bottom. Save appears only once the
/// store has been read.
struct RestrictionsSheet: View {
    @State var model: RestrictionsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        Group {
            if model.loaded {
                WSIEPinnedActionLayout {
                    RestrictionsContent(model: model)
                        .padding(.horizontal, WSIESize.screenMargin)
                        .padding(.vertical, WSIESpace.s4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } action: {
                    VStack(alignment: .leading, spacing: WSIESpace.s2) {
                        if model.saveFailed {
                            SettingsIconLine(icon: WSIEIcon.caution, text: Self.saveFailedLine,
                                             color: WSIEColor.caution)
                        }
                        WSIEPrimaryButton("Save") { model.save() }
                    }
                }
            } else {
                WSIEScrollPage {
                    VStack(alignment: .leading, spacing: WSIESpace.s6) {
                        SettingsTopRow(title: "Restrictions", readyID: SettingsID.restrictions, closeTitle: "Cancel") {
                            model.cancel()
                        }
                        if model.loadFailed {
                            WSIEStateView(
                                title: Self.loadFailedLine,
                                message: "Nothing changed. Try again.",
                                primary: WSIEStateAction("Try again") { model.load() }
                            )
                        }
                        TourEndLine()
                    }
                    .padding(.horizontal, WSIESize.screenMargin)
                    .padding(.vertical, WSIESpace.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onChange(of: model.failureCount) {
            WSIEAnnounce.post(model.loadFailed ? Self.loadFailedLine : Self.saveFailedLine)
        }
        .task {
            guard loads else { return }
            model.load()
        }
    }

    static let saveFailedLine = "I couldn't save. Your restrictions are as they were."
    static let loadFailedLine = "I can't read your restrictions."
}

/// The Restrictions screen's content above the pinned Save.
struct RestrictionsContent: View {
    @Bindable var model: RestrictionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s6) {
            SettingsTopRow(title: title, readyID: SettingsID.restrictions, closeTitle: "Cancel") { model.cancel() }
            Text(WSIEDietCopy.sentence(subject: "I leave out dishes with these"))
                .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            WSIEFlowLayout() {
                ForEach(model.presets, id: \.id) { preset in
                    WSIEChip(WSIEChipItem(id: preset.id, title: preset.label, isSelected: model.isOn(preset))) {
                        model.toggle(preset)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Restrictions")
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                // `WSIETextField` comes from the design PR (#40).
                WSIETextField(
                    "Anything else to avoid?",
                    text: $model.typed,
                    prompt: "A food or an ingredient, such as peanuts",
                    id: SettingsID.customEntry,
                    message: model.typedEntry == .rejected
                        ? .problem("That's too short for me to check. Type a longer word.") : nil,
                    onSubmit: { model.addTyped() }
                )
                RestrictionsTypedCheck(model: model)
            }
            if !model.settings.custom.isEmpty || !model.retiredPresets.isEmpty {
                VStack(alignment: .leading, spacing: WSIESpace.s4) {
                    ForEach(model.retiredPresets, id: \.self) { id in
                        RestrictionsStoredRow(entry: id, remove: { model.remove(retired: id) }) {
                            SettingsIconLine(icon: WSIEIcon.caution, text: Self.retiredLine, color: WSIEColor.caution)
                        }
                    }
                    ForEach(Array(model.settings.custom.enumerated()), id: \.offset) { _, entry in
                        RestrictionsStoredRow(entry: entry, remove: { model.remove(custom: entry) }) {
                            RestrictionsPartList(parts: model.parts(entry))
                        }
                    }
                }
            }
            TourEndLine()
        }
    }

    private var title: String {
        model.entry == .firstLaunch ? "Anything to avoid?" : "Restrictions"
    }

    /// Under a stored preset the catalogue no longer offers. True to the
    /// engine, which shows no dish while one is on.
    static let retiredLine =
        "I no longer offer this one, so I can't check dishes for it and show none while it's on. "
            + "Remove it to see dishes again."
}

/// What the engine made of the text in the field, with Add when it can
/// use it. A rejected entry gets no Add; the field's message says why.
struct RestrictionsTypedCheck: View {
    let model: RestrictionsModel

    var body: some View {
        switch model.typedEntry {
        case .empty, .rejected:
            EmptyView()
        case let .accepted(parts):
            RestrictionsPartList(parts: parts)
            WSIESecondaryButton("Add", size: .compact) { model.addTyped() }
        }
    }
}

/// One stored restriction, the lines under it, and Remove: a custom entry
/// with what the engine made of it, or a preset the catalogue no longer
/// offers.
struct RestrictionsStoredRow<Lines: View>: View {
    let entry: String
    let remove: () -> Void
    @ViewBuilder let lines: Lines

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            WSIEAdaptiveStack(verticalAlignment: .firstTextBaseline) {
                Text(entry)
                    .wsieText(WSIEType.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                WSIETextButton("Remove", action: remove)
                    .accessibilityLabel("Remove \(entry)")
            }
            lines
        }
    }
}

/// One line per result of an entry (engine-spec, "Custom free-text
/// entries", step 7): recognised with its term, not recognised with the
/// engine's notice, rejected with the reason.
struct RestrictionsPartList: View {
    let parts: [EntryPart]

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s1) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part.check {
                case let .recognised(term):
                    SettingsIconLine(icon: WSIEIcon.check, text: "“\(part.text)”: I check for \(term).",
                                     color: WSIEColor.textSecondary)
                case let .notRecognised(notice):
                    SettingsIconLine(icon: WSIEIcon.caution, text: notice, color: WSIEColor.caution)
                case .rejected:
                    SettingsIconLine(icon: WSIEIcon.info, text: "“\(part.text)” is too short for me to check.",
                                     color: WSIEColor.textSecondary)
                }
            }
        }
    }
}

/// An icon and one line of words, so color is never alone: a part of
/// an entry, or a failed action with the caution icon.
struct SettingsIconLine: View {
    let icon: String
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            Image(systemName: icon)
                .wsieText(WSIEType.callout, color: color)
                .accessibilityHidden(true)
            Text(text)
                .wsieText(WSIEType.callout, color: color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
