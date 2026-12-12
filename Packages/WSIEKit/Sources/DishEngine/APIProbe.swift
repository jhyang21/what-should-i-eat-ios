// Throwaway file for CI probe pull requests; never merged.

public enum ProbeSpice: Sendable {
    case mild, medium
}

public struct ProbeDish: Sendable {
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

public extension ProbeDish {
    var shout: String { name.uppercased() }
    var whisper: String { name.lowercased() }
}

let probeDepth = 3

// A probe comment.
