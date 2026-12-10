import Foundation

extension CatalogueLinter {
    /// The oracle's near-duplicate score: raw cosine over `attr` plus Jaccard
    /// on cuisines, format and proteins, equal weights. Kept separate from
    /// `Similarity` (the engine's score) so lint warnings match the oracle.
    func lintSimilarity(_ a: Dish, _ b: Dish) -> Double {
        let ks = v.attributes.map(\.id).sorted()
        var dot = 0.0, na = 0.0, nb = 0.0
        for k in ks {
            let x = Double(a.attr[k] ?? 0), y = Double(b.attr[k] ?? 0)
            dot += x * y
            na += x * x
            nb += y * y
        }
        let cos = na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
        return (cos + Similarity.jaccard(a.cuisines, b.cuisines) + (a.format == b.format ? 1 : 0)
                + Similarity.jaccard(a.proteins, b.proteins)) / 4
    }

    /// Spec section 1 coverage tests plus catalogue warnings, as in the
    /// oracle's `--coverage`. Returns the number of failures. Preset ids
    /// named here are the coverage rows the spec lists.
    public func coverage(_ ds: [Dish], emit: (String) -> Void) -> Int {
        var fails = 0
        let slotMin = LintWords.slotMin
        emit("\nCOVERAGE over \(ds.count) dishes (diets counted as if approved; slot counts at weight >= \(slotMin))")
        emit("slot        all  vegetarian(+opt-in)  vegan(+opt-in)  gluten_free  cuisines")
        func pad(_ s: String, _ n: Int, left: Bool = false) -> String {
            let gap = String(repeating: " ", count: max(0, n - s.count))
            return left ? s + gap : gap + s
        }
        func eligible(_ d: Dish, _ p: String, _ opt: Bool) -> Bool {
            passes(p, diet.profile(of: d, asApproved: true), optIn: opt)
        }
        for s in v.slots {
            let inSlot = ds.filter { ($0.slots[s] ?? 0) >= slotMin }
            var row: [(Int, Int)] = []
            for p in ["vegetarian", "vegan", "gluten_free"] {
                let strict = inSlot.filter { eligible($0, p, false) }.count
                let opt = inSlot.filter { eligible($0, p, true) }.count
                row.append((strict, opt))
                if strict < 12 {
                    fails += 1
                    emit("FAIL \(s) x \(p): \(strict) eligible dishes, need 12")
                }
            }
            let cus = Set(inSlot.compactMap(\.cuisines.first)).count
            if cus < 6 {
                fails += 1
                emit("FAIL \(s): \(cus) cuisines, need 6")
            }
            emit("\(pad(s, 10, left: true)) \(pad("\(inSlot.count)", 4))  \(pad("\(row[0].0)", 6)) (\(row[0].1))        "
                 + "\(pad("\(row[1].0)", 4)) (\(row[1].1))     \(pad("\(row[2].0)", 6))       \(pad("\(cus)", 3))")
        }
        for c in v.cuisines.sorted(by: { $0.id < $1.id }) where c.tier == "A" {
            let mine = ds.filter { $0.cuisines.first == c.id }
            let fm = Set(mine.map(\.format)).subtracting(["drink"]).count
            let lo = mine.filter { ($0.attr["price"] ?? 0) <= 2 }.count
            let hi = mine.filter { ($0.attr["price"] ?? 0) >= 3 }.count
            if fm < 3 || lo == 0 || hi == 0 {
                fails += 1
                emit("FAIL \(c.id): \(mine.count) dishes, \(fm) formats, \(lo) at price <= 2, \(hi) at price >= 3")
            }
        }
        // Warnings.
        var byCuisine: [String: [Dish]] = [:]
        for d in ds { byCuisine[d.cuisines.first ?? "", default: []].append(d) }
        for cid in byCuisine.keys.sorted() {
            let mine = byCuisine[cid] ?? []
            for i in mine.indices {
                for j in mine.indices where j > i {
                    let s = lintSimilarity(mine[i], mine[j])
                    if s > 0.95 {
                        emit("warning: near-duplicate: \(mine[i].id) and \(mine[j].id) similarity \(FixedFormat.fixed(s, 2))")
                    }
                }
            }
        }
        var names: [String: String] = [:]
        for d in ds {
            for x in [d.name] + d.aliases {
                let k = TextMatch.normalize(x)
                if let other = names[k], other != d.id {
                    emit("warning: same-name: \(other) and \(d.id) both use \(CatalogueLinter.q(x))")
                }
                names[k] = d.id
            }
        }
        if !ds.isEmpty {
            let fam = v.cuisineFamilyMap
            for q in v.questions where !q.dynamicOptions {
                for o in q.options where o.role != .surprise {
                    guard let m = o.match else { continue }
                    var sum = 0.0
                    for d in ds { sum += m.evaluate(d, families: fam) }
                    let p = sum / Double(ds.count)
                    if p < 0.05 {
                        emit("warning: question-rare: \(q.id).\(o.id) matches \(FixedFormat.fixed(p * 100, 1))% of the catalogue")
                    }
                }
            }
        }
        emit("coverage: " + (fails == 0 ? "PASS" : "\(fails) FAIL"))
        return fails
    }
}

extension Vocabulary {
    /// Cuisine id to cuisine family id.
    public var cuisineFamilyMap: [String: String] {
        var out: [String: String] = [:]
        for c in cuisines { out[c.id] = c.family }
        return out
    }
}
