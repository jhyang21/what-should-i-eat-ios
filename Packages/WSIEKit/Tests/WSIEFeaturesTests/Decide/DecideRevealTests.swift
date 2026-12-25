#if DEBUG
import Testing
import WSIEDesign
@testable import WSIEFeatures

extension MainActorTests {
    /// The played reveal's timeline, as `DecideRevealView` builds it for the
    /// dish on screen (DesignDoc.md, The reveal).
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct DecideRevealTests {
        @Test func aDishWithNoToppingsPlaysItsWholeRevealAndSettles() throws {
            let harness = try DecideHarness()
            let (model, reveal, timeline) = try firstReveal(harness) { $0.toppings.isEmpty }
            let full = WSIERevealTimeline(toppingCount: WSIEReveal.toppingSlots)

            #expect(model.playsReveal)
            #expect(timeline.toppingCount == 0)
            #expect(timeline.beats.map(\.event) == [.plateLanded, .dishRevealed])
            for line in WSIERevealTimeline.TextLine.allCases {
                let arrives = timeline.delay(for: .text(line))
                #expect(arrives > timeline.delay(for: .placemat))
                #expect(arrives < full.delay(for: .text(line)))
                #expect(arrives < timeline.totalDuration)
            }
            #expect(timeline.totalDuration < full.totalDuration)

            #expect(!model.takesActs)
            model.settle()
            #expect(model.takesActs)
            #expect(try harness.impressions() == [reveal.recommendation.primary.dish.id])
        }

        @Test func theTimelineCountsTheDishsToppings() throws {
            let (_, reveal, timeline) = try firstReveal(DecideHarness()) { !$0.toppings.isEmpty }
            let art = try #require(WSIEDishArtMap.art(forDish: reveal.recommendation.primary.dish.id))
            #expect(!art.toppings.isEmpty)
            #expect(timeline.toppingCount == art.toppings.count)
        }

        /// The reveal when only one dish passes, one whose own art fits.
        private func firstReveal(_ harness: DecideHarness, where fits: (WSIEDishArt) -> Bool) throws
            -> (model: DecideModel, reveal: RevealState, timeline: WSIERevealTimeline) {
            let restrictions = try findOneDish(harness.deps) { WSIEDishArtMap.art(forDish: $0.id).map(fits) ?? false }
            try harness.deps.store.restrictions.save(restrictions)
            let model = harness.model()
            model.justTellMe()
            guard case let .revealed(reveal) = model.state else {
                throw NoCase(wanted: "a reveal, got \(model.stateName)")
            }
            return (model, reveal, DecideRevealView(model: model, revision: model.revision, reveal: reveal).timeline)
        }
    }
}
#endif
