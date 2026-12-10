import DishCatalogue
@_spi(Simulation) import DishEngine
import Foundation

// wsie-sim: the offline evaluation (spec section 7).
//
//   wsie-sim [--seed N] [--users N] [--catalogue DIR] [--dishes PATH...]
//            [--trace FILE] [--thresholds FILE] [--quick] [--as-approved]
//
// Without --dishes it runs on the bundled catalogue.json. --as-approved
// treats draft dishes as reviewed, so the restriction sweep can judge them
// by their ingredients; it changes nothing that ships. The trace holds
// every simulated choice; its FNV-1a hash must match across platforms for
// the same seed. Timing is printed but kept out of the trace.

let usage = """
    usage: wsie-sim [--seed N] [--users N] [--catalogue DIR] [--dishes PATH...]
                    [--trace FILE] [--thresholds FILE] [--quick] [--as-approved]
    """

let args = Array(CommandLine.arguments.dropFirst())
var seed: UInt64 = 42
var users = 2000
var catalogueDir = "Catalogue"
var dishPaths: [String] = []
var tracePath: String?
var thresholdsPath: String?
var quick = false
var asApproved = false

func value(_ i: inout Int) -> String {
    i += 1
    guard i < args.count else {
        print(usage)
        exit(2)
    }
    return args[i]
}

var i = 0
while i < args.count {
    switch args[i] {
    case "--seed": seed = UInt64(value(&i)) ?? 42
    case "--users": users = Int(value(&i)) ?? 2000
    case "--catalogue": catalogueDir = value(&i)
    case "--dishes":
        while i + 1 < args.count, !args[i + 1].hasPrefix("--") {
            i += 1
            dishPaths.append(args[i])
        }
    case "--trace": tracePath = value(&i)
    case "--thresholds": thresholdsPath = value(&i)
    case "--quick": quick = true
    case "--as-approved": asApproved = true
    case "-h", "--help":
        print(usage)
        exit(0)
    default:
        print(usage)
        exit(2)
    }
    i += 1
}

var catalogue: Catalogue
do {
    if dishPaths.isEmpty {
        catalogue = try Catalogue.bundled()
    } else {
        catalogue = try Catalogue.load(vocabulary: URL(fileURLWithPath: catalogueDir),
                                       dishes: dishPaths.map { URL(fileURLWithPath: $0) }, ship: false)
    }
} catch {
    print("wsie-sim: \(error)")
    exit(2)
}

if asApproved {
    catalogue = Catalogue(vocabulary: catalogue.vocabulary, dishes: catalogue.dishes.map { $0.approvedForSim() })
}

var sim = Simulator(catalogue: catalogue, config: EngineConfig(), seed: seed)
let started = Date()
sim.runGuided(users: quick ? users / 10 : users)
sim.runSweep(every: quick ? 16 : 1)
sim.runInstant(users: quick ? 20 : 200)
sim.runLearning(users: quick ? 20 : 200)
let timing = Timing.run(catalogue, seed: seed, sessions: quick ? 20 : 100)
let seconds = Date().timeIntervalSince(started)

let trace = sim.trace.joined(separator: "\n") + "\n"
let hash = Fnv.hex(Fnv.hash(trace))
if let p = tracePath {
    do {
        try Data(trace.utf8).write(to: URL(fileURLWithPath: p))
    } catch {
        print("wsie-sim: cannot write trace: \(error)")
        exit(2)
    }
}

print("wsie-sim seed \(seed), \(catalogue.dishes.count) dishes, \(sim.trace.count) trace lines")
for k in sim.metrics.keys.sorted() { print("  \(k) = \(FixedFormat.fixed(sim.metrics[k]!, 4))") }
print("  timing.stepMeanMs = \(FixedFormat.fixed(timing.mean, 3)) (1,000 dishes)")
print("  timing.stepMaxMs = \(FixedFormat.fixed(timing.max, 3))")
print("trace fnv1a \(hash)")
print("ran in \(FixedFormat.fixed(seconds, 1)) s")

if let p = thresholdsPath {
    let failures = Gates.check(URL(fileURLWithPath: p), metrics: sim.metrics, timing: timing)
    for f in failures { print("FAIL \(f)") }
    if !failures.isEmpty { exit(1) }
    print("all gates pass")
}
