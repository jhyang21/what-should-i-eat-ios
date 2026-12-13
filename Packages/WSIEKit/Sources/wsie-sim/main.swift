import DishCatalogue
import DishEngine
import Foundation
import WSIESim

// wsie-sim: the quality run (spec section 7). A regression trace and a
// determinism check; restriction safety is `wsie-safety`.
//
// Without --dishes it runs on the bundled catalogue.json. --as-approved
// treats draft dishes as reviewed; it changes nothing that ships. The trace
// holds every simulated choice; its FNV-1a hash must match across platforms
// for the same seed. Timing is printed but kept out of the trace. --config
// reads a JSON object of EngineConfig fields that replace the defaults, for
// tuning sweeps; --gates judges the defaults only, so the two do not mix.

let options: SimOptions
do {
    options = try SimOptions.parse(Array(CommandLine.arguments.dropFirst()), for: .quality)
} catch {
    print("wsie-sim: \(error.message)\n\(SimCommand.quality.usage)")
    exit(2)
}
if options.help {
    print(SimCommand.quality.usage)
    exit(0)
}

let catalogue: Catalogue
do {
    catalogue = try options.loadCatalogue().catalogue
} catch {
    print("wsie-sim: \(error)")
    exit(2)
}

/// The defaults with the fields in `path` replaced. The merge reads and
/// writes through `JSONValue`, which keeps every value's scalars. Keys, at
/// every depth, become `[String: Any]` keys, which compare canonically, so
/// a key could merge with another or name one it does not spell. The check
/// below refuses any key outside ASCII (`firstNonASCIIKey`), and `JSONValue`
/// refuses two keys with the same scalars, so no key is lost or changed.
func loadConfig(_ path: String) throws -> EngineConfig {
    let base = try JSONValue.parse(JSONEncoder().encode(EngineConfig.default)).plain
    let file = try JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: path)))
    if let k = file.firstNonASCIIKey {
        print("wsie-sim: config keys are ASCII: \(k)")
        exit(2)
    }
    let patch = file.plain
    guard var merged = base as? [String: Any], let changes = patch as? [String: Any] else {
        throw CocoaError(.coderReadCorrupt)
    }
    for k in changes.keys.sorted() {
        // `epsilon` is nil by default, so the encoder leaves it out.
        guard merged[k] != nil || k == "epsilon" else {
            print("wsie-sim: unknown config field \(k)")
            exit(2)
        }
        merged[k] = changes[k]
    }
    return try JSONDecoder().decode(EngineConfig.self, from: Data(JSONValue(plain: merged).serialized().utf8))
}

var config = EngineConfig.default
if let p = options.configPath {
    do {
        config = try loadConfig(p)
    } catch {
        print("wsie-sim: cannot read config: \(error)")
        exit(2)
    }
}

let users = options.users
var sim: Simulator
do {
    sim = try Simulator(catalogue: catalogue, config: config, seed: options.seed)
} catch {
    print("wsie-sim: \(error)")
    exit(2)
}
let started = Date()
sim.runGuided(users: options.quick ? users / 10 : users)
sim.runInstant(users: options.quick ? 20 : 200)
sim.runLearning(users: options.quick ? 20 : 200)
let timing = Timing.run(catalogue, seed: options.seed, sessions: options.quick ? 20 : 100)
let seconds = Date().timeIntervalSince(started)

let trace = sim.trace.joined(separator: "\n") + "\n"
let hash = Fnv.hex(Fnv.hash(trace))
if let p = options.tracePath {
    do {
        try Data(trace.utf8).write(to: URL(fileURLWithPath: p))
    } catch {
        print("wsie-sim: cannot write trace: \(error)")
        exit(2)
    }
}

print("wsie-sim seed \(options.seed), \(catalogue.dishes.count) dishes, \(sim.trace.count) trace lines")
for k in sim.metrics.keys.sorted() { print("  \(k) = \(FixedFormat.fixed(sim.metrics[k]!, 4))") }
print("  timing.stepMeanMs = \(FixedFormat.fixed(timing.mean, 3)) (1,000 dishes)")
print("  timing.stepMaxMs = \(FixedFormat.fixed(timing.max, 3))")
print("trace fnv1a \(hash)")
print("ran in \(FixedFormat.fixed(seconds, 1)) s")

if let p = options.gatesPath {
    let failures = Gates.check(URL(fileURLWithPath: p), metrics: sim.metrics)
    for f in failures { print("FAIL \(f)") }
    if !failures.isEmpty { exit(1) }
    print("all gates pass")
}
