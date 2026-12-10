import DishCatalogue
@_spi(Simulation) import DishEngine
import Foundation

/// Writes the parity records. Every time is a whole number of seconds, so
/// `Date`'s reference-date storage round-trips it exactly; every Double is
/// written as its bit pattern (see `J.bits`).
struct Dumper {
    let catalogue: Catalogue
    let engine: Engine
    let vocabulary: Vocabulary
    let families: [String: String]
    let dishIds: [String]
    let byId: [String: Dish]
    let presetIds: [String]

    init(catalogue: Catalogue) {
        self.catalogue = catalogue
        engine = Engine(catalogue: catalogue, config: EngineConfig())
        vocabulary = catalogue.vocabulary
        families = catalogue.vocabulary.cuisineFamilyMap
        dishIds = catalogue.dishes.map(\.id).sorted()
        var b: [String: Dish] = [:]
        for d in catalogue.dishes { b[d.id] = d }
        byId = b
        presetIds = catalogue.vocabulary.restrictions.map(\.id)
    }

    /// '1' per dish id (sorted) in the set, else '0'.
    func bitString(_ ids: Set<String>) -> String {
        String(dishIds.map { ids.contains($0) ? Character("1") : Character("0") })
    }

    /// The numbers the Python loader must read the same way.
    func header(mode: String, seed: UInt64) -> String {
        var rows: [J] = []
        for id in dishIds {
            let d = byId[id]!
            rows.append(.o([
                ("id", .s(id)),
                ("popularity", .bits(d.popularity)),
                ("availability", .int(d.availability)),
                ("family", .s(d.family)),
                ("slots", .o(d.slots.keys.sorted().map { ($0, .bits(d.slots[$0]!)) })),
                ("seasons", d.seasons.map { s in .o(s.keys.sorted().map { ($0, .bits(s[$0]!)) }) } ?? .null),
                ("attr", .o(d.attr.keys.sorted().map { ($0, .int(d.attr[$0]!)) })),
            ]))
        }
        return J.o([("kind", .s("header")), ("mode", .s(mode)), ("seed", .s(String(seed))),
                    ("dishes", .a(rows))]).text
    }

    // MARK: Diet

    /// Every preset combination (bit k = presets[k], enums.json order), with
    /// adaptable opt-in off and on. The engine's allowed set is the support
    /// of its prior, as wsie-sim's restriction sweep reads it.
    func diet() -> [String] {
        var out: [String] = []
        let now = Date(timeIntervalSince1970: Double(20_454 * 86_400 + 12 * 3600))
        for optIn in [false, true] {
            for combo in 0..<(1 << presetIds.count) {
                let chosen = presetIds.indices.filter { combo & (1 << $0) != 0 }.map { presetIds[$0] }
                let ctx = SessionContext(restrictions: RestrictionSettings(presets: chosen, adaptableOptIn: optIn),
                                         now: now, timeZone: TimeZone(secondsFromGMT: 0)!, seed: 1)
                let allowed = Set(engine.priorView(context: ctx).probability.keys)
                out.append(J.o([("kind", .s("diet")), ("combo", .int(combo)), ("optIn", .b(optIn)),
                                ("presets", .a(chosen.map { .s($0) })), ("allowed", .s(bitString(allowed)))]).text)
            }
        }
        return out
    }

    // MARK: Sessions

    static let zones = [0, -5 * 3600, -8 * 3600, 3600, 9 * 3600, 19_800]
    static let types: [(HistoryEvent.Kind, Double)] = [
        (.impression, 0.40), (.accepted, 0.15), (.rejected, 0.15), (.confirmedEaten, 0.15), (.saved, 0.08),
        (.directions, 0.07),
    ]
    static let kinds: [Refinement.Kind] = [.notThis, .moreLike, .lighter, .cheaper, .lessSpicy, .warmer]
    /// Two sessions carry more than `historyMax` (1,000) events.
    static let bigHistory: Set<Int> = [14, 255]

    func eventType(_ rng: inout SplitMix64) -> HistoryEvent.Kind {
        let r = rng.nextDouble()
        var acc = 0.0
        for (t, w) in Dumper.types {
            acc += w
            if r < acc { return t }
        }
        return .impression
    }

    /// Age in seconds: mostly recent, some past the 365-day window, a few in
    /// the future (which the engine drops).
    func age(_ rng: inout SplitMix64) -> Int64 {
        let r = rng.nextDouble()
        if r < 0.25 { return Int64(rng.nextInt(below: 2 * 86_400)) }
        if r < 0.55 { return Int64(rng.nextInt(below: 20 * 86_400)) }
        if r < 0.85 { return Int64(rng.nextInt(below: 120 * 86_400)) }
        if r < 0.98 { return Int64(rng.nextInt(below: 400 * 86_400)) }
        return -Int64(1 + rng.nextInt(below: 3600))
    }

    func history(_ rng: inout SplitMix64, now: Int64, big: Bool) -> [HistoryEvent] {
        var raw: [(Int64, HistoryEvent)] = []
        func add(_ id: String, _ t: HistoryEvent.Kind, _ ago: Int64, _ m: SessionMode) {
            raw.append((now - ago, HistoryEvent(dishId: id, type: t,
                                               timestamp: Date(timeIntervalSince1970: Double(now - ago)), mode: m)))
        }
        let n = big ? 1100 : 1 + rng.nextInt(below: 40)
        for _ in 0..<n {
            let id = rng.nextDouble() < 0.02 ? "not-a-dish" : dishIds[rng.nextInt(below: dishIds.count)]
            let t = eventType(&rng)
            let ago = age(&rng)
            add(id, t, ago, rng.nextDouble() < 0.3 ? .instant : .guided)
        }
        if rng.nextDouble() < 0.5 {
            // A favourite: eaten two or three times, last over 30 days ago.
            let fav = dishIds[rng.nextInt(below: dishIds.count)]
            for _ in 0..<(2 + rng.nextInt(below: 2)) {
                add(fav, .confirmedEaten, Int64(31 * 86_400 + rng.nextInt(below: 60 * 86_400)), .guided)
            }
        }
        if rng.nextDouble() < 0.5 {
            // Dishes shown in the last day, for the instant-mode rules.
            for _ in 0..<(1 + rng.nextInt(below: 4)) {
                let id = dishIds[rng.nextInt(below: dishIds.count)]
                add(id, .impression, Int64(rng.nextInt(below: 23 * 3600)), .instant)
            }
        }
        // Oldest first, as the app stores the log; ties keep their order.
        let order = raw.indices.sorted { raw[$0].0 != raw[$1].0 ? raw[$0].0 < raw[$1].0 : $0 < $1 }
        return order.map { raw[$0].1 }
    }

    /// wsie-sim's `draw`: one dish from a probability map, keys sorted.
    func draw(_ p: [String: Double], _ rng: inout SplitMix64) -> Dish? {
        let ids = p.keys.sorted()
        var total = 0.0
        for id in ids { total += p[id]! }
        guard total > 0 else { return nil }
        let r = rng.nextDouble() * total
        var acc = 0.0
        for id in ids {
            acc += p[id]!
            if r < acc { return byId[id] }
        }
        return byId[ids[ids.count - 1]]
    }

    func pickJ(_ p: DishPick) -> J {
        .o([("id", .s(p.dish.id)), ("reason", .s(p.reason)), ("contrast", .str(p.contrast)),
            ("wildcard", .b(p.isWildcard))])
    }

    func stepJ(_ s: Step) -> J {
        switch s {
        case let .ask(q):
            return .o([("type", .s("ask")), ("question", .s(q.question.id)),
                       ("options", .a(q.options.map { .s($0.id) })), ("number", .int(q.number))])
        case let .recommend(r):
            return .o([("type", .s("recommend")), ("mode", .s(r.mode.rawValue)), ("primary", pickJ(r.primary)),
                       ("alternatives", .a(r.alternatives.map(pickJ)))])
        case .noDishes:
            return .o([("type", .s("noDishes"))])
        }
    }

    func sessions(seed: UInt64, count: Int) -> [String] {
        let broadPairs = vocabulary.questions.filter { $0.kind == .pair && $0.stage == .broad }.map(\.id)
        var out: [String] = []
        for u in 0..<count {
            var rng = SplitMix64(seed: SplitMix64.derive(seed, UInt64(u)))
            let category: String
            switch u % 10 {
            case 0, 1, 2: category = "plain"
            case 3: category = "presets"
            case 4, 5: category = "history"
            case 6: category = "instant"
            case 7, 8: category = "refine"
            default: category = "skip"
            }
            let day = rng.nextInt(below: 365)
            let minute = rng.nextInt(below: 1440)
            let now = Int64((20_454 + day) * 86_400 + minute * 60 + rng.nextInt(below: 60))
            let offset = Dumper.zones[rng.nextInt(below: Dumper.zones.count)]
            let tz = TimeZone(secondsFromGMT: offset)!
            let hemisphere: Hemisphere = rng.nextDouble() < 0.15 ? .south : .north
            var presets: [String] = []
            var optIn = false
            let presetChance: Double = (["presets": 1.0, "history": 0.5, "instant": 0.3, "refine": 0.3, "skip": 0.3] as [String: Double])[category] ?? 0
            if rng.nextDouble() < presetChance {
                let k = 1 + rng.nextInt(below: 3)
                while presets.count < k {
                    let p = presetIds[rng.nextInt(below: presetIds.count)]
                    if !presets.contains(p) { presets.append(p) }
                }
                optIn = rng.nextDouble() < 0.3
            }
            let historyChance: Double = (["history": 1.0, "instant": 0.7, "refine": 0.5, "skip": 0.5] as [String: Double])[category] ?? 0
            var hist: [HistoryEvent] = []
            if rng.nextDouble() < historyChance || Dumper.bigHistory.contains(u) {
                hist = history(&rng, now: now, big: Dumper.bigHistory.contains(u))
            }
            let temperature: Int? = rng.nextDouble() < 0.25 ? rng.nextInt(below: 46) - 10 : nil
            let opener: String? = rng.nextDouble() < 0.3 ? broadPairs[rng.nextInt(below: broadPairs.count)] : nil
            let ctx = SessionContext(
                restrictions: RestrictionSettings(presets: presets, adaptableOptIn: optIn),
                now: Date(timeIntervalSince1970: Double(now)), timeZone: tz, region: Region(hemisphere: hemisphere),
                history: hist, seed: rng.next(), temperatureC: temperature.map(Double.init), previousOpener: opener)
            let local = LocalTime(ctx.now, tz)
            let prior = engine.priorView(context: ctx)
            var priorText = ""
            for id in prior.probability.keys.sorted() { priorText += id + "=" + J.hex(prior.probability[id]!) + "\n" }
            var fitText = ""
            for id in dishIds { fitText += id + "=" + J.hex(prior.slotFit[id] ?? 0) + "\n" }

            var ops: [J] = []
            var s = engine.startSession(context: ctx)
            ops.append(.o([("op", .s("start")), ("step", stepJ(s.nextStep))]))
            if category == "instant" {
                s = s.recommendNow()
                ops.append(.o([("op", .s("recommendNow")), ("step", stepJ(s.nextStep))]))
            } else {
                // 70% answer as a simulated user with a dish in mind, else at random.
                var user: ParityUser?
                if rng.nextDouble() < 0.7, let t = draw(prior.probability, &rng) {
                    user = ParityUser(target: t, epsilon: [0.05, 0.15, 0.25][u % 3], rng: &rng,
                                      attributes: vocabulary.attributes)
                }
                let skipAfter: Int? = category == "skip" ? rng.nextInt(below: 3) : nil
                var answered = 0
                while case let .ask(q) = s.nextStep {
                    if let k = skipAfter, answered == k {
                        s = s.recommendNow()
                        ops.append(.o([("op", .s("recommendNow")), ("step", stepJ(s.nextStep))]))
                        break
                    }
                    let o: String
                    if user != nil {
                        o = user!.answer(q, families: families)
                    } else {
                        o = q.options[rng.nextInt(below: q.options.count)].id
                    }
                    s = s.answering(q.answer(o))
                    ops.append(.o([("op", .s("answer")), ("question", .s(q.question.id)), ("option", .s(o)),
                                   ("step", stepJ(s.nextStep))]))
                    answered += 1
                }
            }
            if category == "refine" || (category == "instant" && rng.nextDouble() < 0.5) {
                for _ in 0..<(1 + rng.nextInt(below: 4)) {
                    let k = Dumper.kinds[rng.nextInt(below: Dumper.kinds.count)]
                    var dishId: String?
                    if rng.nextDouble() < 0.25, case let .recommend(r) = s.nextStep, !r.alternatives.isEmpty {
                        dishId = r.alternatives[rng.nextInt(below: r.alternatives.count)].dish.id
                    }
                    let stepOut: J
                    switch s.refining(Refinement(k, dishId: dishId)) {
                    case let .refined(n):
                        s = n
                        stepOut = stepJ(s.nextStep)
                    case let .noStrictImprovement(closest):
                        stepOut = .o([("type", .s("noImprovement")), ("closest", .str(closest?.id))])
                    }
                    ops.append(.o([("op", .s("refine")), ("refinement", .s(k.rawValue)), ("dishId", .str(dishId)),
                                   ("step", stepOut)]))
                }
            }

            let context: J = .o([
                ("now", .i(now)), ("tzOffset", .int(offset)),
                ("local", .o([("dayNumber", .int(local.dayNumber)), ("minuteOfDay", .int(local.minuteOfDay)),
                              ("weekday", .int(local.weekday)), ("month", .int(local.month))])),
                ("hemisphere", .s(hemisphere.rawValue)),
                ("temperatureC", temperature.map { .int($0) } ?? .null),
                ("presets", .a(presets.map { .s($0) })), ("optIn", .b(optIn)),
                ("previousOpener", .str(opener)), ("seed", .s(String(ctx.seed))),
                ("mode", .s(category == "instant" ? "instant" : "guided")),
                ("history", .a(hist.map { e in
                    .o([("dishId", .s(e.dishId)), ("type", .s(e.type.rawValue)),
                        ("timestamp", .i(Int64(e.timestamp.timeIntervalSince1970))), ("mode", .s(e.mode.rawValue))])
                })),
                ("allowed", .s(bitString(Set(prior.probability.keys)))),
                ("priorHash", .s(Fnv.hex(Fnv.hash(priorText)))),
                ("slotFitHash", .s(Fnv.hex(Fnv.hash(fitText)))),
            ])
            out.append(J.o([("kind", .s("session")), ("n", .int(u)), ("category", .s(category)),
                            ("context", context), ("ops", .a(ops))]).text)
        }
        return out
    }
}
