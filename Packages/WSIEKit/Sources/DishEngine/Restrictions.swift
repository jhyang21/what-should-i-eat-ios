import DishCatalogue
import Foundation

/// What the user set on the restrictions screen.
public struct RestrictionSettings: Sendable, Hashable, Codable {
    /// Preset ids from `enums.json` → `restrictions`.
    public var presets: [String]
    /// Free-text entries, as typed.
    public var custom: [String]
    /// Lets `adaptable` dishes pass presets with `adaptableAllowed`
    /// (vegetarian, vegan). Never helps an allergy.
    public var adaptableOptIn: Bool

    public init(presets: [String] = [], custom: [String] = [], adaptableOptIn: Bool = false) {
        self.presets = presets
        self.custom = custom
        self.adaptableOptIn = adaptableOptIn
    }

    public var isEmpty: Bool {
        presets.isEmpty && custom.allSatisfy { TextMatch.normalizeEntry($0).isEmpty }
    }
}

/// How one custom entry was read (spec section 1, "Custom free-text entries").
public enum CustomResolution: Sendable, Hashable {
    /// Matched a synonym. Any of the three parts may be empty.
    case mapped(term: String, ingredients: [String], classes: [String], preset: String?)
    /// Matched nothing: a substring exclusion with a standing notice.
    case unmapped(needle: String, notice: String)
}

/// The hard filter: restrictions compiled once per session. Every rule
/// comes from the vocabulary; nothing here names a class or a preset.
public struct HardFilter: Sendable {
    let rules: [CompiledRule]
    let optIn: Bool
    let excludedIngredients: Set<String>
    let needles: [String]
    /// An unknown preset id: fail closed and exclude every dish.
    let failAll: Bool
    /// Classes whose adaptable ingredients the user must ask to leave out.
    let adaptMask: UInt32
    public let disclosures: [String]
    public let qualifiers: [String]
    let noticeRules: [(mask: UInt32, text: String)]
    /// Classes an active rule lets through on `crossContact`, each with its
    /// filled-in notice, in `allergenClasses` order.
    let crossNotices: [(bit: UInt32, text: String)]
    public let unmappedNotices: [String]
    public let resolutions: [CustomResolution]

    public var isActive: Bool { !rules.isEmpty || !excludedIngredients.isEmpty || !needles.isEmpty || failAll }

    /// Looks up one typed entry in `synonyms.json`.
    public static func resolve(_ typed: String, synonyms: [String: Synonym]) -> CustomResolution? {
        let n = TextMatch.normalizeEntry(typed)
        if n.isEmpty { return nil }
        func mapped(_ s: Synonym) -> CustomResolution {
            .mapped(term: s.term, ingredients: s.ingredients, classes: s.classes, preset: s.preset)
        }
        if let s = synonyms[n] { return mapped(s) }
        var stripped = n
        if stripped.hasPrefix("no ") { stripped.removeFirst(3) }
        for suffix in [" allergy", " intolerance", "-free", " free"] where stripped.hasSuffix(suffix) {
            stripped.removeLast(suffix.count)
            break
        }
        stripped = stripped.trimmingCharacters(in: .whitespaces)
        if !stripped.isEmpty, let s = synonyms[stripped] { return mapped(s) }
        let shown = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unmapped(needle: stripped.isEmpty ? n : stripped, notice: "We can't check '\(shown)'. Confirm with the restaurant.")
    }

    init(_ settings: RestrictionSettings, core: CatalogueIndex) {
        let diet = core.diet
        var presetIds: Set<String> = []
        var unknownPreset = false
        for id in settings.presets {
            if diet.presetById[id] != nil { presetIds.insert(id) } else { unknownPreset = true }
        }
        var customRules: [CompiledRule] = []
        var ingredients: Set<String> = []
        var needles: [String] = []
        var unmapped: [String] = []
        var resolutions: [CustomResolution] = []
        var customActive = false
        for typed in settings.custom {
            guard let r = HardFilter.resolve(typed, synonyms: core.synonyms) else { continue }
            resolutions.append(r)
            switch r {
            case let .mapped(term, ings, classes, preset):
                if let p = preset {
                    if diet.presetById[p] != nil { presetIds.insert(p) } else { unknownPreset = true }
                }
                if !ings.isEmpty {
                    ingredients.formUnion(ings)
                    customActive = true
                }
                if !classes.isEmpty {
                    customRules.append(diet.allergyRule(id: "custom:" + term, classes: classes))
                    customActive = true
                }
            case let .unmapped(needle, notice):
                needles.append(needle)
                if !unmapped.contains(notice) { unmapped.append(notice) }
                customActive = true
            }
        }
        let customDisclosure = core.vocabulary.customDisclosure
        // Presets in `enums.json` order, so disclosures come out in preset order.
        var rules: [CompiledRule] = []
        var disclosures: [String] = []
        var qualifiers: [String] = []
        var notices: [(UInt32, String)] = []
        var adaptMask: UInt32 = 0
        for (i, r) in diet.presets.enumerated() where presetIds.contains(r.id) {
            rules.append(r)
            let info = core.vocabulary.restrictions[i]
            if !disclosures.contains(info.disclosure) { disclosures.append(info.disclosure) }
            if let q = info.searchQualifier, !q.isEmpty, !qualifiers.contains(q) { qualifiers.append(q) }
            for n in info.notices { notices.append((diet.mask([n.className]), n.text)) }
            // classMask covers pairs too, so a pair that passes only through
            // adaptable classes still gets its "ask to leave out" note.
            if r.adaptablePasses && settings.adaptableOptIn { adaptMask |= r.classMask }
        }
        var crossMask: UInt32 = 0
        for r in rules where r.crossPasses { crossMask |= r.classMask }
        var cross: [(UInt32, String)] = []
        let template = core.vocabulary.crossContactNotice
        for c in core.vocabulary.allergenClasses {
            let bit = diet.mask([c.id])
            if bit & crossMask != 0 {
                cross.append((bit, template.replacingOccurrences(of: "{class}", with: c.sentenceLabel)))
            }
        }
        rules += customRules
        if customActive && !disclosures.contains(customDisclosure) { disclosures.append(customDisclosure) }
        self.rules = rules
        optIn = settings.adaptableOptIn
        excludedIngredients = ingredients
        self.needles = needles
        failAll = unknownPreset
        self.adaptMask = adaptMask
        self.disclosures = disclosures
        self.qualifiers = qualifiers
        noticeRules = notices
        crossNotices = cross
        unmappedNotices = unmapped
        self.resolutions = resolutions
    }

    /// Whether dish `i` passes every active restriction.
    func allows(_ i: Int, _ core: CatalogueIndex) -> Bool {
        if failAll { return false }
        let p = core.profiles[i]
        for r in rules where !r.passes(p, optIn: optIn) { return false }
        if !excludedIngredients.isEmpty {
            let d = core.dishes[i]
            for ing in d.ingredients + (d.sometimes ?? []) where excludedIngredients.contains(ing) { return false }
        }
        if !needles.isEmpty {
            let text = core.searchText[i]
            for n in needles where text.contains(where: { $0.contains(n) }) { return false }
        }
        return true
    }

    /// Notes for the ingredients the user must ask the kitchen to leave out,
    /// for a dish that passes only because of `adaptable`.
    func adaptations(_ i: Int, _ core: CatalogueIndex) -> [String] {
        guard adaptMask != 0 else { return [] }
        let d = core.dishes[i]
        let p = core.profiles[i]
        // Only classes that are adaptable (not contained) can need a removal.
        let need = adaptMask & p.adapt & ~p.contains & ~p.may
        guard need != 0 else { return [] }
        var out: [String] = []
        // A held ingredient takes its own mayContain with it, so that counts too.
        for a in d.adaptable
        where ((core.diet.ingredientMask[a.remove] ?? 0) | (core.diet.ingredientMay[a.remove] ?? 0)) & need != 0 {
            if !out.contains(a.note) { out.append(a.note) }
        }
        return out
    }

    /// Preset notices for dish `i` ("Often made with animal rennet."), then
    /// one notice per class the dish passes on `crossContact`, including a
    /// class it passes only once an adaptable ingredient is left out.
    func notices(_ i: Int, _ core: CatalogueIndex) -> [String] {
        let p = core.profiles[i]
        let present = p.contains | p.may | p.adapt
        var out: [String] = []
        for (mask, text) in noticeRules where mask & present != 0 && !out.contains(text) {
            out.append(text)
        }
        for (bit, text) in crossNotices where bit & p.cross != 0 && !out.contains(text) {
            out.append(text)
        }
        return out
    }
}
