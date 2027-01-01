import Foundation
import StrictJSON

/// One entry of `UITests/AuditWaivers.json`: a textClipped finding the tour
/// accepts on one state's element that truncates by design at default text
/// sizes (a place's meta line past its cap). No other audit type can be waived, and no
/// accessibility text size: there nothing truncates. `scripts/lint_design.py`
/// checks every entry.
public struct ClippedTextWaiver: Decodable, Sendable, Equatable {
    /// A `TourState` name: a waiver covers one state, as a baseline entry
    /// does, so it cannot accept a new finding on another page.
    public let state: String
    /// An `AuditPolicy.types` name whose rule is `ratchetedUnlessCapped`.
    public let type: String
    /// The element's accessibility identifier.
    public let identifier: String
    /// Tour configurations at default text sizes (large-light, ...).
    public let configs: [String]
    public let reason: String

    public init(state: String, type: String, identifier: String, configs: [String], reason: String) {
        self.state = state
        self.type = type
        self.identifier = identifier
        self.configs = configs
        self.reason = reason
    }
}

/// One entry of `UITests/AuditBaseline.json`: a finding of a ratcheted
/// audit type the tour has seen and a reviewer accepted, on one state, in
/// the configurations listed, with the reviewer's reason.
/// `scripts/lint_design.py` checks every entry and fails one without a
/// reason.
public struct BaselineFinding: Codable, Sendable, Equatable {
    /// A `TourState` name.
    public let state: String
    /// An `AuditPolicy.types` name whose rule is ratcheted.
    public let type: String
    /// `AuditElementKey.element`: the element's type, "staticText".
    public let element: String
    /// The element's accessibility identifier; empty when it has none.
    public let identifier: String
    /// `AuditElementKey.label`: the label in lower case, white space joined.
    public let label: String
    public let configs: [String]
    /// Why the finding is accepted rather than fixed. The tour writes an
    /// empty reason in a proposed baseline; a reviewer fills it in.
    public let reason: String

    public init(state: String, type: String, key: AuditElementKey, configs: [String], reason: String) {
        self.state = state
        self.type = type
        self.element = key.element
        self.identifier = key.identifier
        self.label = key.label
        self.configs = configs
        self.reason = reason
    }

    /// The element this entry names.
    public var key: AuditElementKey {
        AuditElementKey(element: element, identifier: identifier, label: label)
    }
}

/// One rule of `UITests/AuditComponents.json`: a finding the tour accepts on
/// every state, keyed on the component that draws it rather than on a state:
/// one audit type, on one element type and identifier, in the configurations
/// listed. Any other finding on the same screen is judged as before. The
/// file also gives each rule's evidence, reason, owner and removal
/// condition, which only the design lint reads (DesignDoc.md, section 9).
/// The tour writes how many findings each rule accepted to `components.txt`.
public struct AcceptedComponentFinding: Decodable, Sendable {
    public enum IdentifierMatch: String, Decodable, Sendable {
        /// The identifier alone.
        case exact
        /// The identifier, or one that starts with it and a dot.
        case exactOrDotted
    }

    /// What the tour's reports call it.
    public let name: String
    /// An `AuditPolicy.types` name whose rule is ratcheted.
    public let type: String
    /// `AuditElementKey.element`, "button".
    public let element: String
    public let identifier: String
    public let identifierMatch: IdentifierMatch
    /// Tour configurations, light or dark.
    public let configs: Set<String>

    /// True when the rule accepts a finding of `type` on `element`; the
    /// ledger keeps only the rules for its configuration.
    public func accepts(_ element: AuditElementKey, type: String) -> Bool {
        type == self.type && element.element == self.element && names(element.identifier)
    }

    /// True when `other` is the rule's identifier by its `identifierMatch`.
    func names(_ other: String) -> Bool {
        switch identifierMatch {
        case .exact: other == identifier
        case .exactOrDotted: other == identifier || other.hasPrefix(identifier + ".")
        }
    }
}

public enum AuditFiles {
    public struct Components: Decodable, Sendable {
        public let components: [AcceptedComponentFinding]
    }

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
        try JSONValue.decode(Waivers.self, from: data).waivers
    }

    public static func components(from data: Data) throws -> [AcceptedComponentFinding] {
        try JSONValue.decode(Components.self, from: data).components
    }

    public static func baseline(from data: Data) throws -> [BaselineFinding] {
        try JSONValue.decode(Baseline.self, from: data).findings
    }

    /// The findings one configuration saw, one entry per state, type and
    /// element, sorted, as JSON in the baseline's shape. The contact-sheet
    /// job merges the four configurations into a proposed
    /// `AuditBaseline.json`.
    public static func encode(_ findings: [BaselineFinding]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Baseline(findings: findings))
    }
}

/// What names a finding's element in the baseline: its type, its
/// accessibility identifier and its label, all three. An identifier alone
/// let `place.row.name` accept a new finding on any place name, and a label
/// alone made the map pin "1" and the row badge "1" one key (blind review of
/// PR 3, M1).
public struct AuditElementKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The element type's name, "staticText" or "button".
    public let element: String
    public let identifier: String
    /// The label in lower case with every run of white space as one space.
    /// Case alone changed between two runs with the same findings (runs
    /// 48758382196 and 48764898174).
    public let label: String

    public init(element: String, identifier: String, label: String) {
        self.element = element
        self.identifier = identifier
        self.label = Self.normalized(label)
    }

    private static func normalized(_ label: String) -> String {
        label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func < (a: Self, b: Self) -> Bool {
        (a.element, a.identifier, a.label) < (b.element, b.identifier, b.label)
    }

    public var description: String {
        "\(element)\(identifier.isEmpty ? "" : " id=\(identifier)") '\(label)'"
    }
}
