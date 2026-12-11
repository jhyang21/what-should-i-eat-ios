import DishCatalogue
import DishEngine
import Foundation
import WSIESim

// wsie-safety: the restriction sweep (spec section 7, safety).
//
// Without --dishes it checks the bundled catalogue.json, the bytes that
// ship, and prints their FNV-1a hash. --gates judges only those bytes, so it
// refuses --dishes and --as-approved. With --dishes it sweeps linted dish
// files for exploration; --as-approved treats drafts as reviewed there.
// Every form exits 1 on a fault count above 0 (Simulator.safetyFaults).

let options: SimOptions
do {
    options = try SimOptions.parse(Array(CommandLine.arguments.dropFirst()), for: .safety)
} catch {
    print("wsie-safety: \(error.message)\n\(SimCommand.safety.usage)")
    exit(2)
}
if options.help {
    print(SimCommand.safety.usage)
    exit(0)
}

let loaded: (catalogue: Catalogue, bundleHash: String?)
do {
    loaded = try options.loadCatalogue()
} catch {
    print("wsie-safety: \(error)")
    exit(2)
}

var sim = Simulator(catalogue: loaded.catalogue, config: .default, seed: options.seed)
let started = Date()
sim.runSafety()
let seconds = Date().timeIntervalSince(started)

let source = loaded.bundleHash.map { "bundled catalogue.json fnv1a \($0)" } ?? options.dishPaths.joined(separator: " ")
print("wsie-safety seed \(options.seed), \(loaded.catalogue.dishes.count) dishes from \(source)")
for k in sim.metrics.keys.sorted() { print("  \(k) = \(FixedFormat.fixed(sim.metrics[k]!, 4))") }
print("trace fnv1a \(Fnv.hex(Fnv.hash(sim.trace.joined(separator: "\n") + "\n")))")
print("ran in \(FixedFormat.fixed(seconds, 1)) s")

let faults = Simulator.safetyFaults(sim.metrics)
for f in faults { print("FAULT \(f)") }

if let p = options.gatesPath {
    let failures = Gates.check(URL(fileURLWithPath: p), metrics: sim.metrics)
    for f in failures { print("FAIL \(f)") }
    if !failures.isEmpty { exit(1) }
    print("all gates pass")
}
if !faults.isEmpty { exit(1) }
