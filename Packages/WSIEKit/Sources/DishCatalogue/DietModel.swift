import Foundation

/// The status of one allergen class for one dish (spec section 1, "Diet and
/// allergen model"). The first that applies wins.
public enum ClassStatus: String, Sendable, Hashable, Codable {
    case contains, mayContain, adaptable, crossContact, absent, unknown
}

/// Per-dish class facts as bit masks, one bit per class in `enums.json`
/// order.
public struct DietProfile: Sendable, Hashable, Codable {
    /// Classes of ingredients the kitchen cannot hold.
    public let contains: UInt32
    /// Authored `mayContain`, the cuisine defaults (none for a drink), the
    /// own `mayContain` of ingredients the kitchen cannot hold, and the
    /// classes and own `mayContain` of `sometimes` ingredients it cannot hold.
    public let may: UInt32
    /// Classes that removable (`adaptable`) items bring, listed or
    /// `sometimes`, their own `mayContain` included.
    public let adapt: UInt32
    /// Authored `crossContact`, less any class in `contains` or `may`. A
    /// class in `adapt` stays here too: its status is still adaptable, but
    /// once the item is left out the shared equipment remains, so the
    /// profile without it still carries the class as crossContact.
    public let cross: UInt32
    /// Absent is only trusted when an allergen reviewer approved the dish.
    public let approved: Bool

    public func status(_ bit: Int) -> ClassStatus {
        let m: UInt32 = 1 << UInt32(bit)
        if contains & m != 0 { return .contains }
        if may & m != 0 { return .mayContain }
        if adapt & m != 0 { return .adaptable }
        if cross & m != 0 { return .crossContact }
        return approved ? .absent : .unknown
    }

    /// Every class whose status is not absent.
    public var present: UInt32 { contains | may | adapt | cross }

    /// Bits whose status passes: absent, plus crossContact when allowed.
    /// adaptable never passes; a dish passes an asking rule only through the
    /// profile with one entry's items left out (`DietModel.askProfiles`).
    func okMask(crossOK: Bool) -> UInt32 {
        var ok: UInt32 = approved ? ~present : 0
        if crossOK { ok |= cross & ~adapt }
        return ok
    }
}

/// A restriction compiled to masks. Built from a preset or from a custom
/// class entry; the rules live in the data, not here.
public struct CompiledRule: Sendable, Hashable {
    public let id: String
    public let excludes: UInt32
    public let togetherA: [UInt32]
    public let togetherB: [UInt32]
    /// `adaptableAllowed && !allergy`: a dish that fails may still show
    /// with an "Ask without" entry (spec section 1). The `!allergy` guard
    /// keeps an allergy from ever asking, whatever the data says.
    public let asks: Bool
    /// `!allergy`: `crossContact` counts as absent, in pairs too, and the
    /// app shows `crossContactNotice`.
    public let crossPasses: Bool

    /// Every class the rule names, alone or in a pair.
    public var classMask: UInt32 { zip(togetherA, togetherB).reduce(excludes) { $0 | $1.0 | $1.1 } }

    /// Strict: the dish as served, with no ask.
    public func passes(_ p: DietProfile) -> Bool {
        let ok = p.okMask(crossOK: crossPasses)
        if excludes & ~ok != 0 { return false }
        for i in togetherA.indices where togetherA[i] & ok == 0 && togetherB[i] & ok == 0 {
            return false
        }
        return true
    }
}

/// Class lookups compiled from the vocabulary. Shared by the lint and the
/// engine so both derive statuses the same way.
public struct DietModel: Sendable {
    public let classIds: [String]
    public let classBit: [String: Int]
    public let ingredientMask: [String: UInt32]
    /// Each ingredient's own `mayContain`.
    public let ingredientMay: [String: UInt32]
    public let baseIngredients: Set<String>
    public let cuisineMay: [String: UInt32]
    /// Per class bit, every class it implies through `classImplies`,
    /// directly or through a chain.
    public let implied: [UInt32]
    /// Presets in `enums.json` order.
    public let presets: [CompiledRule]
    public let presetById: [String: Restriction]

    public init(_ v: Vocabulary) {
        precondition(v.allergenClasses.count <= 32, "more than 32 allergen classes")
        classIds = v.allergenClasses.map(\.id)
        var bit: [String: Int] = [:]
        for (i, c) in classIds.enumerated() { bit[c] = i }
        classBit = bit
        func mask(_ xs: [String]) -> UInt32 {
            xs.reduce(UInt32(0)) { m, c in bit[c].map { m | (1 << UInt32($0)) } ?? m }
        }
        var im: [String: UInt32] = [:]
        var imay: [String: UInt32] = [:]
        var base: Set<String> = []
        for ing in v.ingredients {
            im[ing.id] = mask(ing.classes)
            if !ing.mayContain.isEmpty { imay[ing.id] = mask(ing.mayContain) }
            if ing.base { base.insert(ing.id) }
        }
        ingredientMask = im
        ingredientMay = imay
        baseIngredients = base
        var cm: [String: UInt32] = [:]
        for (c, xs) in v.cuisineMayContain { cm[c] = mask(xs) }
        cuisineMay = cm
        // Closure of the direct edges: repeat until no mask grows.
        var imp = classIds.map { mask(v.classImplies[$0] ?? []) }
        var grew = true
        while grew {
            grew = false
            for i in imp.indices {
                var m = imp[i]
                for j in imp.indices where m & (1 << UInt32(j)) != 0 { m |= imp[j] }
                if m != imp[i] { imp[i] = m; grew = true }
            }
        }
        implied = imp
        presets = v.restrictions.map { r in
            CompiledRule(
                id: r.id, excludes: mask(r.excludes),
                togetherA: r.excludesTogether.map { mask(Array($0.prefix(1))) },
                togetherB: r.excludesTogether.map { mask(Array($0.dropFirst().prefix(1))) },
                asks: r.adaptableAllowed && !r.allergy,
                crossPasses: !r.allergy)
        }
        var byId: [String: Restriction] = [:]
        for r in v.restrictions { byId[r.id] = r }
        presetById = byId
    }

    public func mask(_ classes: [String]) -> UInt32 {
        classes.reduce(UInt32(0)) { m, c in classBit[c].map { m | (1 << UInt32($0)) } ?? m }
    }

    /// `m` plus every class its classes imply.
    public func closed(_ m: UInt32) -> UInt32 {
        implied.indices.reduce(m) { r, i in m & (1 << UInt32(i)) != 0 ? r | implied[i] : r }
    }

    public func classes(of m: UInt32) -> [String] {
        classIds.indices.filter { m & (1 << UInt32($0)) != 0 }.map { classIds[$0] }
    }

    /// A rule that excludes classes with allergy rules (custom entries).
    public func allergyRule(id: String, classes: [String]) -> CompiledRule {
        CompiledRule(id: id, excludes: mask(classes), togetherA: [], togetherB: [], asks: false, crossPasses: false)
    }

    public func preset(_ id: String) -> CompiledRule? {
        presets.first(where: { $0.id == id })
    }

    /// The course whose dishes take no cuisine defaults (`dish_check.py`
    /// `cuisine_defaults`). DietModelTests fail when `enums.json` lacks it.
    public static let drinkCourse = "drink"

    /// Derives the profile. With `strict`, an ingredient id missing from the
    /// vocabulary makes every class unknown, so the dish fails every
    /// restriction. The lint passes `strict: false` to match the oracle,
    /// which reports the unknown id instead. Every mask is taken with the
    /// `classImplies` closure; the lint passes `closeImplied: false` to find
    /// data that leaves an implied class out (`implied-class`). `cuisines`
    /// are those whose defaults apply: none for a drink.
    public func profile(ingredients: [String], mayContain: [String], crossContact: [String] = [],
                        sometimes: [String] = [], cuisines: [String], removable: Set<String>, approved: Bool,
                        strict: Bool = true, closeImplied: Bool = true) -> DietProfile {
        var contains: UInt32 = 0
        var adapt: UInt32 = 0
        var may = mask(mayContain)
        var known = true
        // A listed item the kitchen cannot hold is contained; a `sometimes`
        // one is mayContain. Either kind may be marked removable.
        for (items, listed) in [(ingredients, true), (sometimes, false)] {
            for i in items {
                guard let m = ingredientMask[i] else { known = false; continue }
                let im = ingredientMay[i] ?? 0
                if removable.contains(i) {
                    adapt |= m | im
                } else if listed {
                    contains |= m
                    may |= im
                } else {
                    may |= m | im
                }
            }
        }
        for c in cuisines { may |= cuisineMay[c] ?? 0 }
        var cross = mask(crossContact)
        if closeImplied {
            contains = closed(contains)
            may = closed(may)
            adapt = closed(adapt)
            cross = closed(cross)
        }
        cross &= ~(contains | may)
        return DietProfile(contains: contains, may: may, adapt: adapt, cross: cross, approved: approved && (known || !strict))
    }

    public func profile(of d: Dish, asApproved: Bool? = nil) -> DietProfile {
        profile(of: d, leavingOut: [], asApproved: asApproved)
    }

    /// One profile per `adaptable` entry, in record order: the dish with
    /// that entry's items taken out of `ingredients` and `sometimes`. Every
    /// other entry's items stay removable, so their classes still fail.
    public func askProfiles(of d: Dish, asApproved: Bool? = nil) -> [DietProfile] {
        d.adaptable.map { profile(of: d, leavingOut: Set($0.remove), asApproved: asApproved) }
    }

    func profile(of d: Dish, leavingOut gone: Set<String>, asApproved: Bool?) -> DietProfile {
        profile(ingredients: d.ingredients.filter { !gone.contains($0) }, mayContain: d.mayContain,
                crossContact: d.crossContact, sometimes: (d.sometimes ?? []).filter { !gone.contains($0) },
                cuisines: d.course == Self.drinkCourse ? [] : d.cuisines,
                removable: Set(d.adaptable.flatMap(\.remove)), approved: asApproved ?? d.isApproved)
    }

    /// The first `adaptable` entry whose items, left out, make the dish pass
    /// every rule in `rules` (spec section 1, "Ask without"); nil when the
    /// dish passes as it is or no entry works. `asks` are the dish's
    /// `askProfiles`.
    public static func ask(_ rules: [CompiledRule], profile p: DietProfile, asks: [DietProfile]) -> Int? {
        if rules.allSatisfy({ $0.passes(p) }) { return nil }
        return asks.firstIndex { a in rules.allSatisfy { $0.passes(a) } }
    }
}
