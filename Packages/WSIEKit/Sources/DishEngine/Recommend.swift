import DishCatalogue
import Foundation
import StrictJSON

/// The place search for one dish, with the active diet qualifiers
/// ("halal", "kosher") appended.
public struct SearchQuery: Sendable, Hashable, Codable {
    public let term: String
    public let alt: [String]
    public let fallback: String
    public let qualifiers: [String]

    init(_ s: Dish.SearchTerms, qualifiers: [String]) {
        func q(_ t: String) -> String { ([t] + qualifiers).joined(separator: " ") }
        term = q(s.term)
        alt = s.alt.map(q)
        fallback = q(s.fallback)
        self.qualifiers = qualifiers
    }
}

/// An answer the reason cites, with the dish's match for that answer.
public struct Citation: Sendable, Hashable, Codable {
    public let questionId: String
    public let optionId: String
    public let match: Double
}

public struct DishPick: Sendable, Hashable {
    public let dish: Dish
    public let reason: String
    /// Alternatives only: how the dish differs from the primary.
    public let contrast: String?
    public let isWildcard: Bool
    public let search: SearchQuery
    /// The "Ask without" entry, when the dish passes a diet only once its
    /// items are left out (spec section 1).
    public let ask: Dish.Adaptation?
    /// This dish's notices: restriction notices, the cross-contact
    /// notice, then custom miss notices (spec section 1, "Notices and disclosures").
    public let notices: [String]
    public let probability: Double
    public let citations: [Citation]
}

public struct Recommendation: Sendable, Hashable {
    public let primary: DishPick
    public let alternatives: [DishPick]
    /// One per distinct active-preset disclosure, in preset order, then the
    /// custom disclosure. Notices live on each `DishPick`.
    public let disclosures: [String]
    public let mode: SessionMode
}

/// Everything excluded leaves nothing to suggest.
public struct NoDishes: Sendable, Hashable {
    public let disclosures: [String]
    /// The custom miss notices: they hold for every dish.
    public let notices: [String]
}

/// Picks the primary and alternatives and writes their reasons.
enum Recommender {
    /// Maximal marginal relevance: argmax λ·p̃(d) − (1−λ)·max_s sim(d, s).
    /// `allowed` filters candidate positions; the primary is position `first`.
    /// A held-back dish is a pick only when `admitted` holds its course, and
    /// at most `heldBackAlternatives` of them.
    static func diverse(_ post: Posterior, first: Int, count: Int, admitted: Set<String>, core: CatalogueIndex,
                        allowed: (Int) -> Bool) -> [Int] {
        let c = core.config
        let primary = post.indices[first]
        let family = core.dishes[primary].family
        var chosen = [primary]
        var pmax = 0.0
        for x in post.p where x > pmax { pmax = x }
        var maxSim = Array(repeating: 0.0, count: post.indices.count)
        for (k, i) in post.indices.enumerated() { maxSim[k] = core.similarity(i, primary) }
        var used = Set([first])
        var heldLeft = c.heldBackAlternatives
        while chosen.count < count + 1 {
            var best: (k: Int, v: Double)?
            for (k, i) in post.indices.enumerated() where !used.contains(k) {
                if core.dishes[i].family == family || maxSim[k] > c.maxAltSimilarity || !allowed(k) { continue }
                if core.isHeld[i] && (heldLeft == 0 || !admitted.contains(core.dishes[i].course)) { continue }
                let v = c.mmrLambda * (pmax > 0 ? post.p[k] / pmax : 0) - (1 - c.mmrLambda) * maxSim[k]
                if best == nil || v > best!.v { best = (k, v) }
            }
            guard let b = best else { break }
            used.insert(b.k)
            let i = post.indices[b.k]
            if core.isHeld[i] { heldLeft -= 1 }
            chosen.append(i)
            for (k, j) in post.indices.enumerated() { maxSim[k] = Swift.max(maxSim[k], core.similarity(j, i)) }
        }
        return Array(chosen.dropFirst())
    }

    /// Positions in `post`, most likely first, of the dishes that may lead
    /// a recommendation: none held back. The stop rules and the primary
    /// both read this one ranking, so a dish that cannot be shown never
    /// decides when to stop.
    static func showable(_ post: Posterior, core: CatalogueIndex) -> [Int] {
        post.ranked().filter { !core.isHeld[post.indices[$0]] }
    }

    /// Posterior mass of the primary at position `first` and its diverse alternatives.
    static func diverseMass(_ post: Posterior, first: Int, admitted: Set<String>, core: CatalogueIndex) -> Double {
        let alts = diverse(post, first: first, count: core.config.alternatives, admitted: admitted, core: core) { _ in true }
        var m = post.p[first]
        for i in alts { m += post.p[post.indices.firstIndex(of: i)!] }
        return m
    }

    struct Input {
        let post: Posterior
        let base: SessionBase
        let answers: [AnswerRecord]
        let indifferent: Set<String>
        let mode: SessionMode
        /// Positions in `post` that may be shown.
        let allowed: (Int) -> Bool
        /// Overrides the primary's reason (refinements); nil gives the normal one.
        let primaryReason: String?
        /// Forces the primary: instant mode samples it (never held back),
        /// and a choose act names it (spec section 5, "Choose").
        var primaryPosition: Int?
    }

    /// Which dishes show, in order, as catalogue indices.
    struct Layout: Sendable, Equatable {
        var primary: Int
        var alternatives: [Int]
        /// Flagged while it is an alternative; a primary is never flagged.
        var wildcard: Int?
        /// The engine's own primary before any choose act. A refinement's
        /// reason ("Lighter than the ramen") is about it, so it shows only
        /// while this dish leads.
        var own: Int
    }

    /// The engine's own pick never leads with a held-back dish; an answer
    /// that admits a held-back course lets one such alternative show (spec
    /// section 3, "Held-back courses"). Nil when only held-back dishes are
    /// left. A forced primary leads as it is.
    static func layout(_ input: Input) -> Layout? {
        let post = input.post
        let core = input.base.core
        let open = showable(post, core: core).filter(input.allowed)
        guard let first = input.primaryPosition ?? open.first else { return nil }
        let primary = post.indices[first]
        var alts = diverse(post, first: first, count: core.config.alternatives, admitted: core.admitted(input.answers),
                           core: core, allowed: input.allowed)
        var wildcard: Int?
        if !alts.isEmpty, let w = wildcardPick(input, primary: primary, keep: Array(alts.dropLast())) {
            wildcard = w
            alts[alts.count - 1] = w
        }
        return Layout(primary: primary, alternatives: alts, wildcard: wildcard, own: primary)
    }

    /// The picks for `layout`: the primary's reason, and each alternative's
    /// contrast with whichever dish leads.
    static func build(_ layout: Layout, _ input: Input) -> Recommendation {
        let reason = layout.primary == layout.own ? input.primaryReason : nil
        let primaryPick = pick(layout.primary, input, contrastTo: nil, wildcard: false, reasonOverride: reason)
        let altPicks = layout.alternatives.map {
            pick($0, input, contrastTo: layout.primary, wildcard: $0 == layout.wildcard, reasonOverride: nil)
        }
        return Recommendation(primary: primaryPick, alternatives: altPicks, disclosures: input.base.filter.disclosures,
                              mode: input.mode)
    }

    /// A dish not held back, from a cuisine not taken in `wildcardDays`, matching
    /// every answer at ≥ `wildcardMinMatch`, diverse from the picks so far.
    static func wildcardPick(_ input: Input, primary: Int, keep: [Int]) -> Int? {
        let s = input.base
        let core = s.core
        let c = core.config
        let chosen = [primary] + keep
        let family = core.dishes[primary].family
        var best: (i: Int, p: Double)?
        for (k, i) in input.post.indices.enumerated() where input.allowed(k) && !chosen.contains(i) {
            let d = core.dishes[i]
            if d.family == family || core.isHeld[i] { continue }
            if chosen.contains(where: { core.similarity($0, i) > c.maxAltSimilarity }) { continue }
            if chosen.contains(where: { core.dishes[$0].cuisines.first == d.cuisines.first }) { continue }
            let recent = d.cuisines.contains { (s.prior.history.cuisineTakenDays[$0] ?? .infinity) < c.wildcardDays }
            if recent { continue }
            let fits = input.answers.allSatisfy { a in
                guard let m = a.match, !input.indifferent.contains(a.axis) else { return true }
                return m[i] >= c.wildcardMinMatch
            }
            if !fits { continue }
            if best == nil || input.post.p[k] > best!.p { best = (i, input.post.p[k]) }
        }
        return best?.i
    }

    static func pick(_ i: Int, _ input: Input, contrastTo: Int?, wildcard: Bool, reasonOverride: String?) -> DishPick {
        let s = input.base
        let core = s.core
        let (reason, cites) = reasonOverride.map { ($0, []) } ?? self.reason(i, input)
        let k = input.post.indices.firstIndex(of: i)
        return DishPick(
            dish: core.dishes[i], reason: reason,
            contrast: contrastTo.map { contrast(i, to: $0, core: core) },
            isWildcard: wildcard,
            search: SearchQuery(core.dishes[i].search, qualifiers: s.filter.qualifiers),
            ask: s.filter.ask(i, core),
            notices: s.filter.notices(i, core),
            probability: k.map { input.post.p[$0] } ?? 0,
            citations: cites)
    }

    /// `template` with the dish's name for `{dish}`, or nil when the current
    /// restrictions fail the dish or it is not approved. The only way a dish's
    /// name gets into a reason (`ReasonNameTests`).
    static func naming(_ i: Int, in template: String, _ base: SessionBase) -> String? {
        guard base.allowed[i] else { return nil }
        return UnicodeText.filling(template, "{dish}", with: base.core.dishes[i].name)
    }

    /// Up to `citeMax` answers with c > 0 and m ≥ `citeMinMatch`, plus the
    /// strongest context factor, in a fixed template. Two answers can share
    /// a phrase ("from the sea"); the weaker one gives way to the next.
    static func reason(_ i: Int, _ input: Input) -> (String, [Citation]) {
        let core = input.base.core
        let c = core.config
        let t = c.text
        var scored: [(c: Double, order: Int, rec: AnswerRecord, m: Double)] = []
        if input.mode == .guided {
            for (n, a) in input.answers.enumerated() {
                guard let m = a.match, !input.indifferent.contains(a.axis), a.phrase != nil else { continue }
                let contribution = DMath.log(a.row[i]) - DMath.log(a.predictive)
                if contribution > 0 && m[i] >= c.citeMinMatch { scored.append((contribution, n, a, m[i])) }
            }
        }
        scored.sort { $0.c != $1.c ? $0.c > $1.c : $0.order < $1.order }
        var said: Set<ScalarText> = []
        let cited = scored.filter { said.insert(ScalarText(UnicodeText.caseFold($0.rec.phrase!.unicodeScalars))).inserted }
            .prefix(c.citeMax).sorted { $0.order < $1.order }
        let phrases = cited.compactMap(\.rec.phrase)
        let context = contextPhrases(i, input, max: input.mode == .instant ? 2 : 1)
        var text: String
        if !phrases.isEmpty {
            text = phrases.joined(separator: t.and)
            if !context.isEmpty { text += t.answersThenContext + context.joined(separator: t.answersThenContext) }
        } else if !context.isEmpty {
            text = context.joined(separator: t.answersThenContext)
        } else {
            return (t.fallback, [])
        }
        let cites = cited.map {
            Citation(questionId: core.questions[$0.rec.question].id,
                     optionId: core.questions[$0.rec.question].question.options[$0.rec.chosen].id, match: $0.m)
        }
        return (UnicodeText.capitalizedASCII(text) + ".", cites)
    }

    /// Context factors by strength: favourite, slot fit, not had in a while.
    static func contextPhrases(_ i: Int, _ input: Input, max: Int) -> [String] {
        let s = input.base
        let c = s.core.config
        let t = c.text
        let h = s.prior.history
        var out: [(Double, Int, String)] = []
        if h.isFavourite(i, c) { out.append((c.reasonFavouriteScore, 0, t.favourite)) }
        let fit = s.prior.slotFit[i]
        let slot = s.prior.dominantSlot
        if fit >= c.reasonSlotMinFit {
            let day = t.weekdays.indices.contains(s.prior.time.weekday - 1) ? t.weekdays[s.prior.time.weekday - 1] : ""
            if let tmpl = t.slotWithDay[slot], !day.isEmpty {
                out.append((fit * c.reasonSlotScale, 1, UnicodeText.filling(tmpl, "{day}", with: day)))
            } else if let p = t.slot[slot] {
                out.append((fit * c.reasonSlotScale, 1, p))
            }
        }
        if let days = h.lastTakenDays[i], days >= c.whileDays { out.append((c.reasonWhileScore, 2, t.notInAWhile)) }
        out.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        return out.prefix(max).map(\.2)
    }

    /// "Lighter", "Same feel, Korean": the largest attribute difference,
    /// then the cuisine when it differs.
    static func contrast(_ i: Int, to j: Int, core: CatalogueIndex) -> String {
        let t = core.config.text
        var best: (attr: String, delta: Int)?
        for a in core.attributes {
            let delta = core.attr(i, a.id) - core.attr(j, a.id)
            if abs(delta) >= core.config.contrastMinDelta && (best == nil || abs(delta) > abs(best!.delta)) { best = (a.id, delta) }
        }
        var head = t.sameFeel
        if let b = best, let words = t.contrast[b.attr], words.count == 2 {
            head = b.delta < 0 ? words[0] : words[1]
        }
        let ci = core.dishes[i].cuisines.first ?? ""
        let cj = core.dishes[j].cuisines.first ?? ""
        if ci != cj, let label = core.cuisineLabel[ci] { return head + ", " + label }
        return head
    }
}
