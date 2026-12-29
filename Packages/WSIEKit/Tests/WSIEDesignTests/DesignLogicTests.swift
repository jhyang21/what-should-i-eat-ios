import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import WSIEDesign

// Pure logic in WSIEDesign: the reveal timeline, motion under Reduce Motion,
// the flow solver, diet copy, the gallery route, haptic recipes, glyph
// layers and the Bold Text face map. Views are checked by the screenshot tour.

@Suite struct RevealTimelineTests {
    @Test(arguments: 0...WSIEReveal.toppingSlots, [true, false])
    func endsBeforeTheLimit(toppings: Int, growsPlacemat: Bool) {
        let timeline = WSIERevealTimeline(toppingCount: toppings, growsPlacemat: growsPlacemat)
        #expect(timeline.totalDuration <= WSIEReveal.maxDuration)
    }

    @Test func oneFoodLayerTickPerTopping() {
        for count in 0...WSIEReveal.toppingSlots {
            let beats = WSIERevealTimeline(toppingCount: count).beats
            #expect(beats.filter { $0.event == .foodLayer }.count == count)
        }
    }

    @Test func toppingCountIsClamped() {
        #expect(WSIERevealTimeline(toppingCount: 9).toppingCount == WSIEReveal.toppingSlots)
        #expect(WSIERevealTimeline(toppingCount: -2).toppingCount == 0)
    }

    @Test func beatsAreInOrderAndEndOnTheName() {
        let beats = WSIERevealTimeline(toppingCount: 3).beats
        #expect(beats.map(\.time) == beats.map(\.time).sorted())
        #expect(beats.first?.event == .plateLanded)
        #expect(beats.last?.event == .dishRevealed)
    }

    @Test func refineSkipsThePlacematTick() {
        let beats = WSIERevealTimeline(toppingCount: 2, growsPlacemat: false).beats
        #expect(!beats.contains { $0.event == .plateLanded })
    }

    @Test func reduceMotionPlaysOnlyTheReveal() {
        let timeline = WSIERevealTimeline(toppingCount: 3).resolved(reduceMotion: true)
        #expect(timeline.beats.map(\.event) == [.dishRevealed])
        #expect(timeline.delay(for: .topping(2)) == 0)
        #expect(timeline.delay(for: .controls) == 0)
        #expect(timeline.totalDuration <= WSIEDuration.reducedFade)
    }

    @Test func aFieldReadsItsMessageAfterItsLabel() {
        #expect(WSIEFieldCopy.spokenLabel("Place", message: nil) == "Place")
        #expect(WSIEFieldCopy.spokenLabel("Place", message: .note("City or street")) == "Place. City or street")
        #expect(WSIEFieldCopy.spokenLabel("Place", message: .problem("No place by that name.")) == "Place. No place by that name.")
        // A label that ends its own sentence takes no second mark: not "tonight?.".
        #expect(WSIEFieldCopy.spokenLabel("Where tonight?", message: .note("A street.")) == "Where tonight? A street.")
        #expect(WSIEFieldCopy.spokenLabel("Near St.", message: .note("A street.")) == "Near St. A street.")
        #expect(WSIEFieldCopy.spokenLabel("Search…", message: .note("A street.")) == "Search… A street.")
    }

    @Test func aFieldAnnouncesANewProblemOnly() {
        let problem = WSIEFieldMessage.problem("No place by that name.")
        #expect(WSIEFieldCopy.announcement(from: nil, to: problem) == "No place by that name.")
        #expect(WSIEFieldCopy.announcement(from: .note("City or street"), to: problem) == "No place by that name.")
        #expect(WSIEFieldCopy.announcement(from: problem, to: .problem("Check the spelling.")) == "Check the spelling.")
        #expect(WSIEFieldCopy.announcement(from: problem, to: problem) == nil)
        #expect(WSIEFieldCopy.announcement(from: nil, to: .note("City or street")) == nil)
        #expect(WSIEFieldCopy.announcement(from: problem, to: nil) == nil)
    }

    @Test func thePinnedBarHidesWhatIsUnderIt() {
        let tile = CGRect(x: 16, y: 600, width: 160, height: 120)
        // No bar: all of it.
        #expect(WSIEPinnedBar.uncovered(tile, barTop: nil) == tile)
        // The bar starts below it: all of it.
        #expect(WSIEPinnedBar.uncovered(tile, barTop: 720) == tile)
        // The bar covers its lower 40 pt.
        #expect(WSIEPinnedBar.uncovered(tile, barTop: 680) == CGRect(x: 16, y: 600, width: 160, height: 80))
        // Wholly under the bar: an empty rect at the tile's own top.
        let none = CGRect(x: 16, y: 600, width: 160, height: 0)
        #expect(WSIEPinnedBar.uncovered(tile, barTop: 600) == none)
        #expect(WSIEPinnedBar.uncovered(tile, barTop: 500) == none)
        // A bar not yet measured covers everything; no bar covers nothing.
        #expect(WSIEPinnedBar.top(measured: nil, actionScrolls: false) == -CGFloat.infinity)
        #expect(WSIEPinnedBar.uncovered(tile, barTop: -CGFloat.infinity) == none)
        #expect(WSIEPinnedBar.top(measured: 680, actionScrolls: false) == 680)
        #expect(WSIEPinnedBar.top(measured: 680, actionScrolls: true) == nil)
    }

    @Test func onlyAToggleChipSaysAState() {
        #expect(WSIEChipState.value(isOn: nil) == nil)
        #expect(WSIEChipState.value(isOn: true) == "On")
        #expect(WSIEChipState.value(isOn: false) == "Off")
    }

    // The trait side of TourChecks.toggleChips, which sees only the element
    // type XCUI derives from it.
    @Test func onlyAToggleChipCarriesTheToggleTrait() {
        #expect(WSIEChipState.traits(isOn: true).contains(.isToggle))
        #expect(WSIEChipState.traits(isOn: false).contains(.isToggle))
        #expect(WSIEChipState.traits(isOn: nil).isEmpty)
    }

    // What TourChecks.mealsParts reads on the gallery's meals page.
    @Test func aSegmentReadsItsPlaceAndIdentifier() {
        #expect(WSIESegmentState.position(1, of: 2) == "1 of 2")
        #expect(WSIESegmentState.identifier("meals.list", position: 2) == "meals.list.2")
        // The tour finds each segment by its id and wants exactly one, so no
        // segment may share an id with another, or with a control.
        let controls = [WSIEGalleryID.segmentedTwo, WSIEGalleryID.segmentedThree,
                        WSIEGalleryID.segmentedThreeShort, WSIEGalleryID.segmentedPressed]
        let segments = controls.flatMap { control in
            (1...WSIESegmentState.counts.upperBound).map { WSIESegmentState.identifier(control, position: $0) }
        }
        #expect(Set(controls + segments).count == controls.count + segments.count)
    }

    // Every segment gets the widest one's width, so no label wraps in a row.
    @Test func segmentsStackWhenTheWidestLabelOutgrowsItsShare() {
        #expect(WSIESegmentSolver.rowWidth([60, 100], spacing: 8) == 208)
        #expect(WSIESegmentSolver.fitsInRow([60, 100], spacing: 8, width: 208))
        #expect(!WSIESegmentSolver.fitsInRow([60, 100], spacing: 8, width: 207))
        #expect(WSIESegmentSolver.share(count: 2, spacing: 8, width: 208) == 100)
        #expect(WSIESegmentSolver.roundedUp(100.2, scale: 3) == 301.0 / 3)
        #expect(WSIESegmentSolver.roundedUp(100, scale: 3) == 100)
    }

    @Test func aTileIsSeenWhenHalfOfItShows() {
        let tile = CGRect(x: 16, y: 600, width: 160, height: 120)
        // Wholly under the bar, or the bar not yet measured: not seen.
        #expect(!WSIEPinnedBar.isSeen(tile, barTop: 600))
        #expect(!WSIEPinnedBar.isSeen(tile, barTop: -CGFloat.infinity))
        // Exactly half above it: seen. Just under half: not.
        #expect(WSIEPinnedBar.isSeen(tile, barTop: 660))
        #expect(!WSIEPinnedBar.isSeen(tile, barTop: 659))
        // No bar: seen, unless the frame has no height.
        #expect(WSIEPinnedBar.isSeen(tile, barTop: nil))
        #expect(!WSIEPinnedBar.isSeen(CGRect(x: 16, y: 600, width: 160, height: 0), barTop: nil))
    }

    @Test func aRevealDoesItsWorkOncePerReveal() {
        // #expect holds its subject immutable, so the mutating calls run
        // outside it (macOS CI run 49452727961).
        var once = WSIERevealOnce()
        var owed: [Bool] = []
        owed.append(once.owed(isRevealed: false))
        owed.append(once.owed(isRevealed: true))
        // The view left before the end: still owed when it comes back.
        owed.append(once.owed(isRevealed: true))
        once.finish()
        // Back on screen still revealed: done, so nothing again.
        owed.append(once.owed(isRevealed: true))
        // Hidden, then revealed again: a new reveal owes it again.
        owed.append(once.owed(isRevealed: false))
        owed.append(once.owed(isRevealed: true))
        #expect(owed == [false, true, true, false, false, true])
    }

    @Test func revealSettlesSoonerUnderReduceMotion() {
        let timeline = WSIERevealTimeline(toppingCount: 3)
        let reduced = timeline.resolved(reduceMotion: true).totalDuration
        #expect(reduced <= WSIEDuration.reducedFade)
        #expect(reduced < timeline.totalDuration)
    }

    @Test func fewerToppingsEndSooner() {
        #expect(WSIERevealTimeline(toppingCount: 1).totalDuration < WSIERevealTimeline(toppingCount: 3).totalDuration)
    }

    @Test func textLinesLandInOrder() {
        let timeline = WSIERevealTimeline(toppingCount: 3)
        let delays = WSIERevealTimeline.TextLine.allCases.map { timeline.delay(for: .text($0)) }
        #expect(delays == delays.sorted())
        #expect(Set(delays).count == delays.count)
    }

    @Test func textStepTokenMatchesTheLines() {
        #expect(WSIEReveal.textSteps == WSIERevealTimeline.TextLine.allCases.count)
    }
}

@Suite struct MotionTests {
    @Test func reduceMotionTurnsEveryMotionIntoAFade() {
        for motion in WSIEMotion.allCases {
            let curve = motion.curve(reduceMotion: true)
            switch curve {
            case .easeInOut(let duration):
                #expect(duration == WSIEDuration.reducedFade || duration == WSIEDuration.tap)
            default:
                Issue.record("\(motion) is not a fade under Reduce Motion")
            }
        }
    }

    @Test func pressIsASpringWithoutReduceMotion() {
        #expect(WSIEMotion.press.curve(reduceMotion: false) == .spring(WSIESpring.press))
    }

    @Test func transitionsOnlyFadeUnderReduceMotion() {
        for kind in [WSIETransitionShape.Kind.dishReveal, .chipChange, .questionAdvance, .fade] {
            for phase in [WSIETransitionShape.Phase.appearing, .disappearing] {
                let shape = WSIETransitionShape(kind: kind, phase: phase, reduceMotion: true)
                #expect(shape == WSIETransitionShape(opacity: 0, scale: 1, offsetY: 0))
            }
            #expect(WSIETransitionShape(kind: kind, phase: .shown, reduceMotion: false)
                == WSIETransitionShape(opacity: 1, scale: 1, offsetY: 0))
        }
    }

    @Test func questionArrivesFromBelowAndLeavesUpward() {
        let arriving = WSIETransitionShape(kind: .questionAdvance, phase: .appearing, reduceMotion: false)
        let leaving = WSIETransitionShape(kind: .questionAdvance, phase: .disappearing, reduceMotion: false)
        #expect(arriving.offsetY > 0)
        #expect(leaving.offsetY < 0)
    }

    @Test func fadeOnlyChangesOpacity() {
        for phase in [WSIETransitionShape.Phase.appearing, .disappearing] {
            #expect(WSIETransitionShape(kind: .fade, phase: phase, reduceMotion: false)
                == WSIETransitionShape(opacity: 0, scale: 1, offsetY: 0))
        }
    }

    @Test func contentChangesCrossfadeUnderReduceMotion() {
        for change in WSIEContentChange.allCases {
            #expect(change.style(reduceMotion: true) == .crossfade)
        }
        #expect(WSIEContentChange.number.style(reduceMotion: false) == .rollingDigits)
        #expect(WSIEContentChange.text.style(reduceMotion: false) == .blend)
    }
}

@Suite struct FlowSolverTests {
    @Test func itemsThatFitShareALine() {
        let result = WSIEFlowSolver.solve(
            sizes: [CGSize(width: 40, height: 20), CGSize(width: 40, height: 30)],
            maxWidth: 100, spacing: 8, lineSpacing: 6
        )
        #expect(result.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 48, y: 0)])
        #expect(result.size == CGSize(width: 88, height: 30))
    }

    @Test func overflowStartsANewLine() {
        let result = WSIEFlowSolver.solve(
            sizes: Array(repeating: CGSize(width: 40, height: 20), count: 3),
            maxWidth: 100, spacing: 8, lineSpacing: 6
        )
        #expect(result.origins[2] == CGPoint(x: 0, y: 26))
        #expect(result.size == CGSize(width: 88, height: 46))
    }

    @Test func wideItemGetsALineAlone() {
        let result = WSIEFlowSolver.solve(
            sizes: [CGSize(width: 30, height: 10), CGSize(width: 150, height: 10), CGSize(width: 30, height: 10)],
            maxWidth: 100, spacing: 4, lineSpacing: 2
        )
        #expect(result.origins.map(\.y) == [0, 12, 24])
    }

    @Test func topAlignmentKeepsEveryItemAtTheLineTop() {
        let result = WSIEFlowSolver.solve(
            sizes: [CGSize(width: 40, height: 20), CGSize(width: 40, height: 44), CGSize(width: 40, height: 10)],
            maxWidth: 100, spacing: 8, lineSpacing: 6
        )
        #expect(result.origins.map(\.y) == [0, 0, 50])
    }

    @Test func centerAlignmentCentresEachItemOnItsOwnLine() {
        // A 20 pt stars image, a 44 pt logo tap area, then a wrapped item
        // whose line is only as tall as itself.
        let result = WSIEFlowSolver.solve(
            sizes: [CGSize(width: 40, height: 20), CGSize(width: 40, height: 44), CGSize(width: 40, height: 10)],
            maxWidth: 100, spacing: 8, lineSpacing: 6, alignment: .center
        )
        #expect(result.origins.map(\.y) == [12, 0, 50])
        #expect(result.size == CGSize(width: 88, height: 60))
    }

    @Test func noItemsTakeNoSpace() {
        #expect(WSIEFlowSolver.solve(sizes: [], maxWidth: 100, spacing: 8, lineSpacing: 8).size == .zero)
    }
}

/// The heights are examples near a chip label's at the default size, AX3 and
/// AX5.
@Suite struct ChipLabelInsetTests {
    @Test(arguments: [20, 40.7, 58] as [CGFloat]) func oneLineKeepsItsHeight(line: CGFloat) {
        #expect(WSIEChipLabelInset.vertical(height: line, oneLine: line) == 0)
    }

    @Test func aWrappedLabelStandsClearOfTheEdges() {
        #expect(WSIEChipLabelInset.vertical(height: 81.3, oneLine: 40.7) == WSIESpace.s2)
    }
}

/// The AX3 and AX5 widths are examples near the real labels' widths, not
/// measured ones.
@Suite struct TopBarSolverTests {
    private static let smallestRow: CGFloat = 327
    private static let ax3 = [CGSize(width: 173, height: 44), CGSize(width: 110, height: 44), CGSize(width: 147, height: 44)]
    private static let ax5 = [CGSize(width: 220, height: 58), CGSize(width: 138, height: 58), CGSize(width: 186, height: 58)]

    @Test func buttonsThatFitShareARowFromEdgeToEdge() {
        let sizes = [CGSize(width: 80, height: 44), CGSize(width: 60, height: 50), CGSize(width: 70, height: 44)]
        let result = WSIETopBarSolver.row(oneLine: sizes, width: 300, spacing: 8)
        #expect(result?.origins == [CGPoint(x: 0, y: 3), CGPoint(x: 162, y: 0), CGPoint(x: 230, y: 3)])
        #expect(result?.size == CGSize(width: 300, height: 50))
    }

    @Test func theRowGivesWayOnePointPastTheWidth() {
        let sizes = [CGSize(width: 100, height: 44), CGSize(width: 92, height: 44)]
        #expect(WSIETopBarSolver.row(oneLine: sizes, width: 200, spacing: 8) != nil)
        #expect(WSIETopBarSolver.row(oneLine: sizes, width: 199, spacing: 8) == nil)
    }

    @Test func anUnboundedRowIsAsWideAsItsButtons() {
        let result = WSIETopBarSolver.row(oneLine: [CGSize(width: 100, height: 44), CGSize(width: 92, height: 44)],
                                          width: .infinity, spacing: 8)
        #expect(result?.size == CGSize(width: 200, height: 44))
    }

    @Test func threeButtonsAtAX3PutTheFirstAboveThePair() {
        #expect(WSIETopBarSolver.row(oneLine: Self.ax3, width: Self.smallestRow, spacing: 8) == nil)
        let result = WSIETopBarSolver.stacked(sizes: Self.ax3, width: Self.smallestRow, spacing: 8)
        #expect(result.origins == [.zero, CGPoint(x: 0, y: 52), CGPoint(x: 118, y: 52)])
        #expect(result.size == CGSize(width: Self.smallestRow, height: 96))
    }

    @Test func threeButtonsAtAX5TakeALineEach() {
        let result = WSIETopBarSolver.stacked(sizes: Self.ax5, width: Self.smallestRow, spacing: 8)
        #expect(result.origins == [.zero, CGPoint(x: 0, y: 66), CGPoint(x: 0, y: 132)])
        #expect(result.size == CGSize(width: Self.smallestRow, height: 190))
    }

    @Test func aBarOfOneOrNoneTakesNoExtraHeight() {
        let one = [CGSize(width: 80, height: 64)]
        #expect(WSIETopBarSolver.stacked(sizes: one, width: 80, spacing: 8).size == one[0])
        #expect(WSIETopBarSolver.stacked(sizes: [], width: 80, spacing: 8).size == .zero)
    }
}

@Suite struct DietCopyTests {
    @MainActor @Test func theNoticesShowEachLineAsGivenAndAddNone() {
        let notices = WSIEDietNotices(asks: ["Ask."], notices: ["Notice."], disclosures: ["Disclosure."])
        #expect(notices.lines == ["Ask.", "Notice.", "Disclosure."])
    }

    @Test func sentenceReadsWhole() {
        #expect(WSIEDietCopy.sentence(subject: "Subject") == "Subject in the typical recipe; confirm with the restaurant.")
    }

    @Test func askWithoutReadsAsTheEngineSpecSays() {
        // docs/engine-spec.md, "Ask without". Callers pass the catalogue name.
        #expect(WSIEDietCopy.askWithout(item: "Bacon", sometimes: false) == "Usually made with bacon. Ask for it without.")
        #expect(WSIEDietCopy.askWithout(item: "Worcestershire sauce", sometimes: true)
            == "Sometimes made with Worcestershire sauce. Ask for it without.")
    }

    @Test func askVersionNamesTheRestriction() {
        #expect(WSIEDietCopy.askVersion(restriction: "Vegan") == "Ask for the vegan version.")
        #expect(WSIEDietCopy.askVersion(restriction: "Gluten-free") == "Ask for the gluten-free version.")
    }

    @Test(arguments: [
        ("Bacon", "bacon"), ("Soy sauce", "soy sauce"), ("Char siu (Chinese BBQ pork)", "char siu (Chinese BBQ pork)"),
        ("'Nduja", "'nduja"), ("Açaí", "açaí"),
        ("Thai basil", "Thai basil"), ("Sichuan peppercorn", "Sichuan peppercorn"), ("Dijon mustard", "Dijon mustard"),
        ("MSG", "MSG"), ("BBQ sauce", "BBQ sauce"), ("XO sauce", "XO sauce"),
    ])
    func aNameReadsMidSentence(name: String, shown: String) {
        #expect(WSIEDietCopy.midSentence(name) == shown)
    }

    /// Every name the ask lines can carry: the catalogue's ingredient names
    /// and restriction labels. Only the first letter may change, and every
    /// proper-noun word must start some name, so the list holds no dead entry.
    @Test func everyCatalogueNameReadsMidSentence() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/DishCatalogue/Resources/catalogue.json")
        let vocabulary = try #require(
            (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["vocabulary"] as? [String: Any])
        let ingredients = try #require(vocabulary["ingredients"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        let restrictions = try #require(vocabulary["restrictions"] as? [[String: Any]]).compactMap { $0["label"] as? String }
        #expect(ingredients.count > 100)
        var firstWords = Set<String>()
        for name in ingredients + restrictions {
            let shown = WSIEDietCopy.midSentence(name)
            firstWords.insert(String(name.prefix { !$0.isWhitespace }))
            #expect(shown.count == name.count && shown.lowercased() == name.lowercased(), "\(name)")
            #expect(shown.filter(\.isUppercase).count >= name.filter(\.isUppercase).count - 1, "\(name)")
        }
        let dead = WSIEDietCopy.properNounFirstWords.subtracting(firstWords)
        #expect(dead.isEmpty, "proper-noun words no catalogue name starts with: \(dead.sorted())")
    }

    @Test func phraseMatchesTheRule() {
        // CLAUDE.md, Diet safety.
        #expect(WSIEDietCopy.phrase == "typical recipe; confirm with the restaurant")
        #expect(WSIEDietCopy.standalone == "Typical recipe; confirm with the restaurant.")
    }
}

@Suite struct GalleryRouteTests {
    @Test func noFixtureMeansNoGallery() {
        #expect(WSIEGalleryRoute(arguments: ["app"]) == nil)
        #expect(WSIEGalleryRoute(arguments: ["app", "-uitest-fixture", "places"]) == nil)
    }

    @Test func fixtureAloneOpensTheIndex() {
        #expect(WSIEGalleryRoute(arguments: ["app", "-uitest-fixture", "gallery"]) == WSIEGalleryRoute(page: nil))
    }

    @Test(arguments: WSIEGalleryPage.allCases)
    func everyPageParses(page: WSIEGalleryPage) {
        let route = WSIEGalleryRoute(arguments: ["app", "-uitest-fixture", "gallery", "-uitest-gallery-page", page.rawValue])
        #expect(route?.page == page)
        #expect(!page.title.isEmpty)
        #expect(WSIEGalleryID.page(page) == "gallery.\(page.rawValue)")
    }

    @Test func unknownOrMissingPageOpensTheIndex() {
        #expect(WSIEGalleryRoute(arguments: ["app", "-uitest-fixture", "gallery", "-uitest-gallery-page", "nope"])?.page == nil)
        #expect(WSIEGalleryRoute(arguments: ["app", "-uitest-fixture", "gallery", "-uitest-gallery-page"])?.page == nil)
    }

    @Test func identifiersAreUnique() {
        var ids = WSIEGalleryPage.allCases.map(WSIEGalleryID.page)
        ids += [WSIEGalleryID.index, WSIEGalleryID.end, WSIEGalleryID.fonts, WSIEGalleryID.pressed,
                WSIEGalleryID.typeSample("body"), WSIEGalleryID.chipAction, WSIEGalleryID.chipOff, WSIEGalleryID.chipOn,
                WSIEGalleryID.segmentedTwo, WSIEGalleryID.segmentedThree,
                WSIEGalleryID.segmentedThreeShort, WSIEGalleryID.segmentedPressed, WSIEGalleryID.iconMenu]
        ids += WSIEYelpID.allCases.map(\.rawValue) + WSIEGalleryFieldState.allCases.map(WSIEGalleryID.field)
        #expect(Set(ids).count == ids.count)
    }

    /// A copy of a component on the same page shows other text than its
    /// resting twin, so no two elements share a key the audit can flag
    /// (DesignDoc.md, section 9; screenshots run 49092293282).
    @Test func sampleCopiesShowTheirOwnText() {
        let tiles = WSIEGallerySample.alternativeTiles
        let pressed = WSIEGallerySample.pressedTile
        #expect(!tiles.contains { $0.name == pressed.name || $0.detail == pressed.detail })
        let firstGroup = Set(WSIEGallerySample.multiOptions.map(\.title))
        #expect(firstGroup.isDisjoint(with: WSIEGallerySample.otherMultiOptions.map(\.title)))
        let pair = Set(WSIEGallerySample.questionOptions.map(\.title))
        #expect(pair.isDisjoint(with: WSIEGallerySample.cardOptions.map(\.title)))
        let names = (1...WSIEGallerySample.longestPlaceList).map(WSIEGallerySample.longListName)
        #expect(Set(names).count == names.count)
    }
}

@Suite struct HapticTests {
    @Test func tokenFeedbackMapsToRecipes() {
        #expect(WSIEHapticEvent.dishRevealed.feedback.recipe == .success)
        #expect(WSIEHapticEvent.answerPicked.feedback.recipe == .selection)
        #expect(WSIEHapticEvent.plateLanded.feedback.recipe == .flexibility(.soft, intensity: 1))
        #expect(WSIEHapticEvent.undo.feedback.recipe == .flexibility(.rigid, intensity: 0.4))
        #expect(WSIEHapticEvent.save.feedback.recipe == .weight(.light, intensity: 1))
    }

    @Test func intensitiesStayInRange() {
        for event in WSIEHapticEvent.allCases {
            switch event.feedback {
            case .impact(_, let intensity): #expect((0.0...1.0).contains(intensity), "\(event)")
            default: break
            }
        }
    }

    @MainActor @Test func disabledPlayerRecordsButDoesNotPlay() {
        let haptics = WSIEHaptics(isEnabled: false)
        haptics.play(.save)
        #expect(haptics.lastEvent == .save)
        #expect(haptics.tick == 0)
    }

    @MainActor @Test func enabledPlayerTicksEveryPlay() {
        let haptics = WSIEHaptics()
        haptics.play(.foodLayer)
        haptics.play(.foodLayer)
        #expect(haptics.tick == 2)
    }
}

@Suite struct GlyphTests {
    @Test func everyExampleResolvesFully() {
        for example in WSIEGlyphCatalog.examples {
            let art = example.art
            #expect(WSIEGlyphCatalog.vessels[art.vessel] != nil, "\(example.dish)")
            #expect(art.toppings.allSatisfy { WSIEGlyphCatalog.toppingIDs.contains($0) }, "\(example.dish)")
            let layers = WSIEGlyphLayers(art: art, side: WSIESize.glyphHero)
            #expect(layers.toppings.count == art.toppings.count, "\(example.dish)")
        }
    }

    @Test func everyVesselHasAFillAndEnoughSlots() {
        for (id, spec) in WSIEGlyphCatalog.vessels {
            #expect(!spec.fills.isEmpty, "\(id)")
            #expect(spec.slots.count == WSIEReveal.toppingSlots, "\(id)")
        }
    }

    @Test func unknownVesselDrawsTheEmptyPlate() {
        let layers = WSIEGlyphLayers(art: WSIEDishArt(vessel: "no_such_vessel"), side: 100)
        let plate = WSIEGlyphLayers(art: .emptyPlate, side: 100)
        #expect(layers.backAsset == plate.backAsset)
    }

    @Test func unknownFillUsesTheFirstFill() {
        let spec = WSIEGlyphCatalog.vessels["rice_bowl"]!
        let layers = WSIEGlyphLayers(art: WSIEDishArt(vessel: "rice_bowl", fill: "no_such_fill"), side: 100)
        #expect(layers.backAsset == WSIEGlyphCatalog.vesselAssetName(vessel: "rice_bowl", fill: spec.fills[0], layer: "back"))
    }

    @Test func unknownToppingIsLeftOut() {
        let first = WSIEGlyphCatalog.toppingIDs.sorted()[0]
        let layers = WSIEGlyphLayers(art: WSIEDishArt(vessel: "plate", toppings: ["no_such_topping", first]), side: 100)
        #expect(layers.toppings.map(\.assetName) == [WSIEGlyphCatalog.toppingAssetName(first)])
    }

    @Test func placematScalesWithSide() {
        let layers = WSIEGlyphLayers(art: .emptyPlate, side: CGFloat(WSIEGlyphCatalog.gridSize))
        #expect(Double(layers.placematDiameter) == 2 * WSIEGlyphCatalog.placematRadius)
    }

    @Test func assetNamesHaveNoDots() {
        for (id, spec) in WSIEGlyphCatalog.vessels {
            for fill in spec.fills {
                #expect(!WSIEGlyphCatalog.vesselAssetName(vessel: id, fill: fill, layer: "back").contains("."))
            }
        }
    }
}

@MainActor @Suite struct DishArtMapTests {
    @Test func theBundledMapLoads() {
        #expect(WSIEDishArtMap.file != nil, "Resources/DishArt.json is missing or malformed; run python -I -B scripts/gen_dish_art.py")
        #expect(WSIEDishArtMap.file?.dishes.isEmpty == false)
    }

    @Test func everyEntryDrawsWhatItNames() throws {
        let file = try #require(WSIEDishArtMap.file)
        for id in file.dishes.keys.sorted() {
            let art = try #require(WSIEDishArtMap.art(forDish: id))
            let spec = try #require(WSIEGlyphCatalog.vessels[art.vessel], "\(id)")
            #expect(art.fill.map { spec.fills.contains($0) } ?? true, "\(id)")
            #expect(WSIEGlyphLayers(art: art, side: WSIESize.glyphHero).toppings.count == art.toppings.count, "\(id)")
        }
    }

    /// The empty plate means "no dish", so no dish may look like it.
    @Test func noDishIsTheEmptyPlate() throws {
        let file = try #require(WSIEDishArtMap.file)
        let empty = WSIEGlyphLayers(art: .emptyPlate, side: WSIESize.glyphHero)
        for (id, art) in file.dishes {
            let layers = WSIEGlyphLayers(art: art, side: WSIESize.glyphHero)
            #expect(layers.backAsset != empty.backAsset || !layers.toppings.isEmpty, "\(id)")
        }
    }

    @Test func everyFormatSampleHasArt() {
        #expect(!WSIEDishArtMap.formatSamples.isEmpty)
        for sample in WSIEDishArtMap.formatSamples {
            #expect(WSIEDishArtMap.art(forDish: sample.dish) != nil, "\(sample.dish)")
        }
    }

    @Test func anIdTheCatalogueLacksHasNoArt() {
        #expect(WSIEDishArtMap.art(forDish: "no-such-dish") == nil)
    }
}

@Suite struct TypeTests {
    @Test func boldTextMovesEachFaceOneStep() {
        #expect(WSIEBoldText.face(for: WSIEFontFace.regular, boldText: true) == WSIEFontFace.medium)
        #expect(WSIEBoldText.face(for: WSIEFontFace.medium, boldText: true) == WSIEFontFace.bold)
        #expect(WSIEBoldText.face(for: WSIEFontFace.bold, boldText: true) == WSIEFontFace.bold)
        #expect(WSIEBoldText.face(for: WSIEFontFace.displayBold, boldText: true) == WSIEFontFace.displayBold)
    }

    @Test func noBoldTextKeepsTheFace() {
        for face in WSIEFontFace.all {
            #expect(WSIEBoldText.face(for: face, boldText: false) == face)
        }
    }

    @Test func accessibilityLayoutStartsAtAX1() {
        #expect(!WSIEAdaptive.usesAccessibilityLayout(.xxxLarge))
        #expect(WSIEAdaptive.usesAccessibilityLayout(.accessibility1))
        #expect(WSIEAdaptive.revealGlyphSize(.accessibility3) < WSIEAdaptive.revealGlyphSize(.large))
    }
}

@Suite struct YelpArtTests {
    @Test(arguments: [
        (0.0, "yelp-stars-0"), (0.5, "yelp-stars-1"), (1.5, "yelp-stars-3"), (4.0, "yelp-stars-8"),
        (4.3, "yelp-stars-8"), (4.49, "yelp-stars-8"), (4.5, "yelp-stars-9"), (5.0, "yelp-stars-10"),
    ])
    func aRatingRoundsDownToTheHalfStar(rating: Double, asset: String) {
        #expect(WSIEYelpArt.starsAssetName(rating: rating) == asset)
    }

    @Test(arguments: [(-1.0, "yelp-stars-0"), (7.0, "yelp-stars-10"), (Double.nan, "yelp-stars-0"),
                      (Double.infinity, "yelp-stars-10"), (-Double.infinity, "yelp-stars-0")])
    func aRatingOutOfRangeClamps(rating: Double, asset: String) {
        #expect(WSIEYelpArt.starsAssetName(rating: rating) == asset)
    }

    /// VoiceOver reads the same clamped rating the image shows.
    @Test(arguments: [(-1.0, 0.0), (7.0, 5.0), (Double.nan, 0.0), (4.3, 4.3)])
    func theSpokenRatingIsTheShownRating(rating: Double, shown: Double) {
        #expect(WSIEYelpArt.shownRating(rating) == shown)
    }

    @Test(arguments: ["https://www.yelp.com/biz/thai-basil-kitchen?utm_source=x", "https://yelp.com/biz/a",
                      "https://m.yelp.com/biz/a", "HTTPS://WWW.YELP.COM/biz/a"])
    func aYelpPageIsABusinessLink(string: String) throws {
        let url = try #require(URL(string: string))
        #expect(WSIEYelpBusinessLink(url)?.url == url)
    }

    @Test(arguments: ["http://www.yelp.com/biz/a", "https://notyelp.com/biz/a", "https://yelp.com.example.com/biz/a",
                      "https://example.com/www.yelp.com", "yelp://biz/a", "https://www.yelp.co.uk/biz/a"])
    func anyOtherURLIsNot(string: String) throws {
        #expect(WSIEYelpBusinessLink(try #require(URL(string: string))) == nil)
    }

    @Test(arguments: [(0, "0\u{00A0}reviews"), (1, "1\u{00A0}review"), (2, "2\u{00A0}reviews"),
                      (128, "128\u{00A0}reviews"), (1234, "\(1234.formatted())\u{00A0}reviews")])
    func aReviewCountAgreesWithItsNoun(count: Int, phrase: String) {
        #expect(WSIEReviewCopy.phrase(count) == phrase)
    }

    /// The gallery's sample rows build their links with a precondition.
    @Test(arguments: 1...WSIEGallerySample.longestPlaceList)
    func everySampleRowHasAYelpLink(number: Int) {
        #expect(WSIEGallerySample.yelpBusiness(number: number).url.host() == "www.yelp.com")
    }
}
