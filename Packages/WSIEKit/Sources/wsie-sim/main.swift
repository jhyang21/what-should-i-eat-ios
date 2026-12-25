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
// for the same seed. Timing is kept out of the trace; --gates judges it. --config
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

var config = EngineConfig.default
if let p = options.configPath {
    do {
        config = try EngineConfig.merged(withConfig: Data(contentsOf: URL(fileURLWithPath: p)))
    } catch let e as ConfigFileError {
        print("wsie-sim: \(e)")
        exit(2)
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
// Timing stays out of `sim.metrics`, which the trace tests read, and
// joins only the gate check.
let timingMetrics = ["timing.stepMeanMs": timing.stepMean, "timing.stepMaxMs": timing.stepMax,
                     "timing.replayMaxMs": timing.replayMax]
print("  timing (1,000 dishes, \(EngineConfig.default.historyMax) history events, lowest of 3 runs per call, ms):")
for k in timingMetrics.keys.sorted() { print("  \(k) = \(FixedFormat.fixed(timingMetrics[k]!, 3))") }
print("trace fnv1a \(hash)")
print("ran in \(FixedFormat.fixed(seconds, 1)) s")

if let p = options.gatesPath {
    let failures = Gates.check(URL(fileURLWithPath: p), metrics: sim.metrics.merging(timingMetrics) { a, _ in a })
    for f in failures { print("FAIL \(f)") }
    if !failures.isEmpty { exit(1) }
    print("all gates pass")
}
