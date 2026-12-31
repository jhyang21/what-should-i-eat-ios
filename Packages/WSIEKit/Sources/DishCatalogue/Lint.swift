import Foundation
import StrictJSON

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
                                    "sometimes", "crossContactChecked", "equipment", "alcoholic", "sources", "art"]
    /// `alcoholic` sits on drinks only (rule `drink`). `sources` is editor
    /// evidence that only `dish_check.py` reads (rule `side-source`); `art`
    /// is how the picture is drawn, checked there too (rule `art`).
    static let optional: Set<String> = ["seasons", "sometimes", "crossContactChecked", "alcoholic", "sources", "art"]
    /// Recipe variation in these classes names the ingredient in
    /// `sometimes`, never a bare `mayContain` class.
    static let namedOnly: Set<String> = ["meat", "poultry", "pork", "beef", "fish", "shellfish", "other_animal",
                                         "nonkosher_fish", "nonkosher_meat"]
    /// Proteins a no-meat or no-fish filter turns on (`dish_check.py` FLESH).
    static let flesh: Set<String> = Set(proteinClass.filter { namedOnly.contains($0.value) }.map(\.key))
    static let reviewKeys = ["status", "commit", "fingerprint", "allergenReview", "panel"]
    static let slotMin = 0.5
    // Vocabulary ids the rules name, as dish_check.py names them. The
    // vocabulary marks none of these roles, so they stay here;
    // LintTests.hardCodedIdsAreInTheVocabulary fails when one goes missing.
    static let drinkFormat = "drink"
    static let soupFormats: Set<String> = ["soup", "noodle_soup"]
    static let frozenCourses: Set<String> = ["dessert", DietModel.drinkCourse]
    /// The class every animal food carries; on its own it names no food.
    static let animalProduct = "animal_product"
    static let noProtein = "none"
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
    let patterns: [ScalarText: TextMatch.Pattern]
    /// Base ingredients by id, for the composite check.
    let baseIds: [String]
    /// Dish id → the ingredient records that are that dish served on
    /// another plate (`Ingredient.dish`), sorted by id.
    let sideOf: [String: [String]]
    let askById: [String: AskKind]
    /// The asks that may remove a base ingredient, for the message.
    let baseAsks: String
    /// Normalized name → the dish it means.
    let otherDishNames: [ScalarText: String]
    let termSpelling: TermSpelling
    /// A `cuisineOnly` product id → the cuisines whose kitchens buy it.
    let cuisineOnly: [String: Set<String>]
    /// Dish id → ingredient id → the accounting exception for that pair.
    let accountingException: [String: [String: AccountingException]]

    func pattern(_ w: String) -> TextMatch.Pattern { patterns[ScalarText(w)] ?? TextMatch.Pattern(w) }

    /// Text read from a file (JSON keys, source lists) as a set that
    /// compares scalar by scalar: a `Set<String>` treats canonically
    /// equivalent texts as one, and U+212A KELVIN SIGN equals "K", so
    /// "image\u{212A}ey" would pass as "imageKey".
    static func scalarSet<S: Sequence>(_ xs: S) -> Set<ScalarText> where S.Element == String {
        Set(xs.map(ScalarText.init))
    }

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
        for r in lint.counterChoice.rules { words += r.match.nameKeywords + (r.match.exceptions ?? []) }
        for k in lint.counterChoice.baseWords.keys.sorted() { words += lint.counterChoice.baseWords[k] ?? [] }
        baseIds = v.ingredients.filter(\.base).map(\.id).sorted()
        for i in baseIds { words += Self.compositeWords(ib[i]!) }
        var pats: [ScalarText: TextMatch.Pattern] = [:]
        for w in words { pats[ScalarText(w)] = TextMatch.Pattern(w) }
        patterns = pats
        adaptClasses = Set(v.restrictions.filter { $0.adaptableAllowed && !$0.allergy }.flatMap(\.excludes))
        var sides: [String: [String]] = [:]
        for i in v.ingredients.sorted(by: { $0.id < $1.id }) { if let t = i.dish { sides[t.id, default: []].append(i.id) } }
        sideOf = sides
        var asks: [String: AskKind] = [:]
        for a in lint.asks { asks[a.id] = a }
        askById = asks
        let base = lint.asks.filter(\.allowsBase).map(\.id).joined(separator: " or ")
        baseAsks = base.isEmpty ? "no ask" : base
        var other: [ScalarText: String] = [:]
        for x in lint.otherDishNames { other[ScalarText(x.name)] = x.means }
        otherDishNames = other
        termSpelling = TermSpelling(v)
        var only: [String: Set<String>] = [:]
        for x in lint.cuisineIds where x.cuisineOnly == true { only[x.id] = Set(x.cuisines) }
        cuisineOnly = only
        var accEx: [String: [String: AccountingException]] = [:]
        for x in lint.accountingExceptions { for dish in x.dishes { accEx[dish, default: [:]][x.record] = x } }
        accountingException = accEx
    }

    /// The words that name a base ingredient: its name and its id as words.
    static func compositeWords(_ i: Ingredient) -> [String] {
        [TextMatch.normalize(i.name), UnicodeText.filling(i.id, "_", with: " ")]
    }

    /// The classes ingredient `i` contains or may contain.
    func carried(_ i: String) -> Set<String> { classesOf([i]).union(mayOf([i])) }

    /// The dish fields that can account for ingredient `i` in a hidden-rule
    /// group: sometimes always; absentChecked unless the rule says
    /// `noAbsentCheck`; mayContain for the classes of `i` the dish does not
    /// yet cover, when none is named-only.
    func accountHint(_ i: String, absentOK: Bool, covered: Set<String>) -> String {
        let missing = carried(i).subtracting(covered)
        var ways = absentOK ? ["sometimes", "absentChecked"] : ["sometimes"]
        if !missing.isEmpty && missing.isDisjoint(with: LintWords.namedOnly) {
            ways.append("mayContain " + missing.sorted().joined(separator: ", "))
        }
        return ways.joined(separator: " or ")
    }

    /// A name keyword outside the exceptions. Ingredients bring equipment
    /// through their `equipment` fact, not through the rule.
    func equipmentMatches(_ q: EquipmentRule, _ names: [TextMatch.Prepared]) -> Bool {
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

    func passes(_ presetId: String, _ p: DietProfile) -> Bool {
        diet.preset(presetId)?.passes(p) ?? false
    }

    /// Equipment rule id → the first ingredient (listed, then sometimes)
    /// whose `equipment` fact brings it.
    func inheritedEquipment(_ ids: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for i in ids { for x in ingredientById[i]?.equipment ?? [] where out[x] == nil { out[x] = i } }
        return out
    }

    /// The classes an equipment rule shares for a dish of these cuisines:
    /// its shares plus each cuisine's `sharesByCuisine`, in class order.
    func ruleShares(_ q: EquipmentRule, _ cuisines: [String]) -> [String] {
        var all = Set(q.shares)
        for cu in cuisines { all.formUnion(q.sharesByCuisine?[cu] ?? []) }
        return diet.classIds.filter(all.contains)
    }

    /// Words that name a dish's base protein (`counterChoice.baseWords`):
    /// its meat, poultry, fish or shellfish, else any of its proteins or a
    /// `none` word.
    func baseWords(_ proteins: [String]) -> [String] {
        let flesh = Set(proteins).intersection(LintWords.flesh)
        let keys = flesh.isEmpty ? Set(proteins).union([LintWords.noProtein]) : flesh
        return Set(keys.flatMap { lint.counterChoice.baseWords[$0] ?? [] }).sorted()
    }

    /// Python `re.search(r"https?://\S", s)`.
    static func hasURL(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        for (k, x) in u.enumerated() where x == "h" {
            for scheme in ["http://", "https://"] {
                let p = Array(scheme.unicodeScalars)
                if k + p.count < u.count, Array(u[k..<(k + p.count)]) == p, !Self.isSpace(u[k + p.count]) {
                    return true
                }
            }
        }
        return false
    }

    /// Python `json.dumps` of a list of plain strings.
    static func jsonList(_ xs: [String]) -> String {
        "[" + xs.map { "\"" + $0 + "\"" }.joined(separator: ", ") + "]"
    }

    // MARK: Files

    /// A folder's `_allocation.json` is checked whole. The one beside a dish
    /// file named on its own is checked only when `allocation(near:)` gets no
    /// plan from it, which would leave the dishes unchecked without a word.
    public func run(paths: [URL], ship: Bool) -> LintReport {
        var report = LintReport()
        var seen: [ScalarText: String] = [:]  // an id that fails id-slug may be any text
        var checked: Set<ScalarText> = []
        for p in paths {
            let isFolder = isDirectory(p)
            let a = (isFolder ? p : p.deletingLastPathComponent()).appendingPathComponent("_allocation.json")
            if FileManager.default.fileExists(atPath: a.path), isFolder || allocation(near: p) == nil,
               checked.insert(ScalarText(a.path)).inserted { checkAllocation(a, &report) }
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
            guard let keys = doc.objectKeys, Self.scalarSet(keys) == Self.scalarSet(["cuisine", "dishes"]), let list = doc["dishes"]?.array else {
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
                if let other = seen[ScalarText(did)] {
                    report.issues.append(LintIssue(path: path, dishId: did, rule: "id-unique", message: "id also used in \(other)", isWarning: false))
                }
                seen[ScalarText(did)] = path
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
        UnicodeText.hasSuffix(name, ".json") && !UnicodeText.hasPrefix(name, "_")
    }

    /// A `<cuisine>.missing.json` report of ingredients the vocabulary lacks.
    static func isMissingReport(_ name: String) -> Bool {
        UnicodeText.hasSuffix(name, ".missing.json")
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
        let doc: JSONValue
        do {
            doc = try JSONValue.parse(Data(contentsOf: url))
        } catch {
            return emit("-", "cannot read: \(error)")
        }
        guard case let .object(pairs)? = doc["cuisines"] else {
            return emit("-", "expected {\"cuisines\": {...}}")
        }
        var seen: [String: String] = [:]
        for (c, items) in pairs {
            if cuisineById[c] == nil { emit("-", "unknown cuisine \(Self.q(c))") }
            guard let list = items.array else {
                emit("-", "\(Self.q(c)) must be a list of {id, name}")
                continue
            }
            for x in list {
                let did = x["id"]?.string
                if !x.isObject || Self.scalarSet(x.objectKeys ?? []) != Self.scalarSet(["id", "name"]) || did == nil || !Self.isSlug(did!) {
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
            guard Self.scalarSet(x.objectKeys ?? []) == Self.scalarSet(["id", "name", "classes", "note", "neededBy"]) else {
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
        let u = Array(s.unicodeScalars)
        guard let f = u.first, let l = u.last, f != "-", l != "-", !doubled(u, "-") else { return false }
        return u.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" }
    }

    static func isSnake(_ s: String) -> Bool {
        // ^[a-z][a-z0-9]*(_[a-z0-9]+)*$
        let u = Array(s.unicodeScalars)
        guard let f = u.first, f >= "a" && f <= "z", u.last != "_", !doubled(u, "_") else { return false }
        return u.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_" }
    }

    /// Whether `c` stands twice in a row, scalar by scalar.
    static func doubled(_ u: [Unicode.Scalar], _ c: Unicode.Scalar) -> Bool {
        zip(u, u.dropFirst()).contains { $0 == c && $1 == c }
    }

    static func isHex(_ s: String, _ counts: ClosedRange<Int>) -> Bool {
        counts.contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Python's `str.isspace`, which `split()`, `strip()` and `\\s` use:
    /// White_Space and the separators U+001C to U+001F.
    static func isSpace(_ u: Unicode.Scalar) -> Bool {
        UnicodeText.isWhiteSpace(u) || (0x1C...0x1F).contains(u.value)
    }

    /// Python `len(s.split())`.
    static func wordCount(_ s: String) -> Int {
        s.unicodeScalars.split(whereSeparator: isSpace).count
    }

    /// Python `not s.strip()`.
    static func isBlank(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy(isSpace)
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
            if !(UnicodeText.isAlphanumeric(next) || next == "_") { return true }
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
        if s.unicodeScalars.contains("'") && !s.unicodeScalars.contains("\"") { return "\"" + s + "\"" }
        return "'" + UnicodeText.filling(UnicodeText.filling(s, "\\", with: "\\\\"), "'", with: "\\'") + "'"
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
        let keySet = Self.scalarSet(keys), known = Self.scalarSet(LintWords.keys)
        let missing = LintWords.keys.subtracting(LintWords.optional).filter { !keySet.contains(ScalarText($0)) }
        let extra = keys.filter { !known.contains(ScalarText($0)) }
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
        let isDrink = course == DietModel.drinkCourse
        if isDrink != (format == LintWords.drinkFormat) {
            err("drink", "course drink and format drink go together: a drink has both, a food has neither")
        }
        if isDrink != keySet.contains(ScalarText("alcoholic")) {
            err("drink", "alcoholic is required on a drink and not allowed on a food")
        } else if let alc = d["alcoholic"] {
            let spirits = (d["ingredients"]?.array ?? []).compactMap(\.string)
                .filter { ingredientById[$0]?.beverageAlcohol == true }.sorted()
            if alc != .bool(!spirits.isEmpty) {
                err("drink", "alcoholic must be \(spirits.isEmpty ? "false" : "true"): "
                    + (spirits.isEmpty ? "no ingredient is beverage alcohol (ingredients.json beverageAlcohol)"
                       : "\(spirits.joined(separator: ", ")) is beverage alcohol"))
            }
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
        // adaptable: "Ask without" entries. Each names the items one ask
        // leaves out, the ask kind and a note.
        var removed: [String] = []
        var entries: [[String]] = []
        var flagged: Set<String> = []  // items a per-item rule already reported
        var plated: Set<String> = []  // items an atPlating ask removes: they answer no hidden rule
        if let ad = (d["adaptable"] ?? .array([])).array {
            for a in ad {
                let ak = Self.scalarSet(a.objectKeys ?? [])
                let listsOK = ["remove", "sources"].filter { ak.contains(ScalarText($0)) }.allSatisfy { k in
                    guard let xs = a[k]?.stringList else { return false }
                    return !xs.isEmpty && Self.scalarSet(xs).count == xs.count
                }
                let textOK = ["ask", "note"].allSatisfy { a[$0]?.string.map { !Self.isBlank($0) } ?? false }
                guard a.isObject, ak.isSuperset(of: Self.scalarSet(["remove", "ask", "note"])),
                      ak.isSubset(of: Self.scalarSet(["remove", "ask", "note", "sources"])), listsOK, textOK,
                      let rs = a["remove"]?.stringList, let askId = a["ask"]?.string else {
                    err("adaptable", "each adaptable entry is {remove: [ids], ask, note}, plus sources: [strings] when "
                        + "the ask needs them; lists hold no repeats")
                    continue
                }
                let ask = askById[askId]
                let src = a["sources"]?.stringList ?? []
                removed += rs
                if ask?.atPlating == true { plated.formUnion(rs) }
                entries.append(rs)
                if let ask {
                    if ask.minSources == 0 && !src.isEmpty {
                        err("adaptable-ask", "\(askId) takes no sources")
                    } else if src.count < ask.minSources || !src.allSatisfy(Self.hasURL) {
                        err("adaptable-ask", "\(askId) needs \(ask.minSources) sources: different US restaurants (a chain "
                            + "counts once), each with its city and the address of its own menu or site showing the whole version")
                    } else if rs.count > 1 && !ask.manyItems {
                        err("adaptable-ask", "\(askId) removes one item; give each item its own entry")
                    }
                } else {
                    err("adaptable-ask", "ask \(Self.q(askId)) is not in enums.json asks")
                }
                for r in rs {
                    if !ings.contains(r) && !so.contains(r) {
                        err("adaptable-missing", "adaptable removes \(Self.q(r)), which the dish neither lists nor has in sometimes")
                    } else if ingredientById[r]?.base == true && ask?.allowsBase != true {
                        err("adaptable-base", "\(Self.q(r)) is a base ingredient (cooked in); a cook cannot leave it off, only a "
                            + "\(baseAsks) can go without it")
                    } else if classesOf([r]).union(mayOf([r])).isDisjoint(with: adaptClasses) {
                        err("adaptable-diet-only",
                            "removing \(Self.q(r)) does not help vegetarian or vegan; adaptable never helps an allergy")
                    } else {
                        continue
                    }
                    flagged.insert(r)
                }
            }
        } else {
            err("adaptable", "adaptable must be a list")
        }
        if Set(removed).count != removed.count { err("adaptable", "an ingredient is removed twice") }

        // mayContain: some kitchens' recipe has the class. crossContact:
        // shared equipment. Neither repeats a class the dish already has.
        let fixed = ings.filter { !removed.contains($0) }
        let soFixed = so.filter { !removed.contains($0) }
        // A drink takes no cuisine defaults.
        let defaultCuisines = isDrink ? [] : cuList
        var derived: [String: String] = [:]
        for c in mayOf(fixed) { derived[c] = "an ingredient's own mayContain" }
        for c in classesOf(soFixed).union(mayOf(soFixed)) { derived[c] = "given by a sometimes ingredient" }
        for cu in defaultCuisines { for c in v.cuisineMayContain[cu] ?? [] { derived[c] = "a cuisine default; the engine adds it" } }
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
        // The engine adds no classImplies closure, so the data must hold it:
        // a gap shows as implied-class. `gone` leaves items out of
        // ingredients and sometimes; every entry stays, as in the checker's
        // `without`. `cuisines` are those whose defaults apply.
        let entrySets = entries.map { Set($0) }
        func profile(without gone: [String] = [], cuisines: [String] = defaultCuisines) -> DietProfile {
            diet.profile(ingredients: ings.filter { !gone.contains($0) }, mayContain: validMay, crossContact: validCross,
                         sometimes: so.filter { !gone.contains($0) }, cuisines: cuisines, entries: entrySets,
                         approved: true, strict: false)
        }
        let full = profile()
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
        // Each entry alone must make the dish pass a preset that asks: the
        // engine shows one entry, so an entry that helps only beside another
        // never shows. Every item of an entry must be needed for that.
        let failing = v.restrictions.filter(\.adaptableAllowed).map(\.id).filter { !passes($0, full) }
        for rs in entries where !rs.contains(where: flagged.contains) {
            let helps = failing.filter { passes($0, profile(without: rs)) }
            if helps.isEmpty {
                err("adaptable-pass", "with only \(rs.joined(separator: ", ")) removed the dish still fails "
                    + "\(failing.joined(separator: " and ")); another ingredient or entry keeps the classes")
                continue
            }
            for r in rs where rs.count > 1 {
                let rest = rs.filter { $0 != r }
                if helps.allSatisfy({ passes($0, profile(without: rest)) }) {
                    err("adaptable-no-effect", "\(Self.q(r)) is not needed: without it the entry still passes "
                        + helps.joined(separator: ", "))
                }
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
            if let rule = diet.preset(c), !rule.passes(full) {
                // A class fails when the preset's own pass rule (`okMask`, the
                // one `CompiledRule.passes` uses) rejects its status as served.
                let ok = full.okMask(crossOK: rule.crossPasses)
                func fails(_ k: String) -> Bool { ok & (1 << UInt32(diet.classBit[k] ?? 0)) == 0 }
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
        let shown = termSpelling.display(UnicodeText.lowercase(name))
        if ScalarText(String(shown.dropFirst())) != ScalarText(String(name.dropFirst())) {
            err("name-spelling", "name is \(Self.q(name)) but a title would write the same words as \(Self.q(shown)); "
                + "use that spelling, or add the word to termSpellings in enums.json")
        }
        var stexts: [String] = []
        let srch = d["search"]
        if let sk = srch?.objectKeys, Self.scalarSet(sk) == Self.scalarSet(["term", "alt", "fallback"]) {
            let t = srch?["term"]?.string
            if t == nil || Self.isBlank(t!) || Self.wordCount(t!) > 4 {
                err("search", "search.term must be 1 to 4 words")
            } else {
                // ASCII only: TextMatch.normalize keeps runs of a-z, 0-9 and "'", and cuisine ids are checked ids.
                var generic: Set<String> = ["food", "restaurant", "restaurants"]
                for c in v.cuisines { generic.insert(TextMatch.normalize(c.label)); generic.insert(c.id) }
                if generic.contains(TextMatch.normalize(t!)) { err("search", "search.term must name the dish, not the cuisine") }
            }
            let alt = srch?["alt"]?.stringList
            if alt == nil || alt!.contains(where: { Self.isBlank($0) || Self.wordCount($0) > 4 }) {
                err("search", "search.alt must be a list of 1-to-4-word terms")
            }
            let fb = srch?["fallback"]?.string
            if fb == nil || Self.isBlank(fb!) || fb! != UnicodeText.lowercase(fb!) {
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
            if let means = otherDishNames[ScalarText(TextMatch.normalize(x))] {
                err("other-dish-name", "\(whereText) \(Self.q(x)) names another dish (\(means)); every name a diner "
                    + "may use must name this dish")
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
        // in absentChecked (unless the rule says noAbsentCheck) or
        // sometimes, or every class it contains or may contain is a contains
        // or mayContain status of the dish from any source. An adaptable
        // class does not count, and an id with no classes needs naming. A
        // sometimes id is never "listed". An item an atPlating ask removes is
        // added at plating, and rules ask what is cooked in, so it answers no
        // rule. A dish lists its own side records. A cuisineOnly id is
        // accounted for in a dish of none of its cuisines. An
        // accountingExceptions entry holds the dish past the classes it names;
        // one that accounts for nothing fails.
        let ingSet = Set(ings)
        let abSet = Set(ab).union(so)
        let listed = ingSet.subtracting(plated).union(did.flatMap { sideOf[$0] } ?? [])
        let covered = Set(diet.classIds.enumerated().filter { [.contains, .mayContain].contains(full.status($0.offset)) }.map(\.element))
        let exceptions = did.flatMap { accountingException[$0] } ?? [:]
        var usedExceptions: Set<String> = []
        func accounted(_ i: String, _ absentOK: Bool) -> Bool {
            if (absentOK && ab.contains(i)) || (so.contains(i) && !plated.contains(i)) { return true }
            if let only = cuisineOnly[i], only.isDisjoint(with: cuList) { return true }
            let k = carried(i)
            if k.isEmpty { return false }
            let missing = k.subtracting(covered)
            if !missing.isEmpty, let x = exceptions[i], missing.isSubset(of: x.classes) {
                usedExceptions.insert(i)
                return true
            }
            return missing.isEmpty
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
            let absentOK = r.noAbsentCheck != true
            for g in r.require where Set(g).isDisjoint(with: listed) {
                let oks = g.map { accounted($0, absentOK) }  // every id, so each exception in use is marked
                if !oks.contains(false) { continue }
                let fixes = zip(g, oks).filter { !$0.1 }
                    .map { "\($0.0): \(accountHint($0.0, absentOK: absentOK, covered: covered))" }.joined(separator: "; ")
                let held = g.filter(plated.contains).sorted()
                let why = held.isEmpty ? "" : "; \(held.joined(separator: ", ")) is added at plating, so it answers no rule"
                err("hidden:\(r.id)", "list one of \(g.joined(separator: ", ")); otherwise account for each (\(fixes))\(why) (\(r.why))")
            }
        }
        for i in exceptions.keys.sorted() where !usedExceptions.contains(i) {
            err("hidden-exception", "hidden-ingredients.json accountingExceptions holds \(i) for this dish, which no rule needs now; drop it")
        }
        // Cuisine ids: in these cuisines the kitchen's own product replaces
        // the generic record, which lacks classes that product carries.
        for x in lint.cuisineIds {
            let mine = !Set(x.cuisines).isDisjoint(with: cuList)
            if mine && (ings + so).contains(x.replaces) {
                err("cuisine-id", "\(x.replaces) in a \(x.cuisines.joined(separator: "/")) dish: use \(x.id) (\(x.why))")
            } else if x.cuisineOnly == true && !mine && (ings + so + ab).contains(x.id) {
                err("cuisine-id", "\(x.id) is a \(x.cuisines.joined(separator: "/")) kitchen's product (cuisineOnly): a dish of "
                    + "another cuisine names \(x.replaces) or nothing")
            }
        }

        // Equipment rules: a dish states the shared equipment it is cooked
        // on in `equipment`, or inherits it from an ingredient's equipment
        // fact. It carries every class the rule shares (in its recipe or in
        // crossContact), and states anything else the equipment cooks in
        // crossContact, or names the rule in crossContactChecked, with the
        // classes it cleared, once a reviewer found nothing to add. The
        // cleared classes must equal the rule's current shares, so widening
        // a rule reopens every check mark. Name keywords cross-check: a rule
        // they hit must be among the dish's equipment.
        var eq: [String]
        if let xs = (d["equipment"] ?? .array([])).stringList, Set(xs).count == xs.count {
            eq = xs
        } else {
            err("equipment", "equipment must be a list of equipment rule ids without repeats")
            eq = []
        }
        let ruleIds = Set(lint.equipmentRules.map(\.id))
        let inherited = inheritedEquipment(ings + so)
        for x in eq {
            if !ruleIds.contains(x) {
                err("equipment", "unknown equipment rule \(Self.q(x))")
            } else if let i = inherited[x] {
                err("equipment", "\(Self.q(x)) comes from the ingredient \(i); remove it here")
            }
        }
        let used = Set(eq).union(inherited.keys)
        var cx: [(String, [String])] = []
        if case let .object(pairs) = d["crossContactChecked"] ?? .object([]),
           pairs.allSatisfy({ $0.1.stringList != nil }) {
            cx = pairs.map { ($0.0, $0.1.stringList!) }
        } else {
            err("cross-contact-checked", "crossContactChecked must map each equipment rule id to the classes it cleared")
        }
        for (x, _) in cx where !ruleIds.contains(x) {
            err("cross-contact-checked", "unknown equipment rule \(Self.q(x))")
        }
        for q in lint.equipmentRules {
            let hit = used.contains(q.id)
            if equipmentMatches(q, names) && !hit {
                err("equipment:\(q.id)", "the name says \(q.id); add \(Self.q(q.id)) to equipment (\(q.why))")
            }
            let shares = ruleShares(q, cuList)
            let lack = hit ? shares.filter { full.status(diet.classBit[$0]!) == .absent } : []
            if !lack.isEmpty {
                err("equipment:\(q.id)", "the \(q.id) also cooks \(lack.joined(separator: ", ")); add to crossContact (\(q.why))")
            }
            let checked = cx.first { $0.0 == q.id }?.1
            if hit && validCross.isEmpty && checked == nil {
                err("equipment:\(q.id)", "set crossContact for what else the \(q.id) cooks, or put \(Self.q(q.id)) in "
                    + "crossContactChecked when the dish already carries it all (\(q.why))")
            } else if let checked {
                let both = Set(shares).intersection(validCross).sorted()
                if !hit {
                    err("cross-contact-checked", "\(Self.q(q.id)) is not in this dish's equipment; remove it")
                } else if !both.isEmpty {
                    err("cross-contact-checked", "\(Self.q(q.id)) is checked, yet crossContact holds "
                        + "\(both.joined(separator: ", ")), which the \(q.id) shares; remove the check mark")
                } else if checked != shares {
                    err("cross-contact-checked", "the \(q.id) check mark clears \(Self.jsonList(checked)), but the rule "
                        + "shares \(Self.jsonList(shares)) for this dish's cuisines; check the dish against the rule again and "
                        + "write \(Self.jsonList(shares))")
                }
            }
        }

        // Composites: a name that says a base ingredient (sauce, stock,
        // dough, fat) lists it, unless the dish already carries every class
        // the composite brings, its own mayContain included.
        let haveSt = Set(diet.classIds.indices.filter { [.contains, .mayContain].contains(full.status($0)) }.map { diet.classIds[$0] })
        for i in baseIds where !ingSet.contains(i) && !abSet.contains(i) {
            let x = ingredientById[i]!
            guard names.contains(where: { n in Self.compositeWords(x).contains { says(n, $0) } }) else { continue }
            let k = Set(x.classes + x.mayContain).subtracting([LintWords.animalProduct])
            if k.isEmpty || !k.isSubset(of: haveSt) {
                err("composite", "the name says \(Self.q(x.name)); list \(i), whose usual recipe the parts do not carry")
            }
        }
        for m in twinErrors(did ?? "", ings: ings, so: so, eq: (d["equipment"]?.array ?? []).compactMap(\.string),
                            profile: { profile(without: $0, cuisines: []) }) {
            err("twin", m)
        }

        // Proteins agree with ingredients.
        let pr = d["proteins"]?.stringList ?? []
        if pr.contains(LintWords.noProtein) && pr.count > 1 { err("proteins", "'none' cannot sit with other proteins") }
        for p in pr {
            if let c = LintWords.proteinClass[p], !have.contains(c) {
                err("proteins", "protein \(Self.q(p)) but no ingredient gives \(c)")
            }
        }

        // Counter choice: where the counter asks which protein, a record
        // that passes a filter some offered protein would fail says its own
        // protein in the name, so the diner orders the plate the filter
        // judged; a record with no meat or fish also says it in the search
        // term, so the place search finds a kitchen that makes that version.
        let term = srch?["term"]?.string ?? ""
        let pname = TextMatch.Prepared(name)
        for r in lint.counterChoice.rules {
            let open = r.offers.filter { p in
                guard let c = LintWords.proteinClass[p], let b = diet.classBit[c] else { return false }
                return ![.contains, .mayContain].contains(full.status(b))
            }
            if open.isEmpty { continue }
            if let xs = r.match.cuisines, Set(xs).isDisjoint(with: cuList) { continue }
            let ex = (r.match.exceptions ?? []).map(pattern)
            if !r.match.nameKeywords.contains(where: { TextMatch.hits(pname, pattern($0), exceptions: ex) }) { continue }
            let words = baseWords(pr)
            var said = [("name", name)]
            if Set(pr).isDisjoint(with: LintWords.flesh) { said.append(("search.term", term)) }
            for (whereText, x) in said {
                let px = TextMatch.Prepared(x)
                if !words.contains(where: { says(px, $0) }) {
                    err("counter-choice:\(r.id)", "\(whereText) must say this record's protein ("
                        + (words.isEmpty ? "none" : words.joined(separator: ", ")) + "); the counter also offers "
                        + "\(open.joined(separator: ", ")) (\(r.why))")
                }
            }
        }

        // Sanity.
        if let temp = at?["temp"]?.int {
            if let f = format, LintWords.soupFormats.contains(f) && temp < 3
                && !names.contains(where: { n in LintWords.coldWords.contains { says(n, $0) } }) {
                err("soup-temp", "soups need temp 3 or more; a cold soup must say cold or chilled in its name or aliases")
            }
            let frozen = (!LintWords.frozenIngredients.isDisjoint(with: ingSet)
                || names.contains(where: { n in LintWords.frozenWords.contains { says(n, $0) } }))
                && !names.contains(where: { n in LintWords.hotWithIceCream.contains { says(n, $0) } })
            if let c = course, LintWords.frozenCourses.contains(c) && frozen && temp != 0 {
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

    /// Twins: an ingredient record that is a dish served on another plate
    /// carries what that dish derives, so the side and the dish cannot
    /// drift apart. Its classes hold the dish's contains classes, its
    /// classes and mayContain together are exactly the dish's contains,
    /// mayContain and adaptable classes, and its equipment holds the
    /// dish's. `without` names the dish's own sides. The dish's cuisine
    /// defaults stay out. An ingredient whose id is the dish's id (dashes
    /// as underscores) states its dish, or null when it names something
    /// else. `profile` gives the dish's statuses with items left out and
    /// no cuisine defaults.
    func twinErrors(_ did: String, ings: [String], so: [String], eq: [String],
                    profile: ([String]) -> DietProfile) -> [String] {
        var out: [String] = []
        let same = UnicodeText.filling(did, "-", with: "_")
        if let x = ingredientById[same], !x.statesDish {
            out.append("ingredient \(same) has this dish's id; set its dish to {\"id\": \"\(did)\"}, or to null when it "
                + "names something else")
        }
        for i in sideOf[did] ?? [] {
            let x = ingredientById[i]!
            let without = x.dish?.without ?? []
            let stray = Set(without).subtracting(ings).subtracting(so).sorted()
            if !stray.isEmpty {
                out.append("ingredient \(i): without names \(stray.joined(separator: ", ")), which this dish does not list")
            }
            let st = profile(without)
            let contains = diet.classIds.filter { st.status(diet.classBit[$0]!) == .contains }
            let held = diet.classIds.filter { [.contains, .mayContain, .adaptable].contains(st.status(diet.classBit[$0]!)) }
            let k = Set(x.classes)
            if !Set(contains).isSubset(of: k) || k.union(x.mayContain) != Set(held) {
                out.append("ingredient \(i) must carry what this dish derives: classes with "
                    + (contains.isEmpty ? "nothing" : contains.joined(separator: ", ")) + ", and classes with mayContain exactly "
                    + (held.isEmpty ? "nothing" : held.joined(separator: ", ")))
            }
            let sideItems = (ings + so).filter { !without.contains($0) }
            let lack = Set(eq).union(inheritedEquipment(sideItems).keys).subtracting(x.equipment).sorted()
            if !lack.isEmpty {
                out.append("ingredient \(i): equipment lacks \(lack.joined(separator: ", ")), which this dish uses")
            }
        }
        return out
    }
}
