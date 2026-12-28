import DishCatalogue
import MapKit
import SwiftUI
import WSIEData
import WSIEDesign
import WSIEServices

/// Places on the map and the card under it (DesignDoc.md, Nearby). While a
/// refinement runs, skeleton rows stand in for the places.
struct NearbyResultsScreen: View {
    let model: NearbyModel
    let results: PlaceResults

    var body: some View {
        let rows = model.rows(of: results)
        WSIEMapCardShell {
            model.deps.map.view(
                pins: rows.enumerated().compactMap { NearbyMapPin(place: $0.element, number: $0.offset + 1) })
        } card: {
            NearbyResultsCard(model: model, results: results, rows: rows)
        }
    }
}

/// The card: what the places are for, where, refine chips, up to three
/// rows, then the diet line that keeps places apart from any menu claim.
struct NearbyResultsCard: View {
    let model: NearbyModel
    let results: PlaceResults
    let rows: [Place]
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        let chips = model.chips(for: results)
        let canUndo = !model.undoStack.isEmpty
        VStack(alignment: .leading, spacing: WSIESpace.s4) {
            NearbyCloseButton(model: model)
            if let title = NearbyCopy.resultsTitle(results) {
                Text(title)
                    .wsieText(WSIEType.title)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: WSIESpace.s2) {
                Text(NearbyCopy.nearLine(results.origin))
                    .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                WSIETextButton(NearbyCopy.change) { model.sheet = .typePlace }
                    .accessibilityLabel(NearbyCopy.changePlace)
                    .accessibilityIdentifier(NearbyID.changePlace)
            }
            Group {
                // No chip and no Undo: no row, or VoiceOver would stop on
                // an empty "Refine" group.
                if !chips.isEmpty || canUndo {
                    WSIEChipRow(
                        label: NearbyCopy.refine,
                        items: chips,
                        undoTitle: canUndo ? NearbyCopy.undo : nil,
                        onUndo: undo,
                        onTap: tap
                    )
                    .padding(.horizontal, -WSIESize.screenMargin)
                }
                if model.isSearching {
                    WSIEPlaceRowSkeleton(accessibilityLabel: NearbyCopy.finding)
                } else {
                    places
                }
            }
            .disabled(model.isSearching)
            // The one diet line on the screen (DesignDoc.md, Copy): a
            // place is a suggestion, never a menu or allergen claim
            // (docs/app-spec.md, 5).
            Text(WSIEDietCopy.standalone)
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            TourEndLine()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.isSearching ? NearbyID.searching : NearbyID.results)
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            NearbyTags(model: model)
            let nearest = NearbyModel.nearest(rows)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, place in
                NearbyPlaceRow(
                    model: model, results: results, place: place, number: index + 1, isNearest: place.id == nearest)
            }
        }
    }

    private func tap(_ item: WSIEChipItem) {
        guard let kind = NearbyChipKind(id: item.id) else { return }
        haptics?.play(.refineChip)
        switch kind {
        case let .refine(refinement): Task { await model.refine(refinement) }
        case .anotherPlace: model.anotherPlace()
        }
    }

    private func undo() {
        haptics?.play(.undo)
        Task { await model.undo() }
    }
}

/// One place: the row, and for a Yelp place Yelp's line (stars, review
/// count, the logo that links to the business). An Apple place has no
/// rating line.
struct NearbyPlaceRow: View {
    let model: NearbyModel
    let results: PlaceResults
    let place: Place
    let number: Int
    let isNearest: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        let meta = NearbyCopy.meta(place)
        WSIEPlaceRow(
            number: number,
            name: place.name,
            meta: meta.text,
            metaAccessibilityLabel: meta.spoken,
            closedLabel: place.isClosedNow == true ? NearbyCopy.closedNow : nil,
            isNearest: isNearest,
            directions: WSIEDirectionsAction(label: NearbyCopy.directionsLabel(place), action: directions),
            save: save
        ) {
            if place.source == .yelp, let business = yelpBusiness {
                NearbyYelpLine(model: model, place: place, business: business)
            }
        }
    }

    /// The place's own Yelp page, else the attribution's: never a link
    /// off Yelp (`WSIEYelpBusinessLink`).
    private var yelpBusiness: WSIEYelpBusinessLink? {
        place.link.flatMap(WSIEYelpBusinessLink.init) ?? results.attribution?.url.flatMap(WSIEYelpBusinessLink.init)
    }

    private var save: WSIESaveAction? {
        guard let ref = place.savableRef else { return nil }
        let isSaved = model.saved.contains(ref)
        return WSIESaveAction(isSaved: isSaved, label: NearbyCopy.saveLabel(place, isSaved: isSaved)) {
            haptics?.play(model.toggleSave(place) ? .save : .errorShown)
        }
    }

    private func directions() {
        haptics?.play(.directions)
        Task { await model.openDirections(place) }
    }
}

/// Yelp's display line for one row, in one of `WSIEYelpAttribution`'s two
/// forms: the full line, or the link alone when Yelp gave no rating or no
/// count. The component sets its own ids (`WSIEYelpID`); nothing here tags
/// them.
struct NearbyYelpLine: View {
    let model: NearbyModel
    let place: Place
    let business: WSIEYelpBusinessLink

    var body: some View {
        attribution
            .environment(\.openURL, OpenURLAction { _ in
                model.providerLinkOpened(.yelp)
                return .systemAction
            })
    }

    private var attribution: WSIEYelpAttribution {
        if let rating = place.rating, let count = rating.reviewCount {
            WSIEYelpAttribution(rating: rating.stars, reviewCount: count, business: business)
        } else {
            WSIEYelpAttribution(business: business, linkTitle: NearbyCopy.viewOnYelp)
        }
    }
}

/// The tags on a search's outcome (`NearbyModel.tags`), on the results
/// card and on every state screen. VoiceOver reads "not applied to this
/// search" on a struck one; a refinement's is a button that takes it off.
struct NearbyTags: View {
    let model: NearbyModel
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        let tags = model.tags
        if !tags.isEmpty {
            WSIEFlowLayout(spacing: WSIESpace.s2, lineSpacing: WSIESpace.s2, alignment: .center) {
                ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                    let notApplied = tag.isStruck ? NearbyCopy.notApplied : nil
                    if let refinement = tag.removes {
                        WSIERemovableTag(
                            tag.title, notApplied: notApplied, accessibilityLabel: NearbyCopy.removeLabel(refinement)
                        ) { remove(refinement) }
                            .accessibilityIdentifier(NearbyID.removeRefinement)
                    } else {
                        WSIETag(tag.title, notApplied: notApplied)
                    }
                }
            }
        }
    }

    private func remove(_ refinement: PlaceRefinement) {
        haptics?.play(.refineChip)
        Task { await model.remove(refinement) }
    }
}

/// "Close", at the top of every Nearby screen.
struct NearbyCloseButton: View {
    let model: NearbyModel

    var body: some View {
        WSIETextButton(NearbyCopy.close) { model.close() }
            .accessibilityIdentifier(NearbyID.close)
    }
}

// MARK: - Map

/// One numbered pin; the number matches its row.
nonisolated struct NearbyMapPin: Identifiable, Equatable, Sendable {
    let id: Place.ID
    let number: Int
    let name: String
    let latitude: Double
    let longitude: Double

    /// Nil for a place with no coordinate: it keeps its row, not a pin.
    init?(place: Place, number: Int) {
        guard let point = place.coordinate else { return nil }
        id = place.id
        self.number = number
        name = place.name
        latitude = point.latitude
        longitude = point.longitude
    }
}

/// A pin as every map surface draws it: VoiceOver reads the place.
struct NearbyPin: View {
    let pin: NearbyMapPin

    var body: some View {
        WSIEMapPin(number: pin.number)
            .accessibilityLabel(pin.name)
    }
}

/// The Apple map behind the card, framed on the pins. No points of
/// interest of its own, so only our places show.
struct NearbyMap: View {
    let pins: [NearbyMapPin]
    @State private var position: MapCameraPosition = .automatic

    var body: some View {
        Map(position: $position) {
            ForEach(pins) { pin in
                Annotation(pin.name, coordinate: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude)) {
                    NearbyPin(pin: pin)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onChange(of: pins) { position = .automatic }
    }
}
