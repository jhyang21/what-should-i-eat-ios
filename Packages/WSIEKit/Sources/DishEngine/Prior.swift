import DishCatalogue
import Foundation

/// The feedback log cleaned and summarized per dish: events in the future,
/// past `historyDays`, beyond `historyMax` or for unknown dishes are dropped.
struct HistorySummary: Sendable {
    /// Kept events, oldest first, with their dish index.
    let events: [(event: HistoryEvent, dish: Int)]
    /// Days since the dish was last taken (eaten, accepted, directions).
    let lastTakenDays: [Int: Double]
    /// Per family, dishes by most recent take, newest first.
    let familyTakes: [String: [(dish: Int, days: Double)]]
    /// Hours since the dish was last shown with no action afterwards.
    let unactedShownHours: [Int: Double]
    let eatenCount: [Int: Int]
    let rejected: Set<Int>
    /// Days since any dish of the cuisine was last taken.
    let cuisineTakenDays: [String: Double]
    /// Dishes shown, newest first, with hours ago (impressions only).
    let shown: [(dish: Int, hours: Double)]
    let nowSeconds: Double

    init(_ history: [HistoryEvent], now: Date, core: CatalogueIndex) {
        let c = core.config
        let nowT = now.timeIntervalSince1970
        nowSeconds = nowT
        var kept: [(HistoryEvent, Int, Int)] = []
        for (k, e) in history.enumerated() {
            guard let i = core.indexById[e.dishId] else { continue }
            let age = nowT - e.timestamp.timeIntervalSince1970
            guard age >= 0, age <= c.historyDays * 86_400 else { continue }
            kept.append((e, i, k))
        }
        kept.sort { a, b in
            a.0.timestamp != b.0.timestamp ? a.0.timestamp < b.0.timestamp : a.2 < b.2
        }
        if kept.count > c.historyMax { kept.removeFirst(kept.count - c.historyMax) }
        events = kept.map { ($0.0, $0.1) }

        var lastTaken: [Int: Double] = [:]
        var famTakes: [String: [(Int, Double)]] = [:]
        var unacted: [Int: Double] = [:]
        var acted: Set<Int> = []
        var eaten: [Int: Int] = [:]
        var rejected: Set<Int> = []
        var cuisineDays: [String: Double] = [:]
        var shown: [(Int, Double)] = []
        for (e, i) in events.reversed() {
            let seconds = nowT - e.timestamp.timeIntervalSince1970
            let days = seconds / 86_400
            if e.isTaken {
                if lastTaken[i] == nil {
                    lastTaken[i] = days
                    famTakes[core.dishes[i].family, default: []].append((i, days))
                }
                for cu in core.dishes[i].cuisines where cuisineDays[cu] == nil { cuisineDays[cu] = days }
            }
            if e.type == .confirmedEaten { eaten[i, default: 0] += 1 }
            if e.type == .rejected { rejected.insert(i) }
            if e.isAction {
                acted.insert(i)
            } else {
                shown.append((i, seconds / 3600))
                if !acted.contains(i) && unacted[i] == nil { unacted[i] = seconds / 3600 }
            }
        }
        lastTakenDays = lastTaken
        familyTakes = famTakes
        unactedShownHours = unacted
        eatenCount = eaten
        self.rejected = rejected
        cuisineTakenDays = cuisineDays
        self.shown = shown
    }

    func isFavourite(_ i: Int, _ c: EngineConfig) -> Bool {
        (eatenCount[i] ?? 0) >= c.favouriteEaten && !rejected.contains(i)
    }
}

/// Context facts for one session: slot blend, season, and the prior.
struct PriorModel: Sendable {
    let time: LocalTime
    /// Slot weights summing to 1, in `config.slots` order.
    let slotWeights: [(id: String, weight: Double)]
    let season: String?
    let history: HistorySummary
    let taste: TasteModel
    /// log π(d); −∞ for nothing (the filter is applied separately).
    let logPrior: [Double]
    /// Σ ŵ_s · slots[s], before the floor.
    let slotFit: [Double]

    init(context: SessionContext, core: CatalogueIndex) {
        let c = core.config
        let t = LocalTime(context.now, context.timeZone)
        time = t
        slotWeights = PriorModel.slotWeights(t, slots: c.slots, blend: c.slotBlendMinutes)
        season = PriorModel.season(month: t.month, hemisphere: context.region.hemisphere, months: c.seasonMonths)
        let h = HistorySummary(context.history, now: context.now, core: core)
        history = h
        let taste = TasteModel(h, core: core)
        self.taste = taste
        var lp: [Double] = []
        var fits: [Double] = []
        lp.reserveCapacity(core.dishes.count)
        for (i, d) in core.dishes.enumerated() {
            var fit = 0.0
            for (s, w) in slotWeights { fit += w * (d.slots[s] ?? 0) }
            fits.append(fit)
            var x = DMath.log(Swift.max(d.popularity, c.popularityFloor))
            x += c.alpha * DMath.log(Double(Swift.max(d.availability, 1)) / 5)
            x += DMath.log(Swift.max(fit, c.slotFloor))
            x += c.wDow * PriorModel.dow(d, t, c)
            if let s = season, let f = d.seasons?[s], f > 0 { x += DMath.log(f) }
            x += PriorModel.weather(d, context.temperatureC, c)
            x += taste.personal(i)
            x -= PriorModel.repetition(i, h, core)
            lp.append(x)
        }
        logPrior = lp
        slotFit = fits
    }

    /// The slot with the largest weight; ties go to the earlier slot.
    var dominantSlot: String {
        var best = slotWeights.first?.id ?? ""
        var bw = -1.0
        for (s, w) in slotWeights where w > bw {
            best = s
            bw = w
        }
        return best
    }

    /// Trapezoid membership per slot window, blended linearly ±`blend`
    /// minutes around each boundary, then normalized.
    static func slotWeights(_ t: LocalTime, slots: [SlotWindow], blend: Int) -> [(id: String, weight: Double)] {
        let b = Double(Swift.max(blend, 1))
        var raw: [(String, Double)] = []
        var total = 0.0
        for w in slots {
            if w.weekendOnly && !t.isWeekend {
                raw.append((w.id, 0))
                continue
            }
            let len = Double(((w.end - w.start) % 1440 + 1440) % 1440)
            let u = Double(((t.minuteOfDay - w.start) % 1440 + 1440) % 1440)
            var m: Double
            if u < len {
                m = Swift.min(1, (u + b) / (2 * b), (len - u + b) / (2 * b))
            } else {
                let d = Swift.min(u - len, 1440 - u)
                m = Swift.max(0, (b - d) / (2 * b))
            }
            m = Swift.max(0, m)
            raw.append((w.id, m))
            total += m
        }
        if total <= 0 {
            let n = Double(raw.count)
            return raw.map { ($0.0, 1 / n) }
        }
        return raw.map { ($0.0, $0.1 / total) }
    }

    static func season(month: Int, hemisphere: Hemisphere, months: [String: [Int]]) -> String? {
        let m = hemisphere == .north ? month : (month + 5) % 12 + 1
        for s in months.keys.sorted() where months[s]!.contains(m) { return s }
        return nil
    }

    /// Weekend boost: brunch dishes and dishes at a treat price.
    static func dow(_ d: Dish, _ t: LocalTime, _ c: EngineConfig) -> Double {
        guard t.isWeekend else { return 0 }
        let treat = (d.attr["price"] ?? 0) >= c.dowTreatMinPrice ? 1.0 : 0
        return c.dowBrunchShare * (d.slots["brunch"] ?? 0) + (1 - c.dowBrunchShare) * treat
    }

    static func weather(_ d: Dish, _ tempC: Double?, _ c: EngineConfig) -> Double {
        // Lint requires `temp`; an unlinted dish without it gets no weather
        // term, the same as a dish at the middle of the scale.
        guard let tc = tempC, let temp = d.attr["temp"] else { return 0 }
        let cold = Swift.min(1, Swift.max(-1, (15 - tc) / 15))
        return c.wWeather * (Double(temp) / 4 - 0.5) * cold
    }

    /// rep(d): recent meals of the dish, half for its family, plus a
    /// 12-hour penalty for being shown and passed over.
    static func repetition(_ i: Int, _ h: HistorySummary, _ core: CatalogueIndex) -> Double {
        let c = core.config
        let fav = h.isFavourite(i, c) ? 1.0 : 0.0
        let soften = 1 - c.favouriteRepSoftening * fav
        var r = 0.0
        if let days = h.lastTakenDays[i] {
            r += c.lambdaRep * DMath.exp(-days / c.repDecayDays) * soften
        }
        if let other = h.familyTakes[core.dishes[i].family]?.first(where: { $0.dish != i }) {
            r += c.familyRepShare * c.lambdaRep * DMath.exp(-other.days / c.repDecayDays) * soften
        }
        if let hours = h.unactedShownHours[i] {
            r += c.lambdaShown * DMath.exp(-hours / c.shownDecayHours)
        }
        return r
    }
}
