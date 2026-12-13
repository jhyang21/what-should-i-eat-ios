import Foundation

/// An `EngineConfig` value the engine's maths cannot take.
public struct EngineConfigError: Error, CustomStringConvertible, Sendable {
    /// One line per bad field: "tau must be > 0 (got 0.0)".
    public let problems: [String]
    public var description: String { "invalid engine config:\n" + problems.joined(separator: "\n") }
}

extension EngineConfig {
    /// Throws `EngineConfigError` naming every field outside its range.
    /// The ranges keep logs finite (a 0 likelihood or time constant), keep
    /// probabilities in [0, 1] and counts non-negative. A stop threshold
    /// above 1 is allowed: it switches that rule off. With `attributes`
    /// (the catalogue's attribute ids), refinement axes must name one.
    public func validate(attributes: Set<String>? = nil) throws {
        var bad: [String] = []
        func check(_ name: String, _ x: Double, _ rule: String, _ ok: (Double) -> Bool) {
            if !x.isFinite || !ok(x) { bad.append("\(name) must be \(rule) (got \(x))") }
        }
        func positive(_ name: String, _ x: Double) { check(name, x, "> 0") { $0 > 0 } }
        func nonNegative(_ name: String, _ x: Double) { check(name, x, ">= 0") { $0 >= 0 } }
        func unit(_ name: String, _ x: Double) { check(name, x, "in [0, 1]") { $0 >= 0 && $0 <= 1 } }
        func finite(_ name: String, _ x: Double) { check(name, x, "finite") { _ in true } }
        func count(_ name: String, _ n: Int, atLeast m: Int = 0) {
            if n < m { bad.append("\(name) must be >= \(m) (got \(n))") }
        }

        // Answer model.
        if let e = epsilon { check("epsilon", e, "in (0, 0.5)") { $0 > 0 && $0 < 0.5 } }
        positive("nu", nu)
        nonNegative("beta", beta)
        nonNegative("gamma", gamma)
        positive("tau", tau)

        // Prior.
        check("popularityFloor", popularityFloor, "in (0, 1]") { $0 > 0 && $0 <= 1 }
        finite("alpha", alpha)
        finite("wDow", wDow)
        unit("dowBrunchShare", dowBrunchShare)
        count("dowTreatMinPrice", dowTreatMinPrice)
        finite("wWeather", wWeather)
        nonNegative("lambdaRep", lambdaRep)
        positive("repDecayDays", repDecayDays)
        nonNegative("familyRepShare", familyRepShare)
        unit("favouriteRepSoftening", favouriteRepSoftening)
        nonNegative("lambdaShown", lambdaShown)
        positive("shownDecayHours", shownDecayHours)
        check("slotFloor", slotFloor, "in (0, 1]") { $0 > 0 && $0 <= 1 }
        count("slotBlendMinutes", slotBlendMinutes)
        if slots.isEmpty { bad.append("slots must not be empty") }
        for w in slots where !(0..<1440).contains(w.start) || !(0..<1440).contains(w.end) {
            bad.append("slots \(w.id) must start and end in 0..<1440 minutes (got \(w.start)-\(w.end))")
        }
        for (s, months) in seasonMonths.sorted(by: { $0.key < $1.key }) where months.contains(where: { !(1...12).contains($0) }) {
            bad.append("seasonMonths \(s) must hold months 1...12 (got \(months))")
        }

        // Questions and the stop rule.
        positive("secondsPair", secondsPair)
        positive("secondsTernary", secondsTernary)
        positive("secondsMulti", secondsMulti)
        check("tieBand", tieBand, "in [0, 1)") { $0 >= 0 && $0 < 1 }
        unit("openerRepeatFactor", openerRepeatFactor)
        count("cuisineGroups", cuisineGroups, atLeast: 1)
        unit("cuisineMinMass", cuisineMinMass)
        nonNegative("minQuestionGain", minQuestionGain)
        count("minQuestions", minQuestions)
        count("questionCap", questionCap, atLeast: minQuestions)
        nonNegative("stopTopMass", stopTopMass)
        check("stopTopRatio", stopTopRatio, ">= 1") { $0 >= 1 }
        nonNegative("stopDiverseMass", stopDiverseMass)
        nonNegative("stopMinScore", stopMinScore)

        // Alternatives and reasons.
        unit("mmrLambda", mmrLambda)
        unit("maxAltSimilarity", maxAltSimilarity)
        count("alternatives", alternatives)
        count("heldBackAlternatives", heldBackAlternatives)
        nonNegative("wildcardDays", wildcardDays)
        unit("wildcardMinMatch", wildcardMinMatch)
        unit("citeMinMatch", citeMinMatch)
        count("citeMax", citeMax)
        finite("reasonFavouriteScore", reasonFavouriteScore)
        finite("reasonSlotScale", reasonSlotScale)
        unit("reasonSlotMinFit", reasonSlotMinFit)
        finite("reasonWhileScore", reasonWhileScore)
        count("contrastMinDelta", contrastMinDelta, atLeast: 1)
        if text.weekdays.count != 7 { bad.append("text.weekdays must name 7 days, Sunday first (got \(text.weekdays.count))") }
        let sw = [("attributes", similarity.attributes), ("cuisine", similarity.cuisine),
                  ("format", similarity.format), ("protein", similarity.protein)]
        for (k, w) in sw { nonNegative("similarity.\(k)", w) }
        if sw.allSatisfy({ $0.1 == 0 }) { bad.append("similarity weights must not all be 0") }

        // Refinement.
        let directional = Set(Refinement.Kind.allCases.map(\.rawValue)).subtracting(["notThis", "moreLike"])
        if Set(refineAxes.keys) != directional {
            bad.append("refineAxes must have exactly the keys \(directional.sorted()) (got \(refineAxes.keys.sorted()))")
        }
        if let attributes {
            for (k, a) in refineAxes.sorted(by: { $0.key < $1.key }) where !attributes.contains(a.attribute) {
                bad.append("refineAxes \(k) must name a catalogue attribute (got \(a.attribute))")
            }
        }
        nonNegative("notThisPenalty", notThisPenalty)
        // Above 0 so log(yes) stays finite; below 0.5 so a match still
        // counts for the refinement, as for epsilon.
        check("refineEpsilon", refineEpsilon, "in (0, 0.5)") { $0 > 0 && $0 < 0.5 }
        positive("refineSlope", refineSlope)
        check("refineWorseFactor", refineWorseFactor, "in (0, 1]") { $0 > 0 && $0 <= 1 }
        nonNegative("moreLikeEta", moreLikeEta)
        unit("moreLikeMaxSimilarity", moreLikeMaxSimilarity)

        // Instant mode.
        positive("instantTemperature", instantTemperature)
        count("instantTop", instantTop, atLeast: 1)
        count("instantRecentDishes", instantRecentDishes)
        nonNegative("instantFamilyHours", instantFamilyHours)

        // Learning.
        positive("decayDays", decayDays)
        for (k, r) in signals.sorted(by: { $0.key < $1.key }) { finite("signals.\(k)", r) }
        positive("n0", n0)
        nonNegative("impressionWeight", impressionWeight)
        count("attributeBucketWidth", attributeBucketWidth)
        for (k, w) in personalGroupWeights.sorted(by: { $0.key < $1.key }) { nonNegative("personalGroupWeights.\(k)", w) }
        finite("wPersonalFeatures", wPersonalFeatures)
        finite("wPersonalDish", wPersonalDish)
        nonNegative("personalClip", personalClip)
        nonNegative("rejectFeatureWeight", rejectFeatureWeight)
        count("historyMax", historyMax)
        nonNegative("historyDays", historyDays)
        count("favouriteEaten", favouriteEaten, atLeast: 1)
        nonNegative("whileDays", whileDays)

        if !bad.isEmpty { throw EngineConfigError(problems: bad) }
    }
}
