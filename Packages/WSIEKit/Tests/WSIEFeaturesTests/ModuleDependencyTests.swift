import DishCatalogue
import DishEngine
import Foundation
import Testing
import WSIEData
import WSIEDesign
import WSIEFeatures
import WSIEServices

extension MainActorTests {
    /// Each layer's `dependsOn` against its target's `dependencies:` in
    /// Package.swift, so one cannot change without the other; each layer uses
    /// only layers to its left in the manifest's layer line; and every
    /// `.target` in the manifest is a layer in the table below or stands
    /// apart, so a new layer cannot be left out.
    ///
    /// The manifest is read as text. It fails loudly, never silently, on a `(`
    /// in a comment inside a target, a conditional `.target(name:condition:)`
    /// dependency, or a comment that names a target before the target itself.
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
        // Targets outside the layer line: the tour's audit policy and the
        // offline evaluation, which the app never links.
        let standApart: Set<String> = ["TourAudit", "WSIESim"]
        let layers = try layerLine(in: manifest)
        #expect(modules.map(\.name) == layers, "the table lists Package.swift's layer line, in order")
        let targets = Set(manifest.matches(of: /\.target\(\s*name: "(\w+)"/).map { String($0.output.1) })
        #expect(targets == Set(layers).union(standApart), "every .target is a layer or stands apart")
        for (index, module) in modules.enumerated() {
            #expect(try targetDependencies(module.name, in: manifest) == Set(module.dependsOn), "\(module.name)")
            for used in module.dependsOn {
                let usedIndex = layers.firstIndex(of: used)
                #expect(usedIndex.map { $0 < index } == true, "\(module.name) uses \(used), not a layer to its left")
            }
        }
    }
}

/// The header comment's layer line, left to right:
/// `//   DishCatalogue ← DishEngine ← ...`.
private func layerLine(in manifest: String) throws -> [String] {
    let line = try #require(manifest.firstMatch(of: /\/\/\s*(\w+(?:\s*←\s*\w+)+)/))
    return line.output.1.split(separator: "←").map { part in String(part.filter { !$0.isWhitespace }) }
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
