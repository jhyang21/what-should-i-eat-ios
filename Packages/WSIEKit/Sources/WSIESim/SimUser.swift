import DishCatalogue
@_spi(Simulation) import DishEngine
import Foundation

/// A simulated person with a dish in mind. Their answer noise differs from
/// the engine's model on purpose (spec section 7): a flat error rate ε_sim,
/// "not sure" 10–20% of the time, and each attribute seen off by one with
/// probability 0.2.
struct SimUser {
    let target: Dish
    let perceived: Dish
    let epsilon: Double
    let notSure: Double
    var rng: SplitMix64

    init(target: Dish, epsilon: Double, rng: inout SplitMix64, attributes: [AttributeInfo]) {
        self.target = target
        self.epsilon = epsilon
        notSure = 0.10 + 0.10 * rng.nextDouble()
        var attr = target.attr
        for a in attributes {
            guard let v = attr[a.id] else { continue }
            if rng.nextDouble() < 0.2 {
                let step = rng.nextDouble() < 0.5 ? -1 : 1
                attr[a.id] = Swift.min(a.max, Swift.max(a.min, v + step))
            }
        }
        perceived = target.replacingAttr(attr)
        self.rng = SplitMix64(seed: rng.next())
    }

    mutating func answer(_ q: AskedQuestion, families: [String: String]) -> String {
        let opts = q.options
        func first(_ r: OptionRole) -> QuestionOption? { opts.first { $0.role == r } }
        func m(_ o: QuestionOption?) -> Double { o?.match?.evaluate(perceived, families: families) ?? 0 }
        switch q.question.kind {
        case .pair:
            let a = first(.a), b = first(.b), either = first(.either)
            if rng.nextDouble() < notSure, let e = either { return e.id }
            if rng.nextDouble() < epsilon, let a, let b { return rng.nextDouble() < 0.5 ? a.id : b.id }
            let ma = m(a), mb = m(b)
            if ma > mb, let a { return a.id }
            if mb > ma, let b { return b.id }
            return (either ?? a ?? opts[0]).id
        case .ternary:
            let yes = first(.yes), no = first(.no)
            if rng.nextDouble() < notSure, let ns = first(.notSure) { return ns.id }
            var sayYes = m(yes) >= 0.5
            if rng.nextDouble() < epsilon { sayYes.toggle() }
            return ((sayYes ? yes : no) ?? opts[0]).id
        case .multi:
            let choices = opts.filter { $0.role == .choice }
            let surprise = first(.surprise)
            if rng.nextDouble() < notSure, let s = surprise { return s.id }
            if rng.nextDouble() < epsilon, !choices.isEmpty { return choices[rng.nextInt(below: choices.count)].id }
            var best: (QuestionOption, Double)?
            for o in choices where best == nil || m(o) > best!.1 { best = (o, m(o)) }
            if let b = best, b.1 >= 0.5 { return b.0.id }
            return (surprise ?? best?.0 ?? opts[0]).id
        }
    }
}

extension Dish {
    /// A copy with some fields changed, through JSON so every other field
    /// stays as authored.
    private func editing(_ change: (inout [String: Any]) -> Void) -> Dish {
        var o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
        change(&o)
        return try! JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
    }

    func replacingAttr(_ attr: [String: Int]) -> Dish {
        editing { $0["attr"] = attr }
    }

    /// The dish as if an allergen reviewer had signed it off. Sim only: it
    /// lets the restriction sweep judge draft dishes by their ingredients.
    public func approvedForSim() -> Dish {
        editing { $0["review"] = ["status": "approved", "allergenReviewer": "wsie-sim", "date": review.date] }
    }

    func copy(id: String, attr: [String: Int]) -> Dish {
        editing {
            $0["id"] = id
            $0["attr"] = attr
            $0["imageKey"] = "dish/" + id
        }
    }
}
