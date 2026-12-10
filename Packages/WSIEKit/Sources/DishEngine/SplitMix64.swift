/// The engine's only source of randomness: SplitMix64 (Steele, Lea and
/// Flood 2014). The caller passes the seed; the engine never touches the
/// system RNG. The state is a plain integer, so a session can be saved and
/// resumed mid-stream.
public struct SplitMix64: Sendable, Codable, Hashable {
    public private(set) var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1), 53 random bits.
    public mutating func nextDouble() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    /// Uniform in 0..<bound without modulo bias. `bound` must be positive.
    public mutating func nextInt(below bound: Int) -> Int {
        precondition(bound > 0, "bound must be positive")
        let b = UInt64(bound)
        let limit = UInt64.max - UInt64.max % b
        while true {
            let x = next()
            if x < limit { return Int(x % b) }
        }
    }

    /// A seed made from a local day number and a counter, for production
    /// instant picks ("hash of day + counter").
    public static func seed(day: Int, counter: Int) -> UInt64 {
        var mixer = SplitMix64(seed: UInt64(bitPattern: Int64(day)) &* 0x1000_0000_01B3)
        mixer.state ^= UInt64(bitPattern: Int64(counter))
        return mixer.next()
    }

    /// A child seed for a named sub-stream, so one part of a run never shifts
    /// another part's numbers.
    public static func derive(_ seed: UInt64, _ stream: UInt64) -> UInt64 {
        var mixer = SplitMix64(seed: seed ^ (stream &* 0xD6E8_FEB8_6659_FD93))
        return mixer.next()
    }
}
