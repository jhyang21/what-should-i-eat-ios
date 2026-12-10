import DishCatalogue
import Foundation

/// Taste learned from the feedback log (spec section 6), recomputed at
/// session start. An empty log gives personal(d) = 0 for every dish.
struct TasteModel: Sendable {
    /// θ̂ per feature key ("cuisine:thai", "attr:spice:high", ...).
    let feature: [String: Double]
    /// θ̂ per dish index.
    let dish: [Int: Double]
    let personalByDish: [Double]

    init(_ h: HistorySummary, core: CatalogueIndex) {
        let c = core.config
        let nowEvents = h.events
        var fNum: [String: Double] = [:]
        var fDen: [String: Double] = [:]
        var dNum: [Int: Double] = [:]
        var dDen: [Int: Double] = [:]
        for (e, i) in nowEvents {
            let r = c.signals[e.type.rawValue] ?? 0
            let decay = DMath.exp(-h.ageDays(of: e) / c.decayDays)
            let fw = e.type == .rejected ? c.rejectFeatureWeight : 1
            for f in core.featureKeys[i] {
                fNum[f, default: 0] += r * fw * decay
                fDen[f, default: 0] += fw * decay
            }
            dNum[i, default: 0] += r * decay
            dDen[i, default: 0] += decay
        }
        var theta: [String: Double] = [:]
        for k in fNum.keys.sorted() { theta[k] = fNum[k]! / (c.n0 + fDen[k]!) }
        var thetaD: [Int: Double] = [:]
        for k in dNum.keys.sorted() { thetaD[k] = dNum[k]! / (c.n0 + dDen[k]!) }
        feature = theta
        dish = thetaD
        if nowEvents.isEmpty {
            personalByDish = Array(repeating: 0, count: core.dishes.count)
            return
        }
        personalByDish = core.dishes.indices.map { i in
            let keys = core.featureKeys[i]
            var s = 0.0
            for k in keys { s += theta[k] ?? 0 }
            let meanF = keys.isEmpty ? 0 : s / Double(keys.count)
            let x = c.wPersonalFeatures * meanF + c.wPersonalDish * (thetaD[i] ?? 0)
            return Swift.min(c.personalClip, Swift.max(-c.personalClip, x))
        }
    }

    func personal(_ i: Int) -> Double { personalByDish[i] }
}

extension HistorySummary {
    func ageDays(of e: HistoryEvent) -> Double {
        (nowSeconds - e.timestamp.timeIntervalSince1970) / 86_400
    }
}

extension CatalogueIndex {
    /// Learning features of a dish: cuisines, format, proteins and a
    /// low/mid/high bucket per attribute.
    static func featureKeys(_ d: Dish, attributes: [AttributeInfo]) -> [String] {
        var keys = d.cuisines.map { "cuisine:" + $0 }
        keys.append("format:" + d.format)
        keys += d.proteins.map { "protein:" + $0 }
        for a in attributes {
            let v = d.attr[a.id] ?? a.min
            let bucket = v <= a.min + 1 ? "low" : (v >= a.max - 1 ? "high" : "mid")
            keys.append("attr:\(a.id):\(bucket)")
        }
        return keys
    }
}
