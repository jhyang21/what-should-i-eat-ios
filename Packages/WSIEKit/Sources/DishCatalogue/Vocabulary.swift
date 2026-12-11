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
    public let id: String
    public let name: String
    public let classes: [String]
    public let base: Bool
    public let notes: String?
    /// Classes the ingredient sometimes carries; folded into the dish's
    /// `mayContain`.
    public let mayContain: [String]

    enum CodingKeys: String, CodingKey { case id, name, classes, base, notes, mayContain }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        classes = try c.decode([String].self, forKey: .classes)
        base = try c.decodeIfPresent(Bool.self, forKey: .base) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        mayContain = try c.decodeIfPresent([String].self, forKey: .mayContain) ?? []
    }
}

public struct Synonym: Codable, Sendable, Hashable {
    public let term: String
    public let ingredients: [String]
    public let classes: [String]
    public let preset: String?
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
}

/// Shared equipment (a fryer) that cooks other foods. A dish it matches
/// states what else it cooks in `crossContact`, or names the rule in
/// `crossContactChecked`. Lint only.
public struct EquipmentRule: Codable, Sendable, Hashable {
    public let id: String
    public let why: String
    public let nameKeywords: [String]?
    /// Phrases that hold a keyword; a hit wholly inside one does not count.
    public let exceptions: [String]?
    public let ingredientsAny: [String]?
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
    public var questions: [Question]
    /// Shown when a dish passes a restriction despite `crossContact`;
    /// `{class}` stands for the class's `sentenceLabel`.
    public var crossContactNotice: String
    /// Shown once whenever a custom class, ingredient or unmatched entry is
    /// active.
    public var customDisclosure: String
    /// Direct edges: a class maps to the classes it implies (`pork` → `meat`).
    public var classImplies: [String: [String]]
}

/// Lint-only vocabulary: the engine never reads these two files.
public struct LintVocabulary: Sendable {
    public var vocabulary: Vocabulary
    public var sentinels: [Sentinel]
    public var hiddenRules: [HiddenRule]
    public var equipmentRules: [EquipmentRule]
}

extension Vocabulary {
    fileprivate struct EnumsFile: Decodable {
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
    }

    fileprivate struct IngredientsFile: Decodable { let ingredients: [Ingredient] }
    fileprivate struct SynonymsFile: Decodable { let synonyms: [Synonym] }
    fileprivate struct QuestionsFile: Decodable { let questions: [Question] }
    fileprivate struct SentinelsFile: Decodable { let sentinels: [Sentinel] }
    fileprivate struct HiddenFile: Decodable {
        let rules: [HiddenRule]
        let equipmentRules: [EquipmentRule]
    }

    static func read<T: Decodable>(_ type: T.Type, _ dir: URL, _ name: String) throws -> T {
        let url = dir.appendingPathComponent(name)
        do {
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        } catch {
            throw CatalogueError.unreadable(path: url.path, reason: "\(error)")
        }
    }

    /// Reads the four engine vocabulary files from a `Catalogue` folder.
    public static func load(directory dir: URL) throws -> Vocabulary {
        let e = try read(EnumsFile.self, dir, "enums.json")
        return Vocabulary(
            cuisines: e.cuisines, cuisineFamilies: e.cuisineFamilies, cuisineMayContain: e.cuisineMayContain,
            courses: e.courses, formats: e.formats, slots: e.slots, textures: e.textures, proteins: e.proteins,
            seasons: e.seasons, attributes: e.attributes, allergenClasses: e.allergenClasses,
            restrictions: e.restrictions,
            ingredients: try read(IngredientsFile.self, dir, "ingredients.json").ingredients,
            synonyms: try read(SynonymsFile.self, dir, "synonyms.json").synonyms,
            questions: try read(QuestionsFile.self, dir, "questions.json").questions,
            crossContactNotice: e.crossContactNotice,
            customDisclosure: e.customDisclosure,
            classImplies: e.classImplies
        )
    }
}

extension LintVocabulary {
    public static func load(directory dir: URL) throws -> LintVocabulary {
        let hidden = try Vocabulary.read(Vocabulary.HiddenFile.self, dir, "hidden-ingredients.json")
        return LintVocabulary(
            vocabulary: try Vocabulary.load(directory: dir),
            sentinels: try Vocabulary.read(Vocabulary.SentinelsFile.self, dir, "sentinels.json").sentinels,
            hiddenRules: hidden.rules,
            equipmentRules: hidden.equipmentRules
        )
    }
}

public enum CatalogueError: Error, CustomStringConvertible, Sendable {
    case unreadable(path: String, reason: String)
    case lintFailed(errors: [String])
    case missingResource

    public var description: String {
        switch self {
        case let .unreadable(path, reason): return "cannot read \(path): \(reason)"
        case let .lintFailed(errors): return "catalogue lint failed:\n" + errors.joined(separator: "\n")
        case .missingResource: return "catalogue.json is missing from the DishCatalogue resources"
        }
    }
}
