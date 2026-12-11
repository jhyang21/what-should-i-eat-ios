import Foundation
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
        var sim = Simulator(catalogue: c, config: .default, seed: seed)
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
        let noCross = c.dishes.filter { ($0.crossContact ?? []).isEmpty }
        let m = SimFixture.safety(Catalogue(vocabulary: c.vocabulary, dishes: noCross))
        #expect((m["coverage.statusesMissing"] ?? 0) >= 1)
    }

    /// The safety gate judges the bytes that ship. While the bundle holds
    /// no approved dish the gate fails by design, so the test is off.
    /// `bundleIsStillEmpty` fails the day dishes ship, which forces this
    /// test back on. Owner: the engine branch; remove the `.disabled` when
    /// the first approved bundle is merged.
    @Test(.disabled("the bundle holds no approved dish yet; see bundleIsStillEmpty"))
    func bundlePassesEverySafetyGate() throws {
        let m = SimFixture.safety(try SimOptions().loadCatalogue().catalogue)
        #expect(Gates.check(SimFixture.safetyGates, metrics: m) == [])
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
        // The safety gate file bounds all four, so fixturesPassEverySafetyGate
        // shows the sweep measures them.
        let gates = Dictionary(uniqueKeysWithValues: Simulator.faultMetrics.map { ($0, 1.0) })
        let failures = Gates.check(SimFixture.safetyGates, metrics: gates)
        for k in Simulator.faultMetrics { #expect(failures.contains { $0.hasPrefix(k + " = ") }, "\(k)") }
    }

    @Test func bundleIsStillEmpty() throws {
        let n = try Catalogue.bundled().dishes.count
        #expect(n == 0, "the bundle now ships \(n) dishes: enable bundlePassesEverySafetyGate")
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

    /// Both gate files read, hold gates, and carry no provisional gate
    /// without an owner and an end.
    @Test func gateFilesAreWellFormed() throws {
        for url in [SimFixture.safetyGates, SimFixture.qualityGates] {
            let file = try JSONDecoder().decode(Gates.File.self, from: Data(contentsOf: url))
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
