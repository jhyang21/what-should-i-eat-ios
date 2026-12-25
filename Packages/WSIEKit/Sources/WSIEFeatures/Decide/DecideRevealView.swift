import DishCatalogue
import DishEngine
import os
import SwiftUI
import WSIEDesign

/// The reveal (DesignDoc.md, Answer card, reveal screen): the dish card,
/// its diet lines, the refine chips with Undo, the bookmark, "Or maybe",
/// and "I'm having this" pinned at the bottom.
///
/// The root gives each revision a new view, so a new dish plays its own
/// timeline. Once the timeline ends, the view tells the model the dish is
/// on screen; only then is an impression or `dish_shown` logged (2.4).
struct DecideRevealView: View {
    let model: DecideModel
    let revision: Int
    let reveal: RevealState
    /// A refine or a swap replays the layers without growing the placemat
    /// (DesignDoc.md, Refining).
    private let timeline: WSIERevealTimeline
    @State private var isRevealed: Bool
    /// Whether `start()` has run: once the screen is first uncovered.
    @State private var started = false
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    init(model: DecideModel, revision: Int, reveal: RevealState) {
        self.model = model
        self.revision = revision
        self.reveal = reveal
        timeline = WSIERevealTimeline(
            toppingCount: DecideRevealCopy.art(reveal.recommendation.primary.dish.id).toppings.count,
            growsPlacemat: !model.revealCanUndo)
        // A live act plays the reveal; a restored or rebuilt session shows
        // it still.
        _isRevealed = State(initialValue: !model.playsReveal)
    }

    private var pick: DishPick { reveal.recommendation.primary }
    private var vocabulary: Vocabulary { model.deps.catalogue.vocabulary }

    var body: some View {
        WSIEPinnedActionLayout {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                DecideTopBar(model: model, revision: revision, readyID: DecideID.reveal, startsOver: true)
                    .padding(.horizontal, WSIESize.screenMargin)
                VStack(spacing: WSIESpace.s3) {
                    WSIEDishCard(
                        art: DecideRevealCopy.art(pick.dish.id),
                        eyebrow: DecideRevealCopy.eyebrow(pick.dish, vocabulary),
                        name: pick.dish.name,
                        reason: pick.reason,
                        timeline: timeline,
                        isRevealed: isRevealed
                    )
                    .wsieRevealHaptics(timeline, isRevealed: isRevealed)
                    .wsieRevealSettled(timeline, isRevealed: isRevealed) { model.dishDidAppear(revision: revision) }
                    dietLines
                        .wsieRevealStep(.text(.diet), of: timeline, isRevealed: isRevealed)
                }
                .padding(.horizontal, WSIESize.screenMargin)
                controls
                    .wsieRevealStep(.controls, of: timeline, isRevealed: isRevealed)
                    .modifier(TakesActsOnceSettled(model: model))
                TourEndLine()
                    .padding(.horizontal, WSIESize.screenMargin)
            }
            .padding(.vertical, WSIESpace.s4)
        } action: {
            WSIEPrimaryButton("I'm having this") {
                let opened = model.havingThis(on: revision)
                haptics?.confirm(opened, .imHavingThis)
            }
            .accessibilityIdentifier(DecideID.havingThis)
            .wsieRevealStep(.controls, of: timeline, isRevealed: isRevealed)
            .modifier(TakesActsOnceSettled(model: model))
        }
        // A reveal under a sheet waits for it to go, so a rebuild's
        // replayed reveal is seen (2.5).
        .task { if !model.isCovered { start() } }
        .onChange(of: model.isCovered) { if !model.isCovered { start() } }
    }

    /// The "Ask without" lines, the pick's notices and the restrictions'
    /// disclosures, each framed by `WSIEDietNoticeRow` (app-spec 5).
    private var dietLines: some View {
        let asks = DecideDiet.askLines(
            pick.ask, dish: pick.dish,
            restrictions: model.session?.context.restrictions ?? RestrictionSettings(),
            engine: model.deps.engine, vocabulary: vocabulary)
        return VStack(alignment: .leading, spacing: WSIESpace.s2) {
            ForEach(asks, id: \.self) { WSIEDietNoticeRow(notice: $0) }
            ForEach(pick.notices, id: \.self) { WSIEDietNoticeRow(notice: $0) }
            ForEach(reveal.recommendation.disclosures, id: \.self) { WSIEDietNoticeRow(notice: $0) }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s6) {
            if let closest = reveal.closest {
                tiles([closest], closest: true)
                    .padding(.horizontal, WSIESize.screenMargin)
            }
            HStack(spacing: WSIESpace.s2) {
                Spacer(minLength: 0)
                WSIESaveToggle(WSIESaveAction(isSaved: model.isPrimarySaved, label: "Save") {
                    let toggled = model.toggleSave(on: revision)
                    haptics?.confirm(toggled, .save)
                })
            }
            .padding(.horizontal, WSIESize.screenMargin)
            WSIEChipRow(
                label: "Refine",
                items: DecideRevealCopy.refineChips(without: model.refusedRefinements),
                undoTitle: model.revealCanUndo ? "Undo" : nil,
                onUndo: model.revealCanUndo ? { undo() } : nil
            ) { item in
                guard let kind = Refinement.Kind(rawValue: item.id) else { return }
                let refined = model.refine(kind, on: revision)
                haptics?.confirm(refined, .refineChip)
            }
            if !reveal.alternatives.isEmpty {
                VStack(alignment: .leading, spacing: WSIESpace.s3) {
                    Text("Or maybe")
                        .wsieText(WSIEType.headline)
                        .accessibilityAddTraits(.isHeader)
                    tiles(reveal.alternatives)
                }
                .padding(.horizontal, WSIESize.screenMargin)
            }
        }
        // A refused chip fades out as the "Closest match" tile fades in.
        .wsieAnimation(.fade, value: model.refusedRefinements)
    }

    /// Tiles in a row, or a list at accessibility sizes. Each reports when
    /// it is seen (`DecideTileSight`), for its impression (2.4). `closest`
    /// tags the tile "Closest match": a refine found nothing better.
    private func tiles(_ picks: [DishPick], closest: Bool = false) -> some View {
        WSIEAdaptiveStack(verticalAlignment: .top) {
            ForEach(picks, id: \.dish.id) { tile in
                WSIEAlternativeTile(
                    closest ? DecideRevealCopy.closest(tile, vocabulary) : DecideRevealCopy.alternative(tile, vocabulary),
                    actionLabel: "Swap"
                ) {
                    model.choose(tile.dish.id, on: revision)
                }
                .modifier(TileSight(dishId: tile.dish.id, model: model, revision: revision))
            }
        }
    }

    /// The haptic confirms the undo, so it plays only once one happened.
    private func undo() {
        if model.undo(on: revision) { haptics?.play(.undo) }
    }

    /// Starts the reveal. A still one is on screen at once, so it tells
    /// the model now; a played one tells it once it has settled, by
    /// WSIEDesign's clock (the short crossfade under Reduce Motion).
    private func start() {
        guard !started else { return }
        started = true
        if isRevealed {
            model.dishDidAppear(revision: revision)
        } else {
            isRevealed = true
        }
    }
}

/// Every control that sends the reveal an act (the controls, "I'm having
/// this", Start over) takes no tap and stays out of VoiceOver until the
/// reveal has settled on screen, so no act logs a dish not yet seen (2.4).
/// It takes no tap under a sheet or cover either, so a second tap while
/// Nearby opens is silent; `behindPresentation` keeps it from VoiceOver
/// then. The model refuses such an act too, by the same `takesActs`. The
/// flag goes on a `.contain` container, as `behindPresentation` explains.
struct TakesActsOnceSettled: ViewModifier {
    let model: DecideModel

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(model.takesActs)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!model.isSettled)
    }
}

/// Tells the model when a tile is seen, and only when that changes. The
/// scroll view says whether enough of the tile is in its visible region;
/// the pinned bar's top, from `WSIEPinnedActionLayout`, says how much of
/// it the bar covers. Both read `.global` frames.
private struct TileSight: ViewModifier {
    let dishId: String
    let model: DecideModel
    let revision: Int
    @Environment(\.wsiePinnedBarTop) private var barTop: CGFloat?
    @State private var inScroll = false
    @State private var frame = CGRect.zero
    @State private var seen = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange { visible in
                inScroll = visible
                report()
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { newFrame in
                frame = newFrame
                report()
            }
            .onChange(of: barTop) { report() }
    }

    private func report() {
        let now = DecideTileSight.isSeen(inScroll: inScroll, frame: frame, barTop: barTop)
        guard now != seen else { return }
        seen = now
        #if DEBUG
        // Checks that the tile's frame and the bar's top share one space
        // (compile-risk 7, run time 1); deleted after the screenshot run
        // on this branch's ready PR shows they do.
        DecideTileSight.logger.debug(
            "tile \(dishId, privacy: .public) seen \(now) frame \(String(describing: frame), privacy: .public) bar top \(String(describing: barTop), privacy: .public)")
        #endif
        model.alternative(dishId, isVisible: now, on: revision)
    }
}

/// When a tile counts as seen, for its impression (2.4): at least half of
/// it in the scroll view's visible region (`onScrollVisibilityChange`'s
/// default threshold), and enough of it above the pinned bar
/// (`WSIEPinnedBar.isSeen`, the same share).
nonisolated enum DecideTileSight {
    #if DEBUG
    static let logger = Logger(subsystem: "com.immform.whatshouldieat", category: "decide")
    #endif

    static func isSeen(inScroll: Bool, frame: CGRect, barTop: CGFloat?) -> Bool {
        inScroll && WSIEPinnedBar.isSeen(frame, barTop: barTop)
    }
}

/// No dish fits (1.2, D10). Answers alone never empty the filter
/// (docs/engine-spec.md), so the way back is Undo when the session has an
/// act to take back, and the restrictions otherwise.
struct DecideNoDishesView: View {
    let model: DecideModel
    let revision: Int
    let none: NoDishes
    let canUndo: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        DecidePage(model: model, revision: revision, readyID: DecideID.noDishes, startsOver: true) {
            // One short line and a way forward (DesignDoc, Copy).
            Group {
                if canUndo {
                    WSIEStateView(
                        title: "Nothing fits.",
                        primary: WSIEStateAction("Undo") {
                            if model.undo(on: revision) { haptics?.play(.undo) }
                        },
                        secondary: WSIEStateAction("Edit restrictions") { editRestrictions() }
                    )
                } else {
                    WSIEStateView(
                        title: "Nothing fits your restrictions.",
                        primary: WSIEStateAction("Edit") { editRestrictions() }
                    )
                }
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: WSIESpace.s2) {
                ForEach(none.notices, id: \.self) { WSIEDietNoticeRow(notice: $0) }
                ForEach(none.disclosures, id: \.self) { WSIEDietNoticeRow(notice: $0) }
            }
        }
    }

    private func editRestrictions() {
        model.router.present(.restrictions(.noDishes))
    }
}

extension WSIEHaptics {
    /// Plays the feedback for `result`. A view runs the act first and
    /// passes its result: inside `haptics?.confirm(…)` the act itself would
    /// be skipped when no player is set.
    func confirm(_ result: DecideActResult, _ event: WSIEHapticEvent) {
        if let haptic = DecideRevealCopy.feedback(result, event) { play(haptic) }
    }
}

/// The reveal's words and art, from the catalogue. Pure, for tests.
enum DecideRevealCopy {
    /// "Not this", "Lighter", "Cheaper", "Less spicy", "More like this"
    /// (DesignDoc.md, Chip). Each id is its `Refinement.Kind`. `warmer`
    /// is left out on purpose: DesignDoc's chip list has no label for it,
    /// and a label made up here would be copy the design owner has not
    /// written. It joins once DesignDoc names it.
    static let refineChips: [WSIEChipItem] = [
        WSIEChipItem(id: Refinement.Kind.notThis.rawValue, title: "Not this"),
        WSIEChipItem(id: Refinement.Kind.lighter.rawValue, title: "Lighter"),
        WSIEChipItem(id: Refinement.Kind.cheaper.rawValue, title: "Cheaper"),
        WSIEChipItem(id: Refinement.Kind.lessSpicy.rawValue, title: "Less spicy"),
        WSIEChipItem(id: Refinement.Kind.moreLike.rawValue, title: "More like this"),
    ]

    /// The chips on screen: all but the refused ones.
    static func refineChips(without refused: Set<Refinement.Kind>) -> [WSIEChipItem] {
        refineChips.filter { chip in !refused.contains { $0.rawValue == chip.id } }
    }

    /// What VoiceOver hears once a played reveal has settled (DesignDoc.md,
    /// The reveal). One replayed for new restrictions says so first: sight
    /// has the motion, VoiceOver the words.
    static func announcement(_ reveal: RevealState) -> String {
        let pick = reveal.recommendation.primary
        let dish = "\(pick.dish.name). \(pick.reason)"
        if case .updatedForRestrictions = reveal.notice { return "Updated for your restrictions. \(dish)" }
        return dish
    }

    /// After a refine that found nothing better.
    static let nothingBetter = "Nothing fits that better."

    /// After a rebuild that could not read: D7's line, since no copy names
    /// this case and home shows no text.
    static let somethingWentWrong = "Something went wrong."

    /// The haptic for an act: its own when it took, the error one when it
    /// did not, none when it was refused (2.4).
    static func feedback(_ result: DecideActResult, _ event: WSIEHapticEvent) -> WSIEHapticEvent? {
        switch result {
        case .done: event
        case .failed: .errorShown
        case .refused: nil
        }
    }

    /// The drawn dish, or the empty plate for an id the art map lacks.
    static func art(_ dishId: String) -> WSIEDishArt {
        WSIEDishArtMap.art(forDish: dishId) ?? .emptyPlate
    }

    /// `CUISINE · FORMAT` (the eyebrow style sets the case).
    static func eyebrow(_ dish: Dish, _ vocabulary: Vocabulary) -> String {
        [cuisine(dish, vocabulary), words(dish.format)].compactMap { $0 }.joined(separator: " · ")
    }

    /// A tile: the cuisine under the name, or "Wildcard" on the wildcard.
    static func alternative(_ pick: DishPick, _ vocabulary: Vocabulary) -> WSIEAlternative {
        WSIEAlternative(
            id: pick.dish.id, art: art(pick.dish.id), name: pick.dish.name,
            detail: pick.isWildcard ? "Wildcard" : cuisine(pick.dish, vocabulary) ?? words(pick.dish.format),
            isWildcard: pick.isWildcard)
    }

    /// The closest dish after a refine that found nothing better: a tile
    /// tagged "Closest match" in place of its cuisine.
    static func closest(_ pick: DishPick, _ vocabulary: Vocabulary) -> WSIEAlternative {
        WSIEAlternative(id: pick.dish.id, art: art(pick.dish.id), name: pick.dish.name, detail: closestTag)
    }

    static let closestTag = "Closest match"

    /// The label of the dish's first cuisine in `enums.json`.
    static func cuisine(_ dish: Dish, _ vocabulary: Vocabulary) -> String? {
        guard let id = dish.cuisines.first else { return nil }
        return vocabulary.cuisines.first { $0.id == id }?.label ?? words(id)
    }

    /// A catalogue id in words: "noodle_soup" gives "Noodle soup".
    static func words(_ id: String) -> String {
        let spaced = id.replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }
}
