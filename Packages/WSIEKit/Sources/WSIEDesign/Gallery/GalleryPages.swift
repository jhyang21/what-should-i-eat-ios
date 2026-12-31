#if DEBUG
import SwiftUI
import UIKit

// One view per WSIEGalleryPage. Each shows every state DesignDoc.md lists
// for its components. Taps do nothing unless a state needs them. No two
// elements on a page share a type, identifier and label where the audit
// could flag one: a copy gets its own sample or identifier
// (DesignDoc.md, section 9).

extension View {
    /// Shows a component held down, beside its resting copy. The press
    /// style adds the "Shown pressed" hint.
    func wsieGalleryPressed() -> some View {
        environment(\.wsieForcePressed, true)
            .accessibilityIdentifier(WSIEGalleryID.pressed)
    }
}

// MARK: - Type

struct WSIEGalleryTypePage: View {
    private static let styles: [(name: String, style: WSIETextStyle)] = [
        ("display", WSIEType.display),
        ("title", WSIEType.title),
        ("headline", WSIEType.headline),
        ("body", WSIEType.body),
        ("callout", WSIEType.callout),
        ("footnote", WSIEType.footnote),
        ("button", WSIEType.button),
        ("eyebrow", WSIEType.eyebrow),
    ]

    /// Faces UIKit cannot load. Empty when the app registered all four.
    private var missingFaces: [String] {
        WSIEFontFace.all.filter { UIFont(name: $0, size: WSIEType.body.size) == nil }
    }

    /// The tour asserts this line starts with "All".
    private var fontStatus: String {
        let missing = missingFaces
        return missing.isEmpty
            ? "All \(WSIEFontFace.all.count) fonts loaded"
            : "Fonts missing: \(missing.joined(separator: ", "))"
    }

    var body: some View {
        WSIEGalleryPageFrame(page: .type) {
            Text(fontStatus)
                .wsieText(WSIEType.callout, color: missingFaces.isEmpty ? WSIEColor.positive : WSIEColor.caution)
                .accessibilityIdentifier(WSIEGalleryID.fonts)
            ForEach(Self.styles, id: \.name) { sample in
                WSIEGallerySection(title: sample.name) {
                    Text(WSIEGallerySample.pangram)
                        .wsieText(sample.style)
                        .accessibilityIdentifier(WSIEGalleryID.typeSample(sample.name))
                }
            }
            WSIEGallerySection(title: "Word wider than its line") {
                WSIEWords("Soup", style: WSIEType.display, id: WSIEGalleryID.wordWhole)
                WSIEWords(WSIEGalleryID.wordBrokenText, style: WSIEType.display, id: WSIEGalleryID.wordBroken)
            }
        }
    }
}

// MARK: - Colors

struct WSIEGalleryColorsPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .colors) {
            WSIEGallerySection(title: "Roles") {
                WSIEFlowLayout(spacing: WSIESpace.s4, lineSpacing: WSIESpace.s3) {
                    ForEach(WSIEColor.all, id: \.name) { role in
                        swatch(role.color, name: role.name)
                    }
                }
            }
            WSIEGallerySection(title: "Placemats") {
                WSIEFlowLayout(spacing: WSIESpace.s4, lineSpacing: WSIESpace.s3) {
                    swatch(WSIEPlacemat.neutral, name: "neutral")
                    ForEach(WSIEPlacemat.cuisineIDs, id: \.self) { id in
                        swatch(WSIEPlacemat.color(forCuisine: id), name: id)
                    }
                }
            }
        }
    }

    private func swatch(_ color: Color, name: String) -> some View {
        HStack(spacing: WSIESpace.s2) {
            Circle()
                .fill(color)
                .overlay { Circle().strokeBorder(WSIEColor.hairline, lineWidth: WSIESize.hairlineWidth) }
                .frame(width: WSIESize.minTapTarget, height: WSIESize.minTapTarget)
                .accessibilityHidden(true)
            Text(name)
                .wsieText(WSIEType.footnote)
        }
    }
}

// MARK: - Glyphs

struct WSIEGalleryGlyphsPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .glyphs) {
            WSIEGallerySection(title: "Empty plate") {
                WSIEDishGlyph(.emptyPlate, size: WSIESize.glyphAnswer)
            }
            WSIEGallerySection(title: "Every example dish") {
                WSIEFlowLayout(spacing: WSIESpace.s4, lineSpacing: WSIESpace.s4) {
                    ForEach(WSIEGlyphCatalog.examples, id: \.dish) { example in
                        VStack(spacing: WSIESpace.s1) {
                            WSIEDishGlyph(example.art, size: WSIESize.glyphTile)
                            Text(example.dish)
                                .wsieText(WSIEType.footnote)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            WSIEGallerySection(title: "One dish per format") {
                WSIEFlowLayout(spacing: WSIESpace.s4, lineSpacing: WSIESpace.s4) {
                    ForEach(WSIEDishArtMap.formatSamples, id: \.format) { sample in
                        VStack(spacing: WSIESpace.s1) {
                            WSIEDishGlyph(WSIEDishArtMap.art(forDish: sample.dish) ?? .emptyPlate, size: WSIESize.glyphTile)
                            Text(sample.name)
                                .wsieText(WSIEType.footnote)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            WSIEGallerySection(title: "Sizes") {
                WSIEFlowLayout(spacing: WSIESpace.s4, lineSpacing: WSIESpace.s4) {
                    ForEach([WSIESize.glyphInline, WSIESize.glyphTile, WSIESize.glyphAnswer, WSIESize.glyphHero], id: \.self) { size in
                        WSIEDishGlyph(WSIEGallerySample.hero.art, size: size)
                    }
                }
            }
        }
    }
}

// MARK: - Buttons

struct WSIEGalleryButtonsPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .buttons) {
            WSIEGallerySection(title: "Primary") {
                WSIEPrimaryButton("I'm having this") {}
                // The identifier keeps the pressed copy's key apart from the
                // plain one's whichever of the two identifiers SwiftUI keeps.
                WSIEPrimaryButton("I'm having this", identifier: WSIEGalleryID.pressed) {}
                    .wsieGalleryPressed()
                WSIEPrimaryButton("Finding places", isLoading: true) {}
                WSIEPrimaryButton("Type a place", systemImage: WSIEIcon.forward, size: .compact) {}
            }
            WSIEGallerySection(title: "Secondary") {
                WSIESecondaryButton("Help me choose") {}
                WSIESecondaryButton("Help me choose") {}
                    .wsieGalleryPressed()
                WSIESecondaryButton("Try again", systemImage: WSIEIcon.forward, size: .compact) {}
            }
            WSIEGallerySection(title: "Icon only") {
                HStack(spacing: WSIESpace.s3) {
                    WSIEIconButton(systemImage: WSIEIcon.directions, accessibilityLabel: "Directions to Thai Basil Kitchen", isPrimary: true) {}
                    WSIEIconButton(systemImage: WSIEIcon.directions, accessibilityLabel: "Directions to Lotus Thai", isPrimary: false) {}
                }
            }
            WSIEGallerySection(title: "Text") {
                WSIETextButton("Undo", systemImage: WSIEIcon.undo) {}
                WSIETextButton("Not now") {}
                    .accessibilityIdentifier(WSIEGalleryID.oneLineTextButton)
            }
            WSIEGallerySection(title: "Top bar, three buttons") {
                WSIETopBar() {
                    WSIETextButton("Start over") {}
                        .accessibilityIdentifier(WSIEGalleryID.topBar("session.startOver"))
                    WSIETextButton("Meals") {}
                        .accessibilityIdentifier(WSIEGalleryID.topBar("session.meals"))
                    WSIETextButton("Settings") {}
                        .accessibilityIdentifier(WSIEGalleryID.topBar("session.settings"))
                }
            }
            WSIEGallerySection(title: "Top bar, two buttons") {
                WSIETopBar() {
                    WSIETextButton("Meals") {}
                        .accessibilityIdentifier(WSIEGalleryID.topBar("home.meals"))
                    WSIETextButton("Settings") {}
                        .accessibilityIdentifier(WSIEGalleryID.topBar("home.settings"))
                }
            }
            WSIEGallerySection(title: "Plate") {
                WSIEPlateButton(title: "Just tell me") {}
            }
        }
    }
}

// MARK: - Chips

struct WSIEGalleryChipsPage: View {
    @State private var chips = WSIEGallerySample.refineChips
    @State private var undone = false

    var body: some View {
        WSIEGalleryPageFrame(page: .chips) {
            WSIEGallerySection(title: "One chip per state") {
                WSIEFlowLayout() {
                    WSIEChip(WSIEChipItem(id: "rest", title: "Lighter")) {}
                        .accessibilityIdentifier(WSIEGalleryID.chipAction)
                    WSIEChip(WSIEChipItem(id: "pressed", title: "Cheaper")) {}
                        .wsieGalleryPressed()
                    WSIEChip(WSIEChipItem(id: "off", title: "Closer", isSelected: false)) {}
                        .accessibilityIdentifier(WSIEGalleryID.chipOff)
                    WSIEChip(WSIEChipItem(id: "on", title: "Open now", isSelected: true)) {}
                        .accessibilityIdentifier(WSIEGalleryID.chipOn)
                }
            }
            WSIEGallerySection(title: "Tags") {
                WSIEFlowLayout(spacing: WSIESpace.s2, lineSpacing: WSIESpace.s2, alignment: .center) {
                    WSIETag("Apple Maps")
                    WSIETag("Vegetarian")
                    WSIETag("Halal", notApplied: "not applied to this search")
                    WSIERemovableTag("Closer", accessibilityLabel: "Remove Closer") {}
                    WSIERemovableTag("Cheaper", notApplied: "not applied to this search",
                                     accessibilityLabel: "Remove Cheaper") {}
                }
            }
            WSIEGallerySection(title: "Refine row with Undo") {
                WSIEChipRow(label: "Refine", items: chips, undoTitle: undone ? nil : "Undo", onUndo: { undone = true }) { item in
                    guard let index = chips.firstIndex(of: item), let isSelected = item.isSelected else { return }
                    withWSIEAnimation(.tap) {
                        chips[index] = WSIEChipItem(id: item.id, title: item.title, isSelected: !isSelected)
                    }
                }
                .padding(.horizontal, -WSIESize.screenMargin)
            }
            WSIEGallerySection(title: "Refine row without Undo") {
                WSIEChipRow(label: "Places", items: WSIEGallerySample.placeChips) { _ in }
                    .padding(.horizontal, -WSIESize.screenMargin)
            }
            // At AX3 the long chip takes its own line and wraps between words.
            WSIEGallerySection(title: "Long chip label") {
                WSIEChipRow(label: "Long", items: WSIEGallerySample.longChips) { _ in }
                    .padding(.horizontal, -WSIESize.screenMargin)
            }
        }
    }
}

// MARK: - Questions

struct WSIEGalleryQuestionsPage: View {
    @State private var empty: Set<String> = []

    var body: some View {
        WSIEGalleryPageFrame(page: .questions) {
            WSIEGallerySection(title: "Either or") {
                WSIEWords("Noodles or rice?", style: WSIEType.title)
                WSIEEitherOrQuestion(
                    first: WSIEGallerySample.questionOptions[0],
                    second: WSIEGallerySample.questionOptions[1],
                    eitherTitle: "Either",
                    onPick: { _ in }, onEither: {}
                )
            }
            WSIEGallerySection(title: "Yes, no, not sure") {
                WSIEWords("Spicy today?", style: WSIEType.title)
                WSIEStackedQuestion(options: WSIEGallerySample.yesNoOptions) { _ in }
            }
            WSIEGallerySection(title: "Multi-choice, none picked") {
                WSIEMultiChoiceQuestion(options: WSIEGallerySample.otherMultiOptions, selection: $empty, doneTitle: "Done") {}
            }
            WSIEGallerySection(title: "Either or with Not sure") {
                WSIEEitherOrQuestion(
                    first: WSIEGallerySample.notSureOptions[0],
                    second: WSIEGallerySample.notSureOptions[1],
                    eitherTitle: "Either works",
                    notSureTitle: "No idea",
                    onPick: { _ in }, onEither: {}, onNotSure: {}
                )
            }
        }
    }
}

// MARK: - Answers

struct WSIEGalleryAnswersPage: View {
    @State private var cuisines: Set<String> = ["thai"]

    var body: some View {
        WSIEGalleryPageFrame(page: .answers) {
            WSIEGallerySection(title: "Answers so far") {
                WSIESoFarRow(label: "So far", stickers: WSIEGallerySample.stickers, undoTitle: "Undo", onUndo: {})
                WSIESoFarRow(label: "So far", stickers: [], undoTitle: "Undo", onUndo: nil)
            }
            WSIEGallerySection(title: "Answer card pressed and picked") {
                WSIEAnswerCard(WSIEGallerySample.cardOptions[0]) {}
                    .wsieGalleryPressed()
                WSIEAnswerCard(WSIEGallerySample.cardOptions[1], isSelected: true) {}
            }
            WSIEGallerySection(title: "Multi-choice, one picked") {
                WSIEMultiChoiceQuestion(options: WSIEGallerySample.multiOptions, selection: $cuisines, doneTitle: "Done") {}
            }
        }
    }
}

// MARK: - Fields

struct WSIEGalleryFieldsPage: View {
    @State private var empty = ""
    @State private var filled = "Koreatown"
    @State private var noted = ""
    @State private var problem = "Atlantis"
    // At AX3 the long entry runs past the field's width and the label and
    // message wrap.
    @State private var long = "The corner of Wilshire Boulevard and South Western Avenue, Koreatown"

    var body: some View {
        WSIEGalleryPageFrame(page: .fields) {
            WSIEGallerySection(title: "Empty, with a prompt") {
                WSIETextField("Place", text: $empty, prompt: "City or street", id: WSIEGalleryID.field(.empty))
            }
            WSIEGallerySection(title: "Filled") {
                WSIETextField("Neighbourhood", text: $filled, id: WSIEGalleryID.field(.filled), submitLabel: .search)
            }
            WSIEGallerySection(title: "With a note") {
                WSIETextField("Something to avoid", text: $noted, prompt: "A food or an ingredient",
                              id: WSIEGalleryID.field(.note), message: .note("Type one food at a time."))
            }
            WSIEGallerySection(title: "With a problem") {
                WSIETextField("Town", text: $problem, id: WSIEGalleryID.field(.problem),
                              message: .problem("Can't find Atlantis."))
            }
            WSIEGallerySection(title: "Long entry and long label") {
                WSIETextField("Where should we look for somewhere to eat tonight?", text: $long,
                              id: WSIEGalleryID.field(.long),
                              message: .note("A street corner, a neighbourhood or a whole city all work here."))
            }
        }
    }
}

// MARK: - Dish

struct WSIEGalleryDishPage: View {
    var body: some View {
        WSIEPinnedActionLayout {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                WSIEGalleryHeading(page: .dish)
                WSIEGallerySection(title: "Answer card, still") {
                    WSIEGalleryDishCard(isRevealed: true)
                }
                WSIEGallerySection(title: "Reason line") {
                    WSIEReasonLine(WSIEGallerySample.otherReason)
                }
                WSIEGallerySection(title: "Or maybe") {
                    WSIEAlternativeTiles(WSIEGallerySample.alternativeTiles, actionLabel: "Swap") { _ in }
                }
                WSIEGallerySection(title: "Alternative pressed") {
                    WSIEAlternativeTiles([WSIEGallerySample.pressedTile], actionLabel: "Swap") { _ in }
                        .wsieGalleryPressed()
                }
                WSIEGalleryEnd()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
        } action: {
            WSIEPrimaryButton("I'm having this") {}
        }
    }
}

/// The hero sample as an answer card.
struct WSIEGalleryDishCard: View {
    let isRevealed: Bool
    var timeline = WSIERevealTimeline(toppingCount: WSIEGallerySample.hero.art.toppings.count)

    var body: some View {
        let hero = WSIEGallerySample.hero
        WSIEDishCard(
            art: hero.art,
            eyebrow: WSIEGallerySample.eyebrow(for: hero),
            name: "Thai basil chicken",
            nativeName: hero.dish,
            reason: WSIEGallerySample.reason,
            diet: WSIEDietNote(.pass, subject: WSIEGallerySample.dietPassSubject),
            timeline: timeline,
            isRevealed: isRevealed
        )
    }
}

// MARK: - Reveal

struct WSIEGalleryRevealPage: View {
    @State private var isRevealed = false
    @State private var refine = false

    private var timeline: WSIERevealTimeline {
        WSIERevealTimeline(toppingCount: WSIEGallerySample.hero.art.toppings.count, growsPlacemat: !refine)
    }

    var body: some View {
        WSIEGalleryPageFrame(page: .reveal) {
            WSIEGalleryDishCard(isRevealed: isRevealed, timeline: timeline)
                .wsieRevealHaptics(timeline, isRevealed: isRevealed)
            WSIEFlowLayout() {
                WSIESecondaryButton("Replay", size: .compact) { replay(refine: false) }
                WSIESecondaryButton("Replay as a refine", size: .compact) { replay(refine: true) }
            }
            WSIEGallerySection(title: "Haptic beats") {
                beats(timeline.resolved(reduceMotion: false), title: "Full motion")
                beats(timeline.resolved(reduceMotion: true), title: "Reduce Motion")
            }
        }
        .task { isRevealed = true }
    }

    private func replay(refine: Bool) {
        self.refine = refine
        isRevealed = false
        Task {
            try? await Task.sleep(for: .seconds(WSIEDuration.fade))
            isRevealed = true
        }
    }

    private func beats(_ plan: WSIERevealTimeline, title: String) -> some View {
        let lines = plan.beats.map { "\($0.event.rawValue) at \($0.time.formatted(.number.precision(.fractionLength(2))))\u{00A0}s" }
        let total = plan.totalDuration.formatted(.number.precision(.fractionLength(2)))
        return VStack(alignment: .leading, spacing: WSIESpace.s1) {
            Text(title)
                .wsieText(WSIEType.headline)
            Text(lines.joined(separator: "\n"))
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            Text("Done after \(total)\u{00A0}s")
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Diet

struct WSIEGalleryDietPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .diet) {
            WSIEGallerySection(title: "Pass") {
                WSIEDietNote(.pass, subject: WSIEGallerySample.dietPassSubject)
            }
            WSIEGallerySection(title: "Could not rule out") {
                WSIEDietNote(.caution, subject: WSIEGallerySample.dietCautionSubject)
            }
            WSIEGallerySection(title: "Notices") {
                WSIEDietNotices(notices: [WSIEGallerySample.dietNotice],
                                disclosures: [WSIEGallerySample.dietDisclosure])
            }
        }
    }
}

// MARK: - Places

struct WSIEGalleryPlacesPage: View {
    @State private var saved = true

    var body: some View {
        WSIEGalleryPageFrame(page: .places) {
            WSIEGallerySection(title: "Provider source") {
                WSIEGalleryCountLine()
                WSIEGalleryPlaceRows(saved: $saved)
            }
            // Only here, not on the map page, so the link's key stays one
            // element on its screen.
            WSIEGallerySection(title: "Provider link only (no rating or count)") {
                WSIEYelpAttribution(business: WSIEGallerySample.yelpBusiness(number: 4), linkTitle: "View on Yelp")
            }
            WSIEGallerySection(title: "Apple Maps source") {
                WSIETag("Apple Maps")
                WSIEPlaceRow(
                    number: 1, name: "Corner Noodle House", meta: ["0.5\u{00A0}mi", "10\u{00A0}min walk"],
                    isNearest: true, directions: WSIEDirectionsAction(label: "Directions to Corner Noodle House") {}
                ) { EmptyView() }
            }
            WSIEGallerySection(title: "Loading") {
                WSIEPlaceRowSkeleton(accessibilityLabel: "Finding places")
            }
            WSIEGallerySection(title: "Loading on a card") {
                WSIEPlaceRowSkeleton(accessibilityLabel: "Finding places on a card")
                    .padding(.horizontal, WSIESpace.s3)
                    .background(WSIEColor.surface, in: RoundedRectangle(cornerRadius: WSIERadius.tile, style: .continuous))
            }
            WSIEGallerySection(title: "Pins") {
                HStack(spacing: WSIESpace.s3) {
                    ForEach(1...3, id: \.self) { WSIEMapPin(number: $0) }
                }
                .padding(WSIESpace.s3)
                .background(WSIEColor.surfaceSunken, in: RoundedRectangle(cornerRadius: WSIERadius.tile, style: .continuous))
            }
        }
    }
}

/// Three sample place rows: nearest and open, saved, closed.
struct WSIEGalleryPlaceRows: View {
    @Binding var saved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WSIEPlaceRow(
                number: 1, name: "Thai Basil Kitchen", meta: ["0.3\u{00A0}mi", "6\u{00A0}min walk", "$$"],
                metaAccessibilityLabel: "0.3 miles, 6 minute walk, moderately priced",
                isNearest: true, directions: WSIEDirectionsAction(label: "Directions to Thai Basil Kitchen") {}
            ) {
                WSIEGalleryRating(number: 1, rating: WSIEGallerySample.yelpRating(number: 1), reviewCount: WSIEGallerySample.yelpReviewCount(number: 1))
            }
            Divider().overlay(WSIEColor.hairline)
            WSIEPlaceRow(
                number: 2, name: "Siam Street Food and Noodle Bar on the Corner", meta: ["0.8\u{00A0}mi", "4\u{00A0}min drive", "$"],
                metaAccessibilityLabel: "0.8 miles, 4 minute drive, inexpensive",
                isNearest: false, directions: WSIEDirectionsAction(label: "Directions to Siam Street Food and Noodle Bar on the Corner") {},
                save: WSIESaveAction(isSaved: saved, label: "Save") { saved.toggle() }
            ) { WSIEGalleryRating(number: 2, rating: WSIEGallerySample.yelpRating(number: 2), reviewCount: WSIEGallerySample.yelpReviewCount(number: 2)) }
            Divider().overlay(WSIEColor.hairline)
            WSIEPlaceRow(
                number: 3, name: "Lotus Thai", meta: ["1.1\u{00A0}mi", "5\u{00A0}min drive", "$$$"],
                closedLabel: "Closed now",
                isNearest: false, directions: WSIEDirectionsAction(label: "Directions to Lotus Thai") {}
            ) { WSIEGalleryRating(number: 3, rating: WSIEGallerySample.yelpRating(number: 3), reviewCount: WSIEGallerySample.yelpReviewCount(number: 3)) }
        }
    }
}

/// One word in the review count's style (`WSIEProviderAttribution`): the
/// height of one line of it, at the page's leading margin.
struct WSIEGalleryCountLine: View {
    var body: some View {
        Text("Reviews")
            .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            .accessibilityIdentifier(WSIEGalleryID.countLine)
    }
}

/// A sample row's full Yelp rating line.
struct WSIEGalleryRating: View {
    let number: Int
    let rating: Double
    let reviewCount: Int

    var body: some View {
        WSIEYelpAttribution(rating: rating, reviewCount: reviewCount,
                            business: WSIEGallerySample.yelpBusiness(number: number))
    }
}

// MARK: - Long place list

struct WSIEGalleryLongPlacesPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .longPlaces) {
            WSIEGallerySection(title: "Longest list") {
                WSIEGalleryCountLine()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(1...WSIEGallerySample.longestPlaceList, id: \.self) { number in
                        if number > 1 {
                            Divider().overlay(WSIEColor.hairline)
                        }
                        let name = WSIEGallerySample.longListName(number)
                        WSIEPlaceRow(
                            number: number, name: name, meta: ["\(number)\u{00A0}min walk", "$$"],
                            metaAccessibilityLabel: "\(number) minute walk, moderately priced",
                            isNearest: number == 1, directions: WSIEDirectionsAction(label: "Directions to \(name)") {}
                        ) {
                            WSIEGalleryRating(number: number, rating: WSIEGallerySample.longListRating(number),
                                              reviewCount: WSIEGallerySample.longListReviewCount(number))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Meals parts

/// The tour checks which segment each control starts on
/// (`TourChecks.mealsParts`); change a starting selection in both.
struct WSIEGalleryMealsPage: View {
    @State private var list = "saved"
    @State private var source = "history"
    @State private var serving = "any"
    @State private var meal = "lunch"
    @State private var saved = true

    var body: some View {
        WSIEGalleryPageFrame(page: .meals) {
            WSIEGallerySection(title: "Segmented, two") {
                WSIESegmentedControl(
                    selection: $list,
                    options: [(value: "saved", label: "Saved"), (value: "history", label: "History")],
                    identifier: WSIEGalleryID.segmentedTwo
                )
            }
            // Stacks where the widest of the three labels outgrows its share.
            WSIEGallerySection(title: "Segmented, three") {
                WSIESegmentedControl(
                    selection: $source,
                    options: [(value: "kept", label: "Kept for later"), (value: "history", label: "Eaten before"),
                              (value: "near", label: "Close by")],
                    identifier: WSIEGalleryID.segmentedThree
                )
            }
            // Short enough for a row at the default text size.
            WSIEGallerySection(title: "Segmented, three short") {
                WSIESegmentedControl(
                    selection: $serving,
                    options: [(value: "hot", label: "Hot"), (value: "cold", label: "Cold"), (value: "any", label: "Any")],
                    identifier: WSIEGalleryID.segmentedThreeShort
                )
            }
            WSIEGallerySection(title: "Segmented, shown pressed") {
                WSIESegmentedControl(
                    selection: $meal,
                    options: [(value: "lunch", label: "Lunch"), (value: "dinner", label: "Dinner")],
                    identifier: WSIEGalleryID.segmentedPressed
                )
                // Not wsieGalleryPressed(): its identifier would replace the
                // group's.
                .environment(\.wsieForcePressed, true)
            }
            WSIEGallerySection(title: "Place row, no number") {
                WSIEPlaceRow(
                    number: nil, name: "Golden Dumpling House", meta: ["0.4\u{00A0}mi", "8\u{00A0}min walk", "$"],
                    metaAccessibilityLabel: "0.4 miles, 8 minute walk, inexpensive",
                    isNearest: false, directions: WSIEDirectionsAction(label: "Directions to Golden Dumpling House") {}
                ) { EmptyView() }
            }
            WSIEGallerySection(title: "Place row, no line under the name") {
                WSIEPlaceRow(
                    number: nil, name: "Little Lantern Cafe", meta: [],
                    isNearest: false, directions: WSIEDirectionsAction(label: "Directions to Little Lantern Cafe") {}
                ) { EmptyView() }
            }
            WSIEGallerySection(title: "Place row, no Directions") {
                WSIEPlaceRow(
                    number: nil, name: "Pho Saigon Noodle", meta: ["Saved Tuesday"],
                    isNearest: false, directions: nil,
                    save: WSIESaveAction(isSaved: saved, label: "Save") { saved.toggle() }
                ) { EmptyView() }
            }
            WSIEGallerySection(title: "Icon menu") {
                HStack(spacing: WSIESpace.s3) {
                    WSIEIconMenu(systemImage: WSIEIcon.more, accessibilityLabel: WSIEGalleryID.iconMenuLabel) {
                        Button("Remove") {}
                        Button("Forget this dish", role: .destructive) {}
                    }
                    .accessibilityIdentifier(WSIEGalleryID.iconMenu)
                    WSIEIconMenu(systemImage: WSIEIcon.more, accessibilityLabel: "More for Golden Dumpling House") {
                        Button("Remove") {}
                    }
                    .wsieGalleryPressed()
                }
            }
        }
    }
}

// MARK: - States

struct WSIEGalleryStatesPage: View {
    var body: some View {
        WSIEGalleryPageFrame(page: .states) {
            WSIEGallerySection(title: "No dish fits") {
                WSIEStateView(title: "Nothing fits.", primary: WSIEStateAction("Undo") {},
                              secondary: WSIEStateAction("Edit restrictions") {})
            }
            WSIEGallerySection(title: "Location restricted") {
                WSIEStateView(title: "Location is off.", primary: WSIEStateAction("Type a place") {})
            }
            WSIEGallerySection(title: "Offline") {
                WSIEStateView(title: "Offline", symbol: WSIEIcon.offline, secondary: WSIEStateAction("Try again") {})
            }
            WSIEGallerySection(title: "No places found") {
                WSIEStateView(title: "Nothing close by.",
                              primary: WSIEStateAction("Type a place", identifier: WSIEGalleryID.stateAction("noPlaces")) {})
            }
            WSIEGallerySection(title: "No places service answered") {
                WSIEStateView(title: "Can't search right now.",
                              primary: WSIEStateAction("Try again", identifier: WSIEGalleryID.stateAction("searchFails")) {})
            }
            WSIEGallerySection(title: "No saved meals") {
                WSIEStateView(title: "Nothing saved yet.")
            }
            WSIEGallerySection(title: "With a body line") {
                WSIEStateView(title: "Everything was deleted.", message: "The app could not restart itself.",
                              primary: WSIEStateAction("Try again", identifier: WSIEGalleryID.stateAction("bodyLine")) {})
            }
        }
    }
}

// MARK: - Map

struct WSIEGalleryMapPage: View {
    @State private var saved = false

    var body: some View {
        WSIEMapCardShell {
            // Stands in for MapKit, which the feature layer owns. The pins
            // keep to the safe area, which ends at the card's top.
            ZStack {
                WSIEColor.surfaceSunken
                    .ignoresSafeArea()
                HStack {
                    Spacer()
                    WSIEMapPin(number: 2)
                    Spacer()
                    WSIEMapPin(number: 1)
                    Spacer()
                    WSIEMapPin(number: 3)
                    Spacer()
                }
            }
        } card: {
            VStack(alignment: .leading, spacing: WSIESpace.s3) {
                WSIEGalleryHeading(page: .map)
                WSIEGalleryPlaceRows(saved: $saved)
                WSIEGalleryEnd()
            }
        }
    }
}

// MARK: - Covered end (fixture)

/// Breaks the pinned-bar rule on purpose: the bar is laid over the page
/// instead of inset, and the page is at least one screen tall, so at the
/// bottom the bar covers the end line. The tour passes only if its
/// end-line check reports that (DesignDoc.md, section 10).
struct WSIEGalleryCoveredEndPage: View {
    @State private var screenHeight: CGFloat = 0

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                WSIEGalleryHeading(page: .coveredEnd)
                Text("A test page. The bar below covers the end line, and the screenshot tour must report it.")
                    .wsieText(WSIEType.body)
                Spacer(minLength: 0)
                WSIEGalleryEnd()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, minHeight: screenHeight, alignment: .topLeading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .overlay(alignment: .bottom) {
            WSIEPinnedActionBar {
                WSIEPrimaryButton("I'm having this") {}
            }
        }
    }
}

#endif
