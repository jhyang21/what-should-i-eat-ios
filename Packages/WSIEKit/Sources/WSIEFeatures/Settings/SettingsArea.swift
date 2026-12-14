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
                    } else {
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
        if let failure = model.failure {
            SettingsFailureLine(text: Self.words(for: failure))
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
            SettingsGroupHeading(
                title: "Usage data",
                detail: "Which dishes I show and which you pick, with no name, location or anything you type."
            )
            WSIEChip(WSIEChipItem(id: "usage", title: "Share usage data", isSelected: model.telemetryEnabled)) {
                model.setTelemetry(!model.telemetryEnabled)
            }
            WSIESecondaryButton("Delete everything") { model.confirming = .deleteEverything }
        }
        WSIETextButton("Acknowledgements") { model.sheet = .acknowledgements }
    }

    /// What Settings says after a failed action.
    static func words(for failure: SettingsFailure) -> String {
        switch failure {
        case .load: "I can't read your settings."
        case .resetTaste: "Reset failed. Your taste is as it was."
        case .dataSwitch: "I couldn't change that. Try again."
        case .deleteNothingRemoved: "Delete failed. Nothing was removed."
        }
    }
}

/// A failed action, in words with the caution icon, so color is never
/// alone.
struct SettingsFailureLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            Image(systemName: WSIEIcon.caution)
                .wsieText(WSIEType.callout, color: WSIEColor.caution)
                .accessibilityHidden(true)
            Text(text)
                .wsieText(WSIEType.callout, color: WSIEColor.caution)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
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
                            SettingsFailureLine(text: "I couldn't save. Your restrictions are as they were.")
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
                                title: "I can't read your restrictions.",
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
        .task {
            guard loads else { return }
            model.load()
        }
    }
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
                SettingsGroupHeading(title: "Anything else?", detail: "Type a food or an ingredient, such as peanuts.")
                RestrictionsField(text: $model.typed, prompt: "Something to avoid") { model.addTyped() }
                RestrictionsTypedCheck(model: model)
            }
            if !model.settings.custom.isEmpty {
                VStack(alignment: .leading, spacing: WSIESpace.s4) {
                    ForEach(Array(model.settings.custom.enumerated()), id: \.offset) { _, entry in
                        RestrictionsCustomRow(entry: entry, parts: model.parts(entry)) {
                            model.remove(custom: entry)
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
}

/// What the engine made of the text in the field, with Add when it can
/// use it. A rejected entry is refused here, with the reason.
struct RestrictionsTypedCheck: View {
    let model: RestrictionsModel

    var body: some View {
        switch model.typedEntry {
        case .empty:
            EmptyView()
        case .rejected:
            RestrictionsPartLine(icon: WSIEIcon.info, text: "That's too short for me to check. Type a longer word.",
                                 color: WSIEColor.textSecondary)
        case let .accepted(parts):
            RestrictionsPartList(parts: parts)
            WSIESecondaryButton("Add", size: .compact) { model.addTyped() }
        }
    }
}

/// One stored custom entry, what the engine made of it, and Remove.
struct RestrictionsCustomRow: View {
    let entry: String
    let parts: [EntryPart]
    let remove: () -> Void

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
            RestrictionsPartList(parts: parts)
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
                    RestrictionsPartLine(icon: WSIEIcon.check, text: "“\(part.text)”: I check for \(term).",
                                         color: WSIEColor.textSecondary)
                case let .notRecognised(notice):
                    RestrictionsPartLine(icon: WSIEIcon.caution, text: notice, color: WSIEColor.caution)
                case .rejected:
                    RestrictionsPartLine(icon: WSIEIcon.info, text: "“\(part.text)” is too short for me to check.",
                                         color: WSIEColor.textSecondary)
                }
            }
        }
    }
}

/// An icon and one line of words, so color is never alone.
struct RestrictionsPartLine: View {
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

/// The custom entry field: plain text on the sheet's own ground with a
/// `control` outline, so it draws no fill of its own. Return adds the
/// entry. Provisional home: it moves to WSIEDesign if the design module
/// takes a text field (question open with the lead).
struct RestrictionsField: View {
    @Binding var text: String
    let prompt: String
    let submit: () -> Void

    var body: some View {
        TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(WSIEColor.textSecondary))
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit(submit)
            .wsieText(WSIEType.body)
            .padding(.horizontal, WSIESpace.s4)
            .frame(minHeight: WSIESize.buttonHeight)
            .overlay {
                RoundedRectangle(cornerRadius: WSIERadius.button, style: .continuous)
                    .strokeBorder(WSIEColor.control, lineWidth: WSIESize.controlOutlineWidth)
            }
    }
}
