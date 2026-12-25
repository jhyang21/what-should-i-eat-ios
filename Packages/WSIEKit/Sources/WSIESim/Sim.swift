import DishCatalogue
@_spi(Simulation) import DishEngine
import Foundation

/// The offline evaluation (spec section 7). Every run writes trace lines;
/// the same seed must give the same bytes on every platform. The quality
/// runs answer through the engine's own match tables and score with its
/// Similarity, so they are a regression trace, not a measure of quality.
public struct Simulator {
    let engine: Engine
    let vocabulary: Vocabulary
    let oracle: Oracle
    let families: [String: String]
    let features: [String: SimilarityFeatures]
    let byId: [String: Dish]
    let questions: [String: Question]
    let heldBack: Set<String>
    let seed: UInt64
    public internal(set) var trace: [String] = []
    public internal(set) var metrics: [String: Double] = [:]

    /// With the default engine config.
    public init(catalogue: Catalogue, seed: UInt64) {
        self.init(catalogue, engine: Engine(catalogue: catalogue), seed: seed)
    }

    /// Throws `EngineConfigError` for a config the engine cannot take.
    public init(catalogue: Catalogue, config: EngineConfig, seed: UInt64) throws {
        self.init(catalogue, engine: try Engine(catalogue: catalogue, config: config), seed: seed)
    }

    init(_ catalogue: Catalogue, engine: Engine, seed: UInt64) {
        self.engine = engine
        vocabulary = catalogue.vocabulary
        oracle = Oracle(catalogue.vocabulary, dishes: catalogue.dishes)
        families = catalogue.vocabulary.cuisineFamilyMap
        var f: [String: SimilarityFeatures] = [:]
        var b: [String: Dish] = [:]
        for d in catalogue.dishes {
            f[d.id] = SimilarityFeatures(d, attributes: catalogue.vocabulary.attributes)
            b[d.id] = d
        }
        features = f
        byId = b
        var q: [String: Question] = [:]
        for x in catalogue.vocabulary.questions { q[x.id] = x }
        questions = q
        heldBack = Set(catalogue.vocabulary.heldBack)
        self.seed = seed
    }

    func sim(_ a: String, _ b: String) -> Double {
        Similarity.of(features[a]!, features[b]!, weights: engine.config.similarity)
    }

    func fixed(_ x: Double) -> String { FixedFormat.fixed(x, 4) }

    static let zones = [0, -5, -8, 1, 9].map { TimeZone(secondsFromGMT: $0 * 3600)! }

    /// A random moment in 2026 in one of a few fixed-offset zones.
    func randomContext(_ rng: inout SplitMix64, restrictions: RestrictionSettings = .init(),
                       history: [HistoryEvent] = [], at: Date? = nil, zone: TimeZone? = nil) -> SessionContext {
        let day = rng.nextInt(below: 365)
        let minute = rng.nextInt(below: 1440)
        let now = at ?? Date(timeIntervalSince1970: Double((20_454 + day) * 86_400 + minute * 60))
        let tz = zone ?? Simulator.zones[rng.nextInt(below: Simulator.zones.count)]
        let region = Region(hemisphere: rng.nextDouble() < 0.15 ? .south : .north)
        return SessionContext(restrictions: restrictions, now: now, timeZone: tz, region: region,
                              history: history, seed: rng.next())
    }

    func draw(_ p: [String: Double], _ rng: inout SplitMix64, weight: (Dish) -> Double = { _ in 1 }) -> Dish? {
        let ids = p.keys.sorted()
        var w: [Double] = []
        var total = 0.0
        for id in ids {
            let x = p[id]! * weight(byId[id]!)
            w.append(x)
            total += x
        }
        guard total > 0 else { return nil }
        let r = rng.nextDouble() * total
        var acc = 0.0
        for (k, id) in ids.enumerated() {
            acc += w[k]
            if r < acc { return byId[id] }
        }
        return byId[ids[ids.count - 1]]
    }

    func shown(_ r: Recommendation) -> [String] { ([r.primary] + r.alternatives).map(\.dish.id) }

    /// Runs the guided questions with a simulated user; returns the final
    /// session and the answers given.
    func guided(_ ctx: SessionContext, _ user: inout SimUser) -> (Session, [String]) {
        var s = engine.startSession(context: ctx)
        var answers: [String] = []
        while case let .ask(q) = s.nextStep {
            let o = user.answer(q, families: families)
            answers.append(q.question.id + ":" + o)
            s = s.answering(q.answer(o))
        }
        return (s, answers)
    }

    /// m(d) of a cited answer, worked out here from the question data.
    func citedMatch(_ c: Citation, _ d: Dish) -> Double? {
        guard let q = questions[c.questionId], let o = q.options.first(where: { $0.id == c.optionId }) else { return nil }
        if let m = o.match { return m.evaluate(d, families: families) }
        if o.role == .no, let y = q.options.first(where: { $0.role == .yes })?.match {
            return 1 - y.evaluate(d, families: families)
        }
        return nil
    }

    func citedPhrase(_ c: Citation) -> String? {
        questions[c.questionId]?.options.first { $0.id == c.optionId }?.reasonPhrase
    }

    // MARK: Guided accuracy, alternatives, reasons, refinement

    struct RefineTally {
        var possible = 0
        var strict = 0
        var notThisReshown = 0
        var violations = 0
        var checks = 0
        /// A shown dish whose "Ask without" entry differs from the oracle's.
        var askMismatches = 0
        /// A shown dish whose notices differ from the oracle's.
        var noticeMismatches = 0
        /// A held-back dish as the engine's own primary, more than one
        /// held-back alternative, or one whose course no answer admits.
        var heldBackViolations = 0
    }

    /// The held-back courses the session's answers admit, read from
    /// `questions.json` without the engine (spec section 3, "Held-back
    /// courses").
    func admitted(_ s: Session) -> Set<String> {
        var out: Set<String> = []
        for case let .answer(a) in s.actions {
            let opt = questions[a.questionId]?.options.first { $0.id == a.optionId }
            out.formUnion(heldBack.intersection(opt?.admits ?? []))
        }
        return out
    }

    static let directional: [(Refinement, String, Bool)] = [
        (.lighter, "rich", true), (.cheaper, "price", true), (.lessSpicy, "spice", true), (.warmer, "temp", false),
    ]

    /// One shown dish against the oracle: allowed, its ask and its notices.
    func checkPick(_ pick: DishPick, _ r: RestrictionSettings, _ t: inout RefineTally) {
        t.checks += 1
        if !oracle.allows(pick.dish.id, r) { t.violations += 1 }
        if pick.ask != oracle.askEntry(pick.dish.id, r) { t.askMismatches += 1 }
        if pick.notices != oracle.notices(pick.dish.id, r) { t.noticeMismatches += 1 }
    }

    /// The dish the session's last act chose to lead, if that act was a
    /// choose. Only then is the primary the diner's own pick, which may be
    /// held back (spec section 3, "Held-back courses"); any later act ends
    /// it. The restriction checks exempt nothing.
    static func chosenLead(_ s: Session) -> String? {
        if case let .choose(id)? = s.actions.last { return id }
        return nil
    }

    func checkShown(_ s: Session, _ r: RestrictionSettings, _ t: inout RefineTally) {
        guard case let .recommend(rec) = s.nextStep else { return }
        for pick in [rec.primary] + rec.alternatives { checkPick(pick, r, &t) }
        let held = rec.alternatives.map(\.dish.course).filter(heldBack.contains)
        let admitted = admitted(s)
        let enginePrimary = Simulator.chosenLead(s) != rec.primary.dish.id
        if (enginePrimary && heldBack.contains(rec.primary.dish.course)) || held.count > engine.config.heldBackAlternatives
            || !held.allSatisfy(admitted.contains) {
            t.heldBackViolations += 1
        }
    }

    /// Every choose act on a finished session: each alternative, then one
    /// dish drawn from the whole catalogue, which leads when the session
    /// may show it and gives nil otherwise. Each is checked and followed by
    /// "not this", which hands the lead back to the engine. The drawn dish
    /// is also saved and restored; a restore replays every act, so one per
    /// session keeps the sweep's time down.
    func chooseAll(_ s: Session, _ r: RestrictionSettings, _ t: inout RefineTally, _ mismatches: inout Int,
                   _ rng: inout SplitMix64) {
        guard case let .recommend(rec) = s.nextStep else { return }
        let ids = byId.keys.sorted()
        var tries = rec.alternatives.map(\.dish.id)
        if !ids.isEmpty { tries.append(ids[rng.nextInt(below: ids.count)]) }
        for (n, id) in tries.enumerated() {
            guard let c = s.choosing(id) else { continue }
            checkShown(n == tries.count - 1 ? restored(c, &mismatches) : c, r, &t)
            if case let .refined(next) = c.refining(.notThis) { checkShown(next, r, &t) }
        }
    }

    /// Every refinement on a finished session, plus a chain of "not this".
    func refineAll(_ s: Session, _ r: RestrictionSettings, _ t: inout RefineTally) {
        guard case let .recommend(rec) = s.nextStep else { return }
        let star = rec.primary.dish
        // The engine never leads with a held-back course, so it cannot be the
        // refined pick or the closest one.
        let allowed = byId.keys.sorted().filter { oracle.allows($0, r) && !heldBack.contains(byId[$0]!.course) }
        for (op, attr, lower) in Simulator.directional {
            let x = star.attr[attr] ?? 0
            let better = allowed.contains { id in
                let y = byId[id]!.attr[attr] ?? 0
                return id != star.id && (lower ? y < x : y > x)
            }
            if better { t.possible += 1 }
            switch s.refining(op) {
            case let .refined(n):
                checkShown(n, r, &t)
                if better, case let .recommend(nr) = n.nextStep {
                    let y = nr.primary.dish.attr[attr] ?? 0
                    if lower ? y < x : y > x { t.strict += 1 }
                }
            case let .noStrictImprovement(closest):
                if let c = closest {
                    checkPick(c, r, &t)
                    if heldBack.contains(c.dish.course) { t.heldBackViolations += 1 }
                }
            }
        }
        if case let .refined(n) = s.refining(.moreLike) { checkShown(n, r, &t) }
        var cur = s
        var gone: [String] = []
        for _ in 0..<3 {
            guard case let .recommend(cr) = cur.nextStep, case let .refined(n) = cur.refining(.notThis) else { break }
            gone.append(cr.primary.dish.id)
            cur = n
            checkShown(cur, r, &t)
            if case let .recommend(nr) = cur.nextStep, shown(nr).contains(where: gone.contains) {
                t.notThisReshown += 1
            }
        }
        if case let .refined(n) = cur.refining(.lighter) {
            checkShown(n, r, &t)
            if case let .recommend(nr) = n.nextStep, shown(nr).contains(where: gone.contains) { t.notThisReshown += 1 }
        }
    }

    public mutating func runGuided(users: Int) {
        var questionsAsked: [Int] = []
        var hit = [0.05: 0, 0.15: 0, 0.25: 0]
        var anyHit = [0.05: 0, 0.15: 0, 0.25: 0]
        var count = [0.05: 0, 0.15: 0, 0.25: 0]
        var nearDup = 0
        var pairSims: [Double] = []
        var cites = 0
        var badCites = 0
        var repeatedPhrases = 0
        var tally = RefineTally()
        let noRestrictions = RestrictionSettings()
        for u in 0..<users {
            var rng = SplitMix64(seed: SplitMix64.derive(seed, UInt64(u)))
            let eps = [0.05, 0.15, 0.25][u % 3]
            let ctx = randomContext(&rng)
            guard let t = draw(engine.priorView(context: ctx).probability, &rng) else { continue }
            var user = SimUser(target: t, epsilon: eps, rng: &rng, attributes: vocabulary.attributes)
            let (s, answers) = guided(ctx, &user)
            guard case let .recommend(rec) = s.nextStep else {
                trace.append("g \(u) \(t.id) none")
                continue
            }
            let ids = shown(rec)
            questionsAsked.append(answers.count)
            count[eps]! += 1
            let h = sim(ids[0], t.id) >= 0.8
            let any = ids.contains { sim($0, t.id) >= 0.8 }
            if h { hit[eps]! += 1 }
            if any { anyHit[eps]! += 1 }
            for a in ids.indices {
                for b in ids.indices where a < b {
                    let x = sim(ids[a], ids[b])
                    pairSims.append(x)
                    if x > engine.config.maxAltSimilarity { nearDup += 1 }
                }
            }
            for p in [rec.primary] + rec.alternatives {
                let phrases = p.citations.compactMap { citedPhrase($0).map(UnicodeText.caseFold) }
                if Set(phrases).count < phrases.count { repeatedPhrases += 1 }
                for c in p.citations {
                    cites += 1
                    if (citedMatch(c, p.dish) ?? 0) < engine.config.citeMinMatch { badCites += 1 }
                }
            }
            refineAll(s, noRestrictions, &tally)
            trace.append("g \(u) e=\(fixed(eps)) t=\(t.id) \(answers.joined(separator: ",")) -> \(ids.joined(separator: ",")) hit=\(h ? 1 : 0) why=\(rec.primary.reason)")
        }
        let sorted = questionsAsked.sorted()
        metrics["questions.median"] = Double(sorted.isEmpty ? 0 : sorted[(sorted.count - 1) / 2])
        metrics["questions.max"] = Double(sorted.last ?? 0)
        metrics["questions.p90"] = Double(sorted.isEmpty ? 0 : sorted[Swift.min(sorted.count - 1, Int(Double(sorted.count) * 0.9))])
        for e in [0.05, 0.15, 0.25] {
            let n = Double(Swift.max(count[e]!, 1))
            metrics["accuracy.primary.eps\(Int(e * 100))"] = Double(hit[e]!) / n
            metrics["accuracy.any.eps\(Int(e * 100))"] = Double(anyHit[e]!) / n
        }
        metrics["alternatives.nearDuplicatePairs"] = Double(nearDup)
        metrics["alternatives.meanPairSimilarity"] = pairSims.isEmpty ? 0 : pairSims.reduce(0, +) / Double(pairSims.count)
        metrics["reasons.citationsWithStrongMatch"] = cites == 0 ? 1 : Double(cites - badCites) / Double(cites)
        metrics["reasons.repeatedPhrase"] = Double(repeatedPhrases)
        metrics["refine.strictlyBetterWhenPossible"] = tally.possible == 0 ? 1 : Double(tally.strict) / Double(tally.possible)
        metrics["refine.notThisReshown"] = Double(tally.notThisReshown)
    }

    // MARK: Instant mode

    public mutating func runInstant(users: Int, picks: Int = 20) {
        var sameDish = 0
        var sameFamily = 0
        var distinct: [Int] = []
        var fits = 0
        var total = 0
        for u in 0..<users {
            var rng = SplitMix64(seed: SplitMix64.derive(seed, UInt64(2_000_000 + u)))
            let start = randomContext(&rng)
            var now = start.now
            var history: [HistoryEvent] = []
            var got: [(id: String, at: Date)] = []
            for k in 0..<picks {
                let local = LocalTime(now, start.timeZone)
                let ctx = SessionContext(now: now, timeZone: start.timeZone, region: start.region, history: history,
                                         seed: SplitMix64.seed(day: local.dayNumber, counter: k))
                guard case let .recommend(rec) = engine.startSession(context: ctx).recommendNow().nextStep else { break }
                let id = rec.primary.dish.id
                if got.suffix(3).contains(where: { $0.id == id }) { sameDish += 1 }
                let fam = rec.primary.dish.family
                if got.contains(where: { now.timeIntervalSince($0.at) < 24 * 3600 && byId[$0.id]!.family == fam }) {
                    sameFamily += 1
                }
                if (engine.priorView(context: ctx).slotFit[id] ?? 0) >= 0.5 { fits += 1 }
                total += 1
                got.append((id, now))
                history.append(HistoryEvent(dishId: id, type: .impression, timestamp: now, mode: .instant))
                trace.append("i \(u) \(k) \(local.minuteOfDay) \(id)")
                now = now.addingTimeInterval(Double(2 * 3600 + rng.nextInt(below: 6 * 3600)))
            }
            distinct.append(Set(got.map(\.id)).count)
        }
        metrics["instant.sameDishWithin3"] = Double(sameDish)
        metrics["instant.sameFamilyWithin24h"] = Double(sameFamily)
        metrics["instant.meanDistinctPer20"] = distinct.isEmpty ? 0 : Double(distinct.reduce(0, +)) / Double(distinct.count)
        metrics["instant.slotFitShare"] = total == 0 ? 0 : Double(fits) / Double(total)
    }

    // MARK: Learning

    public mutating func runLearning(users: Int, sessions: Int = 10, trials: Int = 5) {
        let cuisines = vocabulary.cuisines.map(\.id)
        var withHits = 0
        var coldHits = 0
        var trialsRun = 0
        var offTop3 = 0
        var laterSessions = 0
        var priorLift = 0.0
        var eatenTargets = 0
        var keptRun = 0
        var keptWithHits = 0
        var keptColdHits = 0
        let signals: Set<HistoryEvent.Kind> = [.accepted, .confirmedEaten, .directions]
        for u in 0..<users {
            var rng = SplitMix64(seed: SplitMix64.derive(seed, UInt64(3_000_000 + u)))
            var taste: [String: Double] = [:]
            for c in cuisines { taste[c] = (rng.nextDouble() * 2 - 1) * 1.5 }
            func liking(_ d: Dish) -> Double {
                var s = 0.0
                for c in d.cuisines { s += taste[c] ?? 0 }
                return DMath.exp(s / Double(Swift.max(d.cuisines.count, 1)))
            }
            let first = randomContext(&rng)
            var now = first.now
            var history: [HistoryEvent] = []
            for k in 0..<sessions {
                let ctx = randomContext(&rng, history: history, at: now, zone: first.timeZone)
                var cold = ctx
                cold.history = []
                guard let t = draw(engine.priorView(context: cold).probability, &rng, weight: liking) else { continue }
                var user = SimUser(target: t, epsilon: 0.15, rng: &rng, attributes: vocabulary.attributes)
                let (s, _) = guided(ctx, &user)
                guard case let .recommend(rec) = s.nextStep else { continue }
                let ids = shown(rec)
                if k > 0 {
                    laterSessions += 1
                    var counts: [String: Int] = [:]
                    for e in history where e.type == .accepted { for c in byId[e.dishId]!.cuisines { counts[c, default: 0] += 1 } }
                    let top = counts.keys.sorted { counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : $0 < $1 }.prefix(3)
                    if ids.contains(where: { id in !byId[id]!.cuisines.contains(where: top.contains) }) { offTop3 += 1 }
                }
                for id in ids { history.append(HistoryEvent(dishId: id, type: .impression, timestamp: now)) }
                let later = now.addingTimeInterval(3600)
                if let liked = ids.first(where: { sim($0, t.id) >= 0.8 }) {
                    if liked != ids[0] { history.append(HistoryEvent(dishId: ids[0], type: .rejected, timestamp: later)) }
                    history.append(HistoryEvent(dishId: liked, type: .accepted, timestamp: later))
                    history.append(HistoryEvent(dishId: liked, type: .confirmedEaten, timestamp: later.addingTimeInterval(3600)))
                } else {
                    history.append(HistoryEvent(dishId: ids[0], type: .rejected, timestamp: later))
                }
                now = now.addingTimeInterval(Double(86_400 + rng.nextInt(below: 86_400)))
            }
            // Paired trials: the same moment, target and answers, with and
            // without the history.
            for _ in 0..<trials {
                let ctx = randomContext(&rng, history: history, at: now.addingTimeInterval(Double(rng.nextInt(below: 86_400))), zone: first.timeZone)
                var cold = ctx
                cold.history = []
                guard let t = draw(engine.priorView(context: cold).probability, &rng, weight: liking) else { continue }
                let userSeed = rng.next()
                var r1 = SplitMix64(seed: userSeed)
                var r2 = SplitMix64(seed: userSeed)
                var a = SimUser(target: t, epsilon: 0.15, rng: &r1, attributes: vocabulary.attributes)
                var b = SimUser(target: t, epsilon: 0.15, rng: &r2, attributes: vocabulary.attributes)
                let (sw, _) = guided(ctx, &a)
                let (sc, _) = guided(cold, &b)
                guard case let .recommend(rw) = sw.nextStep, case let .recommend(rc) = sc.nextStep else { continue }
                let hitW = sim(rw.primary.dish.id, t.id) >= 0.8
                let hitC = sim(rc.primary.dish.id, t.id) >= 0.8
                trace.append("l \(u) t=\(t.id) with=\(rw.primary.dish.id) cold=\(rc.primary.dish.id)")
                trialsRun += 1
                let pw = engine.priorView(context: ctx).probability[t.id] ?? 1e-9
                let pc = engine.priorView(context: cold).probability[t.id] ?? 1e-9
                priorLift += DMath.log(pw) - DMath.log(pc)
                if history.contains(where: { $0.dishId == t.id && $0.type == .confirmedEaten }) { eatenTargets += 1 }
                if hitW { withHits += 1 }
                if hitC { coldHits += 1 }
                // Kept: the target's family drew no accept, meal or
                // directions in the last 30 days, so a hit is not a repeat.
                let recent = history.contains {
                    signals.contains($0.type) && ctx.now.timeIntervalSince($0.timestamp) < 30 * 86_400
                        && byId[$0.dishId]!.family == t.family
                }
                if !recent {
                    keptRun += 1
                    if hitW { keptWithHits += 1 }
                    if hitC { keptColdHits += 1 }
                }
            }
        }
        // Over every paired trial, repeats included: a do-no-harm check,
        // not a measure of lift.
        metrics["learning.liftPoints"] = trialsRun == 0 ? 0 : 100 * Double(withHits - coldHits) / Double(trialsRun)
        metrics["learning.liftTrials"] = Double(trialsRun)
        metrics["learning.liftPointsKept"] = keptRun == 0 ? 0 : 100 * Double(keptWithHits - keptColdHits) / Double(keptRun)
        metrics["learning.liftTrialsKept"] = Double(keptRun)
        metrics["learning.priorLogLift"] = trialsRun == 0 ? 0 : priorLift / Double(trialsRun)
        metrics["learning.targetEatenBefore"] = trialsRun == 0 ? 0 : Double(eatenTargets) / Double(trialsRun)
        metrics["learning.offTop3Share"] = laterSessions == 0 ? 0 : Double(offTop3) / Double(laterSessions)
    }
}
