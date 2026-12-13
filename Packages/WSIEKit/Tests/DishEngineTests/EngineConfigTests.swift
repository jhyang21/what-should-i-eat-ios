import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// `EngineConfig.validate()` names every field outside its range, and an
/// engine never starts on such a config.
@Suite struct EngineConfigTests {
    typealias Break = (field: String, set: @Sendable (inout EngineConfig) -> Void)

    @Test func theDefaultConfigIsValid() throws {
        try EngineConfig.default.validate(attributes: Set(Fixture.catalogue.vocabulary.attributes.map(\.id)))
    }

    @Test func refineAxesNameCatalogueAttributes() {
        var c = EngineConfig()
        c.refineAxes["lighter"] = RefineAxis("richness", lower: true)
        #expect(throws: EngineConfigError.self) { _ = try Engine(catalogue: Fixture.catalogue, config: c) }
    }

    /// One bad value per bound. Each must fail with its field named.
    static let breaks: [Break] = [
        ("epsilon", { $0.epsilon = 0 }), ("epsilon", { $0.epsilon = 0.5 }), ("epsilon", { $0.epsilon = .nan }),
        ("nu", { $0.nu = 0 }), ("beta", { $0.beta = -1 }), ("gamma", { $0.gamma = -0.1 }),
        ("tau", { $0.tau = 0 }), ("tau", { $0.tau = .infinity }),
        ("popularityFloor", { $0.popularityFloor = 0 }), ("popularityFloor", { $0.popularityFloor = 1.5 }),
        ("alpha", { $0.alpha = .nan }), ("wDow", { $0.wDow = .infinity }),
        ("dowBrunchShare", { $0.dowBrunchShare = 1.1 }), ("wWeather", { $0.wWeather = .nan }),
        ("lambdaRep", { $0.lambdaRep = -1 }), ("repDecayDays", { $0.repDecayDays = 0 }),
        ("familyRepShare", { $0.familyRepShare = -0.5 }), ("favouriteRepSoftening", { $0.favouriteRepSoftening = 2 }),
        ("lambdaShown", { $0.lambdaShown = -1 }), ("shownDecayHours", { $0.shownDecayHours = 0 }),
        ("slotFloor", { $0.slotFloor = 0 }), ("slotBlendMinutes", { $0.slotBlendMinutes = -1 }),
        ("slots", { $0.slots = [] }), ("slots", { $0.slots[0].end = 1440 }),
        ("seasonMonths", { $0.seasonMonths["winter"] = [13] }),
        ("secondsPair", { $0.secondsPair = 0 }), ("secondsTernary", { $0.secondsTernary = -1 }),
        ("secondsMulti", { $0.secondsMulti = .nan }),
        ("tieBand", { $0.tieBand = 1 }), ("tieBand", { $0.tieBand = -0.01 }),
        ("openerRepeatFactor", { $0.openerRepeatFactor = 1.5 }), ("cuisineGroups", { $0.cuisineGroups = 0 }),
        ("cuisineMinMass", { $0.cuisineMinMass = -0.1 }), ("minQuestionGain", { $0.minQuestionGain = -1e-9 }),
        ("minQuestions", { $0.minQuestions = -1 }), ("questionCap", { $0.questionCap = 1 }),
        ("stopTopMass", { $0.stopTopMass = -1 }), ("stopTopRatio", { $0.stopTopRatio = 0.9 }),
        ("stopDiverseMass", { $0.stopDiverseMass = .nan }), ("stopMinScore", { $0.stopMinScore = -1 }),
        ("mmrLambda", { $0.mmrLambda = 1.1 }), ("maxAltSimilarity", { $0.maxAltSimilarity = -0.1 }),
        ("alternatives", { $0.alternatives = -1 }), ("heldBackAlternatives", { $0.heldBackAlternatives = -1 }),
        ("wildcardDays", { $0.wildcardDays = -1 }), ("wildcardMinMatch", { $0.wildcardMinMatch = 2 }),
        ("citeMinMatch", { $0.citeMinMatch = -1 }), ("citeMax", { $0.citeMax = -1 }),
        ("reasonFavouriteScore", { $0.reasonFavouriteScore = .nan }), ("reasonSlotScale", { $0.reasonSlotScale = .infinity }),
        ("reasonSlotMinFit", { $0.reasonSlotMinFit = 1.5 }), ("reasonWhileScore", { $0.reasonWhileScore = .nan }),
        ("contrastMinDelta", { $0.contrastMinDelta = 0 }), ("text.weekdays", { $0.text.weekdays.removeLast() }),
        ("dowTreatMinPrice", { $0.dowTreatMinPrice = -1 }), ("refineAxes", { $0.refineAxes["warmer"] = nil }),
        ("similarity.cuisine", { $0.similarity.cuisine = -1 }),
        ("similarity weights", { $0.similarity = SimilarityWeights(attributes: 0, cuisine: 0, format: 0, protein: 0) }),
        ("notThisPenalty", { $0.notThisPenalty = -1 }), ("refineEpsilon", { $0.refineEpsilon = 1 }),
        ("refineEpsilon", { $0.refineEpsilon = 0 }), ("refineEpsilon", { $0.refineEpsilon = 0.5 }),
        ("refineSlope", { $0.refineSlope = 0 }), ("refineWorseFactor", { $0.refineWorseFactor = 1.5 }),
        ("refineWorseFactor", { $0.refineWorseFactor = 0 }),
        ("moreLikeEta", { $0.moreLikeEta = -1 }), ("moreLikeMaxSimilarity", { $0.moreLikeMaxSimilarity = 2 }),
        ("instantTemperature", { $0.instantTemperature = 0 }), ("instantTop", { $0.instantTop = 0 }),
        ("instantRecentDishes", { $0.instantRecentDishes = -1 }), ("instantFamilyHours", { $0.instantFamilyHours = -1 }),
        ("decayDays", { $0.decayDays = 0 }), ("signals.rejected", { $0.signals["rejected"] = .nan }),
        ("n0", { $0.n0 = 0 }), ("impressionWeight", { $0.impressionWeight = -0.1 }),
        ("attributeBucketWidth", { $0.attributeBucketWidth = -1 }),
        ("personalGroupWeights.cuisine", { $0.personalGroupWeights["cuisine"] = -0.4 }),
        ("wPersonalFeatures", { $0.wPersonalFeatures = .nan }), ("wPersonalDish", { $0.wPersonalDish = .infinity }),
        ("personalClip", { $0.personalClip = -1 }), ("rejectFeatureWeight", { $0.rejectFeatureWeight = -0.3 }),
        ("historyMax", { $0.historyMax = -1 }), ("historyDays", { $0.historyDays = -1 }),
        ("favouriteEaten", { $0.favouriteEaten = 0 }), ("whileDays", { $0.whileDays = -1 }),
    ]

    @Test func everyBoundIsChecked() {
        for (k, b) in Self.breaks.enumerated() {
            var c = EngineConfig()
            b.set(&c)
            do {
                try c.validate()
                Issue.record("break \(k) (\(b.field)) passed")
            } catch let e as EngineConfigError {
                #expect(e.problems.count == 1, "break \(k): \(e.problems)")
                #expect(e.problems.allSatisfy { $0.hasPrefix(b.field + " ") }, "break \(k): \(e.problems)")
            } catch {
                Issue.record("break \(k): \(error)")
            }
        }
    }

    /// Every stored field of the config has a bound in `breaks`, so a new
    /// field cannot skip validation unseen.
    @Test func everyFieldHasABound() {
        let fields = Set(Mirror(reflecting: EngineConfig()).children.compactMap(\.label))
        let covered = Set(Self.breaks.map { String($0.field.prefix { $0 != "." && $0 != " " }) })
        #expect(fields.subtracting(covered).sorted() == [], "fields with no bound")
    }

    @Test func badValuesAreAllNamedAndNoEngineStarts() {
        var c = EngineConfig()
        c.tau = 0
        c.questionCap = -1
        #expect(throws: EngineConfigError.self) { _ = try Engine(catalogue: Fixture.catalogue, config: c) }
        do {
            try c.validate()
        } catch let e as EngineConfigError {
            #expect(e.problems.map { String($0.prefix { $0 != " " }) } == ["tau", "questionCap"])
        } catch {
            Issue.record("\(error)")
        }
    }

    /// A stop threshold above 1 switches its rule off; that stays legal.
    @Test func stopRulesCanBeSwitchedOff() throws {
        var c = EngineConfig()
        c.stopTopMass = 2
        c.stopDiverseMass = 2
        try c.validate()
    }
}
