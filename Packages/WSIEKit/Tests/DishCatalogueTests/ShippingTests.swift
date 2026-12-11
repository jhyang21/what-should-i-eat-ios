import Foundation
import Testing
@testable import DishCatalogue

/// What reaches the app. The app reads one merged `catalogue.json` at run
/// time; the catalogue's sources (`Catalogue/dishes`, `reviews/`, `tools/`,
/// the READMEs) and the offline evaluation never ship. These run in
/// `swift test`, so every CI build checks them.
@Suite struct ShippingTests {
    static let manifest = try! String(contentsOf: Paths.packageRoot.appendingPathComponent("Package.swift"), encoding: .utf8)

    /// Every resource declaration in Package.swift, each with the file the app
    /// reads at run time. Add a line here only for such a file.
    static let declaredResources = [#".copy("Resources/catalogue.json")"#]

    /// File names the platform writes into a resource bundle on its own.
    static let platformFiles: Set<String> = ["Info.plist", "PkgInfo", "CodeResources"]

    @Test func manifestDeclaresOnlyRunTimeResources() throws {
        let rule = /\.(copy|process|embedInCode)\("[^"]*"\)/
        let found = Self.manifest.matches(of: rule).map { String($0.output.0) }
        #expect(found == Self.declaredResources)
        // A resources list with no rule above (a glob, a variable) still counts.
        #expect(Self.manifest.components(separatedBy: "resources:").count - 1 == Self.declaredResources.count)
    }

    @Test func resourceBundleHoldsOnlyTheMergedCatalogue() throws {
        let root = Catalogue.resourceBundleURL
        let walk = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var names: [String] = []
        for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            if url.pathComponents.contains("_CodeSignature") || Self.platformFiles.contains(url.lastPathComponent) { continue }
            names.append(url.lastPathComponent)
        }
        #expect(names == ["catalogue.json"], "stray files in \(root.lastPathComponent)")
    }

    /// The sim's "treat draft as approved" switch lives in WSIESim. WSIESim
    /// is no library product, only the two CLIs and its tests depend on it,
    /// and the app links products only, so no release build can reach it.
    @Test func draftSwitchCannotReachTheApp() throws {
        let allowed: Set<String> = ["WSIESim", "wsie-sim", "wsie-safety", "WSIESimTests"]
        let lines = Self.manifest.split(whereSeparator: \.isNewline).filter { $0.contains(#""WSIESim""#) }
        #expect(lines.count == allowed.count)
        for line in lines {
            #expect(!line.contains(".library("), "\(line)")
            let name = line.firstMatch(of: /name: "([^"]+)"/).map { String($0.output.1) }
            #expect(name.map(allowed.contains) == true, "\(line)")
        }
        let app = try String(contentsOf: Paths.packageRoot.appendingPathComponent("../../project.yml"), encoding: .utf8)
        #expect(!app.contains("WSIESim"))
    }

    /// CI sweeps the drafts on every push. The bundle gate run is owed until
    /// the bundle holds an approved dish (engine-spec section 7); from then on
    /// this fails until the step is in ci.yml, so it cannot be forgotten.
    @Test func ciRunsTheSafetySweeps() throws {
        let ci = try String(contentsOf: Paths.packageRoot.appendingPathComponent("../../.github/workflows/ci.yml"),
                            encoding: .utf8)
        let lines = ci.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("run:") }
        func runs(_ command: String) -> Bool { lines.contains { $0.hasSuffix(command) } }
        #expect(runs("wsie-safety --dishes Catalogue/dishes --as-approved"))
        if try Catalogue.bundled().dishes.contains(where: \.isApproved) {
            #expect(runs("wsie-safety --gates safety-gates.json"),
                    "the bundle holds approved dishes: add the owed safety gate step to the linux job")
        }
    }
}
