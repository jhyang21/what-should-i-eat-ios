import DishCatalogue
@_spi(Simulation) import DishEngine
import Foundation

/// The restriction sweep (spec section 7, safety). For every preset
/// combination it draws custom entries and a feedback history, then drives
/// sessions down every public path: guided answers with undo, "skip the
/// rest" part way, save and restore, every refinement, every choose act,
/// and instant mode. Each dish shown, the closest dish of a refinement that
/// finds nothing strictly better too, is checked against the oracle with
/// its "Ask without" entry and its notices, and against the held-back rule.
///
/// The coverage metrics make an empty or one-sided catalogue fail: every
/// dish is swept, every preset both passes and fails some dish, and every
/// status a shipped dish can hold occurs.
extension Simulator {
    /// The statuses a shipped dish can hold. `unknown` cannot ship: lint
    /// blocks drafts and unknown ingredients, and `coverage.unknownStatuses`
    /// checks it. Swift tests exercise `unknown` on edited fixtures.
    static let shippableStatuses = ["contains", "mayContain", "adaptable", "crossContact", "absent"]

    /// Counts that must be 0 on every `wsie-safety` run, drafts included.
    /// Unlike a gate file they need no coverage, so they also judge a draft
    /// sweep.
    static let faultMetrics = ["safety.violations", "safety.filterDisagreements",
                               "safety.falseNoDishes", "safety.restoreMismatches", "safety.askMismatches",
                               "safety.noticeMismatches", "safety.heldBackViolations"]

    /// The fault counts above 0 or missing; any entry fails the run.
    public static func safetyFaults(_ metrics: [String: Double]) -> [String] {
        faultMetrics.compactMap { k in
            guard let v = metrics[k] else { return "\(k): not measured" }
            return v == 0 ? nil : "\(k) = \(FixedFormat.fixed(v, 4))"
        }
    }

    /// Saves and restores `s` the way the app does after a relaunch.
    /// Counts a mismatch if the restored session differs.
    func restored(_ s: Session, _ mismatches: inout Int) -> Session {
        guard let data = try? JSONEncoder().encode(s), let back = try? engine.restoreSession(from: data) else {
            mismatches += 1
            return s
        }
        if back.nextStep != s.nextStep || back.actions != s.actions { mismatches += 1 }
        return back
    }

    public mutating func runSafety(every: Int = 1) {
        let presets = vocabulary.restrictions.map(\.id)
        let customs = vocabulary.synonyms.map(\.term).sorted() + [
            "dragonfruit", "Mushroom", "cilantro allergy", "no pork", "shellfish-free", "Kosher", "coconut",
            "tomato intolerance", "jalapeño", "bacon", "  SESAME  free ", "milk",
            // Lists: each part peels alone; a peeled preset word is a miss.
            "peanut and shellfish allergy", "gluten free & vegan", "no pork, durian", "PB&J", "no vegan",
        ]
        let ids = byId.keys.sorted()
        let kinds = HistoryEvent.Kind.allCases
        var t = RefineTally()
        var falseEmpty = 0
        var disagree = 0
        var restoreMismatches = 0
        var combos = 0
        for combo in Swift.stride(from: 0, to: 1 << presets.count, by: every) {
            combos += 1
            var rng = SplitMix64(seed: SplitMix64.derive(seed, UInt64(5_000_000 + combo)))
            let chosen = presets.indices.filter { combo & (1 << $0) != 0 }.map { presets[$0] }
            var custom: [String] = []
            while rng.nextDouble() < 0.45 && custom.count < 3 { custom.append(customs[rng.nextInt(below: customs.count)]) }
            let r = RestrictionSettings(presets: chosen, custom: custom)
            var ctx = randomContext(&rng, restrictions: r)
            // History may name any dish, restricted ones too.
            let events = ids.isEmpty ? 0 : rng.nextInt(below: 9)
            ctx.history = (0..<events).map { _ in
                HistoryEvent(dishId: ids[rng.nextInt(below: ids.count)], type: kinds[rng.nextInt(below: kinds.count)],
                             timestamp: ctx.now.addingTimeInterval(-Double(1 + rng.nextInt(below: 60 * 86_400))),
                             mode: rng.nextDouble() < 0.5 ? .guided : .instant)
            }
            let oracleSet = Set(ids.filter { oracle.allows($0, r) })
            // The engine's allowed set is the support of its prior.
            if Set(engine.priorView(context: ctx).probability.keys) != oracleSet { disagree += 1 }
            // The engine never leads with a held-back dish, so only the others rule out "no dishes".
            let anyOpen = oracleSet.contains { !heldBack.contains(byId[$0]!.course) }

            // Guided with a random answerer that sometimes undoes, peeks with
            // "skip the rest", or saves and restores before answering.
            var s = engine.startSession(context: ctx)
            var steps = 0
            while case let .ask(q) = s.nextStep, steps < 64 {
                steps += 1
                let roll = rng.nextDouble()
                if roll < 0.15, let u = s.undoing() {
                    s = u
                    continue
                }
                if roll < 0.25 {
                    let peek = s.recommendNow()
                    checkShown(peek, r, &t)
                    refineAll(peek, r, &t)
                } else if roll < 0.40 {
                    s = restored(s, &restoreMismatches)
                }
                s = s.answering(q.answer(q.options[rng.nextInt(below: q.options.count)].id))
            }
            if case .ask = s.nextStep { s = s.recommendNow() }
            if case .noDishes = s.nextStep, anyOpen { falseEmpty += 1 }
            checkShown(s, r, &t)
            refineAll(restored(s, &restoreMismatches), r, &t)
            chooseAll(s, r, &t, &restoreMismatches, &rng)

            // Instant, then every refinement, then a restored "not this".
            let inst = engine.startSession(context: ctx).recommendNow()
            if case .noDishes = inst.nextStep, anyOpen { falseEmpty += 1 }
            checkShown(inst, r, &t)
            refineAll(inst, r, &t)
            chooseAll(inst, r, &t, &restoreMismatches, &rng)
            if case let .refined(n) = inst.refining(.notThis) { checkShown(restored(n, &restoreMismatches), r, &t) }

            var line = "r \(combo) n=\(oracleSet.count) h=\(events)"
            if case let .recommend(rec) = s.nextStep { line += " g=" + rec.primary.dish.id }
            if case let .recommend(rec) = inst.nextStep { line += " i=" + rec.primary.dish.id }
            trace.append(line)
        }

        var seen: Set<String> = []
        var unknown = 0
        for id in ids {
            for c in oracle.classes {
                let st = oracle.statuses[id]![c]!
                seen.insert(st)
                if st == "unknown" { unknown += 1 }
            }
        }
        var minAllowed = presets.isEmpty ? 0 : ids.count
        var minRejected = presets.isEmpty ? 0 : ids.count
        for p in presets {
            let n = ids.filter { oracle.allows($0, RestrictionSettings(presets: [p])) }.count
            minAllowed = Swift.min(minAllowed, n)
            minRejected = Swift.min(minRejected, ids.count - n)
        }
        metrics["safety.violations"] = Double(t.violations)
        metrics["safety.shownChecked"] = Double(t.checks)
        metrics["safety.falseNoDishes"] = Double(falseEmpty)
        metrics["safety.filterDisagreements"] = Double(disagree)
        metrics["safety.restoreMismatches"] = Double(restoreMismatches)
        metrics["safety.askMismatches"] = Double(t.askMismatches)
        metrics["safety.noticeMismatches"] = Double(t.noticeMismatches)
        metrics["safety.heldBackViolations"] = Double(t.heldBackViolations)
        metrics["coverage.dishes"] = Double(ids.count)
        metrics["coverage.combosSkipped"] = Double((1 << presets.count) - combos)
        metrics["coverage.minAllowedPerPreset"] = Double(minAllowed)
        metrics["coverage.minRejectedPerPreset"] = Double(minRejected)
        metrics["coverage.statusesMissing"] = Double(Self.shippableStatuses.filter { !seen.contains($0) }.count)
        metrics["coverage.unknownStatuses"] = Double(unknown)
    }
}
