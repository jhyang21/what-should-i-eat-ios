import Foundation
import Testing
import DishCatalogue
@testable import DishEngine
@testable import WSIESim

/// Rules that hold by construction (spec section 7), checked over many
/// simulated sessions on the 40 fixtures and on the drafts treated as
/// approved. They hold for any answers, so the sim user's model does not
/// matter here. These were sim gates; a broken rule now fails swift test.
@Suite struct InvariantTests {
    static let drafts: Catalogue = {
        var o = SimOptions()
        o.catalogueDir = SimFixture.packageRoot.appendingPathComponent("Catalogue").path
        o.dishPaths = [SimFixture.packageRoot.appendingPathComponent("Catalogue/dishes").path]
        o.asApproved = true
        return try! o.loadCatalogue().catalogue
    }()

    static func run(_ c: Catalogue, users: Int) -> [String: Double] {
        var sim = Simulator(catalogue: c, config: .default, seed: 42)
        sim.runGuided(users: users)
        sim.runInstant(users: users / 10)
        return sim.metrics
    }

    @Test(arguments: [false, true])
    func invariantsHold(drafts: Bool) {
        let m = Self.run(drafts ? Self.drafts : SimFixture.catalogue, users: drafts ? 120 : 400)
        let cap = Double(EngineConfig.default.questionCap)
        #expect(m["questions.max"]! <= cap, "question cap")
        #expect(m["alternatives.nearDuplicatePairs"] == 0)
        #expect(m["reasons.citationsWithStrongMatch"] == 1)
        #expect(m["reasons.repeatedPhrase"] == 0)
        #expect(m["refine.strictlyBetterWhenPossible"] == 1)
        #expect(m["refine.notThisReshown"] == 0)
        #expect(m["instant.sameDishWithin3"] == 0)
        #expect(m["instant.sameFamilyWithin24h"] == 0)
    }
}

/// The quality sim is a regression trace: same seed, same bytes. The hash
/// was taken on Windows; CI on Linux checks it. If an intended engine
/// change moves it, rerun on both platforms and update it.
@Suite struct SimTraceTests {
    static let expected = "baed9b4f18053098"

    @Test func quickTraceMatchesThePinnedHash() {
        var sim = Simulator(catalogue: SimFixture.catalogue, config: .default, seed: 42)
        sim.runGuided(users: 200)
        sim.runInstant(users: 20)
        sim.runLearning(users: 20)
        let hash = Fnv.hex(Fnv.hash(sim.trace.joined(separator: "\n") + "\n"))
        #expect(hash == Self.expected)
    }
}
