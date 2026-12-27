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

/// The Settings sheet (DesignDoc.md, section 3, item 6): what the person
/// eats, their data, then the links. Reset taste and Delete everything
/// each go through a confirmation in the same sheet; "What's shared" shows
/// in the same sheet too.
///
/// The home page stays laid out under a confirmation or "What's shared",
/// out of VoiceOver's reach: it keeps its scroll position, and a failure's
/// line is there to scroll to.
struct SettingsSheetView: View {
    @State var model: SettingsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        ScrollViewReader { page in
            ZStack {
                WSIEScrollPage {
                    SettingsHome(model: model)
                        .settingsPagePadding()
                }
                .behindPresentation(model.homeIsCovered)
                if let confirming = model.confirming {
                    SettingsConfirmationView(model: model, confirming: confirming)
                } else if model.showingShared {
                    SettingsSharedList(model: model)
                }
            }
            .onChange(of: model.failureCount) {
                guard let failure = model.failure else { return }
                WSIEAnnounce.post(failure.spoken)
                page.scrollTo(failure)
            }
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

private extension View {
    /// The margins every Settings page shares.
    func settingsPagePadding() -> some View {
        padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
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
                .accessibilityIdentifier(SettingsID.close)
        }
    }
}

/// The home page: the top row, then the settings once the store has been
/// read, or the read error.
struct SettingsHome: View {
    let model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s6) {
            SettingsTopRow(title: "Settings", readyID: SettingsID.home, closeTitle: "Close") { model.close() }
            if model.loaded {
                SettingsHomeContent(model: model)
            } else if model.loadFailed {
                WSIEStateView(
                    title: SettingsFailure.load.words,
                    primary: WSIEStateAction("Try again") { model.load() }
                )
            }
            TourEndLine()
        }
    }
}

/// Settings once the store has been read: one control per thing the
/// person can change, no captions (DesignDoc.md, Copy). Three groups:
/// food, data, links.
struct SettingsHomeContent: View {
    let model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s10) {
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                SettingsRestrictionsCard(summary: model.restrictionSummary ?? "None") { model.openRestrictions() }
                WSIETextButton("Reset taste") { model.confirming = .resetTaste }
                    .accessibilityHint("Forgets picks and passes.")
                    .accessibilityIdentifier(SettingsID.openReset)
                SettingsFailureLine(model: model, failure: .resetTaste)
            }
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                WSIEAdaptiveStack(verticalAlignment: .top) {
                    VStack(alignment: .leading, spacing: WSIESpace.s2) {
                        WSIEChip(WSIEChipItem(id: "usage", title: "Share usage data", isSelected: model.switchShowsOn)) {
                            Task { await model.setTelemetry(!model.switchShowsOn) }
                        }
                        .wsieAnimation(.tap, value: model.switchShowsOn)
                        SettingsFailureLine(model: model, failure: .dataSwitchOn)
                    }
                    Spacer(minLength: 0)
                    WSIETextButton("What's shared") { model.showingShared = true }
                        .accessibilityIdentifier(SettingsID.openShared)
                }
                WSIETextButton("Delete everything") { model.confirming = .deleteEverything }
                SettingsFailureLine(model: model, failure: .deleteNothingRemoved)
            }
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                if let page = model.links.privacyPolicy { WSIETextLink("Privacy policy", destination: page) }
                if let page = model.links.support { WSIETextLink("Support", destination: page) }
                WSIETextButton("Acknowledgements") { model.sheet = .acknowledgements }
                    .accessibilityIdentifier(SettingsID.openAcknowledgements)
            }
        }
    }
}

/// The restrictions as one tappable card: the word and the value.
struct SettingsRestrictionsCard: View {
    let summary: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: WSIESpace.s1) {
                Text("Restrictions")
                    .wsieText(WSIEType.headline)
                Text(summary)
                    .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(WSIEPressStyle(.card(radius: WSIERadius.card, isSelected: false)))
        .accessibilityLabel("Restrictions")
        .accessibilityValue(summary)
        .accessibilityHint("Edits restrictions.")
        .accessibilityIdentifier(SettingsID.editRestrictions)
    }
}

/// The caution line of `failure` while it is the model's, placed under the
/// control that failed. Its id is the failure, for the scroll to it.
struct SettingsFailureLine: View {
    let model: SettingsModel
    let failure: SettingsFailure

    var body: some View {
        if model.failure == failure {
            SettingsIconLine(icon: WSIEIcon.caution, text: failure.words, color: WSIEColor.caution)
                .id(failure)
        }
    }
}

extension SettingsFailure {
    /// What Settings shows after a failed action: five words or fewer.
    var words: String {
        switch self {
        case .load: "Can't load settings."
        case .resetTaste: "Reset failed."
        case .dataSwitchOn: "Couldn't save."
        case .deleteNothingRemoved: "Delete failed."
        }
    }

    /// What VoiceOver hears for a failure: the line, plus the switch's
    /// state, which sight gets from the switch.
    var spoken: String {
        switch self {
        case .dataSwitchOn: "\(words) Sharing is off."
        case .load, .resetTaste, .deleteNothingRemoved: words
        }
    }
}

/// "What's shared", in the Settings sheet; `UsageDataCopy` holds its words.
struct SettingsSharedList: View {
    let model: SettingsModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                SettingsTopRow(title: "What's shared", readyID: SettingsID.shared, closeTitle: "Back") {
                    model.showingShared = false
                }
                VStack(alignment: .leading, spacing: WSIESpace.s2) {
                    ForEach(UsageDataCopy.items(asksYelp: model.deps.asksYelp), id: \.self) { item in
                        Text(item)
                            .wsieText(WSIEType.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(UsageDataCopy.never)
                    .wsieText(WSIEType.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let always = UsageDataCopy.always(asksYelp: model.deps.asksYelp) {
                    Text(always)
                        .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TourEndLine()
            }
            .settingsPagePadding()
        }
    }
}

/// Reset taste or Delete everything, waiting for its button.
struct SettingsConfirmationView: View {
    let model: SettingsModel
    let confirming: SettingsConfirmation

    var body: some View {
        WSIEPinnedActionLayout {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                SettingsTopRow(title: title, readyID: SettingsID.confirm, closeTitle: "Cancel") {
                    model.confirming = nil
                }
                Text(consequence)
                    .wsieText(WSIEType.body)
                    .fixedSize(horizontal: false, vertical: true)
                TourEndLine()
            }
            .settingsPagePadding()
        } action: {
            WSIEPrimaryButton(action) {
                Task { await model.confirmTapped() }
            }
        }
    }

    private var title: String {
        switch confirming {
        case .resetTaste: "Reset taste?"
        case .deleteEverything: "Delete everything?"
        }
    }

    /// What is lost, in one line.
    private var consequence: String {
        switch confirming {
        case .resetTaste: "Picks and passes are forgotten."
        case .deleteEverything: "Restrictions, meals, history and taste. Can't be undone."
        }
    }

    private var action: String {
        switch confirming {
        case .resetTaste: "Reset taste"
        case .deleteEverything: "Delete everything"
        }
    }
}

/// The acknowledgements sheet: every notice in `Acknowledgements.shown`.
struct AcknowledgementsView: View {
    let model: SettingsModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                SettingsTopRow(title: "Acknowledgements", readyID: SettingsID.acknowledgements, closeTitle: "Close") {
                    model.sheet = nil
                }
                ForEach(Acknowledgements.shown(asksYelp: model.deps.asksYelp), id: \.title) { item in
                    VStack(alignment: .leading, spacing: WSIESpace.s1) {
                        Text(item.title)
                            .wsieText(WSIEType.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(item.notice)
                            .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                TourEndLine()
            }
            .settingsPagePadding()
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
                        .settingsPagePadding()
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
                                primary: WSIEStateAction("Try again") { model.load() }
                            )
                        }
                        TourEndLine()
                    }
                    .settingsPagePadding()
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

    static let saveFailedLine = "Couldn't save."
    static let loadFailedLine = "Can't load restrictions."
}

/// The Restrictions screen's content above the pinned Save: the presets
/// with the diet line, once on this screen (DesignDoc.md, Copy), then the
/// person's own entries, each stored one on its card.
struct RestrictionsContent: View {
    @Bindable var model: RestrictionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s6) {
            SettingsTopRow(title: title, readyID: SettingsID.restrictions, closeTitle: "Cancel") { model.cancel() }
            VStack(alignment: .leading, spacing: WSIESpace.s10) {
                VStack(alignment: .leading, spacing: WSIESpace.s3) {
                    WSIEFlowLayout() {
                        ForEach(model.presets, id: \.id) { preset in
                            WSIEChip(WSIEChipItem(id: preset.id, title: preset.label, isSelected: model.isOn(preset))) {
                                model.toggle(preset)
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Restrictions")
                    Text(WSIEDietCopy.standalone)
                        .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: WSIESpace.s3) {
                    WSIETextField(
                        "Add your own",
                        text: $model.typed,
                        prompt: "peanuts",
                        id: SettingsID.customEntry,
                        message: model.typedEntry == .rejected ? .problem("Too short.") : nil,
                        onSubmit: { model.addTyped() }
                    )
                    RestrictionsTypedCheck(model: model)
                    ForEach(model.retiredPresets, id: \.self) { id in
                        RestrictionsStoredCard(entry: id, remove: { model.remove(retired: id) }) {
                            SettingsIconLine(icon: WSIEIcon.caution, text: Self.retiredLine, color: WSIEColor.caution)
                                .accessibilityHint("No dish shows while it's on.")
                        }
                    }
                    ForEach(Array(model.settings.custom.enumerated()), id: \.offset) { _, entry in
                        RestrictionsStoredCard(entry: entry, remove: { model.remove(custom: entry) }) {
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

    /// Under a stored preset the catalogue no longer offers. The engine
    /// shows no dish while one is on; Remove is on the same card.
    static let retiredLine = "No longer offered."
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

/// One stored restriction on a card, with its lines and Remove: a custom
/// entry with what the engine made of it, or a preset the catalogue no
/// longer offers.
struct RestrictionsStoredCard<Lines: View>: View {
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
        .padding(WSIESpace.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: WSIERadius.card, style: .continuous)
                .fill(WSIEColor.surface)
                .wsieShadow(WSIEShadow.card)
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
                    SettingsIconLine(icon: WSIEIcon.check, text: "\(part.text): checks \(term)",
                                     color: WSIEColor.textSecondary)
                case let .notRecognised(notice):
                    SettingsIconLine(icon: WSIEIcon.caution, text: notice, color: WSIEColor.caution)
                case .rejected:
                    SettingsIconLine(icon: WSIEIcon.info, text: "\(part.text): too short",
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
