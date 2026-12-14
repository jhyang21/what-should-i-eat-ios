import DishCatalogue
import DishEngine
import WSIEDesign

/// The "Ask without" lines for a pick (docs/engine-spec.md, "Ask
/// without"), built from catalogue names through `WSIEDietCopy`. The
/// reveal shows each through `WSIEDietNoticeRow`, which adds "typical
/// recipe; confirm with the restaurant".
enum DecideDiet {
    /// `Dish.Adaptation.ask` for the version only a kitchen can make
    /// (`enums.json` → `asks`).
    static let kitchenVersion = "kitchen_version"

    /// The lines for `ask`, one per removed item, or one asking for the
    /// restriction's version. Empty when the pick has no ask.
    ///
    /// A `kitchen_version` names the strictest active restriction that may
    /// ask: the one whose excluded classes hold every other's (vegan over
    /// vegetarian). The pick does not say which restriction its ask
    /// answers (owner: engine; the answered restriction on `DishPick` is
    /// on its backlog), so this reads the settings as the engine resolves
    /// them. When no resolved restriction may ask, a kitchen version gets
    /// no line: a per-item line would tell the person to leave off what
    /// only a kitchen can swap. The disclosures still say "Typical recipe;
    /// confirm with the restaurant".
    static func askLines(
        _ ask: Dish.Adaptation?, dish: Dish, restrictions: RestrictionSettings, engine: Engine, vocabulary: Vocabulary
    ) -> [String] {
        guard let ask else { return [] }
        if ask.ask == kitchenVersion {
            guard let restriction = strictestAsking(restrictions, engine: engine, vocabulary: vocabulary) else { return [] }
            return [WSIEDietCopy.askVersion(restriction: restriction.label)]
        }
        let names = Dictionary(vocabulary.ingredients.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let sometimes = Set(dish.sometimes ?? [])
        return ask.remove.map { id in
            WSIEDietCopy.askWithout(item: names[id] ?? id, sometimes: sometimes.contains(id))
        }
    }

    /// The active restrictions that may ask: the switches, and the presets
    /// the engine resolves a custom entry to (`Engine.checkEntry`, the
    /// resolution the filter uses, then the recognised term's
    /// `synonyms.json` preset). Of those, the one whose `excludes` hold all
    /// the others'. "May ask" is the engine's own rule,
    /// `CompiledRule.asks` (`adaptableAllowed && !allergy`), read from
    /// `DietModel`, not a copy of it.
    static func strictestAsking(
        _ settings: RestrictionSettings, engine: Engine, vocabulary: Vocabulary
    ) -> Restriction? {
        let presetOfTerm = Dictionary(
            vocabulary.synonyms.compactMap { synonym in synonym.preset.map { (synonym.term, $0) } },
            uniquingKeysWith: { first, _ in first })
        var active = Set(settings.presets)
        for typed in settings.custom {
            for part in engine.checkEntry(typed) {
                if case let .recognised(term) = part.check, let preset = presetOfTerm[term] {
                    active.insert(preset)
                }
            }
        }
        let mayAsk = Set(DietModel(vocabulary).presets.filter(\.asks).map(\.id))
        let asking = vocabulary.restrictions.filter { mayAsk.contains($0.id) && active.contains($0.id) }
        return asking.first { candidate in
            asking.allSatisfy { Set($0.excludes).isSubset(of: Set(candidate.excludes)) }
        }
    }
}
