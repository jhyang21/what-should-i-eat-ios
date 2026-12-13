import Foundation

/// Dish similarity in [0, 1] (spec section 3, "Alternatives"): a weighted
/// cosine over `attr` plus Jaccard on cuisines, format and proteins.
///
/// The cosine is taken on attributes centred on the middle of their range,
/// then mapped from [-1, 1] to [0, 1]. Raw 0-4 vectors are all positive, so
/// their cosine sits near 1 for almost any pair and cannot tell dishes apart.
public struct SimilarityWeights: Sendable, Hashable, Codable {
    public var attributes: Double
    public var cuisine: Double
    public var format: Double
    public var protein: Double

    public init(attributes: Double, cuisine: Double, format: Double, protein: Double) {
        self.attributes = attributes
        self.cuisine = cuisine
        self.format = format
        self.protein = protein
    }

    public static let standard = SimilarityWeights(attributes: 0.4, cuisine: 0.25, format: 0.2, protein: 0.15)
}

/// Precomputed per-dish features so the engine can compare dishes cheaply.
public struct SimilarityFeatures: Sendable, Hashable {
    /// Centred attribute vector in `enums.json` attribute order.
    public let centred: [Double]
    public let norm: Double
    public let cuisines: [String]
    public let format: String
    public let proteins: [String]

    public init(_ d: Dish, attributes: [AttributeInfo]) {
        var v: [Double] = []
        var n = 0.0
        for a in attributes {
            let mid = Double(a.min + a.max) / 2
            let x = Double(d.attr[a.id] ?? a.min) - mid
            v.append(x)
            n += x * x
        }
        centred = v
        norm = n.squareRoot()
        cuisines = d.cuisines
        format = d.format
        proteins = d.proteins
    }
}

public enum Similarity {
    public static func jaccard(_ a: [String], _ b: [String]) -> Double {
        if a.isEmpty && b.isEmpty { return 1 }
        var inter = 0
        var union = b.count
        for x in a {
            if b.contains(x) { inter += 1 } else { union += 1 }
        }
        return Double(inter) / Double(union)
    }

    public static func of(_ a: SimilarityFeatures, _ b: SimilarityFeatures, weights w: SimilarityWeights) -> Double {
        var cos01 = 0.5
        if a.norm > 0 && b.norm > 0 {
            var dot = 0.0
            for i in a.centred.indices { dot += a.centred[i] * b.centred[i] }
            cos01 = (dot / (a.norm * b.norm) + 1) / 2
        } else if a.norm == 0 && b.norm == 0 {
            cos01 = 1
        }
        let total = w.attributes + w.cuisine + w.format + w.protein
        let s = w.attributes * cos01
            + w.cuisine * jaccard(a.cuisines, b.cuisines)
            + w.format * (a.format == b.format ? 1 : 0)
            + w.protein * jaccard(a.proteins, b.proteins)
        return Swift.min(1, Swift.max(0, s / total))
    }
}
