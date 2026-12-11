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
    let implies: [String: [String]]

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
        implies = v.classImplies
    }

    /// The set plus every class `classImplies` reaches from it.
    func close(_ s: Set<String>) -> Set<String> {
        var out = s
        var todo = Array(s)
        while let c = todo.popLast() {
            for x in implies[c] ?? [] where out.insert(x).inserted { todo.append(x) }
        }
        return out
    }

    func statuses(_ d: Dish) -> [String: String] {
        let removable = Set(d.adaptable.map(\.remove))
        var contains: Set<String> = []
        var adapt: Set<String> = []
        var may = Set(d.mayContain)
        var unknownIngredient = false
        for i in d.ingredients {
            guard let cs = ingredientClasses[i] else { unknownIngredient = true; continue }
            // An ingredient's own mayContain goes where the ingredient goes.
            if removable.contains(i) {
                adapt.formUnion(cs + (ingredientMay[i] ?? []))
            } else {
                contains.formUnion(cs)
                may.formUnion(ingredientMay[i] ?? [])
            }
        }
        for i in d.sometimes ?? [] {
            guard let cs = ingredientClasses[i] else { unknownIngredient = true; continue }
            may.formUnion(cs + (ingredientMay[i] ?? []))
        }
        for c in d.cuisines { may.formUnion(cuisineMay[c] ?? []) }
        contains = close(contains)
        may = close(may)
        adapt = close(adapt)
        let cross = close(Set(d.crossContact ?? []))
        var st: [String: String] = [:]
        for c in classes {
            if contains.contains(c) { st[c] = "contains" }
            else if may.contains(c) { st[c] = "mayContain" }
            else if adapt.contains(c) { st[c] = "adaptable" }
            else if cross.contains(c) { st[c] = "crossContact" }
            else if d.review.status == "approved" && !unknownIngredient { st[c] = "absent" }
            else { st[c] = "unknown" }
        }
        return st
    }

    func passes(_ p: Restriction, _ st: [String: String], optIn: Bool) -> Bool {
        func ok(_ c: String) -> Bool {
            st[c] == "absent" || (st[c] == "adaptable" && optIn && p.adaptableAllowed && !p.allergy)
                || (st[c] == "crossContact" && !p.allergy)
        }
        for c in p.excludes where !ok(c) { return false }
        for pair in p.excludesTogether where pair.count == 2 && !ok(pair[0]) && !ok(pair[1]) { return false }
        return true
    }
}

@Suite struct HardFilterTests {
    static let v = Fixture.catalogue.vocabulary

    /// Fixtures plus edited copies: not approved, an unknown ingredient,
    /// authored mayContain and crossContact, adaptable removals (alone and
    /// with the removed classes also in crossContact), `sometimes`
    /// ingredients, and an ingredient with its own mayContain (cornbread:
    /// pork), held and not.
    static let wideDishes: [Dish] = {
        var ds: [Dish] = []
        for d in Fixture.catalogue.dishes {
            ds.append(d)
            ds.append(d.with(id: d.id + "-draft", status: "draft"))
            ds.append(d.with(id: d.id + "-unknown", ingredients: d.ingredients + ["not_an_ingredient"]))
            ds.append(d.with(id: d.id + "-may", mayContain: ["peanut", "sesame", "gluten"]))
            ds.append(d.with(id: d.id + "-cross", crossContact: ["peanut", "fish", "pork", "dairy", "alcohol"]))
            if let first = d.ingredients.first(where: { !Fixture.index.diet.baseIngredients.contains($0) }) {
                let hold = [Dish.Adaptation(remove: first, note: "Hold the \(first)")]
                ds.append(d.with(id: d.id + "-adapt", adaptable: hold))
                let held = Self.v.ingredients.first { $0.id == first }!
                ds.append(d.with(id: d.id + "-adapt-cross", crossContact: held.classes + held.mayContain, adaptable: hold))
            }
            // bacon brings pork, meat and animal_product; chicken_stock brings
            // poultry and its own mayContain (gluten, soy, dairy).
            ds.append(d.with(id: d.id + "-some", sometimes: ["bacon", "chicken_stock"].filter { !d.ingredients.contains($0) }))
            ds.append(d.with(id: d.id + "-some-unknown", sometimes: ["not_an_ingredient"]))
            if !d.ingredients.contains("cornbread") {
                let withBread = d.ingredients + ["cornbread"]
                ds.append(d.with(id: d.id + "-bread", ingredients: withBread))
                ds.append(d.with(id: d.id + "-bread-held", ingredients: withBread,
                                 adaptable: d.adaptable + [.init(remove: "cornbread", note: "Hold the cornbread")]))
            }
        }
        return ds
    }()

    static let wideIndex = CatalogueIndex(Fixture.catalogue(wideDishes), config: .default)

    func filter(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.index) -> HardFilter {
        HardFilter(s, core: idx)
    }

    func allowed(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.index) -> [String] {
        let f = filter(s, idx)
        return idx.dishes.indices.filter { f.allows($0, idx) }.map { idx.dishes[$0].id }
    }

    @Test func everyPresetCombinationMatchesTheReference() {
        let idx = Self.wideIndex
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
        #expect(filter(.init(custom: ["tamarind"])).disclosures == [Self.v.customDisclosure])
        // So do `sometimes` names: "tzatziki" maps to nothing.
        let base = Fixture.dish("chana-masala")
        let idx = CatalogueIndex(Fixture.catalogue([base.with(id: "with-tzatziki", sometimes: ["tzatziki"]), base]), config: .default)
        guard case .unmapped? = HardFilter.resolve("tzatziki", synonyms: idx.synonyms) else {
            Issue.record("tzatziki mapped")
            return
        }
        #expect(allowed(.init(custom: ["tzatziki"]), idx) == ["chana-masala"])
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
        // Presets first, deduplicated; then the custom-entry disclosure from the vocabulary.
        #expect(f.disclosures == [d("vegan"), d("soy_free"), d("kosher"), Self.v.customDisclosure])
        #expect(filter(.init()).disclosures.isEmpty)
        #expect(!filter(.init()).isActive)
        #expect(filter(.init(custom: ["   "])).resolutions.isEmpty)
    }

    @Test func unknownPresetFailsClosed() {
        #expect(allowed(.init(presets: ["no_such_preset"])).isEmpty)
        // A known preset beside it must not reopen the filter.
        #expect(!allowed(.init(presets: ["dairy_free"])).isEmpty)
        #expect(allowed(.init(presets: ["dairy_free", "no_such_preset"])).isEmpty)
        #expect(allowed(.init(presets: ["no_such_preset"], custom: ["sesame"])).isEmpty)
    }
}

/// mayContain from dishes and ingredients, crossContact, kosher
/// poultry+fish, and the preset notices.
@Suite struct CrossContactTests {
    func filter(_ s: RestrictionSettings, _ idx: CatalogueIndex = Fixture.index) -> HardFilter {
        HardFilter(s, core: idx)
    }

    func index(_ dishes: [Dish]) -> CatalogueIndex {
        CatalogueIndex(Fixture.catalogue(dishes), config: .default)
    }

    static func crossNote(_ label: String) -> String { "May share a fryer, grill or other equipment with \(label)." }

    @Test func mayContainFailsEveryRestrictionThatExcludesTheClass() {
        let base = Fixture.dish("chana-masala")
        let idx = index([base, base.with(id: "may-pork", mayContain: ["pork"])])
        let plain = idx.indexById["chana-masala"]!
        let may = idx.indexById["may-pork"]!
        for preset in ["vegetarian", "halal", "kosher"] {
            #expect(filter(.init(presets: [preset]), idx).allows(plain, idx), "\(preset)")
            #expect(!filter(.init(presets: [preset]), idx).allows(may, idx), "\(preset)")
        }
    }

    /// An ingredient's own mayContain counts where the ingredient goes:
    /// cornbread may hold pork (lard, bacon fat). Kept, it is mayContain;
    /// held, it is adaptable and leaves with the bread.
    @Test func ingredientMayContainFollowsTheIngredient() {
        let base = Fixture.dish("chana-masala")
        let bread = base.ingredients + ["cornbread"]
        let idx = index([
            base.with(id: "kept", ingredients: bread),
            base.with(id: "held", ingredients: bread, adaptable: [.init(remove: "cornbread", note: "Hold the cornbread")]),
        ])
        let pork = idx.diet.classBit["pork"]!
        let kept = idx.indexById["kept"]!, held = idx.indexById["held"]!
        #expect(idx.profiles[kept].status(pork) == .mayContain)
        #expect(idx.profiles[held].status(pork) == .adaptable)
        let veg = filter(.init(presets: ["vegetarian"], adaptableOptIn: true), idx)
        #expect(!veg.allows(kept, idx))
        #expect(veg.allows(held, idx))
        #expect(veg.adaptations(held, idx) == ["Hold the cornbread"])
        // Halal is not adaptable: held or not, the bread's maybe-pork fails it.
        let halal = filter(.init(presets: ["halal"], adaptableOptIn: true), idx)
        #expect(!halal.allows(kept, idx) && !halal.allows(held, idx))
    }

    @Test func crossContactFailsAllergiesOnlyAndGivesTheNotice() {
        let idx = Fixture.index
        let i = idx.indexById["falafel-wrap"]!
        let p = idx.profiles[i]
        #expect(p.status(idx.diet.classBit["fish"]!) == .crossContact)
        for allergy in ["fish_free", "shellfish_free"] {
            #expect(!filter(.init(presets: [allergy])).allows(i, idx), "\(allergy)")
        }
        #expect(!filter(.init(custom: ["fish allergy"])).allows(i, idx))
        let notes = [Self.crossNote("fish"), Self.crossNote("shellfish")]
        // Kosher names shellfish alone and fish in a pair with poultry. Vegan
        // also reads animal_product, which the shared fryer carries.
        for (preset, extra) in [("vegetarian", []), ("vegan", [Self.crossNote("animal products")]), ("kosher", [])] {
            let f = filter(.init(presets: [preset]))
            #expect(f.allows(i, idx), "\(preset)")
            #expect(f.notices(i, idx) == notes + extra, "\(preset)")
        }
        // An allergy preset that fails the dish adds no notice for it.
        #expect(filter(.init(presets: ["fish_free"])).notices(i, idx).isEmpty)
        // A dish without crossContact gets no such notice.
        #expect(filter(.init(presets: ["vegetarian"])).notices(idx.indexById["chana-masala"]!, idx).isEmpty)
    }

    /// A class can be both removable and on shared equipment: bacon comes
    /// off the burrito, but the grill still cooks pork. The status stays
    /// adaptable. Only a rule that takes adaptable through the opt-in
    /// passes it, and then shows the hold note and the shared-equipment notice.
    @Test func removableClassOnSharedEquipment() {
        let base = Fixture.dish("breakfast-burrito")
        let idx = index([base.with(id: "grill-pork", crossContact: ["pork"])])
        #expect(idx.profiles[0].status(idx.diet.classBit["pork"]!) == .adaptable)
        let meatPork = idx.diet.mask(["meat", "pork"])
        #expect(idx.profiles[0].cross & meatPork == meatPork)
        let veg = filter(.init(presets: ["vegetarian"], adaptableOptIn: true), idx)
        #expect(veg.allows(0, idx))
        #expect(veg.adaptations(0, idx) == ["Most places will leave out the bacon"])
        #expect(veg.notices(0, idx) == [Self.crossNote("meat"), Self.crossNote("pork")])
        #expect(!filter(.init(presets: ["vegetarian"]), idx).allows(0, idx))
        for preset in ["halal", "kosher"] {
            #expect(!filter(.init(presets: [preset], adaptableOptIn: true), idx).allows(0, idx), "\(preset)")
        }
        #expect(!filter(.init(custom: ["pork"], adaptableOptIn: true), idx).allows(0, idx))
    }

    /// `sometimes` ingredients turn up in some versions of the dish: their
    /// classes and their own mayContain become the dish's mayContain, and a
    /// custom entry for one blocks the dish.
    @Test func sometimesIngredientsAreMayContain() {
        let base = Fixture.dish("chana-masala")
        let idx = index([
            base.with(id: "stock", ingredients: ["chickpea", "tomato"], sometimes: ["chicken_stock"]),
            base.with(id: "bacon", ingredients: ["chickpea", "tomato"], sometimes: ["bacon"]),
            base.with(id: "unknown", ingredients: ["chickpea", "tomato"], sometimes: ["no_such_ingredient"]),
        ])
        let stock = idx.indexById["stock"]!, bacon = idx.indexById["bacon"]!
        for c in ["poultry", "animal_product", "gluten", "dairy", "soy"] {
            #expect(idx.profiles[stock].status(idx.diet.classBit[c]!) == .mayContain, "\(c)")
        }
        #expect(idx.profiles[bacon].status(idx.diet.classBit["pork"]!) == .mayContain)
        #expect(!filter(.init(presets: ["gluten_free"]), idx).allows(stock, idx))
        #expect(!filter(.init(presets: ["vegetarian"], adaptableOptIn: true), idx).allows(bacon, idx))
        #expect(!filter(.init(custom: ["bacon"]), idx).allows(bacon, idx))
        #expect(filter(.init(custom: ["bacon"]), idx).allows(stock, idx))
        #expect(!filter(.init(presets: ["nut_free"]), idx).allows(idx.indexById["unknown"]!, idx))
    }

    /// The engine closes each status set over `classImplies`, so a dish
    /// that names only beef still fails a rule on meat or animal products.
    @Test func statusesCloseOverClassImplies() {
        let base = Fixture.dish("chana-masala")
        let idx = index([base.with(id: "may-beef", ingredients: ["chickpea", "tomato"], mayContain: ["beef"])])
        for c in ["beef", "meat", "animal_product"] {
            #expect(idx.profiles[0].status(idx.diet.classBit[c]!) == .mayContain, "\(c)")
        }
        #expect(!filter(.init(custom: ["meat"]), idx).allows(0, idx))
        #expect(!filter(.init(presets: ["vegan"]), idx).allows(0, idx))
        let d = idx.diet
        #expect(d.closed(d.mask(["nonkosher_meat"])) == d.mask(["nonkosher_meat", "meat", "animal_product"]))
        #expect(d.closed(d.mask(["animal_rennet"])) == d.mask(["animal_rennet", "dairy", "animal_product"]))
    }

    /// The lint keeps a class out of two fields; the model must not rely on
    /// it. A class the dish contains or may contain keeps that status when
    /// `crossContact` names it too, so a non-allergy rule still fails it.
    @Test func crossContactNeverLowersAStatus() {
        let base = Fixture.dish("chana-masala")
        let idx = index([
            base.with(id: "may-and-cross", ingredients: ["chickpea", "tomato"], mayContain: ["beef"],
                      crossContact: ["beef"], cuisines: ["american"]),
            base.with(id: "sometimes-and-cross", ingredients: ["chickpea", "tomato"], crossContact: ["pork"],
                      sometimes: ["bacon"], cuisines: ["american"]),
            base.with(id: "contains-and-cross", ingredients: ["chickpea", "bacon"], crossContact: ["pork"],
                      cuisines: ["american"]),
        ])
        func status(_ id: String, _ c: String) -> ClassStatus? {
            idx.indexById[id].map { idx.profiles[$0].status(idx.diet.classBit[c]!) }
        }
        #expect(status("may-and-cross", "beef") == .mayContain)
        #expect(status("sometimes-and-cross", "pork") == .mayContain)
        #expect(status("contains-and-cross", "pork") == .contains)
        for i in idx.dishes.indices {
            for preset in ["vegetarian", "vegan"] {
                #expect(!filter(.init(presets: [preset]), idx).allows(i, idx), "\(idx.dishes[i].id) \(preset)")
            }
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
            // Under a non-allergy rule crossContact counts as absent in a pair too.
            base.with(id: "chicken-cross-fish", ingredients: ["chicken", "jasmine_rice"], crossContact: ["fish"],
                      cuisines: ["american"]),
        ])
        let ok = idx.dishes.indices.filter { filter(.init(presets: ["kosher"]), idx).allows($0, idx) }
        #expect(ok.map { idx.dishes[$0].id } == ["chicken-cross-fish", "chicken-only"])
        let cross = idx.indexById["chicken-cross-fish"]!
        #expect(filter(.init(presets: ["kosher"]), idx).notices(cross, idx) == [Self.crossNote("fish")])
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
        let alcohol = "Wine and grape products need kosher certification."
        #expect(filter(.init(presets: ["halal"]), idx).notices(parmesan, idx) == [rennet])
        #expect(filter(.init(presets: ["kosher"]), idx).notices(parmesan, idx) == [rennet])
        #expect(filter(.init(presets: ["kosher"]), idx).notices(mirin, idx) == [alcohol])
        #expect(filter(.init(presets: ["halal"]), idx).notices(mirin, idx).isEmpty)
        #expect(filter(.init(presets: ["halal", "kosher", "vegetarian"]), idx).notices(parmesan, idx) == [rennet])
    }
}
