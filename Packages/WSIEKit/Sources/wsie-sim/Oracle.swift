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
    /// The vocabulary has a cross-contact notice, so non-allergy presets
    /// may pass a crossContact class.
    let crossNoticeExists: Bool
    let statuses: [String: [String: String]]
    let dishes: [String: Dish]

    init(_ v: Vocabulary, dishes ds: [Dish]) {
        classes = v.allergenClasses.map(\.id)
        var ic: [String: [String]] = [:]
        var names: [String: String] = [:]
        var ingMay: [String: [String]] = [:]
        for i in v.ingredients {
            ic[i.id] = i.classes
            names[i.id] = i.name
            ingMay[i.id] = i.mayContain
        }
        crossNoticeExists = v.crossContactNotice != nil
        ingredientClasses = ic
        ingredientNames = names
        cuisineMay = v.cuisineMayContain
        var ps: [String: Restriction] = [:]
        for r in v.restrictions { ps[r.id] = r }
        presets = ps
        var syn: [String: Synonym] = [:]
        for s in v.synonyms { syn[Oracle.normalize(s.term)] = s }
        synonyms = syn
        var st: [String: [String: String]] = [:]
        var byId: [String: Dish] = [:]
        for d in ds {
            byId[d.id] = d
            var contains: Set<String> = []
            var adapt: Set<String> = []
            var unknown = false
            let removable = Set(d.adaptable.map(\.remove))
            for i in d.ingredients {
                guard let cs = ic[i] else {
                    unknown = true
                    continue
                }
                if removable.contains(i) { adapt.formUnion(cs) } else { contains.formUnion(cs) }
            }
            var may = Set(d.mayContain)
            for c in d.cuisines { may.formUnion(v.cuisineMayContain[c] ?? []) }
            for i in d.ingredients { may.formUnion(ingMay[i] ?? []) }
            let cross = Set(d.crossContact ?? [])
            var s: [String: String] = [:]
            for c in classes {
                if contains.contains(c) { s[c] = "contains" }
                else if may.contains(c) { s[c] = "mayContain" }
                // A class an ingredient brings keeps its own status: the spec order
                // would let crossContact hide a removable ingredient.
                else if cross.contains(c) && !adapt.contains(c) { s[c] = "crossContact" }
                else if adapt.contains(c) { s[c] = "adaptable" }
                else if d.review.status == "approved" && !unknown { s[c] = "absent" }
                else { s[c] = "unknown" }
            }
            st[d.id] = s
        }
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

    func passesPreset(_ p: Restriction, _ st: [String: String], optIn: Bool) -> Bool {
        func ok(_ c: String) -> Bool {
            st[c] == "absent" || (st[c] == "adaptable" && optIn && p.adaptableAllowed && !p.allergy)
        }
        // crossContact passes a lone exclusion for non-allergy rules, never a pair.
        for c in p.excludes where !ok(c) && !(st[c] == "crossContact" && !p.allergy && crossNoticeExists) { return false }
        for pair in p.excludesTogether where pair.count == 2 && !ok(pair[0]) && !ok(pair[1]) { return false }
        return true
    }

    /// Whether the dish may be shown under these settings.
    func allows(_ id: String, _ r: RestrictionSettings) -> Bool {
        guard let d = dishes[id], let st = statuses[id] else { return false }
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
                if syn.ingredients.contains(where: d.ingredients.contains) { return false }
                if syn.classes.contains(where: { st[$0] != "absent" }) { return false }
                if let p = syn.preset { active.append(p) }
            } else {
                var text = [d.name] + d.aliases
                for i in d.ingredients {
                    text.append(i.replacingOccurrences(of: "_", with: " "))
                    if let name = ingredientNames[i] { text.append(name) }
                }
                if text.contains(where: { Oracle.normalize($0).contains(needle) }) { return false }
            }
        }
        for id in active {
            guard let p = presets[id] else { return false }
            if !passesPreset(p, st, optIn: r.adaptableOptIn) { return false }
        }
        return true
    }
}
