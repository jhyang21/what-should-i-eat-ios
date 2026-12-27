import SwiftUI
import WSIEDesign

/// Decide's seam: the only Decide code the shell calls (docs/app-spec.md,
/// 3.2).
enum DecideArea {
    /// The live Decide model: the saved session when D5's window still
    /// holds it (2.5), else home. `readEpoch` is the shell's epoch reader
    /// for this model (2.5, "Epoch").
    static func makeModel(
        deps: FeatureDependencies, router: AppRouter, events: StoreEvents, readEpoch: @escaping SnapshotEpochReader
    ) -> DecideModel {
        let model = DecideModel(
            deps: deps, router: router, events: events, readEpoch: readEpoch, state: DecideModel.homeState(deps))
        model.restore()
        return model
    }

    /// Keyed by the model: the shell swaps in a new one after Delete
    /// everything, and a root that kept its identity would read the old
    /// model's counters against the new one's and play feedback for a
    /// change nobody made. A new model is a new view, whatever it counts.
    static func root(model: DecideModel) -> some View {
        DecideRootView(model: model)
            .id(ObjectIdentifier(model))
    }
}

/// Decide's one screen at a time: home, a question, the reveal or No dish
/// fits (1.2). It reruns the session when the restrictions change (D4),
/// with the error haptic when that failed and the session ended (2.5; the
/// model posts the announcement), rereads the bookmark when Meals changes,
/// and tells the model when the sheet or cover over it has gone (2.4).
/// Each screen gets the revision it is drawn for as a value and passes it
/// back with every act; one read at the tap would be the new screen's.
struct DecideRootView: View {
    let model: DecideModel
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        screen
            .onChange(of: model.events.restrictionsChanged) { model.rebuild() }
            .onChange(of: model.failedRebuilds) { haptics?.play(.errorShown) }
            .onChange(of: model.events.mealsChanged) { model.refreshSaved() }
            .onChange(of: model.isCovered) { model.coverDidClose() }
    }

    @ViewBuilder private var screen: some View {
        switch model.state {
        case let .home(firstLaunch):
            DecideHomeView(model: model, revision: model.revision, firstLaunch: firstLaunch)
        case let .asking(question):
            DecideQuestionView(model: model, revision: model.revision, asked: question)
                .id(model.revision)
        case let .revealed(reveal):
            DecideRevealView(model: model, revision: model.revision, reveal: reveal)
                .id(model.revision)
        case let .noDishes(none, canUndo):
            DecideNoDishesView(model: model, revision: model.revision, none: none, canUndo: canUndo)
        }
    }
}

/// The row at the top of every Decide screen and the first element under
/// the status bar, so it carries the screen's ready id (app-spec 4.2).
/// Home has Meals and Settings in its corners (DesignDoc.md, section 3);
/// a session adds "Start over" at the leading edge.
struct DecideTopBar: View {
    let model: DecideModel
    let revision: Int
    let readyID: String
    let startsOver: Bool

    var body: some View {
        HStack(spacing: WSIESpace.s2) {
            if startsOver {
                WSIETextButton("Start over") { model.startOver(on: revision) }
                    .modifier(TakesActsOnceSettled(model: model))
            } else {
                WSIETextButton("Meals") { model.router.present(.meals) }
                    .accessibilityIdentifier(DecideID.meals)
            }
            Spacer(minLength: 0)
            if startsOver {
                WSIETextButton("Meals") { model.router.present(.meals) }
                    .accessibilityIdentifier(DecideID.meals)
            }
            WSIETextButton("Settings") { model.router.present(.settings) }
                .accessibilityIdentifier(DecideID.settings)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(readyID)
    }
}

/// A Decide page: the top bar, then the content, then the tour's end line,
/// inside the margins.
struct DecidePage<Content: View>: View {
    let model: DecideModel
    let revision: Int
    let readyID: String
    let startsOver: Bool
    let content: Content

    init(
        model: DecideModel, revision: Int, readyID: String, startsOver: Bool, @ViewBuilder content: () -> Content
    ) {
        self.model = model
        self.revision = revision
        self.readyID = readyID
        self.startsOver = startsOver
        self.content = content()
    }

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                DecideTopBar(model: model, revision: revision, readyID: readyID, startsOver: startsOver)
                content
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
