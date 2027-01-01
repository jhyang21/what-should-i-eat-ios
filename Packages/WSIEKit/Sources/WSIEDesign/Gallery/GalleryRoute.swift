#if DEBUG
import Foundation

/// One page of the component gallery. Each case needs a line in
/// `UITests/TourRegistry.swift`; `scripts/lint_design.py` fails CI if one
/// is missing, so a new page cannot skip the screenshot tour.
public nonisolated enum WSIEGalleryPage: String, CaseIterable, Sendable, Hashable, Identifiable {
    case type
    case colors
    case glyphs
    case buttons
    case chips
    /// Every question with nothing picked. Picked cards are on `answers`, so
    /// no screen of either page shows more than six whole answer cards with a
    /// glyph, the most a question asks with (DesignDoc.md, section 9).
    case questions
    case answers
    case fields
    case dish
    case reveal
    case diet
    case places
    /// A stress page for the place row, not a screen: as many rows as the
    /// service can return, so the tour times the audit at that length and
    /// audits two-digit number badges (DesignDoc.md, section 9).
    case longPlaces
    case states
    case map
    case meals
    /// A fixture that breaks a rule on purpose: its end line sits under the
    /// pinned bar, and the tour must report that (DesignDoc.md, section 10).
    case coveredEnd

    public var id: String { rawValue }

    /// The page's heading, shown on the page and in the index.
    public var title: String {
        switch self {
        case .type: return "Type"
        case .colors: return "Colors and placemats"
        case .glyphs: return "Dish glyphs"
        case .buttons: return "Buttons"
        case .chips: return "Chips"
        case .questions: return "Questions"
        case .answers: return "Answers"
        case .fields: return "Text fields"
        case .dish: return "Dish card"
        case .reveal: return "Reveal"
        case .diet: return "Diet notes"
        case .places: return "Places"
        case .longPlaces: return "Places, longest list"
        case .states: return "Empty and error states"
        case .map: return "Map card"
        case .meals: return "Meals parts"
        case .coveredEnd: return "Fixture: end line under the bar"
        }
    }
}

/// Accessibility identifiers the screenshot tour waits for. The UI test
/// target cannot import this module, so `UITests/TourRegistry.swift` spells
/// the same strings; the lint checks they match.
public nonisolated enum WSIEGalleryID {
    /// On every page's heading: `gallery.<page>`.
    public static func page(_ page: WSIEGalleryPage) -> String { "gallery.\(page.rawValue)" }
    /// The gallery index.
    public static let index = "gallery.index"
    /// The last element of every page; at the bottom, the tour checks it is on screen.
    public static let end = "tour.end"
    /// The font check on the type page.
    public static let fonts = "gallery.fonts"
    /// The type page's short word and its word too wide for one line at any
    /// toured size, which must break at a syllable with a hyphen. The tour
    /// checks only that it takes more than one line, stays on the screen and
    /// reads plain (`TourChecks.longWordBreaks`).
    public static let wordWhole = "gallery.word.whole"
    public static let wordBroken = "gallery.word.broken"
    public static let wordBrokenText = "ACKNOWLEDGEMENTS"
    /// A places page's one word in the review count's style. It cannot wrap
    /// and starts at the page's margin, so the tour measures each count's
    /// height and trailing edge from it (`TourChecks.yelpAttribution`).
    /// Gallery only: no screen of the app shows it.
    public static let countLine = "gallery.countLine"
    /// A component shown held down, beside its resting copy. The tour's
    /// audit tells elements apart by type, identifier and label, so a copy
    /// with the same label needs an identifier of its own (DesignDoc.md,
    /// section 9).
    public static let pressed = "gallery.pressed"
    /// A states page action whose title another action on the page also
    /// shows, so the audit can tell the two apart.
    public static func stateAction(_ state: String) -> String { "gallery.state.\(state)" }
    /// The chips page's one-shot chip and its toggle chips off and on. The
    /// tour checks the toggles' trait and state (`TourChecks.toggleChips`).
    public static let chipAction = "gallery.chip.action"
    public static let chipOff = "gallery.chip.off"
    public static let chipOn = "gallery.chip.on"
    /// The meals page's segmented controls, two segments, three, three with
    /// short labels, and two shown pressed, and its icon menu with the name
    /// it reads. The tour checks each segment's role, place and selection,
    /// and the menu's role and name (`TourChecks.mealsParts`).
    public static let segmentedTwo = "gallery.segmented.two"
    public static let segmentedThree = "gallery.segmented.three"
    public static let segmentedThreeShort = "gallery.segmented.threeShort"
    public static let segmentedPressed = "gallery.segmented.pressed"
    public static let iconMenu = "gallery.iconMenu"
    public static let iconMenuLabel = "More for Pho Saigon Noodle"
    /// The fields page's text field in one state. The tour checks each is a
    /// text field and that a note or problem is read with it
    /// (`TourChecks.fieldsReadTheirMessage`).
    public static func field(_ state: WSIEGalleryFieldState) -> String { "gallery.field.\(state.rawValue)" }
    /// The buttons page's text button with a row to itself, so its label is
    /// one line. The tour holds every top bar button to its height
    /// (`TourChecks.topBarLabelsStayOnOneLine`).
    public static let oneLineTextButton = "gallery.textButton.oneLine"
    /// One button of a top bar on the buttons page.
    public static func topBar(_ button: String) -> String { "gallery.topBar.\(button)" }
    /// The type page's sample line in one text style.
    public static func typeSample(_ style: String) -> String { "gallery.type.\(style)" }
}

/// The states the fields page shows, one text field each.
public nonisolated enum WSIEGalleryFieldState: String, CaseIterable, Sendable {
    case empty, filled, note, problem, long
}

/// Which gallery the launch arguments ask for.
///
///     -uitest-fixture gallery                       the index
///     -uitest-fixture gallery -uitest-gallery-page chips   one page
public nonisolated struct WSIEGalleryRoute: Sendable, Hashable {
    public static let fixtureArgument = "-uitest-fixture"
    public static let fixtureName = "gallery"
    public static let pageArgument = "-uitest-gallery-page"

    /// nil opens the index.
    public let page: WSIEGalleryPage?

    public init(page: WSIEGalleryPage?) {
        self.page = page
    }

    /// nil unless the arguments ask for the gallery. An unknown page name
    /// opens the index, so a typo shows up as the wrong screen in the tour
    /// rather than as the app.
    public init?(arguments: [String]) {
        guard Self.value(after: Self.fixtureArgument, in: arguments) == Self.fixtureName else { return nil }
        self.page = Self.value(after: Self.pageArgument, in: arguments).flatMap(WSIEGalleryPage.init(rawValue:))
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}

#endif
