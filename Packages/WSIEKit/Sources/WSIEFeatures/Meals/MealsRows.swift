import Foundation
import SwiftUI
import WSIEData
import WSIEDesign
import WSIEServices

/// The rows built of either Meals list. It builds more when the last one
/// built comes on screen (`MealsWindow`), and tells each row whether it is
/// on screen. The tour's one long state, `meals-saved-long`, runs this
/// growth for Saved; no test covers the closures `MealsContent` gives it for
/// History.
struct MealsList<Row: Identifiable, Content: View>: View {
    let built: ArraySlice<Row>
    let isCut: (Row) -> Bool
    let buildMore: () -> Void
    @ViewBuilder let content: (Row, Bool) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s6) {
            ForEach(built) { row in
                MealsListRow(isCut: isCut(row), buildMore: buildMore) { onScreen in
                    content(row, onScreen)
                }
            }
        }
    }
}

/// One row's place in `MealsList`: it holds whether the row is on screen.
struct MealsListRow<Content: View>: View {
    let isCut: Bool
    let buildMore: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @State private var onScreen = false

    var body: some View {
        content(onScreen)
            .onScrollVisibilityChange { onScreen = $0 }
            .onChange(of: onScreen && isCut) { _, needsMore in
                if needsMore { buildMore() }
            }
    }
}

/// One saved meal: the dish, its "More" menu, and under them its place as
/// looked up now. With no place found, none saved, a place that cannot
/// carry its source's attribution, or a Yelp place while the Yelp switch is
/// off (`MealsPlaceLine`), the row is the dish alone (D9). The row asks for
/// its place once it is on screen and the lookup has resumed.
struct MealsSavedRow: View {
    let model: MealsModel
    let meal: SavedMeal
    let onScreen: Bool

    var body: some View {
        let name = model.dishName(meal.dishId)
        let lookup = model.lookupKey(for: meal, onScreen: onScreen)
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            MealsRowHeading(title: name, detail: nil, menuLabel: MealsCopy.moreLabel(name)) {
                Button(MealsCopy.remove) { model.remove(meal) }
                Button(MealsCopy.forget, role: .destructive) { model.askToForget(meal.dishId) }
            }
            if let place = meal.place.flatMap({ model.places[$0] }) {
                MealsPlaceRow(model: model, place: place, dishId: meal.dishId)
            }
        }
        .accessibilityElement(children: .contain)
        .task(id: lookup) {
            guard let lookup else { return }
            await model.lookUp(lookup.ref)
        }
    }
}

/// One history entry: the dish, the day it was chosen, its "More" menu,
/// then "Did you eat it?" with Yes and No while pending, else the answer in
/// words.
struct MealsHistoryRow: View {
    let model: MealsModel
    let entry: MealHistoryEntry

    var body: some View {
        let name = model.dishName(entry.dishId)
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            MealsRowHeading(
                title: name,
                detail: MealsCopy.day(entry.chosenAt, timeZone: model.deps.timeZone),
                menuLabel: MealsCopy.moreLabel(name)
            ) {
                Button(MealsCopy.remove) { model.remove(entry) }
                Button(MealsCopy.forget, role: .destructive) { model.askToForget(entry.dishId) }
            }
            switch entry.confirmation {
            case .pending:
                VStack(alignment: .leading, spacing: WSIESpace.s1) {
                    Text(MealsCopy.question)
                        .wsieText(WSIEType.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(MealsCopy.spokenQuestion(name))
                    WSIEAdaptiveStack {
                        WSIETextButton(MealsCopy.yes) { model.answer(entry, ate: true) }
                            .accessibilityLabel(MealsCopy.yesLabel(name))
                        WSIETextButton(MealsCopy.no) { model.answer(entry, ate: false) }
                            .accessibilityLabel(MealsCopy.noLabel(name))
                        Spacer(minLength: 0)
                    }
                }
                .accessibilityElement(children: .contain)
            case .eaten, .notEaten:
                Text(MealsCopy.answer(entry.confirmation))
                    .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A row's top line: the dish (and the day, for history) and the "More"
/// menu. At accessibility sizes the menu goes under the name, so the name
/// keeps the row's full width.
struct MealsRowHeading<Items: View>: View {
    let title: String
    let detail: String?
    let menuLabel: String
    @ViewBuilder let items: Items

    var body: some View {
        WSIEAdaptiveStack(verticalAlignment: .top) {
            VStack(alignment: .leading, spacing: WSIESpace.s1) {
                Text(title)
                    .wsieText(WSIEType.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail)
                        .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            WSIEIconMenu(systemImage: WSIEIcon.more, accessibilityLabel: menuLabel) {
                items
            }
        }
    }
}

/// A saved meal's place as looked up now, through the design module's
/// place row with no number (Meals has no map), under its provider's line:
/// Yelp's full attribution or the "Apple Maps" tag. A `.dishOnly` line
/// shows nothing at all. Directions shows only when Apple Maps can be
/// given an address or a coordinate.
struct MealsPlaceRow: View {
    let model: MealsModel
    let place: Place
    let dishId: String
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        switch model.placeLine(place) {
        case .dishOnly:
            EmptyView()
        case let .yelp(business, stars, reviewCount):
            row(WSIEYelpAttribution(rating: stars, reviewCount: reviewCount, business: business)
                .environment(\.openURL, OpenURLAction { _ in
                    model.providerLinkOpened(.yelp, dishId: dishId)
                    return .systemAction
                }))
        case .apple:
            row(WSIETag(MealsCopy.appleMaps))
        }
    }

    private func row<ProviderLine: View>(_ providerLine: ProviderLine) -> some View {
        WSIEPlaceRow(
            number: nil,
            name: place.name,
            meta: MealsCopy.meta(place),
            metaAccessibilityLabel: MealsCopy.spokenMeta(place),
            closedLabel: place.isClosedNow == true ? MealsCopy.closedNow : nil,
            isNearest: false,
            directions: DirectionsLink.url(for: place) == nil
                ? nil : WSIEDirectionsAction(label: MealsCopy.directionsLabel(place.name), action: directions),
            rating: { providerLine }
        )
    }

    /// The haptic plays only once Apple Maps opened.
    private func directions() {
        Task {
            guard await model.openDirections(to: place, dishId: dishId) else { return }
            haptics?.play(.directions)
        }
    }
}

/// Every word Meals shows or speaks (DesignDoc.md, Copy): titles of four
/// words or fewer, controls of three, errors of five; what a control cuts
/// stays in its VoiceOver label.
enum MealsCopy {
    static let title = "Meals"
    static let close = "Close"
    static let saved = "Saved"
    static let history = "History"
    static let noSaved = "Nothing saved yet."
    static let noHistory = "No meals yet."
    static let tryAgain = "Try again"
    static let remove = "Remove"
    static let forget = "Forget this dish"
    static let forgetTitle = "Forget this dish?"
    /// What is lost. "Only", since the saved meals and history stay.
    static let forgetConsequence = "Only its picks and passes are forgotten."
    static let cancel = "Cancel"
    static let question = "Did you eat it?"
    static let yes = "Yes"
    static let no = "No"
    static let closedNow = "Closed now"
    static let appleMaps = "Apple Maps"

    static func words(for failure: MealsFailure) -> String {
        switch failure {
        case .load: "Can't load meals."
        case .remove: "Couldn't remove."
        case .answer: "Couldn't save."
        case .forget: "Couldn't forget."
        }
    }

    static func answer(_ confirmation: MealConfirmation) -> String {
        switch confirmation {
        case .eaten: "Eaten"
        case .notEaten: "Not eaten"
        case .pending: question
        }
    }

    static func moreLabel(_ dish: String) -> String { "More for \(dish)" }
    /// Each label starts with its control's visible words (WCAG 2.2, SC
    /// 2.5.3 Label in Name), then names the dish.
    static func forgetLabel(_ dish: String) -> String { "\(forget), \(dish)" }
    static func yesLabel(_ dish: String) -> String { "\(yes), \(dish)" }
    static func noLabel(_ dish: String) -> String { "\(no), \(dish)" }
    static func spokenQuestion(_ dish: String) -> String { "Did you eat \(dish)?" }
    static func directionsLabel(_ place: String) -> String { "Directions to \(place)" }

    /// The day a meal was chosen, "Dec 15, 2026", in the phone's zone.
    static func day(_ date: Date, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "$$ · Thai": the price and the first category. A lookup by id has no
    /// distance (`PlaceLookup`), so there is none to show. With neither,
    /// the address, else nil, which leaves the line out. Blank text counts
    /// as none.
    static func meta(_ place: Place) -> String? {
        metaLine(place, price: place.priceText, separator: " · ")
    }

    /// The meta line in words: "Price 2 of 4, Thai".
    static func spokenMeta(_ place: Place) -> String? {
        metaLine(place, price: place.priceLevel.map { "Price \($0) of 4" }, separator: ", ")
    }

    private static func metaLine(_ place: Place, price: String?, separator: String) -> String? {
        let parts = [price, filled(place.categories.first)].compactMap { $0 }
        return parts.isEmpty ? filled(place.address) : parts.joined(separator: separator)
    }

    /// `text` without the space around it; nil when nothing is left.
    private static func filled(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
