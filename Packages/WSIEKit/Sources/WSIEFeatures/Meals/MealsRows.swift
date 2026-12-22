import Foundation
import SwiftUI
import WSIEData
import WSIEDesign
import WSIEServices

/// One saved meal: the dish, its "More" menu, and under them its place as
/// looked up now. With no place found, or none saved, the row is the dish
/// alone (D9). The row asks for its place once it is on screen.
struct MealsSavedRow: View {
    let model: MealsModel
    let meal: SavedMeal

    var body: some View {
        let name = model.dishName(meal.dishId)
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
        .task(id: meal.place.map { MealsLookupKey(ref: $0, load: model.loadCount) }) {
            guard let ref = meal.place else { return }
            await model.lookUp(ref)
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
                        WSIETextButton(MealsCopy.yes) { Task { await model.answer(entry, ate: true) } }
                        WSIETextButton(MealsCopy.no) { Task { await model.answer(entry, ate: false) } }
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
    let items: Items

    init(title: String, detail: String?, menuLabel: String, @ViewBuilder items: () -> Items) {
        self.title = title
        self.detail = detail
        self.menuLabel = menuLabel
        self.items = items()
    }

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
/// place row with no number (Meals has no map). Its provider's line: Yelp's
/// attribution for a Yelp place, the "Apple Maps" tag for an Apple one.
struct MealsPlaceRow: View {
    let model: MealsModel
    let place: Place
    let dishId: String
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        WSIEPlaceRow(
            number: nil,
            name: place.name,
            meta: MealsCopy.meta(place),
            metaAccessibilityLabel: MealsCopy.spokenMeta(place),
            closedLabel: place.isClosedNow == true ? MealsCopy.closedNow : nil,
            isNearest: false,
            directionsLabel: MealsCopy.directionsLabel(place.name),
            onDirections: directions
        ) {
            if place.source == .yelp {
                if let business = place.link.flatMap(WSIEYelpBusinessLink.init) {
                    yelpLine(business)
                        .environment(\.openURL, OpenURLAction { _ in
                            Task { await model.providerLinkOpened(.yelp, dishId: dishId) }
                            return .systemAction
                        })
                }
            } else if place.source == .apple {
                WSIETag(MealsCopy.appleMaps)
            }
        }
    }

    /// Yelp's full line when Yelp gave a rating and a count; else the
    /// logo and link alone.
    @ViewBuilder
    private func yelpLine(_ business: WSIEYelpBusinessLink) -> some View {
        if let rating = place.rating, let count = rating.reviewCount {
            WSIEYelpAttribution(rating: rating.stars, reviewCount: MealsCopy.reviewCount(count), business: business)
        } else {
            WSIEYelpAttribution(business: business, linkTitle: MealsCopy.viewOnYelp)
        }
    }

    private func directions() {
        haptics?.play(.directions)
        Task { await model.openDirections(to: place, dishId: dishId) }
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
    static let cancel = "Cancel"
    static let question = "Did you eat it?"
    static let yes = "Yes"
    static let no = "No"
    static let closedNow = "Closed now"
    static let appleMaps = "Apple Maps"
    static let viewOnYelp = "View on Yelp"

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
    static func forgetLabel(_ dish: String) -> String { "Forget \(dish)" }
    static func spokenQuestion(_ dish: String) -> String { "Did you eat \(dish)?" }
    static func directionsLabel(_ place: String) -> String { "Directions to \(place)" }

    static func reviewCount(_ count: Int) -> String {
        count == 1 ? "1 review" : "\(count.formatted()) reviews"
    }

    /// The day a meal was chosen, "Dec 15, 2026", in the phone's zone.
    static func day(_ date: Date, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "$$ · Thai": the price and the first category. A lookup by id has no
    /// distance (`PlaceLookup`), so there is none to show. With neither,
    /// the address.
    static func meta(_ place: Place) -> String {
        let parts = [place.priceText, place.categories.first].compactMap { $0 }
        return parts.isEmpty ? place.address ?? "" : parts.joined(separator: " · ")
    }

    /// The meta line in words: "Price 2 of 4, Thai".
    static func spokenMeta(_ place: Place) -> String {
        let parts = [place.priceLevel.map { "Price \($0) of 4" }, place.categories.first].compactMap { $0 }
        return parts.isEmpty ? place.address ?? "" : parts.joined(separator: ", ")
    }
}
