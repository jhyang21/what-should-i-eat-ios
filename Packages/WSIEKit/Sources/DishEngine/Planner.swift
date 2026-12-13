import DishCatalogue
import Foundation

/// A posterior over the candidate dishes: indices in catalogue order and
/// their probabilities, summing to 1.
struct Posterior: Sendable {
    let indices: [Int]
    let p: [Double]

    init(indices: [Int], p: [Double]) {
        self.indices = indices
        self.p = p
    }

    init(logw: [Double], candidates: [Int]) {
        var mx = -Double.infinity
        for i in candidates where logw[i] > mx { mx = logw[i] }
        var w: [Double] = []
        w.reserveCapacity(candidates.count)
        var total = 0.0
        for i in candidates {
            let x = mx.isFinite ? DMath.exp(logw[i] - mx) : 1
            w.append(x)
            total += x
        }
        indices = candidates
        p = total > 0 ? w.map { $0 / total } : w
    }

    var isEmpty: Bool { indices.isEmpty }

    /// Entropy in bits.
    var entropy: Double {
        var h = 0.0
        for x in p where x > 0 { h -= x * DMath.log2(x) }
        return h
    }

    /// Positions sorted by probability, highest first; ties by catalogue order.
    func ranked() -> [Int] {
        p.indices.sorted { p[$0] != p[$1] ? p[$0] > p[$1] : indices[$0] < indices[$1] }
    }
}

/// The options shown for one question and P(answer | d) for each.
struct QuestionPlan: Sendable {
    let question: Int
    /// Indices into the question's `options`, in display order.
    let options: [Int]
    /// P(option | dish) per shown option, over every dish in the catalogue.
    let likelihood: [[Double]]
    let eig: Double
    let score: Double
}

enum Planner {
    static func seconds(_ q: CompiledQuestion) -> Double { q.seconds }

    /// I(D; A) in bits: H(A) − Σ_d p_d · H(A | d).
    static func eig(_ post: Posterior, likelihood: [[Double]], answerEntropy: [Double]) -> Double {
        var hAD = 0.0
        for (k, i) in post.indices.enumerated() { hAD += post.p[k] * answerEntropy[i] }
        var hA = 0.0
        for row in likelihood {
            var pa = 0.0
            for (k, i) in post.indices.enumerated() { pa += post.p[k] * row[i] }
            if pa > 0 { hA -= pa * DMath.log2(pa) }
        }
        return Swift.max(0, hA - hAD)
    }

    /// Likelihood rows and answer entropy per match signature, for a chosen
    /// subset of a run-time question's options.
    static func subsetLikelihood(_ q: CompiledQuestion, options: [Int],
                                 core: CatalogueIndex) -> (rows: [[Double]], entropy: [Double]) {
        let roles = q.question.options.map(\.role)
        let n = q.signatureCount
        var rows = Array(repeating: Array(repeating: 0.0, count: n), count: options.count)
        var ent = Array(repeating: 0.0, count: n)
        var u = Array(repeating: 0.0, count: options.count)
        for s in 0..<n {
            var total = 0.0
            for (k, o) in options.enumerated() {
                u[k] = CompiledQuestion.unnormalized(roles[o], o, q.kind, roles, q.signatureMatch, s, q.epsilon, core.config)
                total += u[k]
            }
            var h = 0.0
            for k in options.indices {
                let x = u[k] / total
                rows[k][s] = x
                if x > 0 { h -= x * DMath.log2(x) }
            }
            ent[s] = h
        }
        return (rows, ent)
    }

    /// In the greedy cuisine pick, an option replaces the best so far only
    /// when its gain is higher by more than this many bits, so rounding in
    /// the EIG sum never reorders options of equal gain: the first in pool
    /// order keeps a tie. Spec section 3, constants table; changed only if
    /// EIG is computed another way.
    static let cuisineTieBits = 1e-12

    /// Greedy choice of up to `cuisineGroups` options with the highest
    /// information gain, each with posterior mass ≥ `cuisineMinMass`, plus
    /// the constant option. Nil when fewer than two groups qualify.
    static func dynamicPlan(_ q: CompiledQuestion, _ post: Posterior, core: CatalogueIndex) -> QuestionPlan? {
        let c = core.config
        let opts = q.question.options
        let constant = opts.indices.filter { opts[$0].role == .surprise }
        // Dishes with the same match vector behave alike: work per signature.
        var sigMass = Array(repeating: 0.0, count: q.signatureCount)
        for (k, i) in post.indices.enumerated() { sigMass[q.signatureOf[i]] += post.p[k] }
        let sigPost = Posterior(indices: Array(0..<q.signatureCount), p: sigMass)
        var pool: [Int] = []
        for o in opts.indices where opts[o].role == .choice && !q.match[o].isEmpty {
            var mass = 0.0
            for s in 0..<q.signatureCount { mass += sigMass[s] * q.signatureMatch[o][s] }
            if mass >= c.cuisineMinMass { pool.append(o) }
        }
        guard pool.count >= 2 else { return nil }
        var chosen: [Int] = []
        var bestEig = 0.0
        while chosen.count < c.cuisineGroups && !pool.isEmpty {
            var pick: (o: Int, eig: Double)?
            for o in pool {
                let set = (chosen + [o]).sorted() + constant
                let (rows, ent) = subsetLikelihood(q, options: set, core: core)
                let g = eig(sigPost, likelihood: rows, answerEntropy: ent)
                if pick == nil || g > pick!.eig + Self.cuisineTieBits { pick = (o, g) }
            }
            guard let p = pick else { break }
            chosen.append(p.o)
            pool.removeAll { $0 == p.o }
            bestEig = p.eig
        }
        guard chosen.count >= 2 else { return nil }
        let shown = chosen.sorted() + constant
        let (rows, _) = subsetLikelihood(q, options: shown, core: core)
        let perDish = rows.map { row in q.signatureOf.map { row[$0] } }
        return QuestionPlan(question: q.index, options: shown, likelihood: perDish,
                            eig: bestEig, score: bestEig / q.seconds)
    }

    static func staticPlan(_ q: CompiledQuestion, _ post: Posterior) -> QuestionPlan {
        let g = eig(post, likelihood: q.likelihood, answerEntropy: q.answerEntropy)
        return QuestionPlan(question: q.index, options: Array(q.question.options.indices), likelihood: q.likelihood,
                            eig: g, score: g / q.seconds)
    }

    /// Every question the pacing rules allow next, scored.
    static func candidates(_ state: SessionState, _ post: Posterior, core: CatalogueIndex,
                           previousOpener: String?) -> [QuestionPlan] {
        let c = core.config
        let first = state.asked.isEmpty
        let lastKinds = state.asked.suffix(2).map { core.questions[$0.question].kind }
        let blockedKind: QuestionKind? = lastKinds.count == 2 && lastKinds[0] == lastKinds[1] ? lastKinds[0] : nil
        var out: [QuestionPlan] = []
        for q in core.questions {
            if state.spentAxes.contains(q.axis) { continue }
            if first && !(q.kind == .pair && q.question.stage == .broad) { continue }
            if q.kind == blockedKind { continue }
            guard var plan = q.question.dynamicOptions ? dynamicPlan(q, post, core: core) : staticPlan(q, post) else {
                continue
            }
            // A question whose answers cannot move the posterior wastes the
            // diner's time (spec section 3, "Next question").
            guard plan.eig > c.minQuestionGain else { continue }
            if first && q.id == previousOpener {
                plan = QuestionPlan(question: plan.question, options: plan.options, likelihood: plan.likelihood,
                                    eig: plan.eig, score: plan.score * c.openerRepeatFactor)
            }
            out.append(plan)
        }
        return out
    }

    /// The best plan; plans within `tieBand` of the best are broken by the RNG.
    static func choose(_ plans: [QuestionPlan], rng: inout SplitMix64, tieBand: Double) -> QuestionPlan? {
        guard let best = plans.map(\.score).max() else { return nil }
        let near = plans.filter { $0.score >= best * (1 - tieBand) }
        if near.count == 1 { return near[0] }
        return near[rng.nextInt(below: near.count)]
    }
}
