import Foundation

// The vocabulary files under `Catalogue/` are the source of truth. These
// types mirror them field for field; nothing here adds diet knowledge.

public struct CuisineInfo: Codable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let tier: String
    public let family: String
}

public struct CuisineFamily: Codable, Sendable, Hashable {
    public let id: String
    public let label: String
}

public struct AttributeInfo: Codable, Sendable, Hashable {
    public let id: String
    public let min: Int
    public let max: Int
    public let scale: String?
}

public struct AllergenClassInfo: Codable, Sendable, Hashable {
    public let id: String
    public let label: String
    /// The lower-case form used inside a sentence ("tree nuts", "eggs").
    public let sentenceLabel: String
    public let covers: String?
}

public struct RestrictionNotice: Codable, Sendable, Hashable {
    public let className: String
    public let text: String

    enum CodingKeys: String, CodingKey {
        case className = "class"
        case text
    }
}

public struct Restriction: Codable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let excludes: [String]
    public let adaptableAllowed: Bool
    public let allergy: Bool
    public let searchQualifier: String?
    public let disclosure: String
    public let note: String?
    public let notices: [RestrictionNotice]
    public let excludesTogether: [[String]]

    enum CodingKeys: String, CodingKey {
        case id, label, excludes, adaptableAllowed, allergy, searchQualifier, disclosure, note, notices, excludesTogether
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        excludes = try c.decode([String].self, forKey: .excludes)
        adaptableAllowed = try c.decode(Bool.self, forKey: .adaptableAllowed)
        allergy = try c.decode(Bool.self, forKey: .allergy)
        searchQualifier = try c.decodeIfPresent(String.self, forKey: .searchQualifier)
        disclosure = try c.decode(String.self, forKey: .disclosure)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        notices = try c.decodeIfPresent([RestrictionNotice].self, forKey: .notices) ?? []
        excludesTogether = try c.decodeIfPresent([[String]].self, forKey: .excludesTogether) ?? []
    }
}

public struct Ingredient: Codable, Sendable, Hashable {
    /// The dish an ingredient record stands for when it is served on
    /// another plate (a side). `without` names that dish's own sides.
    public struct Twin: Codable, Sendable, Hashable {
        public let id: String
        public let without: [String]?
    }

    public let id: String
    public let name: String
    public let classes: [String]
    public let base: Bool
    public let notes: String?
    /// Classes the ingredient sometimes carries; folded into the dish's
    /// `mayContain`.
    public let mayContain: [String]
    /// Equipment rule ids a dish inherits by listing the ingredient. Lint only.
    public let equipment: [String]
    /// Whether the record states `dish` at all; `dish: null` says the id
    /// names something other than the dish of that id. Lint only.
    public let statesDish: Bool
    public let dish: Twin?
    /// Alcohol sold and drunk as a drink; sets a drink's `alcoholic`.
    public let beverageAlcohol: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, classes, base, notes, mayContain, equipment, dish, beverageAlcohol
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        classes = try c.decode([String].self, forKey: .classes)
        base = try c.decodeIfPresent(Bool.self, forKey: .base) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        mayContain = try c.decodeIfPresent([String].self, forKey: .mayContain) ?? []
        equipment = try c.decodeIfPresent([String].self, forKey: .equipment) ?? []
        statesDish = c.contains(.dish)
        dish = try c.decodeIfPresent(Twin.self, forKey: .dish)
        beverageAlcohol = try c.decodeIfPresent(Bool.self, forKey: .beverageAlcohol) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(classes, forKey: .classes)
        try c.encode(base, forKey: .base)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encode(mayContain, forKey: .mayContain)
        try c.encode(equipment, forKey: .equipment)
        if statesDish { try c.encode(dish, forKey: .dish) }
        try c.encode(beverageAlcohol, forKey: .beverageAlcohol)
    }
}

public struct Synonym: Codable, Sendable, Hashable {
    public let term: String
    public let ingredients: [String]
    public let classes: [String]
    public let preset: String?
}

/// The wrapper words a custom entry may carry around a term ("allergic to
/// peanuts", "dairy-free"): `synonyms.json` → `wrappers`. The engine peels
/// them (spec section 1, "Custom free-text entries", step 2).
public struct EntryWrappers: Codable, Sendable, Hashable {
    public let prefixes: [String]
    /// A suffix that starts with "-" joins the text with no space.
    public let suffixes: [String]
}

public struct Sentinel: Codable, Sendable, Hashable {
    public let word: String
    public let require: [[String]]
    public let exceptions: [String]

    enum CodingKeys: String, CodingKey { case word, require, exceptions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = try c.decode(String.self, forKey: .word)
        require = try c.decode([[String]].self, forKey: .require)
        exceptions = try c.decodeIfPresent([String].self, forKey: .exceptions) ?? []
    }
}

public struct HiddenRule: Codable, Sendable, Hashable {
    public struct Match: Codable, Sendable, Hashable {
        public let cuisines: [String]?
        public let formats: [String]?
        public let courses: [String]?
        public let nameKeywords: [String]?
        public let ingredientsAny: [String]?
        /// Phrases that hold a keyword; a hit wholly inside one does not count.
        public let exceptions: [String]?
    }

    public let id: String
    public let why: String
    public let match: Match
    public let require: [[String]]
    /// The rule's ingredients may not be answered by `absentChecked`.
    public let noAbsentCheck: Bool?
}

/// Shared equipment (a fryer) that cooks other foods. A dish cooked on it
/// (its `equipment`, an ingredient's, or a name keyword) carries the
/// shared classes in `crossContact`, or a `crossContactChecked` mark when
/// it already carries them all. Lint only.
public struct EquipmentRule: Codable, Sendable, Hashable {
    public let id: String
    public let why: String
    public let shares: [String]
    /// Cuisine id → classes the equipment also shares in that cuisine.
    public let sharesByCuisine: [String: [String]]?
    public let nameKeywords: [String]?
    /// Phrases that hold a keyword; a hit wholly inside one does not count.
    public let exceptions: [String]?
}

/// A cuisine whose kitchens use their own form of an ingredient: a dish of
/// those cuisines lists `id`, not `replaces`. Lint only.
public struct CuisineId: Codable, Sendable, Hashable {
    public let id: String
    public let replaces: String
    public let cuisines: [String]
    /// Only kitchens of `cuisines` buy this product: a dish of another
    /// cuisine never names it, and hidden rules do not ask about it there.
    public let cuisineOnly: Bool?
    public let why: String
}

/// Dishes held past named classes of one record in hidden-rule accounting
/// (a twin stock, a coarse record), each with an owner and the condition
/// that removes it. Lint only.
public struct AccountingException: Codable, Sendable, Hashable {
    public let record: String
    public let classes: [String]
    public let dishes: [String]
    public let owner: String
    public let condition: String
    public let why: String
}

/// Counters that sell one dish with a choice of protein: the dish name
/// must say which protein the record holds. Lint only.
public struct CounterChoice: Codable, Sendable, Hashable {
    public struct Rule: Codable, Sendable, Hashable {
        public struct Match: Codable, Sendable, Hashable {
            public let cuisines: [String]?
            public let nameKeywords: [String]
            public let exceptions: [String]?
        }
        public let id: String
        public let why: String
        public let offers: [String]
        public let match: Match
    }
    /// Protein id (or `none`) → words that name it.
    public let baseWords: [String: [String]]
    public let rules: [Rule]
}

/// One word or phrase as the app writes it (`enums.json` → `termSpellings`).
public struct SpelledPhrase: Codable, Sendable, Hashable {
    public let text: String
}

/// A name that means another dish; no name, alias, blurb or search text
/// may be one. Lint only.
public struct OtherDishName: Codable, Sendable, Hashable {
    public let name: String
    public let means: String
}

/// A kind of "Ask without" (`enums.json` → `asks`). Lint only.
public struct AskKind: Codable, Sendable, Hashable {
    public let id: String
    public let means: String
    /// Whether the ask may remove a base (cooked-in) ingredient.
    public let allowsBase: Bool
    /// Sources the entry must give.
    public let minSources: Int
    /// Whether one entry may remove more than one item.
    public let manyItems: Bool
    /// The cook adds the item at plating, so removing it answers no
    /// hidden-ingredient rule (rules ask what is cooked in).
    public let atPlating: Bool
}

public enum QuestionKind: String, Codable, Sendable, Hashable {
    case pair, ternary, multi
}

public enum QuestionStage: String, Codable, Sendable, Hashable {
    case broad, mid, specific
}

public enum OptionRole: String, Codable, Sendable, Hashable {
    case a, b, either, yes, no
    case notSure = "not_sure"
    case choice, surprise
}

public struct QuestionOption: Codable, Sendable, Hashable {
    public let id: String
    public let role: OptionRole
    public let label: String
    public let match: MatchExpr?
    public let reasonPhrase: String?
    public let imageKey: String?
    /// Held-back courses (`questions.json` → `heldBack`) this answer lets
    /// the pick show.
    public let admits: [String]?
}

public struct Question: Codable, Sendable, Hashable {
    public let id: String
    public let kind: QuestionKind
    public let axis: String
    public let stage: QuestionStage
    public let prompt: String
    public let imageKey: String
    public let reliability: Double
    public let dynamicOptions: Bool
    public let options: [QuestionOption]

    enum CodingKeys: String, CodingKey {
        case id, kind, axis, stage, prompt, imageKey, reliability, dynamicOptions, options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(QuestionKind.self, forKey: .kind)
        axis = try c.decode(String.self, forKey: .axis)
        stage = try c.decode(QuestionStage.self, forKey: .stage)
        prompt = try c.decode(String.self, forKey: .prompt)
        imageKey = try c.decode(String.self, forKey: .imageKey)
        reliability = try c.decodeIfPresent(Double.self, forKey: .reliability) ?? 0.12
        dynamicOptions = try c.decodeIfPresent(Bool.self, forKey: .dynamicOptions) ?? false
        options = try c.decode([QuestionOption].self, forKey: .options)
    }
}

/// Everything in `enums.json`, `ingredients.json`, `synonyms.json` and
/// `questions.json`. The engine needs nothing else besides the dishes.
public struct Vocabulary: Codable, Sendable, Hashable {
    public var cuisines: [CuisineInfo]
    public var cuisineFamilies: [CuisineFamily]
    public var cuisineMayContain: [String: [String]]
    public var courses: [String]
    public var formats: [String]
    public var slots: [String]
    public var textures: [String]
    public var proteins: [String]
    public var seasons: [String]
    public var attributes: [AttributeInfo]
    public var allergenClasses: [AllergenClassInfo]
    public var restrictions: [Restriction]
    public var ingredients: [Ingredient]
    public var synonyms: [Synonym]
    /// `synonyms.json` → `wrappers`.
    public var wrappers: EntryWrappers
    /// `synonyms.json` → `separators`: where a custom entry is cut into a
    /// list (step 3). Each is one ASCII punctuation scalar or a lower-case
    /// word with one space on each side.
    public var separators: [String]
    public var questions: [Question]
    /// Courses the pick leaves out until an answer admits them.
    public var heldBack: [String]
    /// Shown when a dish passes a restriction despite `crossContact`;
    /// `{class}` stands for the list of the classes' `sentenceLabel`s.
    public var crossContactNotice: String
    /// Shown once whenever a custom class, ingredient or unmatched entry is
    /// active.
    public var customDisclosure: String
    /// Direct edges: a class maps to the classes it implies (`pork` → `meat`).
    public var classImplies: [String: [String]]
    /// How a title writes a search term's proper nouns, past the cuisine
    /// labels (`TermSpelling`).
    public var termSpellings: [SpelledPhrase]
}

/// Lint-only vocabulary: the engine never reads `sentinels.json`,
/// `hidden-ingredients.json` or the asks in `enums.json`.
public struct LintVocabulary: Sendable {
    public var vocabulary: Vocabulary
    public var sentinels: [Sentinel]
    public var otherDishNames: [OtherDishName]
    public var hiddenRules: [HiddenRule]
    public var equipmentRules: [EquipmentRule]
    public var cuisineIds: [CuisineId]
    public var counterChoice: CounterChoice
    public var accountingExceptions: [AccountingException]
    public var asks: [AskKind]
}

extension Vocabulary {
    /// Cuisine id to cuisine family id.
    public var cuisineFamilyMap: [String: String] {
        var out: [String: String] = [:]
        for c in cuisines { out[c.id] = c.family }
        return out
    }

    struct EnumsFile: Decodable, Equatable {
        let cuisines: [CuisineInfo]
        let cuisineFamilies: [CuisineFamily]
        let cuisineMayContain: [String: [String]]
        let courses: [String]
        let formats: [String]
        let slots: [String]
        let textures: [String]
        let proteins: [String]
        let seasons: [String]
        let attributes: [AttributeInfo]
        let allergenClasses: [AllergenClassInfo]
        let restrictions: [Restriction]
        let crossContactNotice: String
        let customDisclosure: String
        let classImplies: [String: [String]]
        let termSpellings: [SpelledPhrase]
    }

    struct IngredientsFile: Decodable, Equatable { let ingredients: [Ingredient] }
    struct SynonymsFile: Decodable, Equatable {
        let wrappers: EntryWrappers
        let separators: [String]
        let synonyms: [Synonym]
    }
    struct QuestionsFile: Decodable, Equatable {
        let heldBack: [String]
        let questions: [Question]
    }
    fileprivate struct SentinelsFile: Decodable {
        let sentinels: [Sentinel]
        let otherDishNames: [OtherDishName]
    }
    fileprivate struct HiddenFile: Decodable {
        let rules: [HiddenRule]
        let equipmentRules: [EquipmentRule]
        let cuisineIds: [CuisineId]
        let counterChoice: CounterChoice
        let accountingExceptions: [AccountingException]
    }
    struct AsksFile: Decodable, Equatable { let asks: [AskKind] }

    /// `JSONValue.parse` reads the file first, as it does a dish file, so a
    /// repeated key is a load error: `JSONDecoder` alone keeps one of the two.
    static func read<T: Decodable>(_ type: T.Type, _ dir: URL, _ name: String) throws -> T {
        let url = dir.appendingPathComponent(name)
        do {
            let data = try Data(contentsOf: url)
            _ = try JSONValue.parse(data)
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CatalogueError.unreadable(path: url.path, reason: "\(error)")
        }
    }

    /// Every id one vocabulary record names that no record defines: a class
    /// in a restriction, notice, ingredient, cuisine default, implication or
    /// synonym; an ingredient or preset in a synonym; and a synonym that
    /// yields nothing. `DietModel.mask` reads an unknown class as no class,
    /// so one typo would make a rule or a typed entry filter nothing; any
    /// error here is a load error (spec section 1).
    func referenceErrors() -> [String] {
        let classIds = Set(allergenClasses.map(\.id))
        let ingredientIds = Set(ingredients.map(\.id))
        let presetIds = Set(restrictions.map(\.id))
        let cuisineIds = Set(cuisines.map(\.id))
        var out: [String] = []
        func classes(_ xs: [String], _ place: @autoclosure () -> String) {
            for c in xs where !classIds.contains(c) { out.append("\(place()): unknown class \"\(c)\"") }
        }
        for r in restrictions {
            classes(r.excludes, "restriction \(r.id) excludes")
            classes(r.excludesTogether.flatMap { $0 }, "restriction \(r.id) excludesTogether")
            classes(r.notices.map(\.className), "restriction \(r.id) notices")
        }
        for i in ingredients {
            classes(i.classes, "ingredient \(i.id) classes")
            classes(i.mayContain, "ingredient \(i.id) mayContain")
        }
        for (k, xs) in cuisineMayContain.sorted(by: { $0.key < $1.key }) {
            if !cuisineIds.contains(k) { out.append("cuisineMayContain: unknown cuisine \"\(k)\"") }
            classes(xs, "cuisineMayContain \(k)")
        }
        for (k, xs) in classImplies.sorted(by: { $0.key < $1.key }) {
            classes([k] + xs, "classImplies \(k)")
        }
        for s in synonyms {
            let place = "synonym \"\(s.term)\""
            classes(s.classes, place)
            for i in s.ingredients where !ingredientIds.contains(i) { out.append("\(place): unknown ingredient \"\(i)\"") }
            if let p = s.preset, !presetIds.contains(p) { out.append("\(place): unknown preset \"\(p)\"") }
            if s.classes.isEmpty && s.ingredients.isEmpty && s.preset == nil {
                out.append("\(place): names no class, ingredient or preset")
            }
        }
        return out
    }

    /// Throws when `referenceErrors()` finds any.
    func checkReferences() throws {
        let errors = referenceErrors()
        if !errors.isEmpty { throw CatalogueError.badReferences(errors: errors) }
    }

    /// Reads the four engine vocabulary files from a `Catalogue` folder.
    public static func load(directory dir: URL) throws -> Vocabulary {
        let e = try read(EnumsFile.self, dir, "enums.json")
        let q = try read(QuestionsFile.self, dir, "questions.json")
        let syn = try read(SynonymsFile.self, dir, "synonyms.json")
        let v = Vocabulary(
            cuisines: e.cuisines, cuisineFamilies: e.cuisineFamilies, cuisineMayContain: e.cuisineMayContain,
            courses: e.courses, formats: e.formats, slots: e.slots, textures: e.textures, proteins: e.proteins,
            seasons: e.seasons, attributes: e.attributes, allergenClasses: e.allergenClasses,
            restrictions: e.restrictions,
            ingredients: try read(IngredientsFile.self, dir, "ingredients.json").ingredients,
            synonyms: syn.synonyms,
            wrappers: syn.wrappers,
            separators: syn.separators,
            questions: q.questions,
            heldBack: q.heldBack,
            crossContactNotice: e.crossContactNotice,
            customDisclosure: e.customDisclosure,
            classImplies: e.classImplies,
            termSpellings: e.termSpellings
        )
        try v.checkReferences()
        return v
    }
}

extension LintVocabulary {
    public static func load(directory dir: URL) throws -> LintVocabulary {
        let hidden = try Vocabulary.read(Vocabulary.HiddenFile.self, dir, "hidden-ingredients.json")
        let sentinels = try Vocabulary.read(Vocabulary.SentinelsFile.self, dir, "sentinels.json")
        return LintVocabulary(
            vocabulary: try Vocabulary.load(directory: dir),
            sentinels: sentinels.sentinels,
            otherDishNames: sentinels.otherDishNames,
            hiddenRules: hidden.rules,
            equipmentRules: hidden.equipmentRules,
            cuisineIds: hidden.cuisineIds,
            counterChoice: hidden.counterChoice,
            accountingExceptions: hidden.accountingExceptions,
            asks: try Vocabulary.read(Vocabulary.AsksFile.self, dir, "enums.json").asks
        )
    }
}

public enum CatalogueError: Error, CustomStringConvertible, Sendable {
    case unreadable(path: String, reason: String)
    case lintFailed(errors: [String])
    case missingResource
    case badReferences(errors: [String])

    public var description: String {
        switch self {
        case let .badReferences(errors): return "vocabulary names unknown ids:\n" + errors.joined(separator: "\n")
        case let .unreadable(path, reason): return "cannot read \(path): \(reason)"
        case let .lintFailed(errors): return "catalogue lint failed:\n" + errors.joined(separator: "\n")
        case .missingResource: return "catalogue.json is missing from the DishCatalogue resources"
        }
    }
}
