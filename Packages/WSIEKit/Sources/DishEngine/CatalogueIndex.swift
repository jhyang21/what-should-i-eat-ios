import DishCatalogue
import Foundation

/// The catalogue compiled once per `Engine`: dishes sorted by id, their diet
/// profiles, similarity features and per-question likelihood tables.
/// Immutable, so sessions share it freely.
final class CatalogueIndex: Sendable {
    let vocabulary: Vocabulary
    let config: EngineConfig
    let diet: DietModel
    let dishes: [Dish]
    let indexById: [String: Int]
    let profiles: [DietProfile]
    /// Per dish, one profile per `adaptable` entry with its items left out.
    let askProfiles: [[DietProfile]]
    let features: [SimilarityFeatures]
    /// Folded name, aliases, ingredient names and ids, for custom substring
    /// exclusions.
    let searchText: [[String]]
    let synonyms: [String: Synonym]
    let cuisineFamily: [String: String]
    let cuisineLabel: [String: String]
    let attributes: [AttributeInfo]
    let featureKeys: [[String]]
    let questions: [CompiledQuestion]
    let questionById: [String: Int]
    /// Per dish: its course is `DietModel.drinkCourse`. A drink is never the
    /// primary or the instant pick (spec section 3, "Drinks").
    let isDrink: [Bool]
    /// The answer that lets one drink alternative show: question and option
    /// index of `DrinkRule.question` / `DrinkRule.option`; nil when the
    /// vocabulary lacks them.
    let drinkAnswer: (question: Int, option: Int)?
    /// Hash of the catalogue bytes, so a saved session can tell whether the
    /// catalogue changed under it.
    let fingerprint: UInt64

    init(_ catalogue: Catalogue, config: EngineConfig) {
        let v = catalogue.vocabulary
        vocabulary = v
        self.config = config
        let diet = DietModel(v)
        self.diet = diet
        let ds = catalogue.dishes.sorted { $0.id < $1.id }
        dishes = ds
        var byId: [String: Int] = [:]
        for (i, d) in ds.enumerated() where byId[d.id] == nil { byId[d.id] = i }
        indexById = byId
        profiles = ds.map { diet.profile(of: $0) }
        askProfiles = ds.map { diet.askProfiles(of: $0) }
        attributes = v.attributes
        features = ds.map { SimilarityFeatures($0, attributes: v.attributes) }
        featureKeys = ds.map { CatalogueIndex.featureKeys($0, attributes: v.attributes) }
        var ingName: [String: String] = [:]
        for ing in v.ingredients { ingName[ing.id] = ing.name }
        searchText = ds.map { d in
            var t = [d.name] + d.aliases
            // `sometimes` too: an unmatched entry over-blocks, never under-blocks.
            for i in d.ingredients + (d.sometimes ?? []) {
                t.append(i.replacingOccurrences(of: "_", with: " "))
                if let n = ingName[i] { t.append(n) }
            }
            return t.map(TextMatch.normalizeEntry)
        }
        var syn: [String: Synonym] = [:]
        for s in v.synonyms { syn[TextMatch.normalizeEntry(s.term)] = s }
        synonyms = syn
        cuisineFamily = v.cuisineFamilyMap
        var labels: [String: String] = [:]
        for c in v.cuisines { labels[c.id] = c.label }
        cuisineLabel = labels
        var qs: [CompiledQuestion] = []
        var qById: [String: Int] = [:]
        for q in v.questions where qById[q.id] == nil {
            qById[q.id] = qs.count
            qs.append(CompiledQuestion(q, index: qs.count, dishes: ds, families: v.cuisineFamilyMap, config: config))
        }
        questions = qs
        questionById = qById
        isDrink = ds.map { $0.course == DietModel.drinkCourse }
        drinkAnswer = qById[DrinkRule.question].flatMap { q in
            qs[q].question.options.firstIndex { $0.id == DrinkRule.option }.map { (q, $0) }
        }
        fingerprint = Fnv.hash((try? catalogue.encoded()) ?? Data())
    }

    /// One drink alternative may show only after the diner chose this
    /// answer ("Just a bite"). The ids live here, not in data, because the
    /// rule is the product decision, not a catalogue fact; DrinkRuleTests
    /// fail when `questions.json` lacks them.
    enum DrinkRule {
        static let question = "meal_or_bite"
        static let option = "b"
    }

    /// How many drink alternatives the answers allow: one after the
    /// `DrinkRule` answer, else none.
    func drinkSlots(_ answers: [AnswerRecord]) -> Int {
        guard let a = drinkAnswer else { return 0 }
        return answers.contains { $0.question == a.question && $0.chosen == a.option } ? 1 : 0
    }

    func similarity(_ a: Int, _ b: Int) -> Double {
        Similarity.of(features[a], features[b], weights: config.similarity)
    }

    func attr(_ i: Int, _ id: String) -> Int {
        dishes[i].attr[id] ?? 0
    }
}

/// One question with its match values and answer likelihoods per dish.
struct CompiledQuestion: Sendable {
    let question: Question
    let index: Int
    /// m(d) per option, in option order; empty where the option has no match.
    let match: [[Double]]
    /// P(answer | d) per option and dish, normalized over the options.
    /// Empty for questions whose options are built at run time.
    let likelihood: [[Double]]
    /// Entropy of P(· | d) in bits, per dish.
    let answerEntropy: [Double]
    let seconds: Double
    let epsilon: Double
    /// Run-time questions only: dishes grouped by their match vector.
    let signatureOf: [Int]
    /// m per option and signature.
    let signatureMatch: [[Double]]
    var signatureCount: Int { signatureMatch.first?.count ?? 0 }

    var id: String { question.id }
    var kind: QuestionKind { question.kind }
    var axis: String { question.axis }

    init(_ q: Question, index: Int, dishes: [Dish], families: [String: String], config: EngineConfig) {
        question = q
        self.index = index
        epsilon = config.epsilon ?? q.reliability
        match = q.options.map { o in
            o.match.map { m in dishes.map { m.evaluate($0, families: families) } } ?? []
        }
        switch q.kind {
        case .pair: seconds = config.secondsPair
        case .ternary: seconds = config.secondsTernary
        case .multi: seconds = config.secondsMulti
        }
        if q.dynamicOptions {
            likelihood = []
            answerEntropy = []
            var sigId: [[Double]: Int] = [:]
            var of: [Int] = []
            var sigs: [[Double]] = []
            for d in dishes.indices {
                let key = match.map { $0.isEmpty ? 1 : $0[d] }
                if let s = sigId[key] {
                    of.append(s)
                } else {
                    sigId[key] = sigs.count
                    of.append(sigs.count)
                    sigs.append(key)
                }
            }
            signatureOf = of
            signatureMatch = q.options.indices.map { o in sigs.map { $0[o] } }
            return
        }
        signatureOf = []
        signatureMatch = []
        var lik = Array(repeating: Array(repeating: 0.0, count: dishes.count), count: q.options.count)
        var ent = Array(repeating: 0.0, count: dishes.count)
        let roles = q.options.map(\.role)
        var u = Array(repeating: 0.0, count: q.options.count)
        for d in dishes.indices {
            for (k, role) in roles.enumerated() {
                u[k] = CompiledQuestion.unnormalized(role, k, q.kind, roles, match, d, epsilon, config)
            }
            var total = 0.0
            for x in u { total += x }
            var h = 0.0
            for k in u.indices {
                let pk = u[k] / total
                lik[k][d] = pk
                if pk > 0 { h -= pk * DMath.log2(pk) }
            }
            ent[d] = h
        }
        likelihood = lik
        answerEntropy = ent
    }

    /// The unnormalized answer weight u(a | d) from spec section 2.
    static func unnormalized(_ role: OptionRole, _ k: Int, _ kind: QuestionKind, _ roles: [OptionRole],
                             _ match: [[Double]], _ d: Int, _ eps: Double, _ c: EngineConfig) -> Double {
        func m(_ r: OptionRole) -> Double {
            guard let j = roles.firstIndex(of: r), !match[j].isEmpty else { return 0 }
            return match[j][d]
        }
        switch role {
        case .yes:
            return eps + (1 - 2 * eps) * m(.yes)
        case .no:
            return eps + (1 - 2 * eps) * (1 - m(.yes))
        case .notSure:
            let x = m(.yes)
            return c.nu * (1 + c.beta * 4 * x * (1 - x))
        case .a, .b:
            return eps + m(role)
        case .either:
            return c.nu + c.gamma * Swift.min(m(.a), m(.b))
        case .choice, .surprise:
            return eps + (match[k].isEmpty ? 1 : match[k][d])
        }
    }
}

/// FNV-1a, 64 bit: a stable hash for traces and fingerprints.
public enum Fnv {
    public static func hash(_ data: Data) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in data {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return h
    }

    public static func hash(_ s: String) -> UInt64 {
        hash(Data(s.utf8))
    }

    public static func hex(_ h: UInt64) -> String {
        let s = String(h, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }
}
