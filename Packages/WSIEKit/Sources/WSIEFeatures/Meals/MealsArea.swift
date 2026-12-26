import SwiftUI
import WSIEDesign

/// Meals' seam: the only Meals code the shell calls (docs/app-spec.md, 3.2).
enum MealsArea {
    static func sheet(deps: FeatureDependencies, router: AppRouter, events: StoreEvents) -> some View {
        MealsSheet(model: MealsModel(deps: deps, router: router, events: events), loads: true)
    }
}

/// The Meals sheet (DesignDoc.md, section 3, item 5): its top row, Saved
/// and History in a segmented control, then the rows. Each row's "More"
/// menu holds Remove and "Forget this dish"; Forget asks once first.
struct MealsSheet: View {
    @State var model: MealsModel
    /// False for a fixture that loaded the model and looked up its places
    /// already.
    let loads: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                MealsTopRow(title: MealsCopy.title, readyID: readyID, closeTitle: MealsCopy.close) { model.close() }
                WSIESegmentedControl(
                    selection: $model.segment,
                    options: [(value: MealsSegment.saved, label: MealsCopy.saved),
                              (value: MealsSegment.history, label: MealsCopy.history)],
                    identifier: MealsID.segment)
                if model.loaded, model.loadFailed {
                    MealsFailureLine(failure: .load, tryAgain: { model.load() })
                }
                if let failure = model.actFailure {
                    MealsFailureLine(failure: failure)
                }
                MealsContent(model: model)
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .behindPresentation(model.forgetting != nil)
        .sheet(item: $model.forgetting) { forgetting in
            MealsConfirmationView(model: model, forgetting: forgetting)
                .wsieSheetChrome()
        }
        .onChange(of: model.failureCount) {
            // Each failure plays the error haptic and is spoken, a repeat
            // included, since the line appears away from VoiceOver's focus.
            guard let failure = model.lastFailure else { return }
            haptics?.play(.errorShown)
            WSIEAnnounce.post(MealsCopy.words(for: failure))
        }
        .onChange(of: model.events.mealsChanged) {
            // Another area saved, removed or confirmed a meal.
            if loads { model.load() }
        }
        .task(id: scenePhase) {
            // On open, and each time the scene becomes active again: a
            // return to the foreground, and also the end of a pause such as
            // Control Center (inactive to active). That extra call costs a
            // store read; the lookup's cache answers the rows (app-spec 6.3).
            guard loads, scenePhase == .active else { return }
            await model.resume()
        }
    }

    /// The first element below the status bar names the segment shown, so
    /// the tour knows which list it reached.
    private var readyID: String {
        switch model.segment {
        case .saved: MealsID.saved
        case .history: MealsID.history
        }
    }
}

/// "Forget this dish", waiting for its answer, in a sheet over the rows so
/// the list keeps its place. It names the dish, since several rows can
/// share a screen.
struct MealsConfirmationView: View {
    let model: MealsModel
    let forgetting: MealsForgetting

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                MealsTopRow(title: MealsCopy.forgetTitle, readyID: MealsID.forget, closeTitle: MealsCopy.cancel) {
                    model.forgetting = nil
                }
                Text(forgetting.name)
                    .wsieText(WSIEType.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(MealsCopy.forgetConsequence)
                    .wsieText(WSIEType.body)
                    .fixedSize(horizontal: false, vertical: true)
                WSIEPrimaryButton(MealsCopy.forget) { model.forget(forgetting.dishId) }
                    .accessibilityLabel(MealsCopy.forgetLabel(forgetting.name))
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A sheet's top row: the title, carrying the ready id, and the way out. At
/// accessibility sizes the way out goes under the title.
struct MealsTopRow: View {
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

/// The line a failure leaves above the rows. A failed read after the
/// first one keeps the old rows and offers "Try again" here, so no state
/// is a dead end (DesignDoc.md, section 2); a failed act's own control is
/// still on its row, so its line has none.
struct MealsFailureLine: View {
    let failure: MealsFailure
    var tryAgain: (() -> Void)?

    var body: some View {
        WSIEAdaptiveStack(verticalAlignment: .firstTextBaseline) {
            Text(MealsCopy.words(for: failure))
                .wsieText(WSIEType.body, color: WSIEColor.caution)
                .fixedSize(horizontal: false, vertical: true)
            if let tryAgain {
                Spacer(minLength: 0)
                WSIETextButton(MealsCopy.tryAgain, action: tryAgain)
            }
        }
    }
}

/// PROBE, not for merge: a plain stack in place of `LazyVStack`, to see if
/// the lazy stack causes the Dynamic Type finding on the last row. Every
/// saved row asks for its place at once, against app-spec 6.3. Owner: branch C, who
/// reverts this commit once one screenshot run has shown the Meals states.
private typealias MealsUnlazyProbe = VStack

/// The list the segment names, its empty state, or the read error. Before
/// the first read nothing shows here, and no words stand in for rows.
struct MealsContent: View {
    let model: MealsModel

    var body: some View {
        if !model.loaded {
            if model.loadFailed {
                WSIEStateView(
                    title: MealsCopy.words(for: .load),
                    primary: WSIEStateAction(MealsCopy.tryAgain) { model.load() })
            }
        } else {
            switch model.segment {
            case .saved:
                if model.saved.isEmpty {
                    WSIEStateView(title: MealsCopy.noSaved)
                } else {
                    // Lazy, so a row asks for its place only once it is on
                    // screen (app-spec 6.3).
                    MealsUnlazyProbe(alignment: .leading, spacing: WSIESpace.s6) {
                        ForEach(model.saved) { meal in
                            MealsSavedRow(model: model, meal: meal)
                        }
                    }
                }
            case .history:
                if model.history.isEmpty {
                    WSIEStateView(title: MealsCopy.noHistory)
                } else {
                    MealsUnlazyProbe(alignment: .leading, spacing: WSIESpace.s6) {
                        ForEach(model.history) { entry in
                            MealsHistoryRow(model: model, entry: entry)
                        }
                    }
                }
            }
        }
    }
}
