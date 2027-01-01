#if DEBUG
import Foundation

/// Sample words and dishes for the gallery. Copy follows DesignDoc.md,
/// section 8; dishes come from design/glyphs/examples.json through
/// `WSIEGlyphCatalog.examples`, so a renamed glyph breaks the generator,
/// not the gallery.
nonisolated enum WSIEGallerySample {
    /// The example a page leads with, by dish name; the first example if
    /// examples.json drops it.
    static func dish(_ name: String) -> WSIEGlyphExample {
        WSIEGlyphCatalog.examples.first { $0.dish == name } ?? WSIEGlyphCatalog.examples[0]
    }

    static let hero = dish("Pad kra pao")

    /// Rows on the long places page: as many as the service can return
    /// (`PlaceFilters.maximumLimit` in WSIEServices, which this module does
    /// not import; the design lint checks the two match).
    static let longestPlaceList = 20
    /// Names the long places page cycles through: short, two lines, long.
    static let placeNames = [
        "Thai Basil Kitchen", "Siam Street Food and Noodle Bar on the Corner", "Lotus Thai",
        "The Original Family Kitchen of Northern and Northeastern Thai Cooking",
    ]

    /// Row `number`'s name on the long places page: the names in turn, each
    /// round after the first with its round number, so no two rows share a
    /// name (DesignDoc.md, section 9).
    static func longListName(_ number: Int) -> String {
        let name = placeNames[(number - 1) % placeNames.count]
        let round = (number - 1) / placeNames.count + 1
        return round == 1 ? name : "\(name) \(round)"
    }

    /// Row `number`'s Yelp rating on the places page, which has three rows.
    static func yelpRating(number: Int) -> Double {
        yelpRatings[number - 1]
    }
    private static let yelpRatings = [4.5, 4.0, 3.5]

    /// Row `number`'s review count on the places page.
    static func yelpReviewCount(number: Int) -> Int {
        yelpReviewCounts[number - 1]
    }
    private static let yelpReviewCounts = [128, 42, 9]

    /// Row `number`'s Yelp rating on the long places page: `number` half
    /// stars, wrapping after 5 stars, so the list shows each of Yelp's 11
    /// star images.
    static func longListRating(_ number: Int) -> Double {
        Double(number % WSIEYelpArt.halfStepCount) / Double(WSIEYelpArt.stepsPerStar)
    }

    /// Row `number`'s review count on the long places page: `number`, and on
    /// the last row the widest count the rating line is built for
    /// (DesignDoc.md, section 2, Rating line).
    static func longListReviewCount(_ number: Int) -> Int {
        number == longestPlaceList ? widestReviewCount : number
    }
    static let widestReviewCount = 99_999 // design-lint: allow sample data: a review count, not a size

    /// Row `number`'s Yelp page, which its Yelp logo links to. A test
    /// checks the sample URL passes WSIEYelpBusinessLink.
    static func yelpBusiness(number: Int) -> WSIEYelpBusinessLink {
        guard let link = URL(string: "https://www.yelp.com/biz/sample-place-\(number)").flatMap(WSIEYelpBusinessLink.init) else {
            preconditionFailure("the sample business URL is not a Yelp URL")
        }
        return link
    }
    static let alternatives = [dish("Pho bo"), dish("Bibimbap"), dish("Doro wat")]

    /// The answer card eyebrow: "Thai · Rice plate" (set in capitals by the style).
    static func eyebrow(for example: WSIEGlyphExample) -> String {
        let cuisine = example.cuisine.replacingOccurrences(of: "_", with: " ").capitalized
        let format = WSIEGlyphCatalog.vessels[example.art.vessel]?.name ?? example.art.vessel
        return WSIEMetaLine.eyebrow([cuisine, format])
    }

    /// The three "Or maybe" tiles; the last is the wildcard.
    static let alternativeTiles: [WSIEAlternative] = alternatives.enumerated().map { index, example in
        let isWildcard = index == alternatives.count - 1
        return WSIEAlternative(
            id: example.dish,
            art: example.art,
            name: example.dish,
            detail: isWildcard ? "Wildcard" : example.cuisine.capitalized,
            isWildcard: isWildcard
        )
    }

    static let reason = "Warm and spicy, and quick enough for a Tuesday lunch."
    /// The dish page's lone reason line, unlike the card's.
    static let otherReason = "Light and bright, and ready in ten minutes."

    /// The pressed "Or maybe" tile: a dish and a cuisine the three tiles do
    /// not show, so no text on it repeats theirs (DesignDoc.md, section 9).
    static let pressedTile: WSIEAlternative = {
        let example = dish("Tacos al pastor")
        return WSIEAlternative(id: example.dish, art: example.art, name: example.dish,
                               detail: example.cuisine.capitalized, isWildcard: false)
    }()

    // Diet strings stand in for engine output built from catalogue data;
    // WSIEDesign states no diet fact of its own.
    static let dietPassSubject = "Sample pass subject"
    static let dietCautionSubject = "Sample caution subject"
    static let dietNotice = "Sample notice from the catalogue, with its classes filled in by the engine."
    static let dietDisclosure = "Sample disclosure from the catalogue."

    static let pangram = "Hungry? Let's settle it."

    static let questionOptions = [
        WSIEAnswerOption(id: "noodles", title: "Noodles", hint: "Slurp", art: dish("Tonkotsu ramen").art),
        WSIEAnswerOption(id: "rice", title: "Rice", hint: "Scoop", art: dish("Bibimbap").art),
    ]

    /// The either-or pair with "Not sure": other options and titles than
    /// the first pair, since two elements on one page with the same key
    /// cannot be told apart in the audit baseline (DesignDoc.md, section 9).
    static let notSureOptions = [
        WSIEAnswerOption(id: "tacos", title: "Tacos", hint: "Fold", art: dish("Tacos al pastor").art),
        WSIEAnswerOption(id: "salad", title: "Salad", hint: "Crunch", art: dish("Greek salad").art),
    ]

    /// The answer cards shown alone, unlike the either-or pair.
    static let cardOptions = [
        WSIEAnswerOption(id: "soup", title: "Soup", hint: "Sip", art: dish("Pho bo").art),
        WSIEAnswerOption(id: "bread", title: "Bread", hint: "Tear", art: dish("Banh mi").art),
    ]

    static let yesNoOptions = [
        WSIEAnswerOption(id: "yes", title: "Yes", hint: "Bring the heat"),
        WSIEAnswerOption(id: "no", title: "No", hint: "Keep it mild"),
        WSIEAnswerOption(id: "notSure", title: "Not sure"),
    ]

    static let multiOptions = [
        WSIEAnswerOption(id: "thai", title: "Thai", art: dish("Pad kra pao").art),
        WSIEAnswerOption(id: "mexican", title: "Mexican", art: dish("Tacos al pastor").art),
        WSIEAnswerOption(id: "italian", title: "Italian", art: dish("Margherita slice").art),
        WSIEAnswerOption(id: "korean", title: "Korean", art: dish("Bibimbap").art),
    ]

    /// The multi-choice with none picked, on the questions page: other
    /// cuisines than `multiOptions`, which the answers page shows.
    static let otherMultiOptions = [
        WSIEAnswerOption(id: "japanese", title: "Japanese", art: dish("Tonkotsu ramen").art),
        WSIEAnswerOption(id: "greek", title: "Greek", art: dish("Greek salad").art),
        WSIEAnswerOption(id: "ethiopian", title: "Ethiopian", art: dish("Doro wat").art),
        WSIEAnswerOption(id: "peruvian", title: "Peruvian", art: dish("Lomo saltado").art),
    ]

    static let stickers = [
        WSIESticker(id: "warm", label: "Warm", art: dish("Gumbo").art),
        WSIESticker(id: "spicy", label: "Spicy"),
    ]

    static let refineChips = [
        WSIEChipItem(id: "lighter", title: "Lighter"),
        WSIEChipItem(id: "spicier", title: "Spicier"),
        WSIEChipItem(id: "noMeat", title: "No meat"),
        WSIEChipItem(id: "openNow", title: "Open now", isSelected: true),
        WSIEChipItem(id: "cheaper", title: "Cheaper", isSelected: false),
    ]

    /// The row without Undo. No other chip on the page has these words: the
    /// tour's audit cannot tell apart two elements with one label.
    static let placeChips = [
        WSIEChipItem(id: "quieter", title: "Quieter"),
        WSIEChipItem(id: "outdoors", title: "Outdoors"),
    ]

    /// A label longer than the small phone's row at AX3, beside a short one.
    static let longChips = [
        WSIEChipItem(id: "short", title: "Closer"),
        WSIEChipItem(id: "long", title: "Takes reservations for large groups tonight", isSelected: true),
    ]
}

#endif
