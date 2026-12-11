import Foundation

/// One lint finding. `line` prints as `path: id: rule: message`, the same
/// shape as `Catalogue/tools/dish_check.py`, so the two can be diffed.
public struct LintIssue: Sendable, Hashable {
    public let path: String
    public let dishId: String
    public let rule: String
    public let message: String
    public let isWarning: Bool

    public var line: String {
        (isWarning ? "warning: " : "") + "\(path): \(dishId): \(rule): \(message)"
    }
}

public struct LintReport: Sendable {
    public var issues: [LintIssue] = []
    /// Every dish object read, in file order, with its file path.
    public var dishes: [(path: String, value: JSONValue)] = []

    public var errors: [LintIssue] { issues.filter { !$0.isWarning } }
    public var warnings: [LintIssue] { issues.filter(\.isWarning) }
}

/// Lint-only word lists. They mirror `dish_check.py` (the oracle) and judge
/// copy and sanity, not diet: no restriction, class mapping for filtering,
/// synonym, sentinel or hidden rule lives here.
enum LintWords {
    static let frozenWords = ["ice cream", "gelato", "sorbet", "sherbet", "shave ice", "shaved ice", "halo halo", "bingsu",
                              "kakigori", "paleta", "popsicle", "granita", "frozen", "affogato", "mochi ice cream",
                              "raspado", "slushie", "frappe"]
    static let frozenIngredients: Set<String> = ["ice_cream", "sorbet", "gelato", "fruit_ice", "shaved_ice", "shaved_snow"]
    /// Hot desserts served over ice cream: not judged frozen.
    static let hotWithIceCream = ["bananas foster", "a la mode", "cherries jubilee"]
    static let coldWords = ["cold", "chilled", "iced", "gazpacho", "naengmyeon", "salmorejo", "vichyssoise"]
    static let copyBanned = ["safe", "certified", "free of", "halal", "kosher"]
    static let dietWords: [(word: String, preset: String)] = [
        ("vegan", "vegan"), ("plant based", "vegan"), ("vegetarian", "vegetarian"), ("veggie", "vegetarian"),
        ("gluten free", "gluten_free"), ("dairy free", "dairy_free"), ("egg free", "egg_free"),
        ("nut free", "nut_free"), ("soy free", "soy_free"),
    ]
    /// A listed protein must come with this class from the ingredients.
    static let proteinClass: [String: String] = [
        "beef": "beef", "pork": "pork", "chicken": "poultry", "duck": "poultry", "turkey": "poultry",
        "lamb": "meat", "goat": "meat", "other_meat": "meat", "fish": "fish", "shellfish": "shellfish", "egg": "egg",
        "cheese": "dairy", "tofu": "soy",
    ]
    static let keys: Set<String> = ["id", "name", "aliases", "cuisines", "course", "format", "slots", "attr", "textures",
                                    "proteins", "seasons", "popularity", "availability", "ingredients", "mayContain",
                                    "crossContact", "adaptable", "absentChecked", "claims", "search", "imageKey", "blurb", "review",
                                    "sometimes", "crossContactChecked"]
    static let optional: Set<String> = ["seasons", "sometimes", "crossContactChecked"]
    /// Recipe variation in these classes names the ingredient in
    /// `sometimes`, never a bare `mayContain` class.
    static let namedOnly: Set<String> = ["meat", "poultry", "pork", "beef", "fish", "shellfish", "other_animal",
                                         "nonkosher_fish", "nonkosher_meat"]
    static let reviewKeys = ["status", "commit", "fingerprint", "allergenReview", "panel"]
    static let slotMin = 0.5
}

/// `catalogue-lint`: spec section 1 checks 1 to 10, rule for rule with the
/// Python oracle `Catalogue/tools/dish_check.py`.
public struct CatalogueLinter: Sendable {
    public let lint: LintVocabulary
    public let diet: DietModel
    let v: Vocabulary
    let ingredientById: [String: Ingredient]
    let cuisineById: [String: CuisineInfo]
    let attrById: [String: AttributeInfo]
    let classSet: Set<String>
    /// Classes of presets where adaptable may pass (vegetarian, vegan).
    let adaptClasses: Set<String>
    /// Every word the lint matches, compiled once.
    let patterns: [String: TextMatch.Pattern]
    /// Base ingredients by id, for the composite check.
    let baseIds: [String]

    func pattern(_ w: String) -> TextMatch.Pattern { patterns[w] ?? TextMatch.Pattern(w) }

    public init(_ lint: LintVocabulary) {
        self.lint = lint
        v = lint.vocabulary
        diet = DietModel(v)
        var ib: [String: Ingredient] = [:]
        for i in v.ingredients { ib[i.id] = i }
        ingredientById = ib
        var cb: [String: CuisineInfo] = [:]
        for c in v.cuisines { cb[c.id] = c }
        cuisineById = cb
        var ab: [String: AttributeInfo] = [:]
        for a in v.attributes { ab[a.id] = a }
        attrById = ab
        classSet = Set(v.allergenClasses.map(\.id))
        var words = LintWords.copyBanned + LintWords.dietWords.map(\.word) + LintWords.coldWords + LintWords.frozenWords
        words += LintWords.hotWithIceCream
        for s in lint.sentinels { words += [s.word] + s.exceptions }
        for r in lint.hiddenRules { words += (r.match.nameKeywords ?? []) + (r.match.exceptions ?? []) }
        for q in lint.equipmentRules { words += (q.nameKeywords ?? []) + (q.exceptions ?? []) }
        baseIds = v.ingredients.filter(\.base).map(\.id).sorted()
        for i in baseIds { words += Self.compositeWords(ib[i]!) }
        var pats: [String: TextMatch.Pattern] = [:]
        for w in words { pats[w] = TextMatch.Pattern(w) }
        patterns = pats
        adaptClasses = Set(v.restrictions.filter { $0.adaptableAllowed && !$0.allergy }.flatMap(\.excludes))
    }

    /// The words that name a base ingredient: its name and its id as words.
    static func compositeWords(_ i: Ingredient) -> [String] {
        [TextMatch.normalize(i.name), i.id.replacingOccurrences(of: "_", with: " ")]
    }

    /// The dish fields that can account for ingredient `i` in a hidden-rule
    /// group: sometimes and absentChecked always; mayContain only for
    /// classes it may hold (not named-only ones).
    func accountHint(_ i: String) -> String {
        let k = Set(ingredientById[i]?.classes ?? []).subtracting(["animal_product"])
        var ways = ["sometimes", "absentChecked"]
        if !k.isEmpty && k.isDisjoint(with: LintWords.namedOnly) { ways.append("mayContain " + k.sorted().joined(separator: ", ")) }
        return ways.joined(separator: " or ")
    }

    func equipmentMatches(_ q: EquipmentRule, _ names: [TextMatch.Prepared], _ ings: Set<String>) -> Bool {
        if !Set(q.ingredientsAny ?? []).isDisjoint(with: ings) { return true }
        let ex = (q.exceptions ?? []).map(pattern)
        return names.contains { n in (q.nameKeywords ?? []).contains { TextMatch.hits(n, pattern($0), exceptions: ex) } }
    }

    func mayOf(_ ids: [String]) -> Set<String> {
        var out: Set<String> = []
        for i in ids { if let ing = ingredientById[i] { out.formUnion(ing.mayContain) } }
        return out
    }

    func classesOf(_ ids: [String]) -> Set<String> {
        var out: Set<String> = []
        for i in ids { if let ing = ingredientById[i] { out.formUnion(ing.classes) } }
        return out
    }

    /// How strongly a status puts a class in the dish; for the implied-class check.
    static func rank(_ s: ClassStatus) -> Int {
        switch s {
        case .contains: return 4
        case .mayContain: return 3
        case .adaptable: return 2
        case .crossContact: return 1
        case .absent, .unknown: return 0
        }
    }

    func passes(_ presetId: String, _ p: DietProfile, optIn: Bool = false) -> Bool {
        diet.preset(presetId)?.passes(p, optIn: optIn) ?? false
    }

    // MARK: Files

    public func run(paths: [URL], ship: Bool) -> LintReport {
        var report = LintReport()
        var seen: [String: String] = [:]
        for p in paths where isDirectory(p) {
            let a = p.appendingPathComponent("_allocation.json")
            if FileManager.default.fileExists(atPath: a.path) { checkAllocation(a, &report) }
        }
        for url in dishFiles(paths) {
            let path = url.path
            if Self.isMissingReport(url.lastPathComponent) {
                checkMissingFile(url, &report)
                continue
            }
            func fileError(_ msg: String) {
                report.issues.append(LintIssue(path: path, dishId: "-", rule: "file", message: msg, isWarning: false))
            }
            let doc: JSONValue
            do {
                doc = try JSONValue.parse(Data(contentsOf: url))
            } catch {
                fileError("cannot read: \(error)")
                continue
            }
            let cuisine = url.deletingPathExtension().lastPathComponent
            guard let keys = doc.objectKeys, Set(keys) == ["cuisine", "dishes"], let list = doc["dishes"]?.array else {
                fileError("expected {\"cuisine\": <id>, \"dishes\": [...]}")
                continue
            }
            guard doc["cuisine"]?.string == cuisine, cuisineById[cuisine] != nil else {
                fileError("file name and \"cuisine\" must both be the cuisine id")
                continue
            }
            let planned = allocation(near: url).map { Set(($0[cuisine] ?? []).map(\.id)) }
            for d in list {
                let did: String
                if let s = d["id"]?.string { did = s } else if d.isObject, d["id"] != nil { did = Self.pyRepr(d["id"]) } else { did = "?" }
                for f in checkDish(d, cuisine: cuisine, ship: ship) {
                    report.issues.append(LintIssue(path: path, dishId: did, rule: f.rule, message: f.message, isWarning: false))
                }
                if let other = seen[did] {
                    report.issues.append(LintIssue(path: path, dishId: did, rule: "id-unique", message: "id also used in \(other)", isWarning: false))
                }
                seen[did] = path
                if let planned, !planned.contains(did) {
                    report.issues.append(LintIssue(path: path, dishId: did, rule: "allocation",
                                                   message: "\(Self.q(did)) is not in _allocation.json for \(cuisine); add dishes there first",
                                                   isWarning: false))
                }
                report.dishes.append((path, d))
            }
        }
        return report
    }

    func isDirectory(_ u: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue
    }

    /// The files the lint reads from a dish folder: `.json`, no leading `_`
    /// (`_allocation.json` is read on its own).
    static func isFolderFile(_ name: String) -> Bool {
        name.hasSuffix(".json") && !name.hasPrefix("_")
    }

    /// A `<cuisine>.missing.json` report of ingredients the vocabulary lacks.
    static func isMissingReport(_ name: String) -> Bool {
        name.hasSuffix(".missing.json")
    }

    /// The one rule for which files in a dish folder hold dishes.
    /// `Catalogue.unlinted` uses it; the lint lists `isFolderFile` names and
    /// checks the `isMissingReport` ones as reports, so it parses the same
    /// files. A file named just `.json` counts, so the lint reports it (no
    /// cuisine id) instead of skipping it.
    static func isDishFile(_ name: String) -> Bool {
        isFolderFile(name) && !isMissingReport(name)
    }

    func dishFiles(_ paths: [URL]) -> [URL] {
        var out: [URL] = []
        for p in paths {
            if isDirectory(p) {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: p.path)) ?? []
                for n in names.sorted() where Self.isFolderFile(n) {
                    out.append(p.appendingPathComponent(n))
                }
            } else {
                out.append(p)
            }
        }
        return out
    }

    struct Planned { let id: String }

    /// `_allocation.json` next to a dish file, when it reads and has the right shape.
    func allocation(near url: URL) -> [String: [Planned]]? {
        let a = url.deletingLastPathComponent().appendingPathComponent("_allocation.json")
        guard let data = try? Data(contentsOf: a), let doc = try? JSONValue.parse(data),
              case let .object(pairs)? = doc["cuisines"] else { return nil }
        var out: [String: [Planned]] = [:]
        for (c, items) in pairs {
            guard let list = items.array, list.allSatisfy(\.isObject) else { return nil }
            out[c] = list.map { Planned(id: $0["id"]?.string ?? "") }
        }
        return out
    }

    func checkAllocation(_ url: URL, _ report: inout LintReport) {
        let path = url.path
        func emit(_ did: String, _ msg: String) {
            report.issues.append(LintIssue(path: path, dishId: did, rule: "allocation", message: msg, isWarning: false))
        }
        guard let data = try? Data(contentsOf: url), let doc = try? JSONValue.parse(data) else {
            return emit("-", "cannot read")
        }
        guard case let .object(pairs)? = doc["cuisines"] else {
            return emit("-", "expected {\"cuisines\": {...}}")
        }
        var seen: [String: String] = [:]
        for (c, items) in pairs {
            if cuisineById[c] == nil { emit("-", "unknown cuisine \(Self.q(c))") }
            for x in items.array ?? [] {
                let did = x["id"]?.string
                if !x.isObject || Set(x.objectKeys ?? []) != ["id", "name"] || did == nil || !Self.isSlug(did!) {
                    emit(did ?? "None", "each entry is {id, name} with a slug id")
                } else if let other = seen[did!] {
                    emit(did!, "listed under \(other) and \(c)")
                } else {
                    seen[did!] = c
                }
            }
        }
    }

    func checkMissingFile(_ url: URL, _ report: inout LintReport) {
        let path = url.path
        func err(_ rule: String, _ msg: String) {
            report.issues.append(LintIssue(path: path, dishId: "-", rule: rule, message: msg, isWarning: false))
        }
        guard let data = try? Data(contentsOf: url), let m = try? JSONValue.parse(data) else {
            return err("file", "cannot read")
        }
        let cuisine = String(url.lastPathComponent.split(separator: ".").first ?? "")
        guard m["cuisine"]?.string == cuisine, let list = m["missing"]?.array else {
            return err("file", "{\"cuisine\": <id>, \"missing\": [...]} expected")
        }
        let alloc = allocation(near: url)
        let planned = Set((alloc?[cuisine] ?? []).map(\.id))
        for x in list {
            guard Set(x.objectKeys ?? []) == ["id", "name", "classes", "note", "neededBy"] else {
                err("missing", "each entry is {id, name, classes, note, neededBy}")
                continue
            }
            let id = x["id"]?.string ?? x["id"]?.serialized() ?? ""
            if ingredientById[id] != nil { err("missing", "\(Self.q(id)) already exists; use it") }
            if !Self.isSnake(id) { err("missing", "\(Self.q(id)) is not snake_case") }
            if x["classes"]?.stringList?.allSatisfy(classSet.contains) != true {
                err("missing", "\(Self.q(id)): classes must be class ids")
            }
            for did in x["neededBy"]?.stringList ?? [] where alloc != nil && !planned.contains(did) {
                err("missing", "neededBy \(Self.q(did)) is not in _allocation.json for \(cuisine)")
            }
        }
    }

    // MARK: Small matchers

    static func isSlug(_ s: String) -> Bool {
        // ^[a-z0-9]+(-[a-z0-9]+)*$
        guard !s.isEmpty, !s.hasPrefix("-"), !s.hasSuffix("-"), !s.contains("--") else { return false }
        return s.unicodeScalars.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" }
    }

    static func isSnake(_ s: String) -> Bool {
        // ^[a-z][a-z0-9]*(_[a-z0-9]+)*$
        guard let f = s.unicodeScalars.first, f >= "a" && f <= "z", !s.hasSuffix("_"), !s.contains("__") else { return false }
        return s.unicodeScalars.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_" }
    }

    static func isHex(_ s: String, _ counts: ClosedRange<Int>) -> Bool {
        counts.contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).count
    }

    static func isBlank(_ s: String) -> Bool {
        s.allSatisfy(\.isWhitespace)
    }

    /// Python `re.search(r"[a-z]-free\b", fold(x))`.
    static func saysDashFree(_ text: String) -> Bool {
        let u = Array(TextMatch.fold(text).unicodeScalars)
        let pat = Array("-free".unicodeScalars)
        guard u.count >= pat.count + 1 else { return false }
        for i in 1...(u.count - pat.count) where Array(u[i..<(i + pat.count)]) == pat {
            let before = u[i - 1]
            guard before >= "a" && before <= "z" else { continue }
            let end = i + pat.count
            if end == u.count { return true }
            let next = u[end]
            if !(next.properties.isAlphabetic || next.properties.numericType != nil || next == "_") { return true }
        }
        return false
    }

    static func num(_ v: JSONValue?) -> Double? { v?.number }

    /// Python's repr, so messages read the same as the oracle's.
    static func pyRepr(_ v: JSONValue?) -> String {
        switch v {
        case nil, .null?: return "None"
        case let .bool(b)?: return b ? "True" : "False"
        case let .string(s)?: return q(s)
        case let .number(raw)?: return raw
        case let .array(xs)?: return "[" + xs.map { pyRepr($0) }.joined(separator: ", ") + "]"
        case let .object(ps)?: return "{" + ps.map { "'\($0.0)': " + pyRepr($0.1) }.joined(separator: ", ") + "}"
        }
    }

    /// Python's repr of a string: single quotes unless the text holds one
    /// and no double quote.
    static func q(_ s: String) -> String {
        if s.contains("'") && !s.contains("\"") { return "\"" + s + "\"" }
        return "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    static func pyList(_ xs: [String]) -> String {
        "[" + xs.map(q).joined(separator: ", ") + "]"
    }

    // MARK: One dish

    public struct Finding: Sendable, Hashable {
        public let rule: String
        public let message: String
    }

    public func checkDish(_ d: JSONValue, cuisine: String, ship: Bool) -> [Finding] {
        var out: [Finding] = []
        func err(_ rule: String, _ msg: String) {
            out.append(Finding(rule: rule, message: msg))
        }
        guard let keys = d.objectKeys else {
            err("schema", "dish is not an object")
            return out
        }
        let keySet = Set(keys)
        let missing = LintWords.keys.subtracting(LintWords.optional).subtracting(keySet)
        let extra = keySet.subtracting(LintWords.keys)
        if !missing.isEmpty { err("schema", "missing fields: " + missing.sorted().joined(separator: ", ")) }
        if !extra.isEmpty {
            err("schema", "unknown fields (diet facts come from ingredients only): " + extra.sorted().joined(separator: ", "))
        }
        let didValue = d["id"]
        let did = didValue?.string
        let name = d["name"]?.string ?? ""
        if did == nil || !Self.isSlug(did!) {
            err("id-slug", "id \(Self.pyRepr(didValue)) must match ^[a-z0-9-]+$")
        }
        let didText = did ?? Self.pyRepr(didValue)
        if d["imageKey"]?.string != "dish/\(didText)" { err("image-key", "imageKey must be 'dish/\(didText)'") }
        if Self.isBlank(name) { err("schema", "name must be non-empty text") }
        let aliasesValue = d["aliases"] ?? .array([])
        if aliasesValue.stringList == nil { err("schema", "aliases must be a list of text") }

        let cu = d["cuisines"]?.stringList
        let cuList = cu ?? []
        if let cu, (1...2).contains(cu.count), Set(cu).count == cu.count {
            for c in cu where cuisineById[c] == nil { err("enum", "unknown cuisine \(Self.q(c))") }
            if cu[0] != cuisine { err("cuisines", "first cuisine must be the file's cuisine \(Self.q(cuisine))") }
        } else {
            err("cuisines", "cuisines must list 1 or 2 different cuisine ids")
        }
        let course = d["course"]?.string
        let format = d["format"]?.string
        if course == nil || !v.courses.contains(course!) {
            err("enum", "course \(Self.pyRepr(d["course"])) is not one of \(Self.pyList(v.courses))")
        }
        if format == nil || !v.formats.contains(format!) {
            err("enum", "format \(Self.pyRepr(d["format"])) is not one of \(Self.pyList(v.formats))")
        }
        if (course == "drink") != (format == "drink") {
            err("drink", "course drink and format drink go together: a drink has both, a food has neither")
        }
        if case let .object(sl)? = d["slots"], !sl.isEmpty {
            for (k, x) in sl {
                if !v.slots.contains(k) { err("enum", "unknown slot \(Self.q(k))") }
                if !(Self.num(x).map { $0 >= 0 && $0 <= 1 } ?? false) { err("slots", "slot \(k) weight must be 0 to 1") }
            }
            if !sl.contains(where: { (Self.num($0.1) ?? -1) >= LintWords.slotMin }) {
                err("slots", "at least one slot needs weight 0.5 or more")
            }
        } else {
            err("slots", "slots must be an object")
        }
        let at = d["attr"]
        if case let .object(pairs)? = at {
            let have = Set(pairs.map(\.0))
            for a in v.attributes where !have.contains(a.id) { err("attr", "attr \(a.id) missing") }
            for (k, x) in pairs {
                guard let info = attrById[k] else {
                    err("attr", "unknown attr \(Self.q(k))")
                    continue
                }
                if !(x.int.map { $0 >= info.min && $0 <= info.max } ?? false) {
                    err("attr", "attr \(k) must be a whole number \(info.min) to \(info.max)")
                }
            }
        } else {
            err("attr", "attr must be an object")
        }
        for (field, en) in [("textures", v.textures), ("proteins", v.proteins)] {
            if let xs = d[field]?.stringList, !xs.isEmpty, Set(xs).count == xs.count {
                for x in xs where !en.contains(x) { err("enum", "unknown \(field.dropLast()) \(Self.q(x))") }
            } else {
                err(field, "\(field) must be a non-empty list without repeats")
            }
        }
        let se = d["seasons"] ?? .object([])
        if case let .object(pairs) = se {
            for (k, x) in pairs {
                if !v.seasons.contains(k) { err("enum", "unknown season \(Self.q(k))") }
                if !(Self.num(x).map { $0 >= 0.5 && $0 <= 1.5 } ?? false) {
                    err("seasons", "season \(k) multiplier must be 0.5 to 1.5")
                }
            }
        } else {
            err("seasons", "seasons must be an object")
        }
        if !(Self.num(d["popularity"]).map { $0 >= 0 && $0 <= 1 } ?? false) { err("popularity", "popularity must be 0 to 1") }
        if !(d["availability"]?.int.map { $0 >= 1 && $0 <= 5 } ?? false) {
            err("availability", "availability must be a whole number 1 to 5")
        }

        // Ingredients and allergen fields.
        var ings: [String]
        if let xs = d["ingredients"]?.stringList, !xs.isEmpty {
            ings = xs
        } else {
            err("ingredients", "ingredients must be a non-empty list of ids")
            ings = (d["ingredients"]?.array ?? []).compactMap(\.string)
        }
        if Set(ings).count != ings.count { err("ingredients", "ingredient listed twice") }
        for i in ings where ingredientById[i] == nil {
            err("ingredient-unknown", "\(Self.q(i)) is not in ingredients.json; do not invent ids, report it as missing")
        }
        var ab: [String]
        if let xs = (d["absentChecked"] ?? .array([])).stringList {
            ab = xs
        } else {
            err("absent-checked", "absentChecked must be a list of ids")
            ab = []
        }
        for i in ab {
            if ingredientById[i] == nil { err("absent-checked", "\(Self.q(i)) is not in ingredients.json") }
            if ings.contains(i) { err("absent-checked", "\(Self.q(i)) is both listed and marked absent") }
        }
        // sometimes: ingredients some kitchens add (a dip plated with the
        // dish, lard in the tortillas). Not in every kitchen's version, so not
        // listed; the dish gets mayContain for their classes and their own mayContain.
        var so: [String]
        if let xs = (d["sometimes"] ?? .array([])).stringList, Set(xs).count == xs.count {
            so = xs
        } else {
            err("sometimes", "sometimes must be a list of ingredient ids without repeats")
            so = []
        }
        for i in so {
            if ingredientById[i] == nil {
                err("sometimes", "\(Self.q(i)) is not in ingredients.json")
            } else if ings.contains(i) {
                err("sometimes", "\(Self.q(i)) is listed; a listed ingredient is in the typical recipe, not sometimes")
            } else if ab.contains(i) {
                err("sometimes", "\(Self.q(i)) is in both sometimes and absentChecked")
            }
        }
        so = so.filter { ingredientById[$0] != nil && !ings.contains($0) }
        var removed: [String] = []
        var flagged: Set<String> = []  // removals a per-entry rule already reported
        if let ad = (d["adaptable"] ?? .array([])).array {
            for a in ad {
                guard Set(a.objectKeys ?? ["x"]) == ["remove", "note"], let r = a["remove"]?.string,
                      let note = a["note"]?.string, !Self.isBlank(note) else {
                    err("adaptable", "each adaptable entry is {remove, note} with a note")
                    continue
                }
                removed.append(r)
                if !ings.contains(r) {
                    err("adaptable-missing", "adaptable removes \(Self.q(r)), which the dish does not list")
                } else if ingredientById[r]?.base == true {
                    err("adaptable-base", "\(Self.q(r)) is a base ingredient (cooked in); a kitchen cannot hold it")
                } else if classesOf([r]).isDisjoint(with: adaptClasses) {
                    err("adaptable-diet-only",
                        "removing \(Self.q(r)) does not help vegetarian or vegan; adaptable never helps an allergy")
                } else {
                    continue
                }
                flagged.insert(r)
            }
        } else {
            err("adaptable", "adaptable must be a list")
        }
        if Set(removed).count != removed.count { err("adaptable", "an ingredient is removed twice") }

        // mayContain: some kitchens' recipe has the class. crossContact:
        // shared equipment. Neither repeats a class the dish already has.
        let fixed = ings.filter { !removed.contains($0) }
        var derived: [String: String] = [:]
        for c in mayOf(fixed) { derived[c] = "an ingredient's own mayContain" }
        for c in classesOf(so).union(mayOf(so)) { derived[c] = "given by a sometimes ingredient" }
        for cu in cuList { for c in v.cuisineMayContain[cu] ?? [] { derived[c] = "a cuisine default; the engine adds it" } }
        for c in classesOf(fixed) { derived[c] = "already contained by the ingredients" }
        func allergenField(_ field: String, _ rule: String) -> [String] {
            guard let xs = (d[field] ?? .array([])).stringList, Set(xs).count == xs.count else {
                err(rule, "\(field) must be a list of classes without repeats")
                return []
            }
            for c in xs {
                if !classSet.contains(c) {
                    err("enum", "unknown class \(Self.q(c)) in \(field)")
                } else if let why = derived[c] {
                    err(rule, "\(Self.q(c)) is \(why)")
                }
            }
            return xs.filter(classSet.contains)
        }
        let validMay = allergenField("mayContain", "may-contain")
        let validCross = allergenField("crossContact", "cross-contact")
        for c in validMay where LintWords.namedOnly.contains(c) {
            err("may-contain-named", "mayContain \(Self.q(c)): name the ingredient some kitchens add in sometimes")
        }
        for c in Set(validMay).intersection(validCross).sorted() {
            err("cross-contact", "\(Self.q(c)) is in both mayContain and crossContact; keep it in mayContain only")
        }
        // The data itself must be closed over classImplies, so statuses here
        // are not closed: a gap shows as implied-class.
        func profile(_ ingredients: [String], removable: Set<String>) -> DietProfile {
            diet.profile(ingredients: ingredients, mayContain: validMay, crossContact: validCross, sometimes: so,
                         cuisines: cuList, removable: removable, approved: true, strict: false, closeImplied: false)
        }
        let full = profile(ings, removable: Set(removed))
        // Every pork is meat, every animal_rennet is dairy: each implied class
        // must rank at least as high as the class that implies it.
        for (b, c) in diet.classIds.enumerated() {
            let sc = full.status(b)
            for need in diet.classes(of: diet.implied[b] & ~(1 << UInt32(b))).sorted() {
                let sn = full.status(diet.classBit[need]!)
                if Self.rank(sn) < Self.rank(sc) {
                    err("implied-class", "\(Self.q(c)) is \(sc.rawValue) but \(Self.q(need)) is \(sn.rawValue); "
                        + "every \(c) is also \(need) (enums.json classImplies)")
                }
            }
        }
        // Each removal must change a status some opt-in preset reads. A
        // removable class may also be in crossContact: without the opt-in
        // it is adaptable, with it the kitchen holds the ingredient but
        // cooks on the same grill.
        let optPresets = v.restrictions.filter(\.adaptableAllowed)
        let read = diet.mask(optPresets.flatMap { $0.excludes + $0.excludesTogether.flatMap { $0 } })
        for r in removed where !flagged.contains(r) {
            let without = profile(ings, removable: Set(removed.filter { $0 != r }))
            let changed = diet.classIds.indices.contains { read & (1 << UInt32($0)) != 0 && without.status($0) != full.status($0) }
            if !changed {
                err("adaptable-no-effect", "removing \(Self.q(r)) changes no status that "
                    + optPresets.map(\.id).joined(separator: ", ") + " read; another ingredient keeps its classes")
            }
        }
        if !removed.isEmpty && removed.allSatisfy(ings.contains) {
            let st = profile(fixed, removable: [])
            let vegExcludes = Set(diet.presetById["vegetarian"]?.excludes ?? [])
            let vegOnly = removed.contains { classesOf([$0]).isDisjoint(with: vegExcludes) }
            let target = vegOnly ? "vegan" : "vegetarian"
            if !passes(target, st) {
                err("adaptable-pass", "after removing \(removed.joined(separator: ", ")) the dish still fails \(target)")
            }
        }
        var cl: [String]
        if let xs = (d["claims"] ?? .array([])).stringList, Set(xs).count == xs.count {
            cl = xs
        } else {
            err("claims", "claims must be a list of preset ids without repeats")
            cl = []
        }
        for c in cl {
            guard let preset = diet.presetById[c] else {
                err("enum", "claim \(Self.q(c)) is not a preset id")
                continue
            }
            if !passes(c, full) {
                // A class fails unless the preset accepts its status without opt-in.
                func fails(_ k: String) -> Bool {
                    let s = full.status(diet.classBit[k] ?? 0)
                    return !(s == .absent || (s == .crossContact && !preset.allergy))
                }
                func st(_ k: String) -> String { full.status(diet.classBit[k] ?? 0).rawValue }
                var bad = preset.excludes.filter(fails).map { "\($0) (\(st($0)))" }
                bad += preset.excludesTogether.filter { $0.allSatisfy(fails) }.map {
                    $0.joined(separator: "+") + " (" + $0.map(st).joined(separator: "+") + ")"
                }
                err("claims", "claims \(c) but the dish has \(bad.joined(separator: ", "))")
            }
        }
        let unclaimed = v.restrictions.map(\.id).filter { !cl.contains($0) && passes($0, full) }
        if !unclaimed.isEmpty && cl.allSatisfy({ diet.presetById[$0] != nil }) {
            err("claims-unclaimed", "ingredients pass " + unclaimed.joined(separator: ", ")
                + " but claims omit them; claims must list every preset the ingredients pass (if the typical recipe has more, list it)")
        }

        // Text.
        var texts: [(String, String)] = [("name", name)]
        for a in aliasesValue.array ?? [] { if let s = a.string { texts.append(("alias", s)) } }
        var blurb = ""
        if let b = d["blurb"]?.string { blurb = b }
        if d["blurb"]?.string == nil || Self.isBlank(blurb) || blurb.unicodeScalars.count > 80 {
            err("blurb", "blurb must be 1 to 80 characters")
        }
        texts.append(("blurb", blurb))
        var stexts: [String] = []
        let srch = d["search"]
        if let sk = srch?.objectKeys, Set(sk) == ["term", "alt", "fallback"] {
            let t = srch?["term"]?.string
            if t == nil || Self.isBlank(t!) || Self.wordCount(t!) > 4 {
                err("search", "search.term must be 1 to 4 words")
            } else {
                var generic: Set<String> = ["food", "restaurant", "restaurants"]
                for c in v.cuisines { generic.insert(TextMatch.normalize(c.label)); generic.insert(c.id) }
                if generic.contains(TextMatch.normalize(t!)) { err("search", "search.term must name the dish, not the cuisine") }
            }
            let alt = srch?["alt"]?.stringList
            if alt == nil || alt!.contains(where: { Self.isBlank($0) || Self.wordCount($0) > 4 }) {
                err("search", "search.alt must be a list of 1-to-4-word terms")
            }
            let fb = srch?["fallback"]?.string
            if fb == nil || Self.isBlank(fb!) || fb! != fb!.lowercased() {
                err("search", "search.fallback must be a lower-case cuisine or category")
            }
            stexts = [t, fb].compactMap { $0 } + (alt ?? [])
        } else {
            err("search", "search must be {term, alt, fallback}")
        }
        let prepared = texts.map { ($0.0, TextMatch.Prepared($0.1)) }
        let names = prepared.filter { $0.0 != "blurb" }.map(\.1)
        func says(_ t: TextMatch.Prepared, _ w: String) -> Bool { TextMatch.hits(t, pattern(w)) }
        for (whereText, x) in texts + stexts.map({ ("search", $0) }) {
            let px = TextMatch.Prepared(x)
            for word in LintWords.copyBanned where says(px, word) {
                err("copy", "\(whereText) says \(Self.q(word)); never claim safety, certification, halal or kosher")
            }
            if (whereText == "blurb" || whereText == "search") && Self.saysDashFree(x) {
                err("copy", "\(whereText) says '-free'; diet claims belong in claims, not copy")
            }
        }
        for (whereText, x) in prepared {
            for (word, preset) in LintWords.dietWords where says(x, word) && !cl.contains(preset) {
                err("diet-word", "\(whereText) says \(Self.q(word)) but claims lacks \(preset)")
            }
        }

        // Sentinels: name, aliases and blurb against classes from every listed ingredient.
        let have = classesOf(ings)
        for s in lint.sentinels {
            let w = pattern(s.word), ex = s.exceptions.map(pattern)
            guard let found = prepared.first(where: { TextMatch.hits($0.1, w, exceptions: ex) }) else { continue }
            for g in s.require where Set(g).isDisjoint(with: have) {
                err("sentinel:\(s.word)", "\(found.0) says \(Self.q(s.word)); ingredients must give \(g.joined(separator: " or "))")
            }
        }

        // Hidden-ingredient rules: name and aliases only. A group passes when
        // the dish lists one of its ids, or when each id is accounted for:
        // in absentChecked or sometimes, or every class it carries
        // (animal_product aside) is in the fixed ingredients, the sometimes
        // ingredients or the dish's own mayContain. Folds and cuisine
        // defaults do not count, so a stock's fold never excuses leaving out
        // soy sauce. An id with no classes needs absentChecked or sometimes.
        // A sometimes id is never "listed": the group's other ids must still
        // be accounted for.
        let ingSet = Set(ings)
        let abSet = Set(ab).union(so)
        let covered = classesOf(fixed).union(classesOf(so)).union(validMay)
        func accounted(_ i: String) -> Bool {
            if abSet.contains(i) { return true }
            let k = Set(ingredientById[i]?.classes ?? [])
            let own = k.subtracting(["animal_product"])
            let need = own.isEmpty ? k : own
            return !need.isEmpty && need.isSubset(of: covered)
        }
        for r in lint.hiddenRules {
            let m = r.match
            if let xs = m.cuisines, Set(xs).isDisjoint(with: cuList) { continue }
            if let xs = m.formats, format == nil || !xs.contains(format!) { continue }
            if let xs = m.courses, course == nil || !xs.contains(course!) { continue }
            if let xs = m.ingredientsAny, Set(xs).isDisjoint(with: ingSet) { continue }
            if let xs = m.nameKeywords {
                let ex = (m.exceptions ?? []).map(pattern)
                if !names.contains(where: { n in xs.contains { TextMatch.hits(n, pattern($0), exceptions: ex) } }) { continue }
            }
            for g in r.require where Set(g).isDisjoint(with: ingSet) && !g.allSatisfy(accounted) {
                let fixes = g.filter { !accounted($0) }.map { "\($0): \(accountHint($0))" }.joined(separator: "; ")
                err("hidden:\(r.id)", "list one of \(g.joined(separator: ", ")); otherwise account for each (\(fixes)) (\(r.why))")
            }
        }

        // Equipment rules: a dish cooked on shared equipment states what else
        // that equipment cooks in crossContact, or names the rule in
        // crossContactChecked once a reviewer found nothing to add.
        var cx: [String]
        if let xs = (d["crossContactChecked"] ?? .array([])).stringList, Set(xs).count == xs.count {
            cx = xs
        } else {
            err("cross-contact-checked", "crossContactChecked must be a list of equipment rule ids without repeats")
            cx = []
        }
        for x in cx where !lint.equipmentRules.contains(where: { $0.id == x }) {
            err("cross-contact-checked", "unknown equipment rule \(Self.q(x))")
        }
        for q in lint.equipmentRules {
            let hit = equipmentMatches(q, names, ingSet)
            if hit && validCross.isEmpty && !cx.contains(q.id) {
                err("equipment:\(q.id)", "set crossContact for what else the \(q.id) cooks, or put \(Self.q(q.id)) in "
                    + "crossContactChecked when the dish already carries it all (\(q.why))")
            } else if cx.contains(q.id) && !hit {
                err("cross-contact-checked", "\(Self.q(q.id)) does not match this dish; remove it")
            }
        }

        // Composites: a name that says a base ingredient (sauce, stock,
        // dough, fat) lists it, unless the dish already carries every class
        // the composite brings, its own mayContain included.
        let haveSt = Set(diet.classIds.indices.filter { [.contains, .mayContain].contains(full.status($0)) }.map { diet.classIds[$0] })
        for i in baseIds where !ingSet.contains(i) && !abSet.contains(i) {
            let x = ingredientById[i]!
            guard names.contains(where: { n in Self.compositeWords(x).contains { says(n, $0) } }) else { continue }
            let k = Set(x.classes + x.mayContain).subtracting(["animal_product"])
            if k.isEmpty || !k.isSubset(of: haveSt) {
                err("composite", "the name says \(Self.q(x.name)); list \(i), whose usual recipe the parts do not carry")
            }
        }

        // Proteins agree with ingredients.
        let pr = d["proteins"]?.stringList ?? []
        if pr.contains("none") && pr.count > 1 { err("proteins", "'none' cannot sit with other proteins") }
        for p in pr {
            if let c = LintWords.proteinClass[p], !have.contains(c) {
                err("proteins", "protein \(Self.q(p)) but no ingredient gives \(c)")
            }
        }

        // Sanity.
        if let temp = at?["temp"]?.int {
            if (format == "soup" || format == "noodle_soup") && temp < 3
                && !names.contains(where: { n in LintWords.coldWords.contains { says(n, $0) } }) {
                err("soup-temp", "soups need temp 3 or more; a cold soup must say cold or chilled in its name or aliases")
            }
            let frozen = (!LintWords.frozenIngredients.isDisjoint(with: ingSet)
                || names.contains(where: { n in LintWords.frozenWords.contains { says(n, $0) } }))
                && !names.contains(where: { n in LintWords.hotWithIceCream.contains { says(n, $0) } })
            if (course == "dessert" || course == "drink") && frozen && temp != 0 {
                err("frozen-temp", "frozen desserts and drinks need temp 0")
            }
        }

        // Review: the shape only. The approval conditions (fingerprint,
        // allergen review, panel run) read the reviews ledger, which never
        // ships; only dish_check.py judges them.
        guard case let .object(rv)? = d["review"], Set(rv.map(\.0)) == Set(LintWords.reviewKeys),
              rv.count == LintWords.reviewKeys.count else {
            err("review", "review must be {" + LintWords.reviewKeys.joined(separator: ", ") + "}")
            return out
        }
        func field(_ k: String) -> JSONValue { rv.first { $0.0 == k }!.1 }
        func nullOr(_ k: String, _ ok: (String) -> Bool) -> Bool {
            if case .null = field(k) { return true }
            return field(k).string.map(ok) ?? false
        }
        let status = field("status").string
        var bad: [String] = []
        if status != "draft" && status != "approved" { bad.append("review.status must be draft or approved") }
        if !nullOr("commit", { Self.isHex($0, 7...40) }) {
            bad.append("review.commit must be a git commit id (7 to 40 lower-case hex digits) or null")
        }
        if !nullOr("fingerprint", { Self.isHex($0, 64...64) }) { bad.append("review.fingerprint must be 64 lower-case hex digits or null") }
        for k in ["allergenReview", "panel"] where !nullOr(k, { !Self.isBlank($0) }) {
            bad.append("review.\(k) must be an id or null")
        }
        if status == "approved" && bad.isEmpty && (field("commit").string == nil || field("fingerprint").string == nil) {
            bad.append("an approved dish records its commit and fingerprint; approve with --approve")
        }
        for m in bad { err("review", m) }
        if ship && status != "approved" { err("review-approved", "shipped dishes must be approved") }
        return out
    }
}
