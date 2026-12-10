import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// A second, deliberately plain reading of the diet rules in
/// `Catalogue/README.md`: strings and sets, no bit masks. The filter must
/// agree with it on every dish and every restriction combination.
struct ReferenceDiet {
    let classes: [String]
    let ingredientClasses: [String: [String]]
    let cuisineMay: [String: [String]]
    let ingredientMay: [String: [String]]
    let presets: [Restriction]
    let crossNoticeExists: Bool

    init(_ v: Vocabulary) {
        classes = v.allergenClasses.map(\.id)
        var ic: [String: [String]] = [:]
        var im: [String: [String]] = [:]
        for i in v.ingredients {
            ic[i.id] = i.classes
            im[i.id] = i.mayContain
        }
        ingredientClasses = ic
        ingredientMay = im
        cuisineMay = v.cuisineMayContain
        presets = v.restrictions
        crossNoticeExists = v.crossContactNotice != nil
    }

    func statuses(_ d: Dish) -> [String: String] {
        let removable = Set(d.adaptable.map(\.remove))
        var contains: Set<String> = []
        var adapt: Set<String> = []
        var unknownIngredient = false
        for i in d.ingredients {
            guard let cs = ingredientClasses[i] else { unknownIngredient = true; continue }
            if removable.contains(i) { adapt.formUnion(cs) } else { contains.formUnion(cs) }
        }
        var may = Set(d.mayContain)
        for c in d.cuisines { may.formUnion(cuisineMay[c] ?? []) }
        for i in d.ingredients { may.formUnion(ingredientMay[i] ?? []) }
        let cross = Set(d.crossContact ?? [])
        var st: [String: String] = [:]
        for c in classes {
            if contains.contains(c) { st[c] = "contains" }
            else if may.contains(c) { st[c] = "mayContain" }
            // A class an ingredient brings keeps its own status: the spec order
            // would let crossContact hide a removable ingredient.
            else if cross.contains(c) && !adapt.contains(c) { st[c] = "crossContact" }
            else if adapt.contains(c) { st[c] = "adaptable" }
            else if d.review.status == "approved" && !unknownIngredient { st[c] = "absent" }
            else { st[c] = "unknown" }
        }
        return st
    }

    func passes(_ p: Restriction, _ st: [String: String], optIn: Bool) -> Bool {
        func ok(_ c: String) -> Bool {
            st[c] == "absent" || (st[c] == "adaptable" && optIn && p.adaptableAllowed && !p.allergy)
        }
        // crossContact passes a lone exclusion for non-allergy rules, never a pair.
        for c in p.excludes where !ok(c) && !(st[c] == "crossContact" && !p.allergy && crossNoticeExists) { return false }
        for pair in p.excludesTogether where pair.count == 2 && !ok(pair[0]) && !ok(pair[1]) { return false }
        return true
    }
}

@Suite struct HardFilterTests {
    static let v = Fixture.catalogue.vocabulary

    /// Fixtures plus edited copies: not approved, an unknown ingredient,
    /// authored mayContain and crossContact, and adaptable removals.
    static let wideDishes: [Dish] = {
        var ds: [Dish] = []
        for d in Fixture.catalogue.dishes {
            ds.append(d)
            ds.append(d.with(id: d.id + "-draft", status: "draft"))
            ds.append(d.with(id: d.id + "-unknown", ingredients: d.ingredients + ["not_an_ingredient"]))
            ds.append(d.with(id: d.id + "-may", mayContain: ["peanut", "sesame", "gluten"]))
            ds.append(d.with(id: d.id + "-cross", crossContact: ["peanut", "fish", "pork", "dairy", "alcohol"]))
            if let first = d.ingredients.first(where: { !Fixture.index.diet.baseIngredients.contains($0) }) {
                ds.append(d.with(id: d.id + "-adapt", adaptable: [.init(remove: first, note: "Hold the \(first)")]))
            }
        }
        return ds
    }()

    static let wideIndex = CatalogueIndex(Fixture.catalogue(wideDishes), config: .default)
    static let wideSpecIndex = CatalogueIndex(Catalogue(vocabulary: Fixture.specVocabulary, dishes: wideDishes),
                                              config: .default)

    func filter(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.index) -> HardFilter {
        HardFilter(s, core: idx, customDisclosure: EngineConfig.default.customDisclosure)
    }

    func allowed(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.index) -> [String] {
        let f = filter(s, idx)
        return idx.dishes.indices.filter { f.allows($0, idx) }.map { idx.dishes[$0].id }
    }

    /// Run once with the vocabulary as it stands and once with the spec
    /// f4938ef data, where crossContact passes non-allergy presets.
    @Test(arguments: [false, true]) func everyPresetCombinationMatchesTheReference(spec: Bool) {
        let idx = spec ? Self.wideSpecIndex : Self.wideIndex
        let ref = ReferenceDiet(idx.vocabulary)
        let presets = idx.vocabulary.restrictions
        #expect(presets.count == 12)
        // Per dish and preset, the reference verdict; a combination passes
        // when every chosen preset passes.
        let st = idx.dishes.map(ref.statuses)
        var checked = 0
        for optIn in [false, true] {
            let verdict = st.map { s in presets.map { ref.passes($0, s, optIn: optIn) } }
            for combo in 0..<(1 << presets.count) {
                let chosen = presets.indices.filter { combo & (1 << $0) != 0 }
                let f = filter(RestrictionSettings(presets: chosen.map { presets[$0].id }, adaptableOptIn: optIn), idx)
                for i in idx.dishes.indices {
                    let want = chosen.allSatisfy { verdict[i][$0] }
                    if f.allows(i, idx) != want {
                        Issue.record("\(idx.dishes[i].id) combo \(chosen.map { presets[$0].id }) optIn \(optIn)")
                        return
                    }
                    checked += 1
                }
            }
        }
        #expect(checked == 2 * 4096 * idx.dishes.count)
    }

    @Test func mayContainAndUnknownFailAllergies() {
        let idx = Self.wideIndex
        let nutFree = allowed(.init(presets: ["nut_free"]), idx)
        #expect(nutFree.contains("buttermilk-pancakes"))
        #expect(!nutFree.contains("buttermilk-pancakes-may"))
        #expect(!nutFree.contains("buttermilk-pancakes-draft"))
        #expect(!nutFree.contains("buttermilk-pancakes-unknown"))
        // Cuisine defaults count as mayContain: Chinese carries peanut.
        #expect(!nutFree.contains("pork-dumplings"))
        // Same through a custom class entry.
        let custom = allowed(.init(custom: ["peanut allergy"]), idx)
        #expect(custom.contains("buttermilk-pancakes"))
        #expect(!custom.contains("buttermilk-pancakes-may"))
        #expect(!custom.contains("buttermilk-pancakes-draft"))
        #expect(!custom.contains("pork-dumplings"))
    }

    @Test func corianderMapsToCilantro() {
        guard case let .mapped(_, ings, _, _)? = HardFilter.resolve("Coriander", synonyms: Fixture.index.synonyms) else {
            Issue.record("coriander did not map")
            return
        }
        #expect(ings.contains("cilantro"))
        let ok = allowed(.init(custom: ["coriander"]))
        for id in ["chilaquiles", "tacos-al-pastor", "chips-and-guacamole", "banh-mi"] { #expect(!ok.contains(id)) }
        #expect(ok.contains("buttermilk-pancakes"))
    }

    @Test func unmappedEntryGivesNoticeAndSubstringExclusion() {
        let f = filter(.init(custom: ["  Risotto  allergy "]))
        #expect(f.unmappedNotices == ["We can't check 'Risotto  allergy'. Confirm with the restaurant."])
        let ok = allowed(.init(custom: ["Risotto allergy"]))
        #expect(!ok.contains("mushroom-risotto"))
        #expect(ok.count == Fixture.catalogue.dishes.count - 1)
        // Ingredient names count too: "tamarind" is an ingredient of pad thai.
        #expect(HardFilter.resolve("tamarind", synonyms: Fixture.index.synonyms) != nil)
        #expect(!allowed(.init(custom: ["tamarind"])).contains("pad-thai"))
        #expect(filter(.init(custom: ["tamarind"])).disclosures == [EngineConfig.default.customDisclosure])
    }

    @Test func halalExcludesPorkAndAlcohol() {
        let ok = allowed(.init(presets: ["halal"]))
        let idx = Fixture.index
        let pork = idx.diet.classBit["pork"]!
        let alcohol = idx.diet.classBit["alcohol"]!
        for (i, d) in idx.dishes.enumerated() {
            let p = idx.profiles[i]
            if p.status(pork) != .absent || p.status(alcohol) != .absent { #expect(!ok.contains(d.id), "\(d.id)") }
        }
        #expect(!ok.contains("spaghetti-carbonara"))
        #expect(!ok.contains("unagi-don")) // mirin
        #expect(ok.contains("chana-masala"))
    }

    @Test func kosherFailsMeatWithDairyOrFish() {
        let base = Fixture.dish("bibimbap")
        let beefCheese = base.with(id: "beef-cheese", ingredients: ["beef", "jasmine_rice", "cheddar"], cuisines: ["american"])
        let beefWorcestershire = base.with(id: "beef-worcestershire", ingredients: ["beef", "jasmine_rice", "worcestershire"], cuisines: ["american"])
        let beefOnly = base.with(id: "beef-only", ingredients: ["beef", "jasmine_rice"], cuisines: ["american"])
        let idx = CatalogueIndex(Fixture.catalogue([beefCheese, beefWorcestershire, beefOnly]), config: .default)
        let ok = allowed(.init(presets: ["kosher"]), idx)
        #expect(ok == ["beef-only"])
        #expect(!allowed(.init(presets: ["kosher"])).contains("classic-cheeseburger"))
    }

    @Test func kosherTypedEqualsThePreset() {
        let idx = Self.wideIndex
        for typed in ["kosher", "Kosher", "kosher-style"] {
            let a = filter(.init(presets: ["kosher"]), idx)
            let b = filter(.init(custom: [typed]), idx)
            #expect(allowed(.init(presets: ["kosher"]), idx) == allowed(.init(custom: [typed]), idx))
            #expect(a.disclosures == b.disclosures)
            #expect(a.qualifiers == b.qualifiers && a.qualifiers == ["kosher"])
            #expect(b.unmappedNotices.isEmpty)
        }
        // "vegan" typed keeps its adaptable setting.
        #expect(allowed(.init(presets: ["vegan"], adaptableOptIn: true), idx)
                == allowed(.init(custom: ["vegan"], adaptableOptIn: true), idx))
    }

    @Test func peanutAllergyMapsToThePeanutClass() {
        guard case let .mapped(_, ings, classes, preset)? = HardFilter.resolve("Peanut Allergy", synonyms: Fixture.index.synonyms)
        else { Issue.record("no match"); return }
        #expect(classes == ["peanut"] && ings.isEmpty && preset == nil)
        // The strip rule: "no peanuts" and "peanut-free" reach the same class.
        for typed in ["no peanuts", "peanut-free", "peanut free", "PEANUT INTOLERANCE"] {
            guard case let .mapped(_, _, cs, _)? = HardFilter.resolve(typed, synonyms: Fixture.index.synonyms)
            else { Issue.record("\(typed) did not map"); continue }
            #expect(cs == ["peanut"], "\(typed)")
        }
    }

    @Test func vegetarianParmesanPassesWithRennetNotice() {
        let idx = Fixture.index
        let f = filter(.init(presets: ["vegetarian"]))
        let i = idx.indexById["mushroom-risotto"]!
        #expect(f.allows(i, idx))
        #expect(f.notices(i, idx) == ["Often made with animal rennet."])
        let j = idx.indexById["chana-masala"]!
        #expect(f.notices(j, idx).isEmpty)
        #expect(filter(.init(presets: ["vegan"])).notices(i, idx).isEmpty)
    }

    @Test func adaptableNeedsOptInAndNeverHelpsAllergies() {
        let idx = Fixture.index
        let i = idx.indexById["breakfast-burrito"]!
        #expect(!filter(.init(presets: ["vegetarian"])).allows(i, idx))
        let opted = filter(.init(presets: ["vegetarian"], adaptableOptIn: true))
        #expect(opted.allows(i, idx))
        #expect(opted.adaptations(i, idx) == ["Most places will leave out the bacon"])
        #expect(filter(.init(presets: ["dairy_free"], adaptableOptIn: true)).adaptations(i, idx).isEmpty)
        // Pork from the removable bacon still fails halal: halal is not adaptable.
        let halal = filter(.init(presets: ["halal"], adaptableOptIn: true))
        #expect(!halal.allows(i, idx))
        // A custom class entry is an allergy rule: adaptable never passes it.
        #expect(!filter(.init(custom: ["pork"], adaptableOptIn: true)).allows(i, idx))
    }

    @Test func disclosuresFollowPresetOrderOnce() {
        let f = filter(.init(presets: ["kosher", "soy_free", "vegan", "gluten_free"], custom: ["sesame"]))
        let r = Self.v.restrictions
        func d(_ id: String) -> String { r.first { $0.id == id }!.disclosure }
        #expect(f.disclosures == [d("vegan"), d("soy_free"), d("kosher")])
        #expect(filter(.init()).disclosures.isEmpty)
        #expect(!filter(.init()).isActive)
        #expect(filter(.init(custom: ["   "])).resolutions.isEmpty)
    }

    @Test func unknownPresetFailsClosed() {
        #expect(allowed(.init(presets: ["no_such_preset"])).isEmpty)
    }
}

/// Spec f4938ef rules: mayContain from dishes and ingredients, crossContact,
/// kosher poultry+fish, and the new notices. Data comes from
/// `Fixture.specVocabulary` until `Catalogue/` holds it.
@Suite struct CrossContactTests {
    func filter(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.specIndex) -> HardFilter {
        HardFilter(s, core: idx, customDisclosure: EngineConfig.default.customDisclosure)
    }

    func index(_ dishes: [Dish]) -> CatalogueIndex {
        CatalogueIndex(Catalogue(vocabulary: Fixture.specVocabulary, dishes: dishes), config: .default)
    }

    @Test func mayContainFailsEveryRestrictionThatExcludesTheClass() {
        let base = Fixture.dish("chana-masala")
        let idx = index([base, base.with(id: "may-pork", mayContain: ["pork"])])
        let plain = idx.indexById["chana-masala"]!
        let may = idx.indexById["may-pork"]!
        for preset in ["vegetarian", "halal", "kosher"] {
            #expect(filter(.init(presets: [preset]), idx).allows(plain, idx), "\(preset)")
            #expect(!filter(.init(presets: [preset]), idx).allows(may, idx), "\(preset)")
        }
        // An ingredient's own mayContain counts: pancake batter may carry tree nuts.
        let idx2 = Fixture.specIndex
        let pancakes = idx2.indexById["buttermilk-pancakes"]!
        #expect(idx2.profiles[pancakes].status(idx2.diet.classBit["tree_nut"]!) == .mayContain)
        #expect(!filter(.init(presets: ["nut_free"])).allows(pancakes, idx2))
        #expect(filter(.init(presets: ["nut_free"]), Fixture.index).allows(Fixture.index.indexById["buttermilk-pancakes"]!, Fixture.index))
    }

    @Test func crossContactFailsAllergiesOnlyAndGivesTheNotice() {
        let idx = Fixture.specIndex
        let i = idx.indexById["falafel-wrap"]!
        let p = idx.profiles[i]
        #expect(p.status(idx.diet.classBit["fish"]!) == .crossContact)
        for allergy in ["fish_free", "shellfish_free"] {
            #expect(!filter(.init(presets: [allergy])).allows(i, idx), "\(allergy)")
        }
        #expect(!filter(.init(custom: ["fish allergy"])).allows(i, idx))
        let notes = ["Shares equipment with Fish.", "Shares equipment with Shellfish."]
        for preset in ["vegetarian", "vegan"] {
            let f = filter(.init(presets: [preset]))
            #expect(f.allows(i, idx), "\(preset)")
            #expect(f.notices(i, idx) == notes, "\(preset)")
        }
        // Kosher names shellfish alone and fish only in a pair with poultry.
        #expect(filter(.init(presets: ["kosher"])).notices(i, idx) == ["Shares equipment with Shellfish."])
        // An allergy preset that fails the dish adds no notice for it.
        #expect(filter(.init(presets: ["fish_free"])).notices(i, idx).isEmpty)
        // A dish without crossContact gets no such notice.
        #expect(filter(.init(presets: ["vegetarian"])).notices(idx.indexById["chana-masala"]!, idx).isEmpty)
    }

    @Test func crossContactFailsEverythingWithoutTheNotice() {
        let idx = Fixture.index
        let i = idx.indexById["falafel-wrap"]!
        for preset in ["vegetarian", "vegan", "kosher", "fish_free"] {
            #expect(!filter(.init(presets: [preset]), idx).allows(i, idx), "\(preset)")
        }
    }

    @Test func unknownStatusFailsEveryRestriction() {
        let d = Fixture.dish("chana-masala")
        let idx = index([d.with(id: "draft", status: "draft")])
        for preset in ["vegetarian", "halal", "kosher", "nut_free"] {
            #expect(!filter(.init(presets: [preset]), idx).allows(0, idx), "\(preset)")
        }
    }

    @Test func kosherFailsChickenWithFishSauce() {
        let base = Fixture.dish("bibimbap")
        let idx = index([
            base.with(id: "chicken-fish-sauce", ingredients: ["chicken", "jasmine_rice", "fish_sauce"], cuisines: ["american"]),
            base.with(id: "chicken-only", ingredients: ["chicken", "jasmine_rice"], cuisines: ["american"]),
            // A pair fails when both classes are anything but absent, so
            // crossContact never passes a pair.
            base.with(id: "chicken-cross-fish", ingredients: ["chicken", "jasmine_rice"], crossContact: ["fish"],
                      cuisines: ["american"]),
        ])
        let ok = idx.dishes.indices.filter { filter(.init(presets: ["kosher"]), idx).allows($0, idx) }
        #expect(ok.map { idx.dishes[$0].id } == ["chicken-only"])
    }

    @Test func halalAndKosherGiveRennetAndAlcoholNotices() {
        let base = Fixture.dish("chana-masala")
        let idx = index([
            base.with(id: "parmesan", ingredients: ["chickpea", "parmesan"]),
            base.with(id: "mirin", ingredients: ["chickpea", "mirin"]),
        ])
        let parmesan = idx.indexById["parmesan"]!
        let mirin = idx.indexById["mirin"]!
        let rennet = "Often made with animal rennet."
        let alcohol = "May be cooked with wine or spirits."
        #expect(filter(.init(presets: ["halal"]), idx).notices(parmesan, idx) == [rennet])
        #expect(filter(.init(presets: ["kosher"]), idx).notices(parmesan, idx) == [rennet])
        #expect(filter(.init(presets: ["kosher"]), idx).notices(mirin, idx) == [alcohol])
        #expect(filter(.init(presets: ["halal"]), idx).notices(mirin, idx).isEmpty)
        #expect(filter(.init(presets: ["halal", "kosher", "vegetarian"]), idx).notices(parmesan, idx) == [rennet])
    }
}
