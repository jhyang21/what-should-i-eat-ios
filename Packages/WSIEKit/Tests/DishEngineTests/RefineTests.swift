import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

func refined(_ r: RefineResult) -> Session? {
    if case let .refined(s) = r { return s }
    return nil
}

@Suite struct RefineTests {
    let engine = Engine(catalogue: Fixture.catalogue)
    var idx: CatalogueIndex { engine.core }

    func guided(_ seed: UInt64) -> (Session, Recommendation) {
        let (s, _) = run(engine, context(seed: seed), pick: randomPick(seed))
        return (s, recommendation(s)!)
    }

    @Test func notThisIsNeverShownAgain() {
        for seed in UInt64(0)..<40 {
            var (s, rec) = guided(seed)
            var gone: [String] = []
            for _ in 0..<5 {
                gone.append(rec.primary.dish.id)
                guard let next = refined(s.refining(.notThis)) else { Issue.record("notThis failed"); break }
                s = next
                guard let r = recommendation(s) else { break }
                rec = r
                let shown = ([r.primary] + r.alternatives).map(\.dish.id)
                #expect(Set(shown).isDisjoint(with: gone))
                // Later refinements keep the exclusion.
                if let lighter = refined(s.refining(.lighter)), let lr = recommendation(lighter) {
                    #expect(Set(([lr.primary] + lr.alternatives).map(\.dish.id)).isDisjoint(with: gone))
                }
            }
        }
    }

    @Test func directionalOpsAreStrictlyBetterWhenPossible() {
        let ops: [(Refinement, String, Bool)] = [
            (.lighter, "rich", true), (.cheaper, "price", true), (.lessSpicy, "spice", true), (.warmer, "temp", false),
        ]
        var improved = 0
        var none = 0
        for seed in UInt64(0)..<40 {
            let (s, rec) = guided(seed)
            let star = idx.indexById[rec.primary.dish.id]!
            for (op, attr, lower) in ops {
                let x = idx.attr(star, attr)
                let better = s.state.candidates(s.base).filter { i in
                    i != star && (lower ? idx.attr(i, attr) < x : idx.attr(i, attr) > x)
                }
                switch s.refining(op) {
                case let .refined(n):
                    improved += 1
                    #expect(!better.isEmpty)
                    let r = recommendation(n)!
                    for p in [r.primary] + r.alternatives {
                        let y = p.dish.attr[attr] ?? 0
                        #expect(lower ? y < x : y > x, "\(op.kind) gave \(p.dish.id)")
                    }
                    let word = idx.config.text.contrast[attr]![lower ? 0 : 1]
                    #expect(r.primary.reason == "\(word) than \(rec.primary.dish.name)")
                    #expect(r.primary.citations.isEmpty)
                case let .noStrictImprovement(closest):
                    none += 1
                    #expect(better.isEmpty)
                    if let c = closest { #expect(c.dish.id != rec.primary.dish.id) }
                }
            }
        }
        #expect(improved > 0 && none >= 0)
    }

    @Test func noStrictImprovementLeavesTheSessionAlone() {
        // Force the primary to be the lightest dish left.
        let base = SessionBase(context(), core: idx)
        var st = SessionState.start(base)
        let lightest = st.candidates(base).min { idx.attr($0, "rich") < idx.attr($1, "rich") || (idx.attr($0, "rich") == idx.attr($1, "rich") && $0 < $1) }!
        let floor = idx.attr(lightest, "rich")
        for i in st.candidates(base) where idx.attr(i, "rich") < floor { st.excluded[i] = true }
        st.finished = true
        st.logw[lightest] += 50
        st.advance(base)
        let s = Session(base: base, actions: [], state: st)
        guard case let .noStrictImprovement(closest) = s.refining(.lighter) else {
            Issue.record("expected noStrictImprovement")
            return
        }
        let c = try! #require(closest)
        #expect(c.dish.attr["rich"] == floor)
    }

    @Test func onlyTheLatestDirectionIsHard() {
        for seed in UInt64(0)..<30 {
            let (s, rec) = guided(seed)
            guard let a = refined(s.refining(.lighter)), let ra = recommendation(a),
                  let b = refined(a.refining(.cheaper)), let rb = recommendation(b) else { continue }
            #expect((rb.primary.dish.attr["price"] ?? 0) < (ra.primary.dish.attr["price"] ?? 0))
            #expect(b.state.strict?.attribute == "price")
            _ = rec
        }
    }

    @Test func moreLikeThisMovesTowardTheDish() {
        for seed in UInt64(0)..<30 {
            let (s, rec) = guided(seed)
            guard let alt = rec.alternatives.first else { continue }
            let op = Refinement(.moreLike, dishId: alt.dish.id)
            guard let n = refined(s.refining(op)), let r = recommendation(n) else {
                Issue.record("moreLike failed")
                continue
            }
            let star = idx.indexById[alt.dish.id]!
            for p in [r.primary] + r.alternatives {
                let i = idx.indexById[p.dish.id]!
                #expect(i != star)
                #expect(idx.similarity(i, star) <= idx.config.moreLikeMaxSimilarity)
            }
            #expect(r.primary.reason == "More like \(alt.dish.name)")
        }
    }

    @Test func undoAndRestoreCoverRefinements() throws {
        let (s, rec) = guided(4)
        let n = try #require(refined(s.refining(.notThis)))
        let back = try #require(n.undoing())
        #expect(back.nextStep == .recommend(rec))
        let data = try JSONEncoder().encode(n)
        #expect(try engine.restoreSession(from: data).nextStep == n.nextStep)
    }
}
