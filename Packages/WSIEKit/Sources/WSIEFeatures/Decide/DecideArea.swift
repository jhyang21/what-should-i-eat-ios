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

    static func root(model: DecideModel) -> some View {
        DecideRootView(model: model)
    }
}

/// Decide's one screen at a time: home, a question, the reveal or No dish
/// fits (1.2). It reruns the session when the restrictions change (D4),
/// with the error haptic and an announcement when that failed and the
/// session ended (2.5),
/// rereads the bookmark when Meals changes, and tells the model when the
/// sheet or cover over it has gone (2.4).
struct DecideRootView: View {
    let model: DecideModel
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        screen
            .onChange(of: model.events.restrictionsChanged) { model.rebuild() }
            .onChange(of: model.failedRebuilds) {
                haptics?.play(.errorShown)
                // D7's line: no copy names this case, and home shows no text.
                AccessibilityNotification.Announcement("Something went wrong.").post()
            }
            .onChange(of: model.events.mealsChanged) { model.refreshSaved() }
            .onChange(of: model.isCovered) { model.coverDidClose() }
    }

    @ViewBuilder private var screen: some View {
        switch model.state {
        case let .home(firstLaunch):
            DecideHomeView(model: model, firstLaunch: firstLaunch)
        case let .asking(question):
            DecideQuestionView(model: model, asked: question)
                .id(model.revision)
        case let .revealed(reveal):
            DecideRevealView(model: model, reveal: reveal)
                .id(model.revision)
        case let .noDishes(none, canUndo):
            DecideNoDishesView(model: model, none: none, canUndo: canUndo)
        }
    }
}

/// The row at the top of every Decide screen and the first element under
/// the status bar, so it carries the screen's ready id (app-spec 4.2).
/// Home has Meals and Settings in its corners (DesignDoc.md, section 3);
/// a session adds "Start over" at the leading edge.
struct DecideTopBar: View {
    let model: DecideModel
    let readyID: String
    let startsOver: Bool

    var body: some View {
        HStack(spacing: WSIESpace.s2) {
            if startsOver {
                WSIETextButton("Start over") { model.startOver() }
            } else {
                WSIETextButton("Meals") { model.router.present(.meals) }
            }
            Spacer(minLength: 0)
            if startsOver {
                WSIETextButton("Meals") { model.router.present(.meals) }
            }
            WSIETextButton("Settings") { model.router.present(.settings) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(readyID)
    }
}

/// A Decide page: the top bar, then the content, then the tour's end line,
/// inside the margins.
struct DecidePage<Content: View>: View {
    let model: DecideModel
    let readyID: String
    let startsOver: Bool
    let content: Content

    init(model: DecideModel, readyID: String, startsOver: Bool, @ViewBuilder content: () -> Content) {
        self.model = model
        self.readyID = readyID
        self.startsOver = startsOver
        self.content = content()
    }

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                DecideTopBar(model: model, readyID: readyID, startsOver: startsOver)
                content
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
