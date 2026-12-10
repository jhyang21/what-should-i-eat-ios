import DishCatalogue
import Foundation

// catalogue-lint: checks dish files against the vocabulary (spec section 1)
// and, with --merge, writes the one catalogue.json resource.
//
//   catalogue-lint [--catalogue DIR] [--ship] [--coverage] [paths...]
//   catalogue-lint [--catalogue DIR] --merge [OUT]
//
// DIR defaults to ./Catalogue; paths default to DIR/dishes. --merge writes
// nothing if any dish fails the lint, and ships approved dishes only. OUT
// defaults to Sources/DishCatalogue/Resources/catalogue.json.

let usage = """
    usage: catalogue-lint [--catalogue DIR] [--ship] [--coverage] [paths...]
           catalogue-lint [--catalogue DIR] --merge [OUT]
    """

let args = Array(CommandLine.arguments.dropFirst())
var catalogueDir = "Catalogue"
var ship = false
var coverage = false
var merge: String?
var paths: [String] = []

var i = 0
while i < args.count {
    let a = args[i]
    switch a {
    case "--catalogue":
        i += 1
        guard i < args.count else { print(usage); exit(2) }
        catalogueDir = args[i]
    case "--ship": ship = true
    case "--coverage": coverage = true
    case "--merge":
        merge = "Sources/DishCatalogue/Resources/catalogue.json"
        if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
            i += 1
            merge = args[i]
        }
    case "-h", "--help": print(usage); exit(0)
    default:
        if a.hasPrefix("--") { print(usage); exit(2) }
        paths.append(a)
    }
    i += 1
}

let dir = URL(fileURLWithPath: catalogueDir)
let lintVocab: LintVocabulary
do {
    lintVocab = try LintVocabulary.load(directory: dir)
} catch {
    print("catalogue-lint: \(error)")
    exit(2)
}
let linter = CatalogueLinter(lintVocab)

var urls = paths.map { URL(fileURLWithPath: $0) }
if urls.isEmpty {
    let d = dir.appendingPathComponent("dishes")
    if FileManager.default.fileExists(atPath: d.path) { urls = [d] }
}

let report = linter.run(paths: urls, ship: ship)
for issue in report.issues { print(issue.line) }
let errors = report.errors.count

if let out = merge {
    guard errors == 0 else {
        print("\(report.dishes.count) dishes, \(errors) errors; nothing written")
        exit(1)
    }
    do {
        let (cat, drafts) = try Catalogue.merge(vocabulary: dir, dishes: urls)
        let url = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try cat.encoded().write(to: url)
        print("wrote \(out): \(cat.dishes.count) dishes; \(drafts) drafts left out")
        exit(0)
    } catch {
        print("catalogue-lint: \(error)")
        exit(1)
    }
}

var fails = 0
if coverage && errors > 0 {
    print("coverage: skipped until the errors above are fixed")
} else if coverage {
    let dec = JSONDecoder()
    let dishes = report.dishes.compactMap { try? dec.decode(Dish.self, from: Data($0.value.serialized().utf8)) }
    fails = linter.coverage(dishes) { print($0) }
}
print("\(report.dishes.count) dishes, \(errors) errors")
exit(errors > 0 || fails > 0 ? 1 : 0)
