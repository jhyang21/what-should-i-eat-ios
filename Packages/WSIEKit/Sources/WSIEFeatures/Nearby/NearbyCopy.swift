import Foundation
import WSIEServices

/// Nearby's words (DesignDoc.md, Empty and error states; Voice). Pure, so
/// the tests read them without a view.
nonisolated enum NearbyCopy {
    /// A state screen's two lines.
    nonisolated struct Lines: Equatable, Sendable {
        let title: String
        let message: String
    }

    // MARK: Results

    /// "Three spots close by", by the number of rows shown.
    static let spotCounts = ["One spot close by", "Two spots close by", "Three spots close by"]

    /// The results heading: the dish was not found (a lower rung), the
    /// first provider failed, or how many spots the rows show.
    static func heading(_ results: PlaceResults, dishName: String, shown: Int) -> String {
        if (results.rung ?? 0) > 0 { return "No \(dishName) nearby." }
        if firstChoiceFailed(results) { return "Can't reach the places service." }
        return spotCounts[min(max(shown, 1), spotCounts.count) - 1]
    }

    /// The line under the heading. A failed first provider says whose
    /// places these are instead; the search term follows on its own line.
    static func subheading(_ results: PlaceResults) -> String? {
        firstChoiceFailed(results) ? "Here's what \(sourceName(results.source)) has." : nil
    }

    /// "Places for pho": the term the places matched, never "places with"
    /// (docs/app-spec.md, 5): a place is a suggestion, not a menu.
    static func termLine(_ results: PlaceResults) -> String? {
        results.matchedTerm.map { "Places for \($0)" }
    }

    /// Under every list of places: they are suggestions, not menus.
    static let suggestionsNote = "Suggestions only. Check the menu with the restaurant."

    /// True when a provider asked before this one failed (not answered
    /// empty): the Yelp-down state (DesignDoc.md, Places service down).
    static func firstChoiceFailed(_ results: PlaceResults) -> Bool {
        results.isFallback && results.fallbacks.contains { $0.failure != nil }
    }

    /// The provider's name in copy.
    static func sourceName(_ source: PlaceSource) -> String {
        switch source {
        case .yelp: "Yelp"
        case .apple: "Apple Maps"
        default: source.rawValue
        }
    }

    /// The header over places that are not Yelp's, "From Apple Maps".
    static func sourceHeader(_ source: PlaceSource) -> String {
        "From \(sourceName(source))"
    }

    /// "Near San Francisco, CA", or "Near you" from the phone's location.
    static func nearLine(_ origin: ResolvedOrigin) -> String {
        switch origin.kind {
        case .device: "Near you"
        case .typed: "Near \(origin.label ?? "the place you typed")"
        }
    }

    /// A refine chip's title.
    static func title(_ refinement: PlaceRefinement) -> String {
        switch refinement {
        case .closer: "Closer"
        case .cheaper: "Cheaper"
        case .openNow: "Open now"
        }
    }

    /// One line, "Cheaper and vegan not applied to this search", or nil
    /// when the provider applied everything. Refinements first, in chip
    /// order, then the diet words in the search's order.
    static func unappliedLine(refinements: Set<PlaceRefinement>, qualifiers: [String]) -> String? {
        let words = PlaceRefinement.allCases.filter(refinements.contains).map { title($0).lowercased() } + qualifiers
        guard let joined = list(words) else { return nil }
        return joined.prefix(1).uppercased() + joined.dropFirst() + " not applied to this search"
    }

    /// "a", "a and b", "a, b and c"; nil for none.
    static func list(_ words: [String]) -> String? {
        guard let last = words.last else { return nil }
        let head = words.dropLast()
        return head.isEmpty ? last : head.joined(separator: ", ") + " and " + last
    }

    // MARK: Place rows

    /// How the meta line guesses travel time until a provider gives one.
    /// Owner: branch B; removed when `Place` carries a travel time.
    nonisolated enum Travel {
        /// About 4.8 km/h.
        static let walkMetersPerMinute = 80.0 // design-lint: allow a walking speed, not a size
        /// About 24 km/h in town.
        static let driveMetersPerMinute = 400.0 // design-lint: allow a city driving speed, not a size
        /// Up to about a 20 minute walk the row says walk; past it, drive.
        static let walkLimitMeters = 1_600.0 // design-lint: allow a distance that picks walk or drive, not a size
    }

    /// Walking when the place is close enough, else driving. Directions
    /// open in the same mode the row shows.
    static func travelMode(distanceMeters: Double?) -> TravelMode {
        guard let distanceMeters, distanceMeters > Travel.walkLimitMeters else { return .walking }
        return .driving
    }

    /// Whole minutes, at least one.
    static func minutes(distanceMeters: Double, mode: TravelMode) -> Int {
        let speed = mode == .walking ? Travel.walkMetersPerMinute : Travel.driveMetersPerMinute
        let raw = distanceMeters / speed
        return max(1, Int(raw.rounded(.up)))
    }

    /// "0.3 mi · 6 min walk · $$" and its spoken form. A figure never
    /// parts from its unit (a no-break space). With no distance and no
    /// price, the address.
    static func meta(_ place: Place, locale: Locale = .autoupdatingCurrent) -> (text: String, spoken: String) {
        var shown: [String] = []
        var spoken: [String] = []
        if let meters = place.distanceMeters {
            let distance = Measurement(value: meters, unit: UnitLength.meters)
            shown.append(noBreak(distance.formatted(.measurement(width: .abbreviated, usage: .road).locale(locale))))
            spoken.append(distance.formatted(.measurement(width: .wide, usage: .road).locale(locale)))
            let mode = travelMode(distanceMeters: meters)
            let count = minutes(distanceMeters: meters, mode: mode)
            let word = mode == .walking ? "walk" : "drive"
            shown.append("\(count)\u{00A0}min\u{00A0}\(word)")
            spoken.append("\(count) minute \(word)")
        }
        if let price = place.priceText, let level = place.priceLevel {
            shown.append(price)
            spoken.append("price \(level) of \(PlaceFilters.maximumPriceLevel)")
        }
        guard !shown.isEmpty else {
            let address = place.address ?? ""
            return (address, address)
        }
        return (shown.joined(separator: " · "), spoken.joined(separator: ", "))
    }

    /// Spaces inside a formatted figure become no-break spaces.
    static func noBreak(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// Both lines as one, for a field's message: "I can't find Nowhereville.
    /// Check the spelling, or try a city or ZIP code."
    static func sentence(_ lines: Lines) -> String {
        "\(lines.title) \(lines.message)"
    }

    static func reviewCount(_ count: Int) -> String {
        count == 1 ? "1\u{00A0}review" : "\(count.formatted())\u{00A0}reviews"
    }

    static let closedNow = "Closed now"

    static func directionsLabel(_ place: Place) -> String {
        "Directions to \(place.name)"
    }

    static func saveLabel(_ place: Place, isSaved: Bool) -> String {
        isSaved ? "Saved: \(place.name)" : "Save \(place.name)"
    }

    // MARK: States

    static let finding = "Finding places"

    static let ask = Lines(
        title: "Find places near you?",
        message: "I use your location only to find places close by. Or type a place.")

    static func location(_ need: LocationNeed) -> Lines {
        switch need {
        case .notDetermined:
            ask
        case .denied:
            Lines(title: "Where are you eating?", message: "I can't see your location, so type a place.")
        case .restricted:
            Lines(title: "Location is off on this phone.", message: "Type a place to search near it.")
        case .unavailable:
            Lines(title: "I can't find where you are.", message: "Try again, or type a place.")
        case let .placeNotFound(text):
            Lines(title: "I can't find \(text).", message: "Check the spelling, or try a city or ZIP code.")
        case .placeLookupFailed:
            Lines(title: "I can't look up places right now.",
                  message: "Try again in a moment, or use your location.")
        }
    }

    static let offline = Lines(
        title: "You're offline.",
        message: "Your dish is ready. I'll find places when you're back online.")

    static func empty(dishName: String) -> Lines {
        Lines(title: "No \(dishName) nearby.", message: "Nothing close by matched.")
    }

    static let providerDown = Lines(
        title: "Can't find places right now.",
        message: "No places service answered. Try again in a moment.")

    static let typePlaceTitle = "Type a place"
    static let typePlaceLabel = "Place"
    static let typePlacePrompt = "City, ZIP code or address"

    // MARK: Buttons and chips

    static let close = "Close"
    static let useMyLocation = "Use my location"
    static let tryAgain = "Try again"
    static let anotherDish = "Another dish"
    static let openSettings = "Open Settings"
    static let typeAnotherPlace = "Type another place"
    static let search = "Search"
    static let cancel = "Cancel"
    static let change = "Change"
    static let changePlace = "Change place"
    static let refine = "Refine"
    static let undo = "Undo"
    static let anotherPlace = "Another place"
}
