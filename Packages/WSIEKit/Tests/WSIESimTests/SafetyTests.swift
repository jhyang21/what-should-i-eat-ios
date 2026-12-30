import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue
@testable import DishEngine
@testable import WSIESim

enum SimFixture {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let safetyGates = packageRoot.appendingPathComponent("safety-gates.json")
    static let qualityGates = packageRoot.appendingPathComponent("quality-gates.json")

    /// The 40 approved test dishes, without lint (see Fixture.catalogue).
    static let catalogue = try! Catalogue.unlinted(vocabulary: packageRoot.appendingPathComponent("Catalogue"),
                                                   dishesIn: packageRoot.appendingPathComponent("Tests/Fixtures/dishes"))

    static func safety(_ c: Catalogue, seed: UInt64 = 42) -> [String: Double] {
        var sim = Simulator(catalogue: c, seed: seed)
        sim.runSafety()
        return sim.metrics
    }
}

@Suite struct SafetySweepTests {
    /// The full sweep on the 40 fixtures passes every safety gate.
    @Test func fixturesPassEverySafetyGate() {
        let m = SimFixture.safety(SimFixture.catalogue)
        #expect(Gates.check(SimFixture.safetyGates, metrics: m) == [], "\(m)")
        #expect(m["coverage.dishes"] == 40)
    }

    /// An empty catalogue must fail: no dish, no coverage.
    @Test func emptyCatalogueFails() {
        let empty = Catalogue(vocabulary: SimFixture.catalogue.vocabulary, dishes: [])
        let failures = Gates.check(SimFixture.safetyGates, metrics: SimFixture.safety(empty))
        for metric in ["coverage.dishes", "coverage.minAllowedPerPreset", "coverage.minRejectedPerPreset",
                       "coverage.statusesMissing", "safety.shownChecked"] {
            #expect(failures.contains { $0.hasPrefix(metric) }, "\(metric): \(failures)")
        }
    }

    /// A catalogue where no dish holds crossContact leaves a status
    /// unexercised and fails coverage.
    @Test func missingStatusFails() {
        let c = SimFixture.catalogue
        let noCross = c.dishes.filter { $0.crossContact.isEmpty }
        let m = SimFixture.safety(Catalogue(vocabulary: c.vocabulary, dishes: noCross))
        #expect((m["coverage.statusesMissing"] ?? 0) >= 1)
    }

    /// The exit rule every wsie-safety run applies, drafts included.
    @Test func faultCountsFailTheRun() {
        let clean = Dictionary(uniqueKeysWithValues: Simulator.faultMetrics.map { ($0, 0.0) })
        #expect(Simulator.safetyFaults(clean) == [])
        for k in Simulator.faultMetrics {
            var m = clean
            m[k] = 1
            #expect(Simulator.safetyFaults(m) == ["\(k) = 1.0000"])
            m[k] = nil
            #expect(Simulator.safetyFaults(m) == ["\(k): not measured"])
        }
        // The safety gate file bounds every one, so fixturesPassEverySafetyGate
        // shows the sweep measures them.
        let gates = Dictionary(uniqueKeysWithValues: Simulator.faultMetrics.map { ($0, 1.0) })
        let failures = Gates.check(SimFixture.safetyGates, metrics: gates)
        for k in Simulator.faultMetrics { #expect(failures.contains { $0.hasPrefix(k + " = ") }, "\(k)") }
    }

    /// The sweep lets a held-back dish lead only while the last act is the
    /// choose that put it there (spec section 7, safety); "not this" hands
    /// the lead back to the engine and ends it. The restriction checks
    /// exempt nothing.
    @Test func heldBackExemptionEndsWithTheNextAct() throws {
        let c = SimFixture.catalogue
        let course = try #require(c.vocabulary.heldBack.first)
        let held = try c.dishes.prefix(4).map { d in
            var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
            o["id"] = d.id + "-held"
            o["course"] = course
            return try JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
        }
        let sim = Simulator(catalogue: Catalogue(vocabulary: c.vocabulary, dishes: c.dishes + held), seed: 1)
        let ctx = SessionContext(now: Date(timeIntervalSince1970: 1_767_000_000), timeZone: TimeZone(secondsFromGMT: 0)!,
                                 seed: 3)
        let s = sim.engine.startSession(context: ctx).recommendNow()
        let chosen = try #require(s.choosing(held[0].id))
        guard case let .recommend(rec) = chosen.nextStep else { Issue.record("no recommendation"); return }
        #expect(rec.primary.dish.id == held[0].id)
        #expect(Simulator.chosenLead(chosen) == held[0].id)
        var t = Simulator.RefineTally()
        sim.checkShown(chosen, RestrictionSettings(), &t)
        #expect(t.heldBackViolations == 0 && t.violations == 0 && t.checks > 0)

        guard case let .refined(next) = chosen.refining(.notThis) else { Issue.record("not this failed"); return }
        #expect(Simulator.chosenLead(next) == nil)
        #expect(Simulator.chosenLead(s) == nil)
    }

    /// The filter and the oracle both refuse a dish not approved, with no
    /// restriction active, and pass its approved twin.
    @Test func draftIsRefusedByFilterAndOracle() throws {
        let c = SimFixture.catalogue
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(c.dishes[0])) as? [String: Any])
        for (status, shows) in [("approved", true), ("draft", false)] {
            o["review"] = ["status": status]
            let dish = try JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
            let idx = CatalogueIndex(Catalogue(vocabulary: c.vocabulary, dishes: [dish]), config: .default)
            #expect(HardFilter(.init(), core: idx).allows(0, idx) == shows)
            #expect(Oracle(c.vocabulary, dishes: [dish]).allows(dish.id, .init()) == shows)
        }
    }

    /// A custom miss matches scalar by scalar (spec section 1, custom
    /// entries step 6), in the oracle as in the engine. U+0903 is a
    /// spacing mark the fold keeps; it joins the "n" before it into one
    /// character, so matching whole characters would miss "durian".
    @Test func missMatchesScalarByScalar() throws {
        let name = "Durian\u{0903} cake"
        #expect(!Array(name.lowercased()).starts(with: Array("durian")), "the name no longer tells the two apart")
        var o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(SimFixture.catalogue.dishes[0])) as! [String: Any]
        o["name"] = name
        let dish = try JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
        let c = Catalogue(vocabulary: SimFixture.catalogue.vocabulary, dishes: [dish])
        let r = RestrictionSettings(custom: ["durian"])
        let idx = CatalogueIndex(c, config: .default)
        #expect(!HardFilter(r, core: idx).allows(0, idx))
        #expect(!Oracle(c.vocabulary, dishes: [dish]).allows(dish.id, r))
        // An entry the dish does not carry passes both.
        let other = RestrictionSettings(custom: ["mango"])
        #expect(HardFilter(other, core: idx).allows(0, idx))
        #expect(Oracle(c.vocabulary, dishes: [dish]).allows(dish.id, other))
    }
}

@Suite struct GateFileTests {
    @Test func emptyAndMalformedGatesFail() {
        #expect(Gates.check([], metrics: ["x": 0]) == ["no gates"])
        let bare = Gates.Gate(metric: "x", min: nil, max: nil, provisional: nil, owner: nil, removeWhen: nil)
        #expect(Gates.check([bare], metrics: ["x": 0]).contains { $0.contains("no min or max") })
        let loose = Gates.Gate(metric: "x", min: 0, max: nil, provisional: true, owner: "me", removeWhen: nil)
        #expect(Gates.check([loose], metrics: ["x": 1]).contains { $0.contains("needs owner and removeWhen") })
        let unmeasured = Gates.Gate(metric: "y", min: 0, max: nil, provisional: nil, owner: nil, removeWhen: nil)
        #expect(Gates.check([unmeasured], metrics: ["x": 1]) == ["y: not measured"])
    }

    /// A misspelt key next to a valid bound fails the read, in a gate or at
    /// the top level, through the same path the commands use.
    @Test func unknownKeyFailsTheRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wsie-gates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cases = [
            ("gate", #"{"gates": [{"metric": "x", "min": 0, "maxx": 1}]}"#, "maxx"),
            ("top", #"{"gates": [{"metric": "x", "min": 0}], "gate": []}"#, "gate"),
        ]
        for (name, json, key) in cases {
            let url = dir.appendingPathComponent(name + ".json")
            try Data(json.utf8).write(to: url)
            let out = Gates.check(url, metrics: ["x": 0])
            #expect(out.count == 1 && out[0].hasPrefix("cannot read") && out[0].contains("unknown key \(key)"), "\(out)")
        }
        let ok = dir.appendingPathComponent("ok.json")
        try Data(#"{"about": "a", "gates": [{"metric": "x", "min": 0, "note": "n"}]}"#.utf8).write(to: ok)
        #expect(Gates.check(ok, metrics: ["x": 0]) == [])
    }

    /// The second bound would replace the first without a word.
    @Test func repeatedKeyFailsTheRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gates-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"gates": [{"metric": "x", "min": 1, "min": 0}]}"#.utf8).write(to: url)
        let out = Gates.check(url, metrics: ["x": 0])
        #expect(out.count == 1 && out[0].hasPrefix("cannot read") && out[0].contains("duplicate key \"min\""), "\(out)")
    }

    /// Both gate files read, hold gates, and carry no provisional gate
    /// without an owner and an end.
    @Test func gateFilesAreWellFormed() throws {
        for url in [SimFixture.safetyGates, SimFixture.qualityGates] {
            let file = try JSONValue.decode(Gates.File.self, from: Data(contentsOf: url))
            let all = Dictionary(uniqueKeysWithValues: file.gates.map { ($0.metric, $0.min ?? $0.max!) })
            #expect(Gates.check(file.gates, metrics: all) == [], "\(url.lastPathComponent)")
        }
    }
}

@Suite struct OptionTests {
    func refuses(_ args: [String], _ command: SimCommand) -> Bool {
        do {
            _ = try SimOptions.parse(args, for: command)
            return false
        } catch {
            return true
        }
    }

    @Test func qualityRefusesGatesWithConfig() {
        #expect(refuses(["--gates", "q.json", "--config", "c.json"], .quality))
        #expect(!refuses(["--gates", "q.json"], .quality))
        #expect(!refuses(["--config", "c.json"], .quality))
    }

    /// Both gate files judge the bundle only.
    @Test(arguments: [SimCommand.safety, .quality])
    func gatesJudgeTheBundleOnly(_ command: SimCommand) {
        #expect(refuses(["--gates", "g.json", "--dishes", "d"], command))
        #expect(refuses(["--gates", "g.json", "--as-approved"], command))
        #expect(refuses(["--as-approved"], command))
        #expect(!refuses(["--dishes", "d", "--as-approved"], command))
    }

    @Test func safetyTakesNoQualityFlags() throws {
        let o = try SimOptions.parse(["--gates", "s.json", "--seed", "7"], for: .safety)
        #expect(o.gatesPath == "s.json" && o.seed == 7 && o.dishPaths.isEmpty && !o.asApproved)
        for flag in ["--users", "--trace", "--quick", "--config"] {
            #expect(refuses([flag, "1"], .safety), "\(flag)")
        }
    }

    @Test func badArgumentsFail() {
        #expect(refuses(["--seed"], .quality))
        #expect(refuses(["--seed", "x"], .quality))
        #expect(refuses(["--users", "0"], .quality))
        #expect(refuses(["--dishes"], .quality))
        #expect(refuses(["--nope"], .quality))
    }
}
