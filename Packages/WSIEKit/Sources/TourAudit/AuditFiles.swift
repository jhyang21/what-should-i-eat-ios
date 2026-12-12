import Foundation

/// One entry of `UITests/AuditWaivers.json`: a textClipped finding the tour
/// accepts on an element that truncates by design at default text sizes (a
/// place name past two lines). No other audit type can be waived, and no
/// accessibility text size: there nothing truncates. `scripts/lint_design.py`
/// checks every entry.
public struct ClippedTextWaiver: Decodable, Sendable, Equatable {
    /// The element's accessibility identifier.
    public let identifier: String
    /// Tour configurations at default text sizes (large-light, ...).
    public let configs: [String]
    public let reason: String

    public init(identifier: String, configs: [String], reason: String) {
        self.identifier = identifier
        self.configs = configs
        self.reason = reason
    }
}

/// One entry of `UITests/AuditBaseline.json`: a finding of a ratcheted
/// audit type the tour has seen and a reviewer accepted, on one state, in
/// the configurations listed. `scripts/lint_design.py` checks every entry.
public struct BaselineFinding: Codable, Sendable, Equatable {
    /// A `TourState` name.
    public let state: String
    /// An `AuditPolicy.types` name whose rule is ratcheted.
    public let type: String
    /// `AuditBaseline.key(identifier:label:)` of the finding's element.
    public let key: String
    public let configs: [String]

    public init(state: String, type: String, key: String, configs: [String]) {
        self.state = state
        self.type = type
        self.key = key
        self.configs = configs
    }
}

public enum AuditFiles {
    public struct Waivers: Decodable, Sendable {
        public let waivers: [ClippedTextWaiver]
    }

    public struct Baseline: Codable, Sendable {
        public let findings: [BaselineFinding]

        public init(findings: [BaselineFinding]) {
            self.findings = findings
        }
    }

    public static func waivers(from data: Data) throws -> [ClippedTextWaiver] {
        try JSONDecoder().decode(Waivers.self, from: data).waivers
    }

    public static func baseline(from data: Data) throws -> [BaselineFinding] {
        try JSONDecoder().decode(Baseline.self, from: data).findings
    }

    /// The findings one configuration saw, one entry per state, type and
    /// key, sorted, as JSON in the baseline's shape. The contact-sheet job
    /// merges the four configurations into a proposed `AuditBaseline.json`.
    public static func encode(_ findings: [BaselineFinding]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Baseline(findings: findings))
    }
}

public enum AuditBaseline {
    /// How the baseline names a finding's element: its accessibility
    /// identifier when it has one, else its label in lower case with every
    /// run of white space as one space. Case alone changed between two runs
    /// with the same findings (runs 48758382196 and 48764898174).
    public static func key(identifier: String, label: String) -> String {
        if !identifier.isEmpty { return identifier }
        return label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
