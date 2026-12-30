#if DEBUG
import Foundation
import Testing
@testable import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// "What's shared" names everything sharing sends (docs/app-spec.md, 5).
    /// A new `TelemetryEventType` stops this file from compiling until it is
    /// mapped to an item; a new field in the sent JSON fails
    /// `everySentFieldHasAnItem` until it is mapped (the sample sets every
    /// field, and fails if a new optional one is left nil); an item nothing
    /// maps to, or a mapped item the list lacks, fails `theListIsWhatIsSent`.
    /// The request's own items (`transportItems`) are listed by hand with their
    /// reasons.
    @MainActor
    struct UsageDataCopyTests {
        private static func item(for type: TelemetryEventType) -> String {
            switch type {
            case .sessionStarted: "Picks started, quick or guided"
            case .questionAnswered, .guidedCompleted, .guidedAbandoned: "Questions answered or left"
            case .dishShown, .dishAccepted, .dishRejected, .dishRefined: "Dishes shown, picked, passed or changed"
            case .placesShown, .placeOpened: "Places shown and opened"
            case .directionsOpened: "Directions opened"
            case .mealSaved, .mealConfirmed: "Meals saved and confirmed"
            }
        }

        /// Each JSON key the client sends, but `type` (above) and the
        /// `events` array, mapped to its item.
        private static func fieldItems(asksYelp: Bool) -> [String: String] { [
            "ts": "Times and durations",
            "ms": "Times and durations",
            "dishId": "Dishes shown, picked, passed or changed",
            "first": "Dishes shown, picked, passed or changed",
            "mode": "Picks started, quick or guided",
            "questions": "Questions answered or left",
            "rung": "How far search widened",
            "source": asksYelp ? "Yelp or Apple Maps" : "Place source, Apple Maps",
            "installId": "Random install and upload ids",
            "appVersion": "App and iOS versions",
            "batchId": "Random install and upload ids",
        ] }

        /// What leaves the phone outside the JSON body, each with the reason
        /// the list names it. Not checked by a test: update this when the
        /// transport or the server changes.
        private static let transportItems: [String: String] = [
            // Every request carries the phone's network (IP) address. The
            // server keeps only an HMAC of it, in rate-limit counters it
            // deletes after two days (supabase/README.md; `Caller.ip`), but the
            // host's request logs may hold the address itself, so the item
            // claims no scrambling.
            "Network address": "the request's IP address",
            // `Transport` sets no User-Agent, so URLSession sends its default:
            // the app's name and build, and the CFNetwork and Darwin (iOS)
            // versions.
            "App and iOS versions": "URLSession's default User-Agent",
        ]

        /// The keys of a batch holding one event with every field set, as
        /// `TelemetryClient` encodes it. A stored property left nil would be
        /// left out of the JSON, so the sample fails if it has one.
        private static func sentKeys() throws -> Set<String> {
            let dish = try #require(KnownDishIDs(["pho-bo"]).id("pho-bo"))
            let full = try #require(TelemetryEvent(
                .dishShown, at: Date(timeIntervalSince1970: 0), dishID: dish, mode: .guided,
                milliseconds: 1, questions: 1, rung: 1, source: .yelp, first: true
            ))
            let batch = EventBatchBody(installId: "install", appVersion: "1.0", batchId: "batch", events: [full])
            #expect(Self.nilProperties(of: full).isEmpty, "set every field in the sample")
            #expect(Self.nilProperties(of: batch).isEmpty, "set every field in the sample")
            let body = try #require(try JSONSerialization.jsonObject(with: EdgeJSON.encode(batch)) as? [String: Any])
            let event = try #require((body["events"] as? [[String: Any]])?.first)
            return Set(body.keys).union(event.keys).subtracting(["events", "type"])
        }

        /// The names of `value`'s stored properties that hold nil.
        private static func nilProperties(of value: Any) -> [String] {
            Mirror(reflecting: value).children.compactMap { child in
                let inner = Mirror(reflecting: child.value)
                return inner.displayStyle == .optional && inner.children.isEmpty ? child.label ?? "?" : nil
            }
        }

        @Test func everySentFieldHasAnItem() throws {
            for key in try Self.sentKeys() {
                #expect(Self.fieldItems(asksYelp: true)[key] != nil, "no item for \(key)")
            }
        }

        @Test(arguments: [true, false])
        func theListIsWhatIsSent(asksYelp: Bool) throws {
            let sent = try Self.sentKeys()
            let items = UsageDataCopy.items(asksYelp: asksYelp)
            let mapped = Set(TelemetryEventType.allCases.map(Self.item(for:)))
                .union(sent.compactMap { Self.fieldItems(asksYelp: asksYelp)[$0] })
                .union(Self.transportItems.keys)
            #expect(Set(items) == mapped)
            #expect(Set(items).count == items.count)
        }

        /// With Yelp off nothing in Settings names it, and the install id goes
        /// out only with sharing on (design/DesignDoc.md, "With Yelp off in the
        /// build"; docs/app-spec.md, 2.1).
        @Test(arguments: [true, false])
        func settingsNamesYelpOnlyWhileTheAppAsksIt(asksYelp: Bool) {
            let notices = Acknowledgements.shown(asksYelp: asksYelp).flatMap { [$0.title, $0.notice] }
            #expect(notices.contains { $0.contains("Yelp") } == asksYelp)
            let shared = UsageDataCopy.items(asksYelp: asksYelp) + [UsageDataCopy.never]
            #expect(shared.contains { $0.contains("Yelp") } == asksYelp)
            #expect((UsageDataCopy.always(asksYelp: asksYelp) != nil) == asksYelp)
        }

        /// `test_notices.py` checks that each package has an entry; this, that
        /// its entry shows whatever the Yelp switch says.
        @Test func everyPackageNoticeShowsWithYelpOff() {
            let off = Acknowledgements.shown(asksYelp: false).compactMap(\.package)
            #expect(off.contains("GRDB.swift"))
            #expect(off == Acknowledgements.shown(asksYelp: true).compactMap(\.package))
        }
    }
}
#endif
