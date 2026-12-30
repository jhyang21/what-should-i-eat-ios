import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Laws the allowed set obeys, checked without any second reading of the
/// rules: each law compares the filter with itself. A wrong rule that the
/// oracle shares (same data, same misreading) can still break a law.
@Suite struct SetLawTests {
    static let idx = HardFilterTests.wideIndex
    static let presets = Fixture.catalogue.vocabulary.restrictions.map(\.id)
    static let customs = Fixture.catalogue.vocabulary.synonyms.map(\.term).sorted()
        + ["no pork", "cilantro allergy", "Mushroom", "dragonfruit", "  SESAME  free "]

    static func allowed(_ r: RestrictionSettings, _ idx: CatalogueIndex = idx) -> Set<Int> {
        let f = HardFilter(r, core: idx)
        return Set(idx.dishes.indices.filter { f.allows($0, idx) })
    }

    /// Seeded random settings: a few presets and custom entries.
    static func randomSettings(_ rng: inout SplitMix64) -> RestrictionSettings {
        var p: [String] = []
        var c: [String] = []
        for _ in 0..<rng.nextInt(below: 4) { p.append(presets[rng.nextInt(below: presets.count)]) }
        for _ in 0..<rng.nextInt(below: 3) { c.append(customs[rng.nextInt(below: customs.count)]) }
        return RestrictionSettings(presets: p, custom: c)
    }

    static let trials = 300

    static let drafts = Set(idx.dishes.indices.filter { !idx.dishes[$0].isApproved })

    @Test func noRestrictionsAllowsEveryApprovedDish() {
        #expect(Self.allowed(.init()) == Set(Self.idx.dishes.indices).subtracting(Self.drafts))
    }

    /// allowed(A ∪ B) ⊆ allowed(A) ∩ allowed(B): rules never create one
    /// another. Equality holds when one side has no asking rule; when both
    /// ask, the union needs one entry that serves both, so it may be smaller.
    @Test func unionIsIntersection() {
        var rng = SplitMix64(seed: 1)
        var strictPairs = 0
        for _ in 0..<Self.trials {
            let a = Self.randomSettings(&rng)
            let b = Self.randomSettings(&rng)
            let both = RestrictionSettings(presets: a.presets + b.presets, custom: a.custom + b.custom)
            let meet = Self.allowed(a).intersection(Self.allowed(b))
            if !Self.asks(a) || !Self.asks(b) {
                strictPairs += 1
                #expect(Self.allowed(both) == meet, "\(a) + \(b)")
            } else {
                #expect(Self.allowed(both).isSubset(of: meet), "\(a) + \(b)")
            }
        }
        #expect(strictPairs > Self.trials / 2)
    }

    /// Whether any active item of `r` is a preset that asks.
    static func asks(_ r: RestrictionSettings) -> Bool {
        HardFilter(r, core: idx).items.contains {
            if case let .preset(rule) = $0.kind { return rule.asks }
            return false
        }
    }

    /// A dish shows as served, or through the one entry the filter names:
    /// with no ask, it fails no item; with one, every item it fails is a
    /// preset that asks, and without the entry's items it passes them all.
    /// Allergy presets never ask.
    @Test func asksOnlyAdmitThroughTheirEntry() {
        var rng = SplitMix64(seed: 3)
        var asked = 0
        for _ in 0..<Self.trials {
            let r = Self.randomSettings(&rng)
            let f = HardFilter(r, core: Self.idx)
            for i in Self.idx.dishes.indices where f.allows(i, Self.idx) {
                let failing = f.failing(i, Self.idx)
                if let k = f.askIndex(i, failing: failing, Self.idx) {
                    asked += 1
                    for n in failing {
                        guard case let .preset(rule) = f.items[n].kind else {
                            Issue.record("\(i) \(r): a custom item asked")
                            continue
                        }
                        #expect(rule.asks && rule.passes(Self.idx.askProfiles[i][k]), "\(i) \(r)")
                    }
                } else {
                    #expect(failing.isEmpty, "\(i) \(r)")
                }
            }
        }
        #expect(asked > 0)
        for r in Fixture.catalogue.vocabulary.restrictions where r.allergy {
            #expect(!Self.asks(.init(presets: [r.id])), "\(r.id)")
        }
    }

    /// Order and repeats do not matter.
    @Test func orderAndRepeatsDoNotMatter() {
        var rng = SplitMix64(seed: 2)
        for _ in 0..<Self.trials {
            let a = Self.randomSettings(&rng)
            let turned = RestrictionSettings(presets: (a.presets + a.presets).reversed(), custom: (a.custom + a.custom).reversed())
            #expect(Self.allowed(turned) == Self.allowed(a), "\(a)")
        }
    }

    /// A dish no allergen reviewer approved never passes: not with nothing
    /// active, with a rejected entry, or under any preset.
    @Test func draftsNeverPass() {
        #expect(!Self.drafts.isEmpty)
        for r in [.init(), .init(custom: ["a"])] + Self.presets.map({ RestrictionSettings(presets: [$0]) }) {
            #expect(Self.allowed(r).isDisjoint(with: Self.drafts), "\(r)")
        }
    }

    /// Raising one class's status on one dish (absent → crossContact →
    /// adaptable → mayContain → contains) never lets the dish into a set it
    /// was out of.
    @Test func raisingAStatusNeverAdmits() {
        let v = Fixture.catalogue.vocabulary
        // One ingredient per class: the one with the fewest classes.
        var carrier: [String: String] = [:]
        for i in v.ingredients.sorted(by: { ($0.classes.count, $0.id) < ($1.classes.count, $1.id) }) {
            for c in i.classes where carrier[c] == nil && !Fixture.index.diet.baseIngredients.contains(i.id) { carrier[c] = i.id }
        }
        var rng = SplitMix64(seed: 4)
        let base = Fixture.catalogue.dishes
        var ladders: [[Dish]] = []
        for _ in 0..<80 {
            let d = base[rng.nextInt(below: base.count)]
            let classes = v.allergenClasses.map(\.id).filter { carrier[$0] != nil }
            let c = classes[rng.nextInt(below: classes.count)]
            let ing = carrier[c]!
            // Holding an ingredient the dish already has would lower it.
            if d.ingredients.contains(ing) { continue }
            // Each step keeps the one before and raises it.
            let tag = "\(d.id)-\(c)-\(ladders.count)"
            let cross = d.crossContact + [c]
            let more = d.ingredients + [ing]
            let held = d.adaptable + [.hold(ing, "Hold it")]
            ladders.append([
                d.with(id: tag + "-0"),
                d.with(id: tag + "-1", crossContact: cross),
                d.with(id: tag + "-2", ingredients: more, crossContact: cross, adaptable: held),
                d.with(id: tag + "-3", ingredients: more, mayContain: d.mayContain + [c], crossContact: cross, adaptable: held),
                d.with(id: tag + "-4", ingredients: more, mayContain: d.mayContain + [c], crossContact: cross),
            ])
        }
        #expect(ladders.count >= 40)
        let idx = CatalogueIndex(Fixture.catalogue(ladders.flatMap { $0 }), config: .default)
        let pos = Dictionary(uniqueKeysWithValues: idx.dishes.enumerated().map { ($1.id, $0) })
        var settings: [RestrictionSettings] = []
        for p in Self.presets { settings.append(.init(presets: [p])) }
        for _ in 0..<40 { settings.append(Self.randomSettings(&rng)) }
        for r in settings {
            let ok = Self.allowed(r, idx)
            for ladder in ladders {
                for k in 1..<ladder.count where ok.contains(pos[ladder[k].id]!) {
                    #expect(ok.contains(pos[ladder[k - 1].id]!), "\(ladder[k].id) passes \(r) but \(ladder[k - 1].id) does not")
                }
            }
        }
    }
}
