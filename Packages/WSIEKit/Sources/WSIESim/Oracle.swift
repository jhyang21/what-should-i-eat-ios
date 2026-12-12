import DishCatalogue
import DishEngine
import Foundation

/// An independent reading of the restriction rules in the vocabulary
/// README, written with plain strings and sets. It shares no code with the
/// engine's filter, so the sweep checks the engine against a second reading.
struct Oracle {
    let classes: [String]
    let ingredientClasses: [String: [String]]
    let ingredientNames: [String: String]
    let cuisineMay: [String: [String]]
    let presets: [String: Restriction]
    let synonyms: [String: Synonym]
    let statuses: [String: [String: String]]
    /// Per dish, the statuses with each `adaptable` entry left out.
    let askStatuses: [String: [[String: String]]]
    let dishes: [String: Dish]

    init(_ v: Vocabulary, dishes ds: [Dish]) {
        let classIds = v.allergenClasses.map(\.id)
        classes = classIds
        var ic: [String: [String]] = [:]
        var names: [String: String] = [:]
        var ingMay: [String: [String]] = [:]
        for i in v.ingredients {
            ic[i.id] = i.classes
            names[i.id] = i.name
            ingMay[i.id] = i.mayContain
        }
        ingredientClasses = ic
        ingredientNames = names
        cuisineMay = v.cuisineMayContain
        var ps: [String: Restriction] = [:]
        for r in v.restrictions { ps[r.id] = r }
        presets = ps
        var syn: [String: Synonym] = [:]
        for s in v.synonyms { syn[Oracle.normalize(s.term)] = s }
        synonyms = syn
        // Every class a class implies, through any chain of `classImplies`.
        func implied(_ c: String) -> Set<String> {
            var seen: Set<String> = []
            var todo = v.classImplies[c] ?? []
            while let x = todo.popLast() {
                if seen.insert(x).inserted { todo += v.classImplies[x] ?? [] }
            }
            return seen
        }
        func close(_ s: Set<String>) -> Set<String> { s.reduce(into: s) { $0.formUnion(implied($1)) } }
        // Statuses of the dish with the items in `gone` taken out of its
        // ingredients and sometimes.
        func statusesOf(_ d: Dish, leavingOut gone: Set<String>) -> [String: String] {
            var contains: Set<String> = []
            var adapt: Set<String> = []
            var may = Set(d.mayContain)
            var unknown = false
            var removable: Set<String> = []
            for a in d.adaptable { removable.formUnion(a.remove) }
            for i in d.ingredients + (d.sometimes ?? []) where !gone.contains(i) {
                guard let cs = ic[i] else {
                    unknown = true
                    continue
                }
                // A held item's own mayContain leaves with it.
                if removable.contains(i) {
                    adapt.formUnion(cs)
                    adapt.formUnion(ingMay[i] ?? [])
                } else if d.ingredients.contains(i) {
                    contains.formUnion(cs)
                    may.formUnion(ingMay[i] ?? [])
                } else {
                    // A sometimes item: its classes and own mayContain are mayContain.
                    may.formUnion(cs)
                    may.formUnion(ingMay[i] ?? [])
                }
            }
            // Drinks take no cuisine defaults.
            if d.course != "drink" {
                for c in d.cuisines { may.formUnion(v.cuisineMayContain[c] ?? []) }
            }
            contains = close(contains)
            may = close(may)
            adapt = close(adapt)
            let cross = close(Set(d.crossContact))
            var s: [String: String] = [:]
            for c in classIds {
                if contains.contains(c) { s[c] = "contains" }
                else if may.contains(c) { s[c] = "mayContain" }
                else if adapt.contains(c) { s[c] = "adaptable" }
                else if cross.contains(c) { s[c] = "crossContact" }
                else if d.review.status == "approved" && !unknown { s[c] = "absent" }
                else { s[c] = "unknown" }
            }
            return s
        }
        var st: [String: [String: String]] = [:]
        var asks: [String: [[String: String]]] = [:]
        var byId: [String: Dish] = [:]
        for d in ds {
            byId[d.id] = d
            st[d.id] = statusesOf(d, leavingOut: [])
            asks[d.id] = d.adaptable.map { statusesOf(d, leavingOut: Set($0.remove)) }
        }
        askStatuses = asks
        statuses = st
        dishes = byId
    }

    static func normalize(_ s: String) -> String {
        // Drop accent marks after splitting letters from them; lower-case.
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars
        where u.properties.generalCategory != .nonspacingMark {
            out.append(u)
        }
        return String(out).lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// adaptable never passes; crossContact passes a non-allergy preset.
    func passesPreset(_ p: Restriction, _ st: [String: String]) -> Bool {
        func ok(_ c: String) -> Bool { st[c] == "absent" || (st[c] == "crossContact" && !p.allergy) }
        for c in p.excludes where !ok(c) { return false }
        for pair in p.excludesTogether where pair.count == 2 && !ok(pair[0]) && !ok(pair[1]) { return false }
        return true
    }

    /// Whether the dish may be shown under these settings.
    func allows(_ id: String, _ r: RestrictionSettings) -> Bool {
        guard let st = statuses[id], let asking = asking(id, r) else { return false }
        return ask(id, asking) != nil || asking.allSatisfy { passesPreset($0, st) }
    }

    /// The "Ask without" entry the dish should carry under these settings:
    /// nil when it passes as served or fails.
    func askEntry(_ id: String, _ r: RestrictionSettings) -> Dish.Adaptation? {
        guard let asking = asking(id, r), let k = ask(id, asking) else { return nil }
        return dishes[id]?.adaptable[k]
    }

    /// The active presets that may ask (vegetarian, vegan), after every
    /// strict check passed; nil when a strict check or custom entry fails.
    func asking(_ id: String, _ r: RestrictionSettings) -> [Restriction]? {
        guard let d = dishes[id], let st = statuses[id] else { return nil }
        var active = r.presets
        for typed in r.custom {
            let n = Oracle.normalize(typed)
            if n.isEmpty { continue }
            var hit = synonyms[n]
            var needle = n
            if hit == nil {
                var s = n
                if s.hasPrefix("no ") { s = String(s.dropFirst(3)) }
                for suf in [" allergy", " intolerance", "-free", " free"] where s.hasSuffix(suf) {
                    s = String(s.dropLast(suf.count))
                    break
                }
                s = s.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty {
                    hit = synonyms[s]
                    needle = s
                }
            }
            if let syn = hit {
                let listed = d.ingredients + (d.sometimes ?? [])
                if syn.ingredients.contains(where: listed.contains) { return nil }
                if syn.classes.contains(where: { st[$0] != "absent" }) { return nil }
                if let p = syn.preset { active.append(p) }
            } else {
                var text = [d.name] + d.aliases
                for i in d.ingredients + (d.sometimes ?? []) {
                    text.append(i.replacingOccurrences(of: "_", with: " "))
                    if let name = ingredientNames[i] { text.append(name) }
                }
                if text.contains(where: { Oracle.normalize($0).contains(needle) }) { return nil }
            }
        }
        var asking: [Restriction] = []
        for pid in active {
            guard let p = presets[pid] else { return nil }
            if p.adaptableAllowed && !p.allergy { asking.append(p) } else if !passesPreset(p, st) { return nil }
        }
        return asking
    }

    /// Index of the first `adaptable` entry that, left out, makes the dish
    /// pass every preset in `asking`; nil when it passes as served or none
    /// does.
    func ask(_ id: String, _ asking: [Restriction]) -> Int? {
        guard let st = statuses[id], !asking.allSatisfy({ passesPreset($0, st) }) else { return nil }
        return askStatuses[id]?.firstIndex { a in asking.allSatisfy { passesPreset($0, a) } }
    }
}
