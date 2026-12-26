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

    /// Statuses of the dish with the items in `gone` left out of its
    /// ingredients and sometimes.
    func statuses(_ d: Dish, leavingOut gone: Set<String> = []) -> [String: String] {
        let removable = Set(d.adaptable.flatMap(\.remove))
        var contains: Set<String> = []
        var adapt: Set<String> = []
        var may = Set(d.mayContain)
        var unknownIngredient = false
        for i in d.ingredients where !gone.contains(i) {
            guard let cs = ingredientClasses[i] else { unknownIngredient = true; continue }
            // An ingredient's own mayContain goes where the ingredient goes.
            if removable.contains(i) {
                adapt.formUnion(cs + (ingredientMay[i] ?? []))
            } else {
                contains.formUnion(cs)
                may.formUnion(ingredientMay[i] ?? [])
            }
        }
        for i in d.sometimes ?? [] where !gone.contains(i) {
            guard let cs = ingredientClasses[i] else { unknownIngredient = true; continue }
            if removable.contains(i) {
                adapt.formUnion(cs + (ingredientMay[i] ?? []))
            } else {
                may.formUnion(cs + (ingredientMay[i] ?? []))
            }
        }
        // A drink takes no cuisine defaults.
        if d.course != "drink" { for c in d.cuisines { may.formUnion(cuisineMay[c] ?? []) } }
        contains = close(contains)
        may = close(may)
        adapt = close(adapt)
        let cross = close(Set(d.crossContact))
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

    /// The dish as served: adaptable never passes.
    func passes(_ p: Restriction, _ st: [String: String]) -> Bool {
        func ok(_ c: String) -> Bool { st[c] == "absent" || (st[c] == "crossContact" && !p.allergy) }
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
            // A held sometimes item; and a dish whose two entries each fix one rule.
            ds.append(d.with(id: d.id + "-some-held", sometimes: ["bacon"], adaptable: d.adaptable + [.hold("bacon", "No bacon")]))
            if !d.ingredients.contains("cheddar") && !d.ingredients.contains("bacon") {
                ds.append(d.with(id: d.id + "-two", ingredients: d.ingredients + ["bacon", "cheddar"],
                                 adaptable: d.adaptable + [.hold("bacon", "No bacon"), .hold("cheddar", "No cheese")]))
            }
            ds.append(d.with(id: d.id + "-draft", status: "draft"))
            ds.append(d.with(id: d.id + "-unknown", ingredients: d.ingredients + ["not_an_ingredient"]))
            ds.append(d.with(id: d.id + "-may", mayContain: ["peanut", "sesame", "gluten"]))
            ds.append(d.with(id: d.id + "-cross", crossContact: ["peanut", "fish", "pork", "dairy", "alcohol"]))
            if let first = d.ingredients.first(where: { !Fixture.index.diet.baseIngredients.contains($0) }) {
                let hold = [Dish.Adaptation.hold(first, "Hold the \(first)")]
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
                                 adaptable: d.adaptable + [.hold("cornbread", "Hold the cornbread")]))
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
        // Per dish and preset, the reference verdict as served and with each
        // entry left out. A combination passes when every strict preset
        // passes as served, and every asking preset (adaptableAllowed, not
        // an allergy) passes as served or all of them pass through one entry.
        let asks = presets.map { $0.adaptableAllowed && !$0.allergy }
        let served = idx.dishes.map { d in presets.map { ref.passes($0, ref.statuses(d)) } }
        let entries = idx.dishes.map { d in
            d.adaptable.map { a in presets.map { ref.passes($0, ref.statuses(d, leavingOut: Set(a.remove))) } }
        }
        #expect(entries.contains { $0.count > 1 })
        var checked = 0
        for combo in 0..<(1 << presets.count) {
            let chosen = presets.indices.filter { combo & (1 << $0) != 0 }
            let strict = chosen.filter { !asks[$0] }, asking = chosen.filter { asks[$0] }
            let f = filter(RestrictionSettings(presets: chosen.map { presets[$0].id }), idx)
            for i in idx.dishes.indices {
                let entry = entries[i].firstIndex { e in asking.allSatisfy { e[$0] } }
                let passesServed = asking.allSatisfy { served[i][$0] }
                let want = idx.dishes[i].review.status == "approved"
                    && strict.allSatisfy { served[i][$0] } && (passesServed || entry != nil)
                let wantAsk = want && !passesServed ? entry.map { idx.dishes[i].adaptable[$0] } : nil
                if f.allows(i, idx) != want || (want && f.ask(i, idx) != wantAsk) {
                    Issue.record("\(idx.dishes[i].id) combo \(chosen.map { presets[$0].id })")
                    return
                }
                checked += 1
            }
        }
        #expect(checked == 4096 * idx.dishes.count)
    }

    @Test func mayContainAndUnknownFailAllergies() {
        let idx = Self.wideIndex
        let nutFree = allowed(.init(presets: ["nut_free"]), idx)
        #expect(nutFree.contains("mushroom-risotto"))
        #expect(!nutFree.contains("mushroom-risotto-may"))
        #expect(!nutFree.contains("mushroom-risotto-unknown"))
        // crossContact fails an allergy: the pancake griddle shares peanut.
        #expect(!nutFree.contains("buttermilk-pancakes"))
        // Cuisine defaults count as mayContain: Chinese carries peanut.
        #expect(!nutFree.contains("pork-dumplings"))
        // Same through a custom class entry.
        let custom = allowed(.init(custom: ["peanut allergy"]), idx)
        #expect(custom.contains("mushroom-risotto"))
        #expect(!custom.contains("mushroom-risotto-may"))
        #expect(!custom.contains("mushroom-risotto-unknown"))
        #expect(!custom.contains("pork-dumplings"))
    }

    @Test func corianderMapsToCilantro() throws {
        let hit = try #require(Fixture.index.entries.results("Coriander").first?.hit)
        #expect(hit.ingredients.contains("cilantro"))
        let ok = allowed(.init(custom: ["coriander"]))
        for id in ["chilaquiles", "al-pastor-tacos", "chips-and-guacamole", "banh-mi"] { #expect(!ok.contains(id)) }
        #expect(ok.contains("buttermilk-pancakes"))
    }

    @Test func unmappedEntryGivesNoticeAndSubstringExclusion() {
        let f = filter(.init(custom: ["  Risotto  allergy "]))
        #expect(f.missNotices == ["We can't check 'Risotto  allergy'. Confirm with the restaurant."])
        let ok = allowed(.init(custom: ["Risotto allergy"]))
        #expect(!ok.contains("mushroom-risotto"))
        #expect(ok.count == Fixture.catalogue.dishes.count - 1)
        // Ingredient names count too: "tamarind" is an ingredient of pad thai.
        #expect(Fixture.index.entries.results("tamarind").map(\.isActive) == [true])
        #expect(!allowed(.init(custom: ["tamarind"])).contains("pad-thai"))
        #expect(filter(.init(custom: ["tamarind"])).disclosures == [Self.v.customDisclosure])
        // So do `sometimes` names: "tzatziki" maps to nothing.
        let base = Fixture.dish("chana-masala")
        let idx = CatalogueIndex(Fixture.catalogue([base.with(id: "with-tzatziki", sometimes: ["tzatziki"]), base]), config: .default)
        #expect(idx.entries.results("tzatziki").map { $0.hit == nil } == [true])
        #expect(allowed(.init(custom: ["tzatziki"]), idx) == ["chana-masala"])
    }

    /// Two entries that are canonically equivalent but differ in scalars
    /// ("café" with U+00E9, "cafe" plus U+0301) are two entries: each is
    /// named in `failedBy` and quoted in its own notice. `String ==` would
    /// merge them.
    @Test func canonicallyEquivalentEntriesStaySeparate() {
        let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
        let base = Fixture.dish("chana-masala")
        let idx = CatalogueIndex(Fixture.catalogue([base.with(id: "cafe-bowl", name: "Cafe bowl"), base]), config: .default)
        let f = filter(.init(custom: [composed, decomposed]), idx)
        let i = idx.indexById["cafe-bowl"]!
        let failed = f.verdict(i, idx).failedBy.map { Array($0.unicodeScalars) }
        #expect(failed == [Array(("custom:" + composed).unicodeScalars), Array(("custom:" + decomposed).unicodeScalars)])
        #expect(f.missNotices.count == 2)
        #expect(UnicodeText.distinct([composed, decomposed, composed]).map { Array($0.unicodeScalars) }
            == [Array(composed.unicodeScalars), Array(decomposed.unicodeScalars)])
    }

    @Test func halalExcludesPorkAndAlcohol() {
        let ok = allowed(.init(presets: ["halal"]))
        let idx = Fixture.index
        let pork = idx.diet.classBit["pork"]!
        let alcohol = idx.diet.classBit["alcohol"]!
        for (i, d) in idx.dishes.enumerated() {
            let p = idx.profiles[i]
            // Halal is no allergy: crossContact passes it.
            let fails: Set<ClassStatus> = [.contains, .mayContain, .adaptable, .unknown]
            if fails.contains(p.status(pork)) || fails.contains(p.status(alcohol)) { #expect(!ok.contains(d.id), "\(d.id)") }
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
            #expect(b.missNotices.isEmpty)
        }
        // "vegan" typed asks like the preset.
        #expect(allowed(.init(presets: ["vegan"]), idx) == allowed(.init(custom: ["vegan"]), idx))
    }

    @Test func peanutAllergyMapsToThePeanutClass() throws {
        let hit = try #require(Fixture.index.entries.results("Peanut Allergy").first?.hit)
        #expect(hit.classes == ["peanut"] && hit.ingredients.isEmpty && hit.preset == nil)
        // The peel: "no peanuts" and "peanut-free" reach the same class.
        for typed in ["no peanuts", "peanut-free", "peanut free", "PEANUT INTOLERANCE"] {
            let r = Fixture.index.entries.results(typed)
            #expect(r.count == 1 && r[0].hit?.classes == ["peanut"], "\(typed)")
        }
    }

    @Test func vegetarianParmesanPassesWithRennetNotice() {
        let idx = Fixture.index
        let f = filter(.init(presets: ["vegetarian"]))
        let i = idx.indexById["mushroom-risotto"]!
        // The white wine brings the fining notice.
        let fining = "Wine, beer and sake may be clarified with gelatin, isinglass (fish), egg white or casein (milk)."
        #expect(f.allows(i, idx))
        #expect(f.notices(i, idx) == ["Often made with animal rennet.", fining])
        let j = idx.indexById["chana-masala"]!
        #expect(f.notices(j, idx).isEmpty)
        // Each preset carries its own notices: vegan has no rennet notice.
        #expect(filter(.init(presets: ["vegan"])).notices(i, idx) == [fining])
        // A dish that passes as served is served with its removable items,
        // so their notices stay.
        let held = toyIndex([idx.dishes[i].with(adaptable: [.hold("parmesan", "Ask for it without the cheese")])])
        #expect(filter(.init(presets: ["vegetarian"]), held).notices(0, held) == ["Often made with animal rennet.", fining])
    }

    @Test func onlyAskingRulesAskAndNeverAllergies() {
        let idx = Fixture.index
        let i = idx.indexById["avocado-toast"]!
        let veg = filter(.init(presets: ["vegetarian"]))
        #expect(veg.allows(i, idx))
        #expect(veg.ask(i, idx)?.note == "Most places will leave out the bacon")
        #expect(filter(.init(presets: ["dairy_free"])).ask(i, idx) == nil)
        // Pork from the removable bacon still fails halal: halal does not ask.
        #expect(!filter(.init(presets: ["halal"])).allows(i, idx))
        // A custom class entry is an allergy rule: it never asks.
        #expect(!filter(.init(custom: ["pork"])).allows(i, idx))
    }

    /// Two asking rules need one entry that serves both: an entry per rule
    /// does not show the dish, since the app shows one ask.
    @Test func oneEntryMustServeEveryAskingRule() {
        let base = Fixture.dish("chana-masala")
        let ings = base.ingredients + ["bacon", "cheddar"]
        let two = base.with(id: "two", ingredients: ings, adaptable: [.hold("bacon", "No bacon"), .hold("cheddar", "No cheese")])
        let idx = CatalogueIndex(Fixture.catalogue([two]), config: .default)
        #expect(filter(.init(presets: ["vegetarian"]), idx).ask(0, idx)?.remove == ["bacon"])
        #expect(!filter(.init(presets: ["vegan"]), idx).allows(0, idx))
        #expect(!filter(.init(presets: ["vegetarian", "vegan"]), idx).allows(0, idx))
    }

    @Test func disclosuresFollowPresetOrderOnce() {
        let f = filter(.init(presets: ["kosher", "soy_free", "vegan", "gluten_free"], custom: ["sesame"]))
        let r = Self.v.restrictions
        func d(_ id: String) -> String { r.first { $0.id == id }!.disclosure }
        // Presets first, deduplicated; then the custom-entry disclosure from the vocabulary.
        #expect(f.disclosures == [d("vegan"), d("soy_free"), d("kosher"), Self.v.customDisclosure])
        #expect(filter(.init()).disclosures.isEmpty)
        #expect(!filter(.init()).isActive)
        #expect(filter(.init(custom: ["   "])).customRejected == ["   "])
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
    /// one with no classes that may hold pork (taken from the vocabulary, so
    /// a data edit cannot empty the test). Kept, it is mayContain; held, it
    /// is adaptable and leaves with the item.
    @Test func ingredientMayContainFollowsTheIngredient() throws {
        let item = try #require(Fixture.catalogue.vocabulary.ingredients.sorted { $0.id < $1.id }.first {
            $0.classes.isEmpty && $0.mayContain.contains("pork")
        }).id
        let base = Fixture.dish("chana-masala")
        let with = base.ingredients + [item]
        let idx = index([
            base.with(id: "kept", ingredients: with),
            base.with(id: "held", ingredients: with, adaptable: [.hold(item, "Hold it")]),
        ])
        let pork = idx.diet.classBit["pork"]!
        let kept = idx.indexById["kept"]!, held = idx.indexById["held"]!
        #expect(idx.profiles[kept].status(pork) == .mayContain)
        #expect(idx.profiles[held].status(pork) == .adaptable)
        let veg = filter(.init(presets: ["vegetarian"]), idx)
        #expect(!veg.allows(kept, idx))
        #expect(veg.allows(held, idx))
        #expect(veg.ask(held, idx)?.note == "Hold it")
        // Halal does not ask: held or not, the item's maybe-pork fails it.
        let halal = filter(.init(presets: ["halal"]), idx)
        #expect(!halal.allows(kept, idx) && !halal.allows(held, idx))
    }

    @Test func crossContactFailsAllergiesOnlyAndGivesTheNotice() {
        let idx = index([Fixture.dish("falafel-wrap").with(crossContact: ["fish", "shellfish"]), Fixture.dish("chana-masala")])
        let i = idx.indexById["falafel-wrap"]!
        let p = idx.profiles[i]
        #expect(p.status(idx.diet.classBit["fish"]!) == .crossContact)
        for allergy in ["fish_free", "shellfish_free"] {
            #expect(!filter(.init(presets: [allergy]), idx).allows(i, idx), "\(allergy)")
        }
        #expect(!filter(.init(custom: ["fish allergy"]), idx).allows(i, idx))
        let notes = [Self.crossNote("fish and shellfish")]
        // Kosher names shellfish alone and fish in a pair with poultry. The
        // notices follow the dish's list as written: no parent class added.
        for preset in ["vegetarian", "vegan", "kosher"] {
            let f = filter(.init(presets: [preset]), idx)
            #expect(f.allows(i, idx), "\(preset)")
            #expect(f.notices(i, idx) == notes, "\(preset)")
        }
        // A dish without crossContact gets no such notice.
        #expect(filter(.init(presets: ["vegetarian"]), idx).notices(idx.indexById["chana-masala"]!, idx).isEmpty)
    }

    /// Over the shipped catalogue: each shown dish has at most one
    /// cross-contact notice, and it names every class the dish shares
    /// equipment with that an active preset names, in vocabulary order.
    @Test func oneCrossContactNoticeNamesEverySharedClassOfEveryDish() {
        let idx = Fixture.shipped
        let vocabulary = idx.vocabulary
        let template = vocabulary.crossContactNotice.components(separatedBy: "{class}")
        let passOnCrossContact = vocabulary.restrictions.filter { !$0.allergy }
        var dishesNamed: Set<String> = []
        for subset in 1 ..< (1 << passOnCrossContact.count) {
            let active = passOnCrossContact.enumerated().filter { subset >> $0.offset & 1 == 1 }.map(\.element)
            let named = Set(active.flatMap { $0.excludes + $0.excludesTogether.flatMap { $0 } })
            let f = filter(.init(presets: active.map(\.id)), idx)
            for (i, dish) in idx.dishes.enumerated() where f.allows(i, idx) {
                let shared = vocabulary.allergenClasses
                    .filter { named.contains($0.id) && dish.crossContact.contains($0.id) }.map(\.sentenceLabel)
                let rows = f.notices(i, idx).filter { $0.hasPrefix(template[0]) }
                #expect(rows.count == (shared.isEmpty ? 0 : 1), "\(dish.id) \(active.map(\.id))")
                guard let row = rows.first else { continue }
                let listed = row.dropFirst(template[0].count).dropLast(template[1].count)
                #expect(listed.replacingOccurrences(of: " and ", with: ", ") == shared.joined(separator: ", "),
                        "\(dish.id) \(active.map(\.id)): \(row)")
                dishesNamed.insert(dish.id)
            }
        }
        #expect(dishesNamed.count > 1)
    }

    /// "Typical recipe; confirm with the restaurant." reaches a screen once:
    /// from the disclosures, which every active restriction brings, and
    /// never from a dish's notices too.
    @Test func onlyTheDisclosuresSayTypicalRecipeAndSayItOnce() {
        let idx = Fixture.shipped
        let ids = idx.vocabulary.restrictions.map(\.id)
        let presets = ids.map { [$0] } + ids.flatMap { a in ids.filter { $0 > a }.map { [a, $0] } } + [ids]
        for settings in presets.map({ RestrictionSettings(presets: $0) })
            + presets.map({ RestrictionSettings(presets: $0, custom: ["durian"]) }) + [.init(custom: ["durian"])] {
            let f = filter(settings, idx)
            #expect(!f.disclosures.isEmpty, "\(settings)")
            #expect(f.disclosures.allSatisfy { $0.lowercased().contains("typical recipe") }, "\(settings)")
            #expect(f.disclosures.filter { $0 == "Typical recipe; confirm with the restaurant." }.count <= 1, "\(settings)")
            for i in idx.dishes.indices where f.allows(i, idx) {
                #expect(!f.notices(i, idx).contains { $0.lowercased().contains("typical recipe") }, "\(idx.dishes[i].id)")
            }
        }
    }

    /// A class can be both removable and on shared equipment: bacon comes
    /// off the toast, but the grill still cooks pork. The status stays
    /// adaptable. Only a rule that asks passes it, through the entry, and
    /// then shows the ask and the shared-equipment notice for the class the
    /// dish lists.
    @Test func removableClassOnSharedEquipment() {
        let base = Fixture.dish("avocado-toast")
        let idx = index([base.with(id: "grill-pork", crossContact: ["pork"])])
        #expect(idx.profiles[0].status(idx.diet.classBit["pork"]!) == .adaptable)
        #expect(idx.profiles[0].cross == idx.diet.mask(["pork"]))
        let veg = filter(.init(presets: ["vegetarian"]), idx)
        #expect(veg.allows(0, idx))
        #expect(veg.ask(0, idx)?.note == "Most places will leave out the bacon")
        #expect(veg.notices(0, idx) == [Self.crossNote("pork")])
        for preset in ["halal", "kosher"] {
            #expect(!filter(.init(presets: [preset]), idx).allows(0, idx), "\(preset)")
        }
        #expect(!filter(.init(custom: ["pork"]), idx).allows(0, idx))
    }

    /// An ingredient id the vocabulary lacks makes every class unknown, so
    /// the dish fails every rule and never asks, even when the unknown id
    /// sits in the entry: the profile with the entry left out would pass.
    @Test func unknownIngredientInAnEntryNeverAsks() {
        let base = Fixture.dish("avocado-toast")
        let idx = index([base.with(id: "unknown-held", ingredients: base.ingredients + ["no_such_ingredient"],
                                   adaptable: [.init(remove: ["bacon", "no_such_ingredient"], ask: "leave_off",
                                                     note: "Hold it", sources: nil)])])
        #expect(!idx.profiles[0].approved)
        #expect(idx.askProfiles[0][0].approved)
        let veg = filter(.init(presets: ["vegetarian"]), idx)
        #expect(!veg.allows(0, idx))
        #expect(veg.ask(0, idx) == nil)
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
        // A removable `sometimes` item brings its classes as adaptable.
        let heldIdx = index([idx.dishes[bacon].with(adaptable: [.hold("bacon", "Ask for it without the bacon")])])
        #expect(heldIdx.profiles[0].status(heldIdx.diet.classBit["pork"]!) == .adaptable)
        #expect(!filter(.init(presets: ["gluten_free"]), idx).allows(stock, idx))
        #expect(!filter(.init(presets: ["vegetarian"]), idx).allows(bacon, idx))
        #expect(!filter(.init(custom: ["bacon"]), idx).allows(bacon, idx))
        #expect(filter(.init(custom: ["bacon"]), idx).allows(stock, idx))
        #expect(!filter(.init(presets: ["nut_free"]), idx).allows(idx.indexById["unknown"]!, idx))
    }

    /// Each ingredient record carries its parent classes (lint checks it);
    /// the engine adds nothing to a dish's fields. The lint's closure helper
    /// follows `classImplies`.
    @Test func engineAddsNoParentClasses() {
        let base = Fixture.dish("chana-masala")
        let idx = index([base.with(id: "may-beef", ingredients: ["chickpea", "tomato"], mayContain: ["beef"],
                                   crossContact: ["pork"])])
        let p = idx.profiles[0]
        #expect(p.status(idx.diet.classBit["beef"]!) == .mayContain)
        #expect(p.status(idx.diet.classBit["pork"]!) == .crossContact)
        for c in ["meat", "animal_product"] {
            #expect(p.status(idx.diet.classBit[c]!) == .absent, "\(c)")
        }
        // Bacon's record names pork, meat and animal_product itself.
        let bacon = index([base.with(id: "bacon", ingredients: ["chickpea", "bacon"])])
        for c in ["pork", "meat", "animal_product"] {
            #expect(bacon.profiles[0].status(bacon.diet.classBit[c]!) == .contains, "\(c)")
        }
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
        let idx = index([d.with(id: "draft", status: "draft"),
                         d.with(id: "unknown", ingredients: d.ingredients + ["not_an_ingredient"])])
        for i in idx.dishes.indices {
            for preset in ["vegetarian", "halal", "kosher", "nut_free"] {
                let f = filter(.init(presets: [preset]), idx)
                #expect(!f.allows(i, idx), "\(idx.dishes[i].id) \(preset)")
                #expect(f.verdict(i, idx).failedBy == [preset], "\(idx.dishes[i].id) \(preset)")
            }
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
