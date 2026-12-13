import DishCatalogue
import DishEngine
import Foundation

/// The two evaluation commands (spec section 7). Safety and quality keep
/// separate gate files so a quality change can never move a safety gate.
public enum SimCommand: Sendable {
    /// `wsie-safety`: the restriction sweep.
    case safety
    /// `wsie-sim`: the quality run, kept as a regression trace and a
    /// determinism check.
    case quality

    public var usage: String {
        switch self {
        case .safety:
            return """
                usage: wsie-safety [--seed N] [--gates FILE]
                       wsie-safety [--seed N] [--catalogue DIR] --dishes PATH... [--as-approved]
                """
        case .quality:
            return """
                usage: wsie-sim [--seed N] [--users N] [--catalogue DIR] [--dishes PATH...]
                                [--trace FILE] [--gates FILE] [--quick] [--as-approved]
                                [--config FILE]
                """
        }
    }
}

public struct UsageError: Error, Sendable {
    public let message: String
}

/// Parsed command-line options. Parsing throws instead of exiting, so tests
/// can check every refusal.
public struct SimOptions: Sendable {
    public var seed: UInt64 = 42
    public var users = 2000
    public var catalogueDir = "Catalogue"
    public var dishPaths: [String] = []
    public var tracePath: String?
    public var gatesPath: String?
    public var quick = false
    public var asApproved = false
    public var configPath: String?
    public var help = false

    public init() {}

    public static func parse(_ args: [String], for command: SimCommand) throws(UsageError) -> SimOptions {
        var o = SimOptions()
        var i = 0
        func value() throws(UsageError) -> String {
            i += 1
            guard i < args.count else { throw UsageError(message: "\(args[i - 1]) needs a value") }
            return args[i]
        }
        func number<T: FixedWidthInteger>(_: T.Type, min: T) throws(UsageError) -> T {
            let v = try value()
            guard let n = T(v), n >= min else { throw UsageError(message: "\(args[i - 1]) needs a whole number from \(min), got \(v)") }
            return n
        }
        let qualityOnly: Set = ["--users", "--trace", "--quick", "--config"]
        while i < args.count {
            let a = args[i]
            if command == .safety && qualityOnly.contains(a) {
                throw UsageError(message: "wsie-safety does not take \(a)")
            }
            switch a {
            case "--seed": o.seed = try number(UInt64.self, min: 0)
            case "--users": o.users = try number(Int.self, min: 1)
            case "--catalogue": o.catalogueDir = try value()
            case "--dishes":
                while i + 1 < args.count, !UnicodeText.hasPrefix(args[i + 1], "--") {
                    i += 1
                    o.dishPaths.append(args[i])
                }
                if o.dishPaths.isEmpty { throw UsageError(message: "--dishes needs at least one path") }
            case "--trace": o.tracePath = try value()
            case "--gates": o.gatesPath = try value()
            case "--quick": o.quick = true
            case "--as-approved": o.asApproved = true
            case "--config": o.configPath = try value()
            case "-h", "--help": o.help = true
            default: throw UsageError(message: "unknown argument \(a)")
            }
            i += 1
        }
        // Both gate files judge the bytes that ship: no other dishes, no
        // drafts passed off as reviewed, and no tuned config. On the test
        // fixtures the numbers are a trace, not a verdict.
        if o.gatesPath != nil && (!o.dishPaths.isEmpty || o.asApproved) {
            throw UsageError(message: "--gates judges the bundled catalogue; drop --dishes and --as-approved")
        }
        if o.gatesPath != nil && o.configPath != nil {
            throw UsageError(message: "--gates judges the default config; drop --config")
        }
        if o.asApproved && o.dishPaths.isEmpty {
            throw UsageError(message: "--as-approved needs --dishes; the bundle holds approved dishes only")
        }
        return o
    }

    /// The bundled catalogue, or the linted `--dishes` with `--as-approved`
    /// applied. Also returns the FNV-1a hash of the bundled bytes, or nil.
    public func loadCatalogue() throws -> (catalogue: Catalogue, bundleHash: String?) {
        if dishPaths.isEmpty {
            let data = try Catalogue.bundledData()
            return (try Catalogue.decode(data), Fnv.hex(Fnv.hash(data)))
        }
        var c = try Catalogue.load(vocabulary: URL(fileURLWithPath: catalogueDir),
                                   dishes: dishPaths.map { URL(fileURLWithPath: $0) }, ship: false)
        if asApproved {
            c = Catalogue(vocabulary: c.vocabulary, dishes: c.dishes.map { $0.approvedForSim() })
        }
        return (c, nil)
    }
}

/// A `--config` file wsie-sim refuses; the description is its message.
package struct ConfigFileError: Error, CustomStringConvertible {
    package let description: String
}

extension EngineConfig {
    /// The defaults with the fields in `data` (wsie-sim's `--config` file)
    /// replaced. The merge reads and writes through `JSONValue`, which keeps
    /// every value's scalars. Keys, at every depth, become `[String: Any]`
    /// keys, which compare canonically, so a key could merge with another or
    /// name one it does not spell. The check below refuses any key outside
    /// ASCII (`firstNonASCIIKey`), and `JSONValue` refuses two keys with the
    /// same scalars, so no key is lost or changed.
    package static func merged(withConfig data: Data) throws -> EngineConfig {
        let base = try JSONValue.parse(JSONEncoder().encode(EngineConfig.default)).plain
        let file = try JSONValue.parse(data)
        if let k = file.firstNonASCIIKey {
            throw ConfigFileError(description: "config keys are ASCII: \(k)")
        }
        guard var merged = base as? [String: Any], let changes = file.plain as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        for k in changes.keys.sorted() {
            // `epsilon` is nil by default, so the encoder leaves it out.
            guard merged[k] != nil || k == "epsilon" else {
                throw ConfigFileError(description: "unknown config field \(k)")
            }
            merged[k] = changes[k]
        }
        return try JSONDecoder().decode(EngineConfig.self, from: Data(JSONValue(plain: merged).serialized().utf8))
    }
}

extension JSONValue {
    /// The first object key, at any depth, that holds a scalar outside
    /// ASCII. The `--config` merge (`EngineConfig.merged`) goes through `[String: Any]`,
    /// whose keys compare canonically; with ASCII keys only, no two keys
    /// merge and none is changed.
    package var firstNonASCIIKey: String? {
        switch self {
        case let .array(items):
            return items.lazy.compactMap(\.firstNonASCIIKey).first
        case let .object(pairs):
            for (k, v) in pairs {
                if !k.unicodeScalars.allSatisfy(\.isASCII) { return k }
                if let inner = v.firstNonASCIIKey { return inner }
            }
            return nil
        default:
            return nil
        }
    }
}
