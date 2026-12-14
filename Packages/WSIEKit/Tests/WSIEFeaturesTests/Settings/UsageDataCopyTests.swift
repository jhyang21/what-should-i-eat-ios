#if DEBUG
import Testing
import WSIEServices
@testable import WSIEFeatures

/// Settings' usage data copy names every kind of event sharing sends
/// (docs/app-spec.md, 5). A new `TelemetryEventType` stops this file from
/// compiling until it is mapped to words the copy holds.
@MainActor
struct UsageDataCopyTests {
    private static func words(for type: TelemetryEventType) -> String {
        switch type {
        case .sessionStarted: "when you start picking"
        case .questionAnswered: "how many questions you answer"
        case .dishShown: "which dishes I show"
        case .dishAccepted: "which you pick"
        case .dishRejected: "turn down"
        case .dishRefined: "ask to change"
        case .guidedCompleted: "whether you finish the questions"
        case .guidedAbandoned: "or leave them"
        case .placesShown: "whether places came from Yelp or Apple Maps"
        case .placeOpened: "open a place"
        case .directionsOpened: "get directions"
        case .mealSaved: "save"
        case .mealConfirmed: "confirm a meal"
        }
    }

    @Test(arguments: TelemetryEventType.allCases)
    func theCopyNamesEveryEventType(type: TelemetryEventType) {
        #expect(SettingsHomeContent.usageData.contains(Self.words(for: type)))
    }

    /// The batch's install id and app version, and what never goes out.
    @Test func theCopyNamesTheBatchFieldsAndWhatIsNeverSent() {
        for words in ["the app version", "a random id made for this install",
                      "I never send your name, your location, anything you type or the names of places"] {
            #expect(SettingsHomeContent.usageData.contains(words))
        }
    }
}
#endif
