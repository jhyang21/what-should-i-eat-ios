#if DEBUG
import DishCatalogue
import DishEngine
import Foundation
import Testing
import WSIEDesign
@testable import WSIEFeatures

extension MainActorTests {
    /// Decide's words, built from the bundled catalogue: question stickers and
    /// pairs, the reveal's eyebrow and tiles, and the "Ask without" lines.
    @MainActor
    struct DecideCopyTests {
        let vocabulary: Vocabulary
        let catalogue: Catalogue
        let engine: Engine

        init() throws {
            let deps = try FeatureDependencies.fixture()
            catalogue = deps.catalogue
            vocabulary = catalogue.vocabulary
            engine = deps.engine
        }

        // MARK: Questions

        @Test func everyPairHasItsThreeRoles() {
            for question in vocabulary.questions where question.kind == .pair {
                #expect(DecideQuestionCopy.pair(question.options) != nil, "\(question.id)")
            }
        }

        @Test func aPairMissingARoleStacks() throws {
            let question = try #require(vocabulary.questions.first { $0.kind == .pair })
            #expect(DecideQuestionCopy.pair(question.options.filter { $0.role != .either }) == nil)
        }

        @Test func aStickerIsTheReasonPhraseCapitalised() throws {
            let option = try #require(vocabulary.questions.flatMap(\.options).first { $0.reasonPhrase != nil })
            let phrase = try #require(option.reasonPhrase)
            let label = DecideQuestionCopy.label(option)
            #expect(label.lowercased() == phrase.lowercased())
            #expect(label.first?.isUppercase == true)
        }

        @Test func aStickerWithNoReasonPhraseIsTheLabel() throws {
            let option = try #require(vocabulary.questions.flatMap(\.options).first { $0.reasonPhrase == nil })
            #expect(DecideQuestionCopy.label(option) == option.label)
        }

        @Test func stickersFollowTheAnswersAndSkipOtherActs() throws {
            let questions = vocabulary.questions.prefix(2)
            let answers = try questions.map { question in
                Answer(questionId: question.id, optionId: try #require(question.options.first).id)
            }
            let actions: [SessionAction] = [.answer(answers[0]), .refine(Refinement(.lighter)), .answer(answers[1])]
            let stickers = DecideQuestionCopy.stickers(actions, vocabulary)
            #expect(stickers.map(\.id) == answers.map(\.questionId))
        }

        @Test func anUnknownAnswerHasNoSticker() {
            let actions: [SessionAction] = [.answer(Answer(questionId: "no_such_question", optionId: "x"))]
            #expect(DecideQuestionCopy.stickers(actions, vocabulary).isEmpty)
        }

        // MARK: Reveal

        @Test func theEyebrowIsCuisineThenFormat() throws {
            let dish = try #require(catalogue.dishes.first { !$0.cuisines.isEmpty })
            let cuisine = try #require(DecideRevealCopy.cuisine(dish, vocabulary))
            #expect(DecideRevealCopy.eyebrow(dish, vocabulary) == "\(cuisine) ·\u{00A0}\(DecideRevealCopy.words(dish.format))")
            #expect(vocabulary.cuisines.contains { $0.label == cuisine })
        }

        @Test func idsReadAsWords() {
            #expect(DecideRevealCopy.words("noodle_soup") == "Noodle soup")
            #expect(DecideRevealCopy.words("") == "")
        }

        @Test func theClosestTileIsTaggedNotItsCuisine() throws {
            let context = SessionContext(now: Date(timeIntervalSince1970: 0), timeZone: .gmt, seed: 1)
            guard case let .recommend(recommendation) = engine.startSession(context: context).recommendNow().nextStep else {
                Issue.record("wanted a recommendation")
                return
            }
            let pick = recommendation.primary
            let tile = DecideRevealCopy.closest(pick, vocabulary)
            #expect(tile.detail == DecideRevealCopy.closestTag)
            #expect(!tile.isWildcard)
            #expect(tile.name == pick.dish.name)
        }

        @Test func everyRefineChipIsARefinement() {
            for chip in DecideRevealCopy.refineChips {
                #expect(Refinement.Kind(rawValue: chip.id) != nil, "\(chip.id)")
            }
            #expect(Set(DecideRevealCopy.refineChips.map(\.id)).count == DecideRevealCopy.refineChips.count)
        }

        /// A refused refinement's chip goes; the others stay, in order.
        @Test func aRefusedRefinementHidesItsChip() {
            #expect(DecideRevealCopy.refineChips(without: []) == DecideRevealCopy.refineChips)
            let left = DecideRevealCopy.refineChips(without: [.lighter, .moreLike]).map(\.id)
            #expect(left == [Refinement.Kind.notThis, .cheaper, .lessSpicy].map(\.rawValue))
        }

        @Test func eachActResultHasItsHaptic() {
            #expect(DecideRevealCopy.feedback(.done, .save) == .save)
            #expect(DecideRevealCopy.feedback(.done, .imHavingThis) == .imHavingThis)
            #expect(DecideRevealCopy.feedback(.failed, .save) == .errorShown)
            #expect(DecideRevealCopy.feedback(.refused, .save) == nil)
        }

        // MARK: Diet

        @Test func veganAsksOverVegetarian() throws {
            let both = RestrictionSettings(presets: ["vegetarian", "vegan"])
            #expect(DecideDiet.strictestAsking(both, engine: engine, vocabulary: vocabulary)?.id == "vegan")
            let mixed = RestrictionSettings(presets: ["vegetarian"], custom: [try typedSynonym(of: "vegan")])
            #expect(DecideDiet.strictestAsking(mixed, engine: engine, vocabulary: vocabulary)?.id == "vegan")
        }

        /// A typed synonym that is neither the preset's id nor its label
        /// resolves as the engine resolves it.
        @Test func aTypedSynonymAsksForItsPreset() throws {
            for preset in ["vegan", "vegetarian"] {
                let typed = RestrictionSettings(custom: [try typedSynonym(of: preset)])
                #expect(DecideDiet.strictestAsking(typed, engine: engine, vocabulary: vocabulary)?.id == preset, "\(preset)")
            }
        }

        @Test func aRestrictionThatMayNotAskNeverAsks() throws {
            let allergy = try #require(vocabulary.restrictions.first { !$0.adaptableAllowed })
            let settings = RestrictionSettings(presets: [allergy.id])
            #expect(DecideDiet.strictestAsking(settings, engine: engine, vocabulary: vocabulary) == nil)
        }

        /// A made-up preset that is both adaptable and an allergy never asks,
        /// as the engine never asks for it, even when its `excludes` hold
        /// vegan's: vegan still asks.
        @Test func anAdaptableAllergyNeverAsks() throws {
            let vegan = try #require(vocabulary.restrictions.first { $0.id == "vegan" })
            let fields: [String: Any] = [
                "id": "made_up_allergy", "label": "Made-up allergy", "excludes": vegan.excludes + ["made_up_class"],
                "adaptableAllowed": true, "allergy": true, "disclosure": "",
            ]
            let madeUp = try JSONDecoder().decode(Restriction.self, from: JSONSerialization.data(withJSONObject: fields))
            var withMadeUp = vocabulary
            withMadeUp.restrictions.append(madeUp)
            #expect(DietModel(withMadeUp).presets.first { $0.id == madeUp.id }?.asks == false)
            let settings = RestrictionSettings(presets: ["vegan", madeUp.id])
            #expect(DecideDiet.strictestAsking(settings, engine: engine, vocabulary: withMadeUp)?.id == "vegan")
        }

        @Test func noAskNoLines() throws {
            let dish = try #require(catalogue.dishes.first)
            let lines = DecideDiet.askLines(
                nil, dish: dish, restrictions: RestrictionSettings(), engine: engine, vocabulary: vocabulary)
            #expect(lines.isEmpty)
        }

        @Test func aRemoveAskNamesEachItem() throws {
            let (dish, ask) = try #require(catalogue.dishes.lazy.compactMap { dish in
                dish.adaptable.first { $0.ask != DecideDiet.kitchenVersion && !$0.remove.isEmpty }.map { (dish, $0) }
            }.first)
            let lines = DecideDiet.askLines(
                ask, dish: dish, restrictions: RestrictionSettings(), engine: engine, vocabulary: vocabulary)
            #expect(lines.count == ask.remove.count)
            for line in lines {
                #expect(line.hasSuffix("Ask for it without."))
            }
        }

        @Test func aKitchenVersionAsksForTheRestrictionsVersion() throws {
            let (dish, ask) = try kitchenVersionAsk()
            let vegan = try #require(vocabulary.restrictions.first { $0.id == "vegan" })
            for settings in [RestrictionSettings(presets: ["vegan"]), RestrictionSettings(custom: [try typedSynonym(of: "vegan")])] {
                let lines = DecideDiet.askLines(ask, dish: dish, restrictions: settings, engine: engine, vocabulary: vocabulary)
                #expect(lines == [WSIEDietCopy.askVersion(restriction: vegan.label)], "\(settings)")
            }
        }

        /// With no resolved restriction that may ask, a kitchen version says
        /// nothing of its own: never "leave it off" for what only a kitchen
        /// can swap.
        @Test func aKitchenVersionWithNoAskingRestrictionGetsNoLine() throws {
            let (dish, ask) = try kitchenVersionAsk()
            let lines = DecideDiet.askLines(
                ask, dish: dish, restrictions: RestrictionSettings(custom: ["no such food at all"]),
                engine: engine, vocabulary: vocabulary)
            #expect(lines.isEmpty)
        }

        private func kitchenVersionAsk() throws -> (Dish, Dish.Adaptation) {
            try #require(catalogue.dishes.lazy.compactMap { dish in
                dish.adaptable.first { $0.ask == DecideDiet.kitchenVersion }.map { (dish, $0) }
            }.first)
        }

        /// A `synonyms.json` term for `preset` that is not its id or label.
        private func typedSynonym(of preset: String) throws -> String {
            let restriction = try #require(vocabulary.restrictions.first { $0.id == preset })
            let names = [restriction.id, restriction.label].map { $0.lowercased() }
            return try #require(vocabulary.synonyms.first { $0.preset == preset && !names.contains($0.term.lowercased()) }).term
        }
    }
}
#endif
