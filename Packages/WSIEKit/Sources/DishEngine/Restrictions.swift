import DishCatalogue
import Foundation

/// What the user set on the restrictions screen.
public struct RestrictionSettings: Sendable, Hashable, Codable {
    /// Preset ids from `enums.json` → `restrictions`.
    public var presets: [String]
    /// Free-text entries, as the user stored them.
    public var custom: [String]

    public init(presets: [String] = [], custom: [String] = []) {
        self.presets = presets
        self.custom = custom
    }
}

/// One result of a custom entry (spec section 1, "Custom free-text
/// entries", step 7).
public struct EntryPart: Equatable, Sendable {
    /// The result's range of the entry as typed (format characters
    /// removed), White_Space trimmed at both ends.
    public let text: String
    public let check: EntryCheck
}

public enum EntryCheck: Equatable, Sendable {
    /// The `synonyms.json` term the result resolved to.
    case recognised(term: String)
    /// A substring exclusion (step 6); `notice` is the custom miss text.
    case notRecognised(notice: String)
    /// Under the length floors (step 4); never active.
    case rejected
}

/// Custom free-text entries, steps 0 to 4 (spec section 1). Texts are
/// arrays of Unicode scalars: every count and every comparison is scalar by
/// scalar, never by `Character` or `String ==`. The wrapper words and the
/// separators come from `synonyms.json`; none lives here.
struct EntryLookup: Sendable {
    typealias Text = [Unicode.Scalar]

    /// One result of an entry: its shown range, the term it hit (nil on a
    /// miss) and the term or peeled text.
    struct Result: Sendable {
        let shown: Text
        let hit: Synonym?
        let text: Text

        /// A hit, or a miss long enough to become a substring exclusion.
        var isActive: Bool { hit != nil || text.count >= EntryLookup.missFloor }
    }

    /// Words a peel may remove: prefixes and suffix tails, longest word
    /// first. A suffix's tail is the suffix with a space before it, unless
    /// it starts with "-".
    struct Peels: Sendable {
        let prefixes: [Text]
        let suffixes: [Text]

        init(prefixes: [String], suffixes: [String]) {
            func longestFirst(_ xs: [String]) -> [Text] {
                xs.map { Array($0.unicodeScalars) }.sorted { $0.count > $1.count }
            }
            self.prefixes = longestFirst(prefixes)
            self.suffixes = longestFirst(suffixes).map { $0.first == "-" ? $0 : [" "] + $0 }
        }
    }

    /// A lookup on shorter text is a miss without a search (step 4).
    static let lookupFloor = 2
    /// A miss becomes a substring exclusion only from this length (step 4).
    static let missFloor = 3
    /// The custom miss text. The spec states it and the truth table pins
    /// it; `enums.json` does not carry it.
    static let missTemplate = "We can't check '{entry}'. Confirm with the restaurant."

    /// Terms as written in `synonyms.json`; a term is its own fold.
    let synonyms: [Text: Synonym]
    /// The wrappers alone: the whole entry and a single entry (step 2).
    let wrappers: Peels
    /// The wrappers plus each separator word as both prefix and suffix:
    /// the parts of a list (step 3.2).
    let listPeels: Peels
    let separators: [Text]
    /// Folds of parts that are dropped: a wrapper (a suffix's leading "-"
    /// removed) or a separator word (step 3.3).
    let lone: Set<Text>

    init(_ v: Vocabulary) {
        var syn: [Text: Synonym] = [:]
        for s in v.synonyms { syn[Array(s.term.unicodeScalars)] = s }
        synonyms = syn
        wrappers = Peels(prefixes: v.wrappers.prefixes, suffixes: v.wrappers.suffixes)
        let words = v.separators.filter { $0.hasPrefix(" ") }.map { $0.trimmingCharacters(in: [" "]) }
        listPeels = Peels(prefixes: v.wrappers.prefixes + words, suffixes: v.wrappers.suffixes + words)
        separators = v.separators.map { Array($0.unicodeScalars) }
        let suffixWords = v.wrappers.suffixes.map { $0.hasPrefix("-") ? String($0.dropFirst()) : $0 }
        lone = Set((v.wrappers.prefixes + words + suffixWords).map { Array($0.unicodeScalars) })
    }

    // MARK: Step 1, the fold

    static func isWhiteSpace(_ u: Unicode.Scalar) -> Bool { u.properties.isWhitespace }

    static func isPunctuation(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        default:
            return false
        }
    }

    /// Full case folding (CaseFolding.txt statuses C and F) of one scalar.
    /// Swift exposes no folding table, so this derives it from the
    /// runtime's case mappings: the first of lower(u), lower(upper(u)) and
    /// upper(u) that folding leaves alone. Where that differs from
    /// CaseFolding.txt (a precomposed lower-case letter with no one-scalar
    /// fold, such as U+01F0), the NFKD and mark steps of `fold` give the
    /// same text. `EntryFoldTests` holds the edge cases to Python's fold.
    static func caseFold(_ u: Unicode.Scalar) -> Text {
        let p = u.properties
        if !p.changesWhenCaseFolded { return [u] }
        func lower(_ s: String) -> Text { s.unicodeScalars.flatMap { $0.properties.lowercaseMapping.unicodeScalars } }
        let upper = p.uppercaseMapping
        for c in [Array(p.lowercaseMapping.unicodeScalars), lower(upper), Array(upper.unicodeScalars)]
        where c.allSatisfy({ !$0.properties.changesWhenCaseFolded }) {
            return c
        }
        // A capital whose lower-case form folds further (U+1E9E to "ss").
        let l = Array(p.lowercaseMapping.unicodeScalars)
        return l == [u] ? l : l.flatMap(caseFold)
    }

    /// White_Space trimmed at both ends; each inner run becomes one space.
    static func squeeze(_ t: ArraySlice<Unicode.Scalar>) -> Text {
        var out: Text = []
        var gap = false
        for u in t {
            if isWhiteSpace(u) {
                gap = !out.isEmpty
            } else {
                if gap { out.append(" ") }
                gap = false
                out.append(u)
            }
        }
        return out
    }

    /// The trim: White_Space and punctuation off both ends, each scalar
    /// tested alone, then the squeeze.
    static func trim(_ t: ArraySlice<Unicode.Scalar>) -> Text {
        func edge(_ u: Unicode.Scalar) -> Bool { isWhiteSpace(u) || isPunctuation(u) }
        var s = t.startIndex
        var e = t.endIndex
        while s < e && edge(t[s]) { s += 1 }
        while e > s && edge(t[e - 1]) { e -= 1 }
        return squeeze(t[s..<e])
    }

    /// Case fold, NFKD, drop nonspacing marks and format characters, trim.
    static func fold<S: Sequence>(_ s: S) -> Text where S.Element == Unicode.Scalar {
        var folded = String.UnicodeScalarView()
        for u in s { folded.append(contentsOf: caseFold(u)) }
        let kept: Text = String(folded).decomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            let g = $0.properties.generalCategory
            return g != .nonspacingMark && g != .format
        }
        return trim(kept[...])
    }

    /// Whether `needle` occurs in `hay`, scalar by scalar.
    static func contains(_ hay: Text, _ needle: Text) -> Bool {
        guard !needle.isEmpty, needle.count <= hay.count else { return needle.isEmpty }
        for s in 0...(hay.count - needle.count) where hay[s] == needle[0] {
            if hay[s..<(s + needle.count)].elementsEqual(needle) { return true }
        }
        return false
    }

    // MARK: Step 2, lookup and peel

    /// Removes one wrapper word: the longest prefix followed by a space,
    /// else the longest suffix tail, each with text beside it; nil when
    /// none applies.
    static func peel(_ t: Text, _ p: Peels) -> Text? {
        for w in p.prefixes where t.count > w.count + 1 && t.starts(with: w) && t[w.count] == " " {
            return trim(t[(w.count + 1)...])
        }
        for tail in p.suffixes where t.count > tail.count && t.suffix(tail.count).elementsEqual(tail) {
            return trim(t[..<(t.count - tail.count)])
        }
        return nil
    }

    /// Looks up the fold of `typed`, peeling on each miss. A term that
    /// carries `preset` is a hit only before any peel.
    func resolve(_ typed: ArraySlice<Unicode.Scalar>, _ peels: Peels) -> (hit: Synonym?, text: Text) {
        var text = Self.fold(typed)
        var peeled = false
        while true {
            if text.count >= Self.lookupFloor, let hit = synonyms[text], !(peeled && hit.preset != nil) {
                return (hit, text)
            }
            guard let next = Self.peel(text, peels) else { return (nil, text) }
            text = next
            peeled = true
        }
    }

    // MARK: Step 3, lists

    /// Where separator `sep` matched at `at` ends, or nil. A separator
    /// letter also matches its ASCII capital; a separator space matches a
    /// run of White_Space.
    static func separatorEnd(_ t: Text, _ at: Int, _ sep: Text) -> Int? {
        var i = at
        for c in sep {
            if c == " " {
                var j = i
                while j < t.count && isWhiteSpace(t[j]) { j += 1 }
                if j == i { return nil }
                i = j
            } else if i < t.count, (("A"..."Z").contains(t[i]) ? Unicode.Scalar(t[i].value + 32)! : t[i]) == c {
                i += 1
            } else {
                return nil
            }
        }
        return i
    }

    /// The cut (step 3.1): each part's range of the entry, left to right.
    func cut(_ t: Text) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = 0
        var i = 0
        while i < t.count {
            let end = separators.compactMap { Self.separatorEnd(t, i, $0) }.max() ?? i
            if end > i {
                parts.append(start..<i)
                start = end
                i = end
            } else {
                i += 1
            }
        }
        return parts + [start..<t.count]
    }

    /// Steps 0 to 3: one result per kept part, each run of short parts
    /// joined, or one result for the whole entry.
    func results(_ typed: String) -> [Result] {
        let t: Text = typed.unicodeScalars.filter { $0.properties.generalCategory != .format }
        func shown(_ r: Range<Int>) -> Text {
            var s = r.lowerBound
            var e = r.upperBound
            while s < e && Self.isWhiteSpace(t[s]) { s += 1 }
            while e > s && Self.isWhiteSpace(t[e - 1]) { e -= 1 }
            return Array(t[s..<e])
        }
        let whole = resolve(t[...], wrappers)
        if whole.hit == nil {
            let parts = cut(t).filter { r in
                let f = Self.fold(t[r])
                return !f.isEmpty && !lone.contains(f)
            }
            if !parts.isEmpty {
                func check(_ r: Range<Int>) -> Result {
                    let x = resolve(t[r], listPeels)
                    return Result(shown: shown(r), hit: x.hit, text: x.text)
                }
                let checked = parts.map(check)
                let short = checked.map { !$0.isActive } + [false]
                var out: [Result] = []
                var runStart: Int?
                for (n, r) in parts.enumerated() {
                    if !short[n] {
                        out.append(checked[n])
                        continue
                    }
                    let a = runStart ?? r.lowerBound
                    runStart = a
                    if !short[n + 1] {
                        out.append(check(a..<r.upperBound))
                        runStart = nil
                    }
                }
                return out
            }
        }
        return [Result(shown: shown(0..<t.count), hit: whole.hit, text: whole.text)]
    }

    static func missNotice(_ shown: Text) -> String {
        missTemplate.replacingOccurrences(of: "{entry}", with: String(String.UnicodeScalarView(shown)))
    }

    /// `Engine.checkEntry`: steps 0 to 4, one part per result.
    func check(_ typed: String) -> [EntryPart] {
        results(typed).map { r in
            let text = String(String.UnicodeScalarView(r.shown))
            if let hit = r.hit { return EntryPart(text: text, check: .recognised(term: hit.term)) }
            if !r.isActive { return EntryPart(text: text, check: .rejected) }
            return EntryPart(text: text, check: .notRecognised(notice: Self.missNotice(r.shown)))
        }
    }
}

/// The hard filter: restrictions compiled once per session into active
/// items (spec section 1, "Diet and allergen model"). Every rule comes from
/// the vocabulary; nothing here names a class or a preset.
public struct HardFilter: Sendable {
    enum Kind: Sendable {
        /// A preset, switched on or typed: may ask when the preset does.
        case preset(CompiledRule)
        /// A custom class entry: an allergy rule that never asks.
        case classes(CompiledRule)
        /// A custom ingredient entry: fails a dish that lists or sometimes
        /// carries any of them.
        case ingredients(Set<String>)
        /// A custom miss: a substring exclusion with the peeled text.
        case miss([Unicode.Scalar])
    }

    /// One active item under its label: the preset id, or
    /// `custom:<entry as stored>` for every result of a custom entry.
    struct Item: Sendable {
        let label: String
        let kind: Kind
    }

    static let customLabel = "custom:"

    let items: [Item]
    /// Preset ids, switched on or typed, that `enums.json` lacks, by
    /// label: the filter fails closed and excludes every dish.
    let unknownPresets: [String]
    public let disclosures: [String]
    public let qualifiers: [String]
    /// Notices of the active presets, in preset order.
    let noticeRules: [(mask: UInt32, text: String)]
    /// Classes an active preset names, each with its filled-in
    /// cross-contact notice, in `allergenClasses` order.
    let crossNotices: [(bit: UInt32, text: String)]
    /// One custom miss notice per distinct shown text, in entry order.
    public let missNotices: [String]
    /// Stored entries with no active result: refused at input.
    public let customRejected: [String]

    public var isActive: Bool { !items.isEmpty || !unknownPresets.isEmpty }

    init(_ settings: RestrictionSettings, core: CatalogueIndex) {
        let diet = core.diet
        var items: [Item] = []
        var unknown: [String] = []
        var presetIds: Set<String> = []
        func addPreset(_ id: String, label: String) {
            guard let r = diet.preset(id) else {
                unknown.append(label)
                return
            }
            presetIds.insert(id)
            items.append(Item(label: label, kind: .preset(r)))
        }
        for id in settings.presets { addPreset(id, label: id) }
        var quoted: Set<[Unicode.Scalar]> = []
        var missNotices: [String] = []
        var rejected: [String] = []
        for typed in settings.custom {
            let label = Self.customLabel + typed
            var active = false
            for r in core.entries.results(typed) where r.isActive {
                active = true
                guard let hit = r.hit else {
                    items.append(Item(label: label, kind: .miss(r.text)))
                    if quoted.insert(r.shown).inserted { missNotices.append(EntryLookup.missNotice(r.shown)) }
                    continue
                }
                if let p = hit.preset { addPreset(p, label: label) }
                if !hit.classes.isEmpty {
                    items.append(Item(label: label, kind: .classes(diet.allergyRule(id: label, classes: hit.classes))))
                }
                if !hit.ingredients.isEmpty { items.append(Item(label: label, kind: .ingredients(Set(hit.ingredients)))) }
            }
            if !active { rejected.append(typed) }
        }
        // Presets in `enums.json` order, so disclosures come out in preset order.
        var disclosures: [String] = []
        var qualifiers: [String] = []
        var notices: [(UInt32, String)] = []
        var named: UInt32 = 0
        for (i, r) in diet.presets.enumerated() where presetIds.contains(r.id) {
            let info = core.vocabulary.restrictions[i]
            if !disclosures.contains(info.disclosure) { disclosures.append(info.disclosure) }
            if let q = info.searchQualifier, !q.isEmpty, !qualifiers.contains(q) { qualifiers.append(q) }
            for n in info.notices { notices.append((diet.mask([n.className]), n.text)) }
            named |= r.classMask
        }
        let custom = items.contains {
            if case .preset = $0.kind { return false }
            return true
        }
        if custom && !disclosures.contains(core.vocabulary.customDisclosure) {
            disclosures.append(core.vocabulary.customDisclosure)
        }
        var cross: [(UInt32, String)] = []
        let template = core.vocabulary.crossContactNotice
        for c in core.vocabulary.allergenClasses {
            let bit = diet.mask([c.id])
            if bit & named != 0 { cross.append((bit, template.replacingOccurrences(of: "{class}", with: c.sentenceLabel))) }
        }
        self.items = items
        unknownPresets = unknown
        self.disclosures = disclosures
        self.qualifiers = qualifiers
        noticeRules = notices
        crossNotices = cross
        self.missNotices = missNotices
        customRejected = rejected
    }

    static func passes(_ kind: Kind, _ i: Int, _ core: CatalogueIndex) -> Bool {
        switch kind {
        case let .preset(r), let .classes(r):
            return r.passes(core.profiles[i])
        case let .ingredients(ids):
            let d = core.dishes[i]
            return !(d.ingredients + (d.sometimes ?? [])).contains(where: ids.contains)
        case let .miss(needle):
            return !core.searchText[i].contains { EntryLookup.contains($0, needle) }
        }
    }

    /// The active items dish `i` fails, by index. A dish not approved fails
    /// every one.
    func failing(_ i: Int, _ core: CatalogueIndex) -> [Int] {
        if !core.profiles[i].approved { return Array(items.indices) }
        return items.indices.filter { !Self.passes(items[$0].kind, i, core) }
    }

    /// The `adaptable` entry dish `i` shows with: only when every item it
    /// fails is a preset that asks, and one entry left out passes them all.
    func askIndex(_ i: Int, failing: [Int], _ core: CatalogueIndex) -> Int? {
        let p = core.profiles[i]
        guard p.approved, !failing.isEmpty else { return nil }
        var rules: [CompiledRule] = []
        for n in failing {
            guard case let .preset(r) = items[n].kind, r.asks else { return nil }
            rules.append(r)
        }
        return DietModel.ask(rules, profile: p, asks: core.askProfiles[i])
    }

    /// Whether dish `i` shows: it passes every active item, or it is
    /// adaptable and shows with its ask.
    func allows(_ i: Int, _ core: CatalogueIndex) -> Bool {
        if !unknownPresets.isEmpty { return false }
        let f = failing(i, core)
        return f.isEmpty || askIndex(i, failing: f, core) != nil
    }

    /// The "Ask without" entry dish `i` shows with, if any.
    func ask(_ i: Int, _ core: CatalogueIndex) -> Dish.Adaptation? {
        if !unknownPresets.isEmpty { return nil }
        return askIndex(i, failing: failing(i, core), core).map { core.dishes[i].adaptable[$0] }
    }

    /// The labels dish `i` fails: presets in preset order, then custom
    /// labels in the order they first fail; and the ask, if any.
    func verdict(_ i: Int, _ core: CatalogueIndex) -> (failedBy: [String], ask: Int?) {
        if !unknownPresets.isEmpty { return (unknownPresets, nil) }
        let f = failing(i, core)
        var labels: [String] = []
        for n in f where !labels.contains(items[n].label) { labels.append(items[n].label) }
        let presets = core.diet.presets.map(\.id).filter(labels.contains)
        return (presets + labels.filter { $0.hasPrefix(Self.customLabel) }, askIndex(i, failing: f, core))
    }

    /// The notices of shown dish `i`: preset notices for each class that
    /// is not absent, cross-contact notices for each class an active preset
    /// names that the dish lists in `crossContact`, then the custom miss
    /// notices.
    func notices(_ i: Int, _ core: CatalogueIndex) -> [String] {
        let p = core.profiles[i]
        var out: [String] = []
        for (mask, text) in noticeRules where mask & p.notAbsent != 0 && !out.contains(text) {
            out.append(text)
        }
        for (bit, text) in crossNotices where bit & p.cross != 0 { out.append(text) }
        return out + missNotices
    }
}
