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
        }
        .task { start() }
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
            if let notice = reveal.notice {
                noticeView(notice)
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
                items: DecideRevealCopy.refineChips,
                undoTitle: model.revealCanUndo ? "Undo" : nil,
                onUndo: model.revealCanUndo ? { undo() } : nil
            ) { item in
                guard let kind = Refinement.Kind(rawValue: item.id) else { return }
                haptics?.play(.refineChip)
                model.refine(kind)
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

    @ViewBuilder private func noticeView(_ notice: RevealNotice) -> some View {
        switch notice {
        case .updatedForRestrictions:
            Text("Updated for your restrictions.")
                .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case let .noStrictImprovement(closest):
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                Text(closest == nil ? "Nothing fits that better." : "Nothing fits that better. This is the closest.")
                    .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let closest {
                    tiles([closest])
                }
            }
        }
    }

    /// Tiles in a row, or a list at accessibility sizes. Each reports when
    /// it is seen (`DecideTileSight`), for its impression (2.4).
    private func tiles(_ picks: [DishPick]) -> some View {
        WSIEAdaptiveStack(verticalAlignment: .top) {
            ForEach(picks, id: \.dish.id) { tile in
                WSIEAlternativeTile(DecideRevealCopy.alternative(tile, vocabulary), actionLabel: "Swap") {
                    model.choose(tile.dish.id)
                }
                .modifier(TileSight(dishId: tile.dish.id, model: model))
            }
        }
    }

    private func undo() {
        haptics?.play(.undo)
        model.undo()
    }

    /// Starts the reveal. A still one is on screen at once, so it tells
    /// the model now; a played one tells it from `revealDidSettle()`.
    private func start() {
        if isRevealed {
            model.dishDidAppear(revision: revision)
        } else {
            isRevealed = true
        }
    }

    /// The played reveal has finished on screen, by WSIEDesign's clock
    /// (the short crossfade under Reduce Motion): read the dish out once
    /// and tell the model (DesignDoc.md, The reveal). A still reveal has
    /// already told it.
    private func revealDidSettle() {
        guard plays else { return }
        AccessibilityNotification.Announcement("\(pick.dish.name). \(pick.reason)").post()
        model.dishDidAppear(revision: revision)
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
            Group {
                if canUndo {
                    WSIEStateView(
                        title: "Nothing fits all of that.",
                        message: "Undo the last step and I'll look again.",
                        primary: WSIEStateAction("Undo") {
                            haptics?.play(.undo)
                            model.undo()
                        },
                        secondary: WSIEStateAction("Edit restrictions") { editRestrictions() }
                    )
                } else {
                    WSIEStateView(
                        title: "No dish fits your restrictions.",
                        message: "Edit them and I'll look again.",
                        primary: WSIEStateAction("Edit restrictions") { editRestrictions() }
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
