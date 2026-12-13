import Foundation

/// The status of one allergen class for one dish (spec section 1, "Diet and
/// allergen model"). The first that applies wins, in this order: adaptable,
/// contains, mayContain, crossContact, absent, unknown.
public enum ClassStatus: String, Sendable, Hashable, Codable {
    case adaptable, contains, mayContain, crossContact, absent, unknown
}

/// Per-dish class facts as bit masks, one bit per class in `enums.json`
/// order.
public struct DietProfile: Sendable, Hashable, Codable {
    /// Classes of every listed ingredient, removable or not.
    public let contains: UInt32
    /// Authored `mayContain`, the cuisine defaults (none for a drink), the
    /// own `mayContain` of listed ingredients, and the classes and own
    /// `mayContain` of `sometimes` ingredients.
    public let may: UInt32
    /// Classes whose every source (an item that brings the class, listed or
    /// `sometimes`) is in the `remove` of one single `adaptable` entry, less
    /// the dish's own `mayContain` and cuisine defaults. Ranks first.
    public let adapt: UInt32
    /// Authored `crossContact`, as written. It ranks below the other three,
    /// but cross-contact notices read the list itself: leaving an item off
    /// does not clean the shared grill.
    public let cross: UInt32
    /// Absent is only trusted when an allergen reviewer approved the dish.
    public let approved: Bool

    public func status(_ bit: Int) -> ClassStatus {
        let m: UInt32 = 1 << UInt32(bit)
        if adapt & m != 0 { return .adaptable }
        if contains & m != 0 { return .contains }
        if may & m != 0 { return .mayContain }
        if cross & m != 0 { return .crossContact }
        return approved ? .absent : .unknown
    }

    /// Every class whose status is not absent and not unknown.
    public var present: UInt32 { contains | may | adapt | cross }

    /// Every class whose status is not absent: on a dish not approved,
    /// every class.
    public var notAbsent: UInt32 { approved ? present : ~0 }

    /// Bits whose status passes: absent, plus crossContact when allowed.
    /// adaptable never passes; a dish passes an asking rule only through the
    /// profile with one entry's items left out (`DietModel.askProfiles`).
    /// Every adaptable class is also in `contains` or `may` (an item brings
    /// it), so masking those two keeps adaptable out of crossContact too.
    func okMask(crossOK: Bool) -> UInt32 {
        var ok: UInt32 = approved ? ~present : 0
        if crossOK { ok |= cross & ~(contains | may) }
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
    /// directly or through a chain. Lint only: each ingredient record
    /// already carries its parent classes, and the engine adds nothing.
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

    /// `m` plus every class its classes imply. Tests and data checks only; the lint reads `implied`.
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

    /// Derives the profile (spec section 1, "Diet and allergen model").
    /// `entries` are the `remove` sets of the dish's `adaptable` entries.
    /// With `strict`, an ingredient id missing from the vocabulary makes
    /// every class unknown, so the dish fails every restriction; a load
    /// lints the catalogue first, so this only guards an unlinted one. The
    /// lint passes `strict: false` and reports the id instead. `cuisines`
    /// are those whose defaults apply: none for a drink.
    public func profile(ingredients: [String], mayContain: [String], crossContact: [String] = [],
                        sometimes: [String] = [], cuisines: [String], entries: [Set<String>], approved: Bool,
                        strict: Bool = true) -> DietProfile {
        var contains: UInt32 = 0
        var may: UInt32 = 0
        var known = true
        // What each item brings, as one of its classes or its own mayContain.
        var brings: [(id: String, mask: UInt32)] = []
        for (items, listed) in [(ingredients, true), (sometimes, false)] {
            for i in items {
                guard let m = ingredientMask[i] else { known = false; continue }
                let im = ingredientMay[i] ?? 0
                if listed {
                    contains |= m
                    may |= im
                } else {
                    may |= m | im
                }
                brings.append((i, m | im))
            }
        }
        var own = mask(mayContain)
        for c in cuisines { own |= cuisineMay[c] ?? 0 }
        may |= own
        // A class is adaptable when one entry holds every item that brings
        // it: some item inside the entry brings it and none outside does.
        var adapt: UInt32 = 0
        for e in entries {
            var inside: UInt32 = 0
            var outside: UInt32 = 0
            for b in brings {
                if e.contains(b.id) { inside |= b.mask } else { outside |= b.mask }
            }
            adapt |= inside & ~outside
        }
        adapt &= ~own
        return DietProfile(contains: contains, may: may, adapt: adapt, cross: mask(crossContact),
                           approved: approved && (known || !strict))
    }

    public func profile(of d: Dish, asApproved: Bool? = nil) -> DietProfile {
        profile(of: d, leavingOut: nil, asApproved: asApproved)
    }

    /// One profile per `adaptable` entry, in record order: the dish with
    /// that entry's items taken out of `ingredients` and `sometimes`. Every
    /// other entry stays, so the classes it brings stay adaptable and fail.
    public func askProfiles(of d: Dish, asApproved: Bool? = nil) -> [DietProfile] {
        d.adaptable.indices.map { profile(of: d, leavingOut: $0, asApproved: asApproved) }
    }

    func profile(of d: Dish, leavingOut n: Int?, asApproved: Bool?) -> DietProfile {
        let gone = n.map { Set(d.adaptable[$0].remove) } ?? []
        return profile(ingredients: d.ingredients.filter { !gone.contains($0) }, mayContain: d.mayContain,
                       crossContact: d.crossContact, sometimes: (d.sometimes ?? []).filter { !gone.contains($0) },
                       cuisines: d.course == Self.drinkCourse ? [] : d.cuisines,
                       entries: d.adaptable.indices.filter { $0 != n }.map { Set(d.adaptable[$0].remove) },
                       approved: asApproved ?? d.isApproved)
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
