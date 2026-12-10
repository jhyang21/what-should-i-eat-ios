import DishCatalogue
import Foundation

// wsie-parity: dumps what the Swift engine does, for the Python port's
// parity checks in research/engine-next/parity/.
//
//   wsie-parity sessions --catalogue DIR --dishes DIR --out FILE [--seed N] [--count N]
//   wsie-parity diet     --catalogue DIR --dishes DIR --out FILE
//
// Both load the catalogue as `wsie-sim --dishes ... --as-approved` does:
// every dish is treated as approved.

let usage = """
    usage: wsie-parity sessions --catalogue DIR --dishes DIR --out FILE [--seed N] [--count N]
           wsie-parity diet     --catalogue DIR --dishes DIR --out FILE
    """

let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first, mode == "sessions" || mode == "diet" else {
    print(usage)
    exit(2)
}
var seed: UInt64 = 20_261_210
var count = 500
var catalogueDir = ""
var dishesDir = ""
var outPath = ""
var i = 1
while i < args.count {
    guard i + 1 < args.count else {
        print(usage)
        exit(2)
    }
    let v = args[i + 1]
    switch args[i] {
    case "--seed": seed = UInt64(v) ?? seed
    case "--count": count = Int(v) ?? count
    case "--catalogue": catalogueDir = v
    case "--dishes": dishesDir = v
    case "--out": outPath = v
    default:
        print(usage)
        exit(2)
    }
    i += 2
}
guard !catalogueDir.isEmpty, !dishesDir.isEmpty, !outPath.isEmpty else {
    print(usage)
    exit(2)
}

var catalogue: Catalogue
do {
    catalogue = try Catalogue.load(vocabulary: URL(fileURLWithPath: catalogueDir),
                                   dishes: [URL(fileURLWithPath: dishesDir)], ship: false)
} catch {
    print("wsie-parity: \(error)")
    exit(2)
}
catalogue = Catalogue(vocabulary: catalogue.vocabulary, dishes: catalogue.dishes.map { $0.approvedForSim() })

let dumper = Dumper(catalogue: catalogue)
let lines = [dumper.header(mode: mode, seed: seed)]
    + (mode == "diet" ? dumper.diet() : dumper.sessions(seed: seed, count: count))
do {
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: outPath))
} catch {
    print("wsie-parity: cannot write \(outPath): \(error)")
    exit(2)
}
print("wsie-parity \(mode): \(lines.count - 1) records, \(catalogue.dishes.count) dishes -> \(outPath)")
