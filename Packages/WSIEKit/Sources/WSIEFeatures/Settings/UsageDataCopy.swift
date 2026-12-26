/// The words of "What's shared": what sharing sends, as short items, what
/// it never sends and, with Yelp on, that the install id goes out with
/// sharing off too. Kept in full (DesignDoc.md, Copy). The items must name
/// every `TelemetryEventType`, every field an event and its batch carry,
/// and what the request itself carries (docs/app-spec.md, 5);
/// `UsageDataCopyTests` ties them to the first two and lists the third by
/// hand.
enum UsageDataCopy {
    static func items(asksYelp: Bool) -> [String] { [
        "Picks started, quick or guided",
        "Questions answered or left",
        "Dishes shown, picked, passed or changed",
        "Places shown and opened",
        "Directions opened",
        asksYelp ? "Yelp or Apple Maps" : "Place source, Apple Maps",
        "How far search widened",
        "Meals saved and confirmed",
        "Times and durations",
        "App and iOS versions",
        "Random install and upload ids",
        "Network address",
    ] }

    static let never = "Usage data never holds your name, location, place names or typed text."
    /// With Yelp on, the install id goes out for these with sharing off
    /// too, so the switch must not read as stopping it. With Yelp off
    /// nothing does (docs/app-spec.md, 2.1).
    static func always(asksYelp: Bool) -> String? {
        asksYelp ? "Place searches, lookups and app checks send the install id even with sharing off." : nil
    }
}
