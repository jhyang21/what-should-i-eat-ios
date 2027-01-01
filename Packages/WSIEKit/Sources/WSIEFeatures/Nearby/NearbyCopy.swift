import DishCatalogue
import Foundation
import WSIEData
import WSIEServices

/// Nearby's words (DesignDoc.md, Empty and error states; Voice). Pure, so
/// the tests read them without a view.
nonisolated enum NearbyCopy {
    // MARK: Results

    /// The results title, "Places for pho": the term the places matched,
    /// never "places with" (docs/app-spec.md, 5); a place is a suggestion,
    /// not a menu. On a lower rung the term is a broader one, another name
    /// for the dish or its cuisine ("Places for Thai"), so the title alone
    /// shows the dish's own name found nothing (D8). Search terms are kept in
    /// lower case; `TermSpelling` gives "thai" its capital.
    static func resultsTitle(_ results: PlaceResults, _ vocabulary: Vocabulary) -> String? {
        results.matchedTerm.map { "Places for \(TermSpelling(vocabulary).display($0))" }
    }

    /// The provider's name in copy.
    static func sourceName(_ source: PlaceSource) -> String {
        switch source {
        case .yelp: "Yelp"
        case .apple: "Apple Maps"
        default: source.rawValue
        }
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

    /// What VoiceOver adds to a struck tag: a refinement or diet word the
    /// provider could not apply. Sight gets it from the strike.
    static let notApplied = "not applied to this search"

    /// What VoiceOver reads for the tag that takes a refinement off.
    static func removeLabel(_ refinement: PlaceRefinement) -> String {
        "Remove \(title(refinement))"
    }

    /// A tag on a search's outcome.
    nonisolated struct Tag: Equatable, Sendable {
        let title: String
        /// Struck: a refinement or diet word the provider could not apply.
        let isStruck: Bool
        /// The refinement a tap on the tag takes off; nil on a tag that is
        /// not a button. A diet word is none: it comes from the
        /// restrictions, which Nearby does not change.
        var removes: PlaceRefinement?
    }

    /// The tags over the rows: whose places these are when they are not
    /// Yelp's ("Apple Maps"; Yelp's places carry Yelp's logo on every row),
    /// then each refinement in force, then, struck, each diet word the
    /// provider could not apply, under the label the restrictions list
    /// gives it ("halal" shows as "Halal"). Each dropped word gets
    /// its tag, so the screen never hides the drop (docs/app-spec.md, 5); a diet
    /// word no restriction owns shows as searched, which `NearbyCopyTests`
    /// keeps from happening.
    static func tags(_ results: PlaceResults, restrictions: [Restriction]) -> [Tag] {
        let source = results.source == .yelp ? [] : [Tag(title: sourceName(results.source), isStruck: false)]
        let refinements = refinementTags(results.filters, dropped: results.unappliedRefinements)
        let dietWords = results.unappliedQualifiers.map { word in
            Tag(title: restrictions.first { $0.searchQualifier == word }?.label ?? word, isStruck: true)
        }
        return source + refinements + dietWords
    }

    /// A tag for each refinement in force, under its chip's title, struck
    /// when the provider dropped it. Each is the button that takes the
    /// refinement off (`NearbyModel.remove`).
    static func refinementTags(_ filters: PlaceFilters, dropped: Set<PlaceRefinement>) -> [Tag] {
        PlaceRefinement.allCases.filter(filters.requestedRefinements.contains).map {
            Tag(title: title($0), isStruck: dropped.contains($0), removes: $0)
        }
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

    /// "0.3 mi", "6 min walk", "$$" and their spoken form. A figure never
    /// parts from its unit (a no-break space). With no distance and no
    /// price, the address.
    static func meta(_ place: Place, locale: Locale = .autoupdatingCurrent) -> (facts: [String], spoken: String) {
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
            return (address.isEmpty ? [] : [address], address)
        }
        return (shown, spoken.joined(separator: ", "))
    }

    /// Spaces inside a formatted figure become no-break spaces.
    static func noBreak(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    static let closedNow = "Closed now"

    /// The link of a Yelp place that came with no rating or no count.
    static let viewOnYelp = "View on Yelp"

    static func directionsLabel(_ place: Place) -> String {
        "Directions to \(place.name)"
    }

    static func saveLabel(_ place: Place, isSaved: Bool) -> String {
        isSaved ? "Saved: \(place.name)" : "Save \(place.name)"
    }

    // MARK: States

    /// What VoiceOver reads for the skeleton rows; no text on screen.
    static let finding = "Finding places"

    /// A state's one line (DesignDoc.md, Copy: 4 words or fewer).
    static func locationTitle(_ need: LocationNeed) -> String {
        switch need {
        case .notDetermined: "Places near you?"
        case .denied: "Where are you eating?"
        case .restricted: "Location is off."
        case .unavailable: "Can't find you."
        case let .placeNotFound(text): "Can't find \(text)."
        case .placeLookupFailed: cantSearch
        }
    }

    static let offline = "Offline"

    static let empty = "Nothing close by."

    /// A failed place lookup and no places service answering: one string.
    static let cantSearch = "Can't search right now."

    static let typePlaceTitle = "Type a place"
    static let typePlaceLabel = "Place"
    static let typePlacePrompt = "City or ZIP"

    // MARK: Buttons and chips

    static let close = "Close"
    static let useMyLocation = "Use my location"
    static let tryAgain = "Try again"
    static let openSettings = "Open Settings"
    static let search = "Search"
    static let cancel = "Cancel"
    static let change = "Change"
    static let changePlace = "Change place"
    static let refine = "Refine"
    static let undo = "Undo"
    static let anotherPlace = "Another place"
}
