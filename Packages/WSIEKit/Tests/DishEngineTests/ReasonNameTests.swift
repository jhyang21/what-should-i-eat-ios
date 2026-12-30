import DishCatalogue
@testable import DishEngine
import Foundation
import Testing

/// A reason never names a dish the current restrictions fail (spec section 5).
@Suite struct ReasonNameTests {
    let engine = Engine(catalogue: Fixture.catalogue)
    var idx: CatalogueIndex { engine.core }

    /// Expected count per file of reads that can name a dish. A new read
    /// fails until it is listed here.
    static let allowedReads = [
        "CatalogueIndex.swift": 3, "DishEngineModule.swift": 1, "Recommend.swift": 3, "Restrictions.swift": 1,
    ]

    static func reads(_ source: String, file: String) -> Int {
        let read = /\.(name|aliases|blurb|search|searchText)\b|"\{dish\}"/.wordBoundaryKind(.simple)
        return BannedTextCallTests.code(source, file: "DishEngine/" + file).lines.reduce(0) { $0 + $1.matches(of: read).count }
    }

    /// One ingredient of `dish` as a custom entry that fails it.
    func restrictions(failing dish: Int) -> RestrictionSettings? {
        idx.dishes[dish].ingredients
            .map { RestrictionSettings(custom: [$0.replacingOccurrences(of: "_", with: " ")]) }
            .first { !HardFilter($0, core: idx).allows(dish, idx) }
    }

    @Test(arguments: Refinement.Kind.allCases)
    func aRefinedDishTheRestrictionsNowFailIsNotNamed(_ kind: Refinement.Kind) throws {
        var replayed = 0
        for seed in UInt64(0)..<40 {
            let revealed = engine.startSession(context: context(seed: seed)).recommendNow()
            let named = try #require(recommendation(revealed)).primary.dish
            guard let next = refined(revealed.refining(Refinement(kind, dishId: named.id))),
                  let before = recommendation(next),
                  let settings = restrictions(failing: try #require(idx.indexById[named.id])) else { continue }
            #expect(before.primary.reason.contains(named.name) == (kind != .notThis))

            let base = SessionBase(context(seed: seed, restrictions: settings), core: idx)
            guard let again = try? Session.replay(base, next.actions), let after = recommendation(again) else { continue }
            replayed += 1
            let input = again.state.recommenderInput(again.state.posterior(base), base)
            let lead = try #require(idx.indexById[after.primary.dish.id])
            #expect(after.primary.reason == Recommender.reason(lead, input).0)
            for pick in [after.primary] + after.alternatives {
                for i in idx.dishes.indices where !base.allowed[i] {
                    #expect(!"\(pick.reason) \(pick.contrast ?? "")".contains(idx.dishes[i].name))
                }
            }
        }
        #expect(replayed > 0, "no \(kind) was replayed under restrictions that fail its dish")
    }

    /// The draft dish is refused with no restriction on it, so approval
    /// counts by itself.
    @Test func namingRefusesEveryDishNotAllowed() throws {
        let core = RecommendTests.engine(planted: "draft").core
        let base = SessionBase(context(restrictions: try #require(restrictions(failing: 0))), core: core)
        for i in core.dishes.indices {
            #expect((Recommender.naming(i, in: "{dish}", base) != nil) == base.allowed[i])
        }
        let open = SessionBase(context(), core: core)
        #expect(Recommender.naming(try #require(core.indexById["planted"]), in: "{dish}", open) == nil)
        #expect(Recommender.naming(0, in: "{dish}", open) == core.dishes[0].name)
    }

    @Test func onlyNamingReadsADishName() throws {
        let folder = BannedTextCallTests.sources("DishEngine")
        var found: [String: Int] = [:]
        for case let url as URL in try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        where url.pathExtension == "swift" {
            let name = url.lastPathComponent
            let count = Self.reads(try String(contentsOf: url, encoding: .utf8), file: name)
            if count > 0 { found[name] = count }
        }
        #expect(found == Self.allowedReads)
    }

    @Test(arguments: [
        "let name = core.dishes[star].name", "core.dishes.map(\\.name)",
        "UnicodeText.filling(t.like, \"{dish}\", with: word)", "let other = d.aliases.first",
        "let term = core.dishes[star].search.term", "core.searchText[star]", "core.dishes[star].blurb",
    ])
    func aPlantedReadIsFound(_ line: String) {
        #expect(Self.reads(line, file: "Planted.swift") == 1)
    }
}
