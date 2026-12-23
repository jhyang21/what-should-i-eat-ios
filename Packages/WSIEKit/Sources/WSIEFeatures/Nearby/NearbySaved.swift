/// What Nearby hands the shell to keep across a relaunch (docs/app-spec.md,
/// 2.5, "Nearby's slot"): its filters and origin. Phase 8 placeholder
/// (owner: branch B, which adds the filters): the origin only.
///
/// Never a `Place`, coordinates or any provider content: Yelp content may
/// not be stored. The typed origin is the person's own text; it stays on
/// the phone and never goes into telemetry.
nonisolated struct NearbySaved: Codable, Equatable, Sendable {
    /// Bump on any change to the fields, so a slot saved by another build
    /// is dropped, not misread (`NearbySlot`).
    static let version = 1

    /// nil: the current location. Else the place text the person typed.
    var typedOrigin: String?
}
