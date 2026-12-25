import DishCatalogue
import DishEngine
import Foundation

/// An independent reading of the restriction rules in engine-spec section 1
/// ("Diet and allergen model", "Ask without", "Custom free-text entries"),
/// written with plain strings and sets. It shares no code with the engine's
/// filter, so the sweep checks the engine against a second reading.
///
/// The boundary: the oracle calls nothing in DishEngine and keeps its own
/// algorithm for every step (fold order, trim, peel, cut, lookup, verdict).
/// For character data it reads DishCatalogue's `UnicodeText` (case
/// folding, NFKD, the Mn, Cf, P and White_Space tables, scalar-level text
/// replacement): the pinned Unicode data of spec section 1, so no result
/// depends on the runtime's Unicode version. A fault in that data is
/// caught by `UnicodeTextTests`, which check it against Python, not by the
/// sweep.
struct Oracle {
    let classes: [String]
    let ingredientNames: [String: String]
    let presets: [String: Restriction]
    /// The presets in `enums.json` order, for notices.
    let presetOrder: [Restriction]
    let allergenClasses: [AllergenClassInfo]
    let crossContactNotice: String
    /// Keyed by scalars (`ScalarText`): String keys compare by canonical
    /// equivalence, which reads the runtime's normalization data.
    let synonyms: [ScalarText: Synonym]
    let prefixes: [String]
    let suffixes: [String]
    let separators: [String]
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
        ingredientNames = names
        var ps: [String: Restriction] = [:]
        for r in v.restrictions { ps[r.id] = r }
        presets = ps
        presetOrder = v.restrictions
        allergenClasses = v.allergenClasses
        crossContactNotice = v.crossContactNotice
        var syn: [ScalarText: Synonym] = [:]
        for s in v.synonyms { syn[ScalarText(s.term)] = s }
        synonyms = syn
        prefixes = v.wrappers.prefixes
        suffixes = v.wrappers.suffixes
        separators = v.separators
        // The statuses of `d` with `entries` as its adaptable list and every
        // listed or sometimes item in `gone` taken out. Each ingredient
        // record already carries its parent classes: nothing is closed here.
        func statusesOf(_ d: Dish, gone: Set<String>, entries: [Dish.Adaptation]) -> [String: String] {
            var own = Set(d.mayContain)
            // Drinks take no cuisine defaults.
            if d.course != "drink" {
                for c in d.cuisines { own.formUnion(v.cuisineMayContain[c] ?? []) }
            }
            var contains: Set<String> = []
            var may = own
            var unknown = false
            // The items that bring each class, as a class or their own mayContain.
            var bringers: [String: Set<String>] = [:]
            for (i, listed) in d.ingredients.map({ ($0, true) }) + (d.sometimes ?? []).map({ ($0, false) })
            where !gone.contains(i) {
                guard let cs = ic[i] else {
                    unknown = true
                    continue
                }
                let im = ingMay[i] ?? []
                if listed { contains.formUnion(cs) } else { may.formUnion(cs) }
                may.formUnion(im)
                for c in cs + im { bringers[c, default: []].insert(i) }
            }
            let cross = Set(d.crossContact)
            var s: [String: String] = [:]
            for c in classIds {
                let from = bringers[c] ?? []
                if !from.isEmpty && !own.contains(c) && entries.contains(where: { from.isSubset(of: $0.remove) }) {
                    s[c] = "adaptable"
                } else if contains.contains(c) { s[c] = "contains" }
                else if may.contains(c) { s[c] = "mayContain" }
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
            st[d.id] = statusesOf(d, gone: [], entries: d.adaptable)
            asks[d.id] = d.adaptable.indices.map { n in
                var rest = d.adaptable
                rest.remove(at: n)
                return statusesOf(d, gone: Set(d.adaptable[n].remove), entries: rest)
            }
        }
        askStatuses = asks
        statuses = st
        dishes = byId
    }

    // MARK: Custom entries

    static func isEdge(_ u: Unicode.Scalar) -> Bool { UnicodeText.isWhiteSpace(u) || UnicodeText.isPunctuation(u) }

    /// Case fold, NFKD, case fold again, marks and format characters out,
    /// punctuation and White_Space off the ends, inner White_Space runs as
    /// one space.
    static func fold(_ s: String) -> String {
        var scalars = UnicodeText.caseFold(UnicodeText.decompose(UnicodeText.caseFold(s.unicodeScalars))).filter {
            !UnicodeText.isNonspacingMark($0) && !UnicodeText.isFormat($0)
        }
        while let f = scalars.first, isEdge(f) { scalars.removeFirst() }
        while let l = scalars.last, isEdge(l) { scalars.removeLast() }
        return scalars.split(whereSeparator: UnicodeText.isWhiteSpace)
            .map { UnicodeText.text($0) }.joined(separator: " ")
    }

    /// The separators that are words (" and "), White_Space off both ends.
    var separatorWords: [String] {
        separators.filter { $0.unicodeScalars.first == " " }.map { w in
            var s = Array(w.unicodeScalars)
            while let f = s.first, UnicodeText.isWhiteSpace(f) { s.removeFirst() }
            while let l = s.last, UnicodeText.isWhiteSpace(l) { s.removeLast() }
            return UnicodeText.text(s)
        }
    }

    /// One wrapper off `t`: the longest prefix and a space, else the longest
    /// suffix (a space before it unless it starts with "-"); nil if none.
    static func peel(_ t: String, prefixes: [String], suffixes: [String]) -> String? {
        let ts = Array(t.unicodeScalars)
        for p in prefixes.sorted(by: { $0.unicodeScalars.count > $1.unicodeScalars.count }) {
            let head = Array((p + " ").unicodeScalars)
            if ts.count > head.count && Array(ts.prefix(head.count)) == head {
                return fold(String(String.UnicodeScalarView(ts.dropFirst(head.count))))
            }
        }
        for s in suffixes.sorted(by: { $0.unicodeScalars.count > $1.unicodeScalars.count }) {
            let tail = Array((s.unicodeScalars.first == "-" ? s : " " + s).unicodeScalars)
            if ts.count > tail.count && Array(ts.suffix(tail.count)) == tail {
                return fold(String(String.UnicodeScalarView(ts.dropLast(tail.count))))
            }
        }
        return nil
    }

    enum Result {
        case hit(Synonym)
        /// `shown` is the result's range of the entry as typed, White_Space
        /// trimmed at both ends: the X of the miss notice.
        case miss(needle: String, shown: String)
        case rejected
    }

    /// Steps 1, 2 and 4 on one text: the term hit, or nil and the peeled text.
    func lookup(_ typed: String, listWords: Bool) -> (Synonym?, String) {
        let words = listWords ? separatorWords : []
        let pre = prefixes + words
        let suf = suffixes + words
        var t = Self.fold(typed)
        var peeled = false
        while true {
            if t.unicodeScalars.count >= 2, let s = synonyms[ScalarText(t)], !(peeled && s.preset != nil) { return (s, t) }
            guard let next = Self.peel(t, prefixes: pre, suffixes: suf) else { return (nil, t) }
            t = next
            peeled = true
        }
    }

    /// Steps 0 to 4: the results of one entry.
    func results(_ entry: String) -> [Result] {
        let typed = Array(entry.unicodeScalars.filter { !UnicodeText.isFormat($0) })
        func text(_ a: Int, _ b: Int) -> String { UnicodeText.text(typed[a..<b]) }
        func trimmed(_ a: Int, _ b: Int) -> String {
            var a = a, b = b
            while a < b && UnicodeText.isWhiteSpace(typed[a]) { a += 1 }
            while b > a && UnicodeText.isWhiteSpace(typed[b - 1]) { b -= 1 }
            return text(a, b)
        }
        func result(_ x: (Synonym?, String), _ a: Int, _ b: Int) -> Result {
            if let s = x.0 { return .hit(s) }
            return x.1.unicodeScalars.count >= 3 ? .miss(needle: x.1, shown: trimmed(a, b)) : .rejected
        }
        let whole = lookup(text(0, typed.count), listWords: false)
        if whole.0 != nil { return [result(whole, 0, typed.count)] }
        // The cut: where a separator matches, a part ends.
        var parts: [(Int, Int)] = []
        var start = 0
        var i = 0
        while i < typed.count {
            var end = i
            for sep in separators {
                var j = i
                var ok = true
                for c in sep.unicodeScalars where ok {
                    if c == " " {
                        let k = j
                        while j < typed.count && UnicodeText.isWhiteSpace(typed[j]) { j += 1 }
                        ok = j > k
                    } else if j < typed.count && typed[j].isASCII && UnicodeText.caseFold([typed[j]]) == [c] {
                        j += 1
                    } else {
                        ok = false
                    }
                }
                if ok { end = max(end, j) }
            }
            if end > i {
                parts.append((start, i))
                start = end
                i = end
            } else {
                i += 1
            }
        }
        parts.append((start, typed.count))
        let lone = Set((prefixes + separatorWords + suffixes.map {
            $0.unicodeScalars.first == "-" ? UnicodeText.text($0.unicodeScalars.dropFirst()) : $0
        }).map { Array($0.unicodeScalars) })
        let kept = parts.filter { p in
            let f = Array(Self.fold(text(p.0, p.1)).unicodeScalars)
            return !f.isEmpty && !lone.contains(f)
        }
        if kept.isEmpty { return [result(whole, 0, typed.count)] }
        let looked = kept.map { lookup(text($0.0, $0.1), listWords: true) }
        func short(_ n: Int) -> Bool { looked[n].0 == nil && looked[n].1.unicodeScalars.count < 3 }
        var out: [Result] = []
        var n = 0
        while n < kept.count {
            if !short(n) {
                out.append(result(looked[n], kept[n].0, kept[n].1))
                n += 1
                continue
            }
            var m = n
            while m + 1 < kept.count && short(m + 1) { m += 1 }
            out.append(result(lookup(text(kept[n].0, kept[m].1), listWords: true), kept[n].0, kept[m].1))
            n = m + 1
        }
        return out
    }

    // MARK: Verdicts

    /// Every excluded class and one class of each pair must be absent, or
    /// crossContact for a non-allergy rule; adaptable never passes.
    func passes(_ excludes: [String], _ pairs: [[String]], allergy: Bool, _ st: [String: String]) -> Bool {
        func ok(_ c: String) -> Bool { st[c] == "absent" || (st[c] == "crossContact" && !allergy) }
        for c in excludes where !ok(c) { return false }
        for pair in pairs where pair.count == 2 && !ok(pair[0]) && !ok(pair[1]) { return false }
        return true
    }

    /// Whether the dish passes one custom class, ingredient or miss result.
    func passesCustom(_ d: Dish, _ st: [String: String], _ r: Result) -> Bool {
        let carried = d.ingredients + (d.sometimes ?? [])
        switch r {
        case .rejected:
            return true
        case let .hit(s):
            return !s.ingredients.contains(where: carried.contains) && passes(s.classes, [], allergy: true, st)
        case let .miss(needle, _):
            // Scalar by scalar, as the spec says: String matching compares
            // whole characters, so a mark after the needle would hide it.
            let n = Array(needle.unicodeScalars)
            let hay = [d.name] + d.aliases + carried.compactMap { ingredientNames[$0] }
            return !hay.contains { name in
                let h = Array(Self.fold(name).unicodeScalars)
                return h.count >= n.count && (0...(h.count - n.count)).contains { Array(h[$0..<($0 + n.count)]) == n }
            }
        }
    }

    /// nil when the dish is not shown; else the `adaptable` entry index it
    /// shows with, nil inside when it passes as served.
    func verdict(_ id: String, _ r: RestrictionSettings) -> Int?? {
        guard let d = dishes[id], let st = statuses[id] else { return nil }
        var active = r.presets
        var custom: [Result] = []
        for typed in r.custom {
            for x in results(typed) {
                switch x {
                case .rejected: continue
                case let .hit(s) where s.preset != nil: active.append(s.preset!)
                default: custom.append(x)
                }
            }
        }
        var rules: [Restriction] = []
        for pid in active {
            // An unknown preset fails closed.
            guard let p = presets[pid] else { return nil }
            rules.append(p)
        }
        // A draft fails every active item.
        if d.review.status != "approved" { return rules.isEmpty && custom.isEmpty ? .some(nil) : nil }
        // Custom class, ingredient and miss results never ask.
        guard custom.allSatisfy({ passesCustom(d, st, $0) }) else { return nil }
        let failing = rules.filter { !passes($0.excludes, $0.excludesTogether, allergy: $0.allergy, st) }
        if failing.isEmpty { return .some(nil) }
        guard failing.allSatisfy(\.adaptableAllowed),
              let k = askStatuses[id]?.firstIndex(where: { a in
                  failing.allSatisfy { passes($0.excludes, $0.excludesTogether, allergy: $0.allergy, a) }
              })
        else { return nil }
        return .some(k)
    }

    /// The notices a shown dish carries (spec section 1, "Notices and
    /// disclosures"): restriction notices for every class not absent, then
    /// one cross-contact notice for the classes an active preset names that
    /// the dish lists in `crossContact`, then one miss notice per distinct
    /// shown text, compared scalar by scalar.
    func notices(_ id: String, _ r: RestrictionSettings) -> [String] {
        guard let d = dishes[id], let st = statuses[id] else { return [] }
        var active = Set(r.presets)
        var misses: [String] = []
        for typed in r.custom {
            for x in results(typed) {
                switch x {
                case let .hit(s): if let p = s.preset { active.insert(p) }
                case let .miss(_, shown): misses.append(shown)
                case .rejected: break
                }
            }
        }
        let on = presetOrder.filter { active.contains($0.id) }
        var out: [String] = []
        var said: Set<ScalarText> = []
        for p in on {
            for n in p.notices where st[n.className] != "absent" && said.insert(ScalarText(n.text)).inserted {
                out.append(n.text)
            }
        }
        let named = Set(on.flatMap { $0.excludes + $0.excludesTogether.flatMap { $0 } })
        let cross = Set(d.crossContact)
        let shared = allergenClasses.filter { named.contains($0.id) && cross.contains($0.id) }
        var list = ""
        for (n, c) in shared.enumerated() {
            if n > 0 { list += n == shared.count - 1 ? " and " : ", " }
            list += c.sentenceLabel
        }
        if !shared.isEmpty { out.append(UnicodeText.filling(crossContactNotice, "{class}", with: list)) }
        var quoted: Set<ScalarText> = []
        for m in misses where quoted.insert(ScalarText(m)).inserted {
            out.append("We can't check '\(m)'. Confirm with the restaurant.")
        }
        return out
    }

    /// Whether the dish may be shown under these settings.
    func allows(_ id: String, _ r: RestrictionSettings) -> Bool {
        verdict(id, r) != nil
    }

    /// The "Ask without" entry the dish shows with: nil when it passes as
    /// served or is not shown.
    func askEntry(_ id: String, _ r: RestrictionSettings) -> Dish.Adaptation? {
        guard let v = verdict(id, r), let k = v else { return nil }
        return dishes[id]?.adaptable[k]
    }
}
