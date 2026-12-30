import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

func recommendation(_ s: Session) -> Recommendation? {
    if case let .recommend(r) = s.nextStep { return r }
    return nil
}

/// Random preset sets, plus a custom entry now and then.
func randomRestrictions(_ rng: inout SplitMix64, presets: [String]) -> RestrictionSettings {
    var chosen: [String] = []
    for p in presets where rng.nextDouble() < 0.12 { chosen.append(p) }
    let customs = ["coriander", "peanut allergy", "mushroom", "no pork", "kosher", ""]
    let custom = rng.nextDouble() < 0.3 ? [customs[rng.nextInt(below: customs.count)]] : []
    return RestrictionSettings(presets: chosen, custom: custom)
}

@Suite struct RecommendTests {
    let engine = Engine(catalogue: Fixture.catalogue)
    var idx: CatalogueIndex { engine.core }

    static let planted = Fixture.dish("mushroom-risotto").with(id: "planted")

    static func engine(planted status: String) -> Engine {
        Engine(catalogue: Fixture.catalogue(Fixture.catalogue.dishes + [planted.with(status: status)]))
    }

    /// A planted dish that is not approved, with no restriction active:
    /// alone it gives no dish, and beside the others it is no candidate and
    /// cannot be chosen. Its approved twin is and can.
    @Test func unapprovedDishIsNeverRecommended() {
        for (status, shows) in [("approved", true), ("draft", false)] {
            let dish = Self.planted.with(status: status)
            let alone = Engine(catalogue: Fixture.catalogue([dish])).startSession(context: context())
            #expect((recommendation(alone.recommendNow())?.primary.dish.id == dish.id) == shows)
            if case .noDishes = alone.nextStep { #expect(!shows) } else { #expect(shows) }

            let among = Self.engine(planted: status)
            let started = among.startSession(context: context())
            let candidates = started.state.candidates(started.base).map { among.core.dishes[$0].id }
            #expect(candidates.contains(dish.id) == shows)
            #expect((started.recommendNow().choosing(dish.id) != nil) == shows)
        }
    }

    /// No refinement can name an unapproved dish, so its name reaches no
    /// reason. The approved twin can be named.
    @Test func unapprovedDishCannotBeRefined() {
        for (status, answers) in [("approved", true), ("draft", false)] {
            let s = Self.engine(planted: status).startSession(context: context()).recommendNow()
            for kind in Refinement.Kind.allCases {
                switch s.refining(Refinement(kind, dishId: Self.planted.id)) {
                case .noStrictImprovement(closest: nil): #expect(!answers, "\(kind)")
                default: #expect(answers, "\(kind)")
                }
            }
        }
    }

    /// A session saved while a dish was approved does not restore with it
    /// once it is not: the act that chose or named it no longer applies.
    @Test func restoreRefusesADishNoLongerApproved() throws {
        let before = Self.engine(planted: "approved")
        let after = Self.engine(planted: "draft")
        let revealed = before.startSession(context: context()).recommendNow()
        let chosen = try #require(revealed.choosing(Self.planted.id))
        let named = try #require(refined(revealed.refining(Refinement(.moreLike, dishId: Self.planted.id))))
        for s in [chosen, named] {
            let data = try JSONEncoder().encode(s)
            #expect(try before.restoreSession(from: data).nextStep == s.nextStep)
            #expect(throws: SessionError.actionDoesNotApply(index: 1)) { try after.restoreSession(from: data) }
        }
    }

    @Test func alternativesAreDiverseAndPassTheFilter() {
        var rng = SplitMix64(seed: 11)
        let presets = idx.vocabulary.restrictions.map(\.id)
        var checked = 0
        for seed in UInt64(0)..<300 {
            let r = randomRestrictions(&rng, presets: presets)
            let ctx = context(hour: Int(seed % 24), day: 6 + Int(seed % 7), seed: seed, restrictions: r)
            let (s, _) = run(engine, ctx, pick: randomPick(seed))
            let filter = HardFilter(r, core: idx)
            switch s.nextStep {
            case .ask: Issue.record("still asking")
            case .noDishes: #expect(idx.dishes.indices.allSatisfy { !filter.allows($0, idx) })
            case let .recommend(rec):
                checked += 1
                let picks = [rec.primary] + rec.alternatives
                let ids = picks.map { idx.indexById[$0.dish.id]! }
                #expect(Set(ids).count == ids.count)
                for i in ids { #expect(filter.allows(i, idx), "restriction violated by \(idx.dishes[i].id)") }
                for a in ids.indices {
                    for b in ids.indices where a < b {
                        #expect(idx.similarity(ids[a], ids[b]) <= idx.config.maxAltSimilarity)
                    }
                }
                for alt in rec.alternatives {
                    #expect(alt.dish.family != rec.primary.dish.family)
                    #expect(alt.contrast != nil)
                }
                #expect(rec.primary.contrast == nil)
                #expect(rec.alternatives.filter(\.isWildcard).count <= 1)
                #expect(rec.disclosures == filter.disclosures)
                #expect(filter.isActive == !rec.disclosures.isEmpty)
                for p in picks {
                    #expect(p.citations.count <= idx.config.citeMax)
                    for c in p.citations { #expect(c.match >= idx.config.citeMinMatch) }
                    let suffix = filter.qualifiers.map { " " + $0 }.joined()
                    #expect(p.search.term == p.dish.search.term + suffix)
                    #expect(p.search.qualifiers == filter.qualifiers)
                }
            }
        }
        #expect(checked > 250)
    }

    @Test func disclosuresAndNoticesWhenRestrictionsAreActive() {
        let r = RestrictionSettings(presets: ["vegetarian", "halal"], custom: ["dragonfruit"])
        let s = run(engine, context(restrictions: r), pick: randomPick(2)).0
        guard let rec = recommendation(s) else { Issue.record("no recommendation"); return }
        let byId = Dictionary(uniqueKeysWithValues: idx.vocabulary.restrictions.map { ($0.id, $0) })
        #expect(rec.disclosures.first == byId["vegetarian"]!.disclosure)
        #expect(rec.disclosures.contains(byId["halal"]!.disclosure))
        #expect(rec.disclosures.contains(idx.vocabulary.customDisclosure))
        #expect(Set(rec.disclosures).count == rec.disclosures.count)
        // The miss notice holds for every pick, last.
        for p in [rec.primary] + rec.alternatives {
            #expect(p.notices.last == "We can't check 'dragonfruit'. Confirm with the restaurant.")
        }
        if let q = byId["halal"]!.searchQualifier {
            #expect(rec.primary.search.term.hasSuffix(q))
            #expect(rec.primary.search.fallback.hasSuffix(q))
        }
        // No restriction, no disclosure.
        let plain = recommendation(run(engine, context(), pick: randomPick(2)).0)!
        #expect(plain.disclosures.isEmpty && plain.primary.notices.isEmpty)
    }

    @Test func rennetNoticeFollowsThePrimary() {
        let base = SessionBase(context(restrictions: .init(presets: ["vegetarian"])), core: idx)
        let parm = idx.dishes.indices.first { i in
            base.allowed[i] && !base.filter.notices(i, idx).isEmpty
        }
        guard let i = parm else { Issue.record("fixture has no vegetarian dish with a notice"); return }
        var s = SessionState.start(base)
        s.finished = true
        s.logw[i] += 50
        s.advance(base)
        guard case let .recommend(rec) = s.step else { Issue.record("no recommendation"); return }
        #expect(rec.primary.dish.id == idx.dishes[i].id)
        #expect(rec.primary.notices == base.filter.notices(i, idx))
    }

    @Test func reasonsCiteStrongAnswersAndUseTemplates() {
        var sawCitation = false
        for seed in UInt64(0)..<80 {
            let (s, _) = run(engine, context(seed: seed), pick: randomPick(seed + 1000))
            guard let rec = recommendation(s) else { continue }
            let r = rec.primary.reason
            #expect(r.hasSuffix(".") && r.first!.isUppercase, "\(r)")
            if !rec.primary.citations.isEmpty { sawCitation = true }
            var phrases: Set<String> = []
            for c in rec.primary.citations {
                let q = idx.questions[idx.questionById[c.questionId]!]
                let phrase = q.question.options.first { $0.id == c.optionId }!.reasonPhrase!
                #expect(r.lowercased().contains(phrase.lowercased()))
                #expect(phrases.insert(phrase.lowercased()).inserted, "\(r)")
            }
        }
        #expect(sawCitation)
    }

    @Test func reasonNeverRepeatsAPhrase() {
        // Two answers share "from the sea"; the third answer takes the
        // second slot instead of repeating it.
        let base = SessionBase(context(), core: idx)
        let i = idx.indexById["pad-thai"]!
        let row = idx.dishes.indices.map { $0 == i ? 1.0 : 0.1 }
        let match = idx.dishes.indices.map { _ in 1.0 }
        let answers = [("from the sea", "a"), ("From the sea", "b"), ("warm", "c")].enumerated().map { n, x in
            AnswerRecord(question: n, chosen: 0, axis: x.1, row: row, predictive: 0.2, match: match, phrase: x.0)
        }
        let input = Recommender.Input(
            post: SessionState.start(base).posterior(base), base: base, answers: answers, indifferent: [],
            mode: .guided, allowed: { _ in true }, primaryReason: nil, primaryPosition: nil)
        let (text, cites) = Recommender.reason(i, input)
        #expect(text.hasPrefix("From the sea and warm"), "\(text)")
        #expect(cites.map(\.questionId) == [idx.questions[0].id, idx.questions[2].id])
    }

    @Test func contrastNamesTheLargestGapAndCuisine() {
        let d = Fixture.dish("pho-bo-house")
        let light = d.with(id: "pho-light", cuisines: ["korean"], attr: attrs(d, rich: 0))
        let heavy = d.with(id: "pho-heavy", attr: attrs(d, rich: 4))
        let i2 = toyIndex([light, heavy])
        let a = i2.indexById["pho-light"]!
        let b = i2.indexById["pho-heavy"]!
        #expect(Recommender.contrast(a, to: b, core: i2) == "Lighter, " + i2.cuisineLabel["korean"]!)
        #expect(Recommender.contrast(b, to: a, core: i2).hasPrefix("Richer"))
        let twin = toyIndex([d, d.with(id: "pho-twin")])
        #expect(Recommender.contrast(0, to: 1, core: twin) == "Same feel")
    }

    @Test func wildcardComesFromAnUntakenCuisine() {
        let now = instant(hour: 12)
        var flagged = 0
        for seed in UInt64(0)..<120 {
            // Recent meals in two cuisines: neither may be the wildcard.
            let history = [
                HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: now.addingTimeInterval(-5 * 86_400)),
                HistoryEvent(dishId: "pho-bo-house", type: .accepted, timestamp: now.addingTimeInterval(-9 * 86_400)),
            ]
            let (s, _) = run(engine, context(seed: seed, history: history), pick: randomPick(seed))
            guard let rec = recommendation(s) else { continue }
            for w in rec.alternatives where w.isWildcard {
                flagged += 1
                #expect(!w.dish.cuisines.contains("thai") && !w.dish.cuisines.contains("vietnamese"))
            }
        }
        #expect(flagged > 0)
    }
}
