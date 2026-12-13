import DishCatalogue
import DishEngine
import Foundation
import Testing
import WSIEData
import WSIEDesign
import WSIEFeatures
import WSIEServices

/// Each layer's `dependsOn` against its target's `dependencies:` in
/// Package.swift, so one cannot change without the other. The list below
/// is kept by hand: a new layer with a `*Module` enum goes in it.
@MainActor
@Test func dependsOnMatchesThePackageManifest() throws {
    let modules: [(name: String, dependsOn: [String])] = [
        (DishCatalogueModule.name, []),
        (DishEngineModule.name, DishEngineModule.dependsOn),
        (WSIEDataModule.name, WSIEDataModule.dependsOn),
        (WSIEServicesModule.name, WSIEServicesModule.dependsOn),
        (WSIEDesignModule.name, []),
        (WSIEFeaturesModule.name, WSIEFeaturesModule.dependsOn),
    ]
    let manifest = try String(
        contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Package.swift"),
        encoding: .utf8
    )
    for module in modules {
        #expect(try targetDependencies(module.name, in: manifest) == Set(module.dependsOn), "\(module.name)")
    }
}

/// The local targets in the `dependencies:` list of target `name`; another
/// package's `.product(...)` is left out.
private func targetDependencies(_ name: String, in manifest: String) throws -> Set<String> {
    let start = try #require(manifest.firstMatch(of: try Regex(#"\.target\(\s*name: ""# + name + "\"")))
    var depth = 1
    var end = start.range.upperBound
    while depth > 0, end < manifest.endIndex {
        if manifest[end] == "(" { depth += 1 }
        if manifest[end] == ")" { depth -= 1 }
        end = manifest.index(after: end)
    }
    try #require(depth == 0, "unbalanced .target( for \(name)")
    let args = String(manifest[start.range.upperBound..<end]).replacing(/\.product\([^)]*\)/, with: "")
    guard let list = args.firstMatch(of: /dependencies:\s*\[([^\]]*)\]/) else { return [] }
    return Set(list.output.1.matches(of: /"([^"]+)"/).map { String($0.output.1) })
}
