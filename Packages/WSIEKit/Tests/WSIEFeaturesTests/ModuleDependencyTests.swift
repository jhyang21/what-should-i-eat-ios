import DishCatalogue
import DishEngine
import Foundation
import StrictJSON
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
            (StrictJSONModule.name, []),
            (DishCatalogueModule.name, DishCatalogueModule.dependsOn),
            (DishEngineModule.name, DishEngineModule.dependsOn),
            (WSIEDataModule.name, WSIEDataModule.dependsOn),
            (WSIEServicesModule.name, WSIEServicesModule.dependsOn),
            (WSIEDesignModule.name, []),
            (WSIEFeaturesModule.name, WSIEFeaturesModule.dependsOn),
        ]
        let manifest = try packageManifest()
        // Targets outside the layer line: the tour's audit policy and the
        // offline evaluation, which the app never links.
        let standApart: [String: Set<String>] = [
            "TourAudit": ["StrictJSON"],
            "WSIESim": ["StrictJSON", "DishCatalogue", "DishEngine"],
        ]
        let layers = try layerLine(in: manifest)
        #expect(modules.map(\.name) == layers, "the table lists Package.swift's layer line, in order")
        let targets = Set(manifest.matches(of: /\.target\(\s*name: "(\w+)"/).map { String($0.output.1) })
        #expect(targets == Set(layers).union(standApart.keys), "every .target is a layer or stands apart")
        for (name, dependsOn) in standApart {
            #expect(try targetDependencies(name, in: manifest) == dependsOn, "\(name)")
        }
        for (index, module) in modules.enumerated() {
            #expect(try targetDependencies(module.name, in: manifest) == Set(module.dependsOn), "\(module.name)")
            for used in module.dependsOn {
                let usedIndex = layers.firstIndex(of: used)
                #expect(usedIndex.map { $0 < index } == true, "\(module.name) uses \(used), not a layer to its left")
            }
        }
    }
}

/// `StrictJSON` imports Foundation only. The other Foundation-only targets
/// import Foundation and the targets they declare, so `TourAudit`, which
/// declares only `StrictJSON`, never imports `DishCatalogue`.
@Test(arguments: ["StrictJSON", "DishCatalogue", "DishEngine", "TourAudit", "WSIESim"])
nonisolated func aFoundationOnlyTargetImportsOnlyWhatItDeclares(target: String) throws {
    let allowed = try targetDependencies(target, in: packageManifest()).union(["Foundation"])
    let folder = packageRoot.appendingPathComponent("Sources/" + target)
    let names = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
    let files = names.filter { $0.hasSuffix(".swift") }
    #expect(!files.isEmpty, "\(target) has no Swift files")
    for file in files {
        let found = imports(in: try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8))
        #expect(found.isSubset(of: allowed), "\(target)/\(file) imports \(found.subtracting(allowed).sorted())")
    }
}

@Test nonisolated func everyFormOfImportIsRead() {
    let source = """
        import A
        @testable import B
        @_spi(Test) public import C
        package import struct D.Part
        #if canImport(E)
            import E.Sub
        #endif
        import F; import G
        // import H
        """
    #expect(imports(in: source) == ["A", "B", "C", "D", "E", "F", "G"])
}

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func packageManifest() throws -> String {
    try String(contentsOf: packageRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
}

/// The modules that `source` imports, comment lines left out.
private func imports(in source: String) -> Set<String> {
    let code = source.split(whereSeparator: \.isNewline).filter { !$0.drop(while: \.isWhitespace).starts(with: "//") }
    let form = /\bimport\s+(?:(?:struct|class|enum|protocol|typealias|func|let|var|actor)\s+)?(\w+)/
    return Set(code.flatMap { $0.matches(of: form) }.map { String($0.output.1) })
}

/// The header comment's layer line, left to right:
/// `//   StrictJSON ← DishCatalogue ← DishEngine ← ...`.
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
