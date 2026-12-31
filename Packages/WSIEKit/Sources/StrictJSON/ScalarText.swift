/// Text that compares and hashes scalar by scalar. `String ==`,
/// `[String].contains` and `String` keys in a `Set` or `Dictionary` treat
/// canonically equivalent texts as equal ("café" with U+00E9 and "cafe"
/// plus U+0301), which reads the runtime's normalization data. Code that
/// compares, dedups or keys entered or catalogue text uses this type (or
/// `[Unicode.Scalar]`). No test can see a `==`, so the type is the guard.
/// Catalogue ids need neither: the catalogue checks hold them to a-z, 0-9,
/// "-" and "_", and no other text is canonically equivalent to such a string.
package struct ScalarText: Hashable, Sendable {
    package let scalars: [Unicode.Scalar]

    package init(_ s: String) { scalars = Array(s.unicodeScalars) }

    package init(_ s: [Unicode.Scalar]) { scalars = s }
}
