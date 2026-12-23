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
    let reveal: RevealState
    /// The model's revision this view shows.
    private let revision: Int
    /// A refine or a swap replays the layers without growing the placemat
    /// (DesignDoc.md, Refining).
    private let timeline: WSIERevealTimeline
    /// A live act plays the reveal; a restored or rebuilt session shows
    /// it still.
    private let plays: Bool
    @State private var isRevealed: Bool
    /// Whether `start()` has run: once the screen is first uncovered.
    @State private var started = false
    /// Refine chips that found nothing better for this dish. Hidden, as an
    /// action that cannot run is hidden (DesignDoc.md, Primary button,
    /// Disabled); a new dish is a new view, so they return with it.
    @State private var refused: Set<String> = []
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    init(model: DecideModel, reveal: RevealState) {
        self.model = model
        self.reveal = reveal
        revision = model.revision
        timeline = WSIERevealTimeline(
            toppingCount: DecideRevealCopy.art(reveal.recommendation.primary.dish.id).toppings.count,
            growsPlacemat: !model.revealCanUndo)
        plays = model.playsReveal
        _isRevealed = State(initialValue: !plays)
    }

    private var pick: DishPick { reveal.recommendation.primary }
    private var vocabulary: Vocabulary { model.deps.catalogue.vocabulary }

    var body: some View {
        WSIEPinnedActionLayout {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                DecideTopBar(model: model, readyID: DecideID.reveal, startsOver: true)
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
                    .wsieRevealSettled(timeline, isRevealed: isRevealed) { revealDidSettle() }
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
                haptics?.play(DecideRevealCopy.feedback(model.havingThis(), .imHavingThis))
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
            if case let .noStrictImprovement(closest?) = reveal.notice {
                tiles([closest], closest: true)
                    .padding(.horizontal, WSIESize.screenMargin)
            }
            HStack(spacing: WSIESpace.s2) {
                Spacer(minLength: 0)
                WSIESaveToggle(WSIESaveAction(isSaved: model.isPrimarySaved, label: "Save") {
                    haptics?.play(DecideRevealCopy.feedback(model.toggleSave(), .save))
                })
            }
            .padding(.horizontal, WSIESize.screenMargin)
            WSIEChipRow(
                label: "Refine",
                items: DecideRevealCopy.refineChips.filter { !refused.contains($0.id) },
                undoTitle: model.revealCanUndo ? "Undo" : nil,
                onUndo: model.revealCanUndo ? { undo() } : nil
            ) { item in
                guard let kind = Refinement.Kind(rawValue: item.id) else { return }
                refine(kind, chip: item.id)
            }
            if !reveal.recommendation.alternatives.isEmpty {
                VStack(alignment: .leading, spacing: WSIESpace.s3) {
                    Text("Or maybe")
                        .wsieText(WSIEType.headline)
                        .accessibilityAddTraits(.isHeader)
                    tiles(reveal.recommendation.alternatives)
                }
                .padding(.horizontal, WSIESize.screenMargin)
            }
        }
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
                    model.choose(tile.dish.id)
                }
                .modifier(TileSight(dishId: tile.dish.id, model: model))
            }
        }
    }

    /// A refine chip. One that finds nothing better leaves with the
    /// warning haptic, and VoiceOver hears why; the dish stays. One that
    /// did not run (the reveal had already gone) plays the warning only.
    private func refine(_ kind: Refinement.Kind, chip: String) {
        let refined = model.refine(kind)
        haptics?.play(DecideRevealCopy.feedback(refined, .refineChip))
        guard !refined, model.revision == revision, case let .revealed(now) = model.state,
              case .noStrictImprovement = now.notice else { return }
        withWSIEAnimation(.fade) { _ = refused.insert(chip) }
        AccessibilityNotification.Announcement("Nothing fits that better.").post()
    }

    /// The haptic confirms the undo, so it plays only once one happened.
    private func undo() {
        if model.undo() { haptics?.play(.undo) }
    }

    /// Starts the reveal. A still one is on screen at once, so it tells
    /// the model now; a played one tells it from `revealDidSettle()`.
    private func start() {
        guard !started else { return }
        started = true
        if isRevealed {
            model.dishDidAppear(revision: revision)
        } else {
            isRevealed = true
        }
    }

    /// The played reveal has finished on screen, by WSIEDesign's clock
    /// (the short crossfade under Reduce Motion): read the dish out once
    /// and tell the model (DesignDoc.md, The reveal). A still reveal has
    /// already told it. A reveal replayed for new restrictions says so
    /// first: sight has the motion, VoiceOver the words.
    private func revealDidSettle() {
        guard plays else { return }
        let dish = "\(pick.dish.name). \(pick.reason)"
        if case .updatedForRestrictions = reveal.notice {
            AccessibilityNotification.Announcement("Updated for your restrictions. \(dish)").post()
        } else {
            AccessibilityNotification.Announcement(dish).post()
        }
        model.dishDidAppear(revision: revision)
    }
}

/// The reveal's controls and "I'm having this" take no tap and stay out of
/// VoiceOver until the reveal has settled on screen, so no act logs a dish
/// not yet seen (2.4). The model refuses such an act too.
private struct TakesActsOnceSettled: ViewModifier {
    let model: DecideModel

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(model.isRevealSettled)
            .accessibilityHidden(!model.isRevealSettled)
    }
}

/// Tells the model when a tile is seen, and only when that changes. The
/// scroll view says whether enough of the tile is in its visible region;
/// the pinned bar's top, from `WSIEPinnedActionLayout`, says how much of
/// it the bar covers. Both read `.global` frames.
private struct TileSight: ViewModifier {
    let dishId: String
    let model: DecideModel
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
        model.alternative(dishId, isVisible: now)
    }
}

/// When an "Or maybe" tile counts as seen, for its impression (2.4): at
/// least half of it in the scroll view's visible region
/// (`onScrollVisibilityChange`'s default threshold), and at least half of
/// it above the pinned bar. Only the part above the bar counts
/// (`WSIEPinnedBar.uncovered`), never the full frame.
nonisolated enum DecideTileSight {
    #if DEBUG
    static let logger = Logger(subsystem: "com.immform.whatshouldieat", category: "decide")
    #endif

    static func isSeen(inScroll: Bool, frame: CGRect, barTop: CGFloat?) -> Bool {
        guard inScroll, frame.height > 0 else { return false }
        // Pending: the half belongs with the measure, as
        // `WSIEPinnedBar.isSeen(_:barTop:)` in WSIEDesign (asked of the
        // design owner). Until it lands this states it here; the call
        // replaces these two lines at the merge of main that brings it.
        let above = WSIEPinnedBar.uncovered(frame, barTop: barTop).height
        return above >= frame.height - above
    }
}

/// No dish fits (1.2, D10). Answers alone never empty the filter
/// (docs/engine-spec.md), so the way back is Undo when the session has an
/// act to take back, and the restrictions otherwise.
struct DecideNoDishesView: View {
    let model: DecideModel
    let none: NoDishes
    let canUndo: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        DecidePage(model: model, readyID: DecideID.noDishes, startsOver: true) {
            // One short line and a way forward (DesignDoc, Copy). Pending:
            // `WSIEStateView(title:message:...)` with a nil message (asked of
            // the design owner); the empty messages go at the merge of main
            // that brings it.
            Group {
                if canUndo {
                    WSIEStateView(
                        title: "Nothing fits.",
                        message: "",
                        primary: WSIEStateAction("Undo") {
                            if model.undo() { haptics?.play(.undo) }
                        },
                        secondary: WSIEStateAction("Edit restrictions") { editRestrictions() }
                    )
                } else {
                    WSIEStateView(
                        title: "Nothing fits your restrictions.",
                        message: "",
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

    /// The refinements the chips offer, in order.
    static var refineKinds: [Refinement.Kind] {
        refineChips.compactMap { Refinement.Kind(rawValue: $0.id) }
    }

    /// The haptic for an act whose write may fail: its own when it took,
    /// the error one when it did not (2.4). The view keys on the act's
    /// result.
    static func feedback(_ succeeded: Bool, _ event: WSIEHapticEvent) -> WSIEHapticEvent {
        succeeded ? event : .errorShown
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
