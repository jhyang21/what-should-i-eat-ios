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
        let f = HardFilter(r, core: idx, customDisclosure: EngineConfig.default.customDisclosure)
        return Set(idx.dishes.indices.filter { f.allows($0, idx) })
    }

    /// Seeded random settings: a few presets and custom entries.
    static func randomSettings(_ rng: inout SplitMix64, optIn: Bool? = nil) -> RestrictionSettings {
        var p: [String] = []
        var c: [String] = []
        for _ in 0..<rng.nextInt(below: 4) { p.append(presets[rng.nextInt(below: presets.count)]) }
        for _ in 0..<rng.nextInt(below: 3) { c.append(customs[rng.nextInt(below: customs.count)]) }
        return RestrictionSettings(presets: p, custom: c, adaptableOptIn: optIn ?? (rng.nextDouble() < 0.5))
    }

    static let trials = 300

    @Test func noRestrictionsAllowsEveryDish() {
        #expect(Self.allowed(.init()).count == Self.idx.dishes.count)
        #expect(Self.allowed(.init(adaptableOptIn: true)).count == Self.idx.dishes.count)
    }

    /// allowed(A ∪ B) = allowed(A) ∩ allowed(B): every rule is a filter of
    /// its own, so rules neither cancel nor create one another.
    @Test func unionIsIntersection() {
        var rng = SplitMix64(seed: 1)
        for _ in 0..<Self.trials {
            let optIn = rng.nextDouble() < 0.5
            let a = Self.randomSettings(&rng, optIn: optIn)
            let b = Self.randomSettings(&rng, optIn: optIn)
            let both = RestrictionSettings(presets: a.presets + b.presets, custom: a.custom + b.custom, adaptableOptIn: optIn)
            #expect(Self.allowed(both) == Self.allowed(a).intersection(Self.allowed(b)), "\(a) + \(b)")
        }
    }

    /// Order and repeats do not matter.
    @Test func orderAndRepeatsDoNotMatter() {
        var rng = SplitMix64(seed: 2)
        for _ in 0..<Self.trials {
            let a = Self.randomSettings(&rng)
            let turned = RestrictionSettings(presets: (a.presets + a.presets).reversed(), custom: (a.custom + a.custom).reversed(),
                                             adaptableOptIn: a.adaptableOptIn)
            #expect(Self.allowed(turned) == Self.allowed(a), "\(a)")
        }
    }

    /// Opting in to "ask to leave out" only ever adds dishes, and never
    /// changes what allergy presets allow.
    @Test func optInOnlyAdds() {
        var rng = SplitMix64(seed: 3)
        for _ in 0..<Self.trials {
            let off = Self.randomSettings(&rng, optIn: false)
            let on = RestrictionSettings(presets: off.presets, custom: off.custom, adaptableOptIn: true)
            #expect(Self.allowed(off).isSubset(of: Self.allowed(on)), "\(off)")
        }
        for r in Fixture.catalogue.vocabulary.restrictions where r.allergy {
            #expect(Self.allowed(.init(presets: [r.id])) == Self.allowed(.init(presets: [r.id], adaptableOptIn: true)), "\(r.id)")
        }
    }

    /// A dish no allergen reviewer approved passes no preset that names a
    /// class: its classes are unknown.
    @Test func draftsPassNoPreset() {
        let drafts = Set(Self.idx.dishes.indices.filter { Self.idx.dishes[$0].review.status != "approved" })
        #expect(!drafts.isEmpty)
        for r in Fixture.catalogue.vocabulary.restrictions where !r.excludes.isEmpty || !r.excludesTogether.isEmpty {
            #expect(Self.allowed(.init(presets: [r.id], adaptableOptIn: true)).isDisjoint(with: drafts), "\(r.id)")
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
            let cross = (d.crossContact ?? []) + [c]
            let more = d.ingredients + [ing]
            let held = d.adaptable + [.init(remove: ing, note: "Hold it")]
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
        for p in Self.presets { settings += [.init(presets: [p]), .init(presets: [p], adaptableOptIn: true)] }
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
