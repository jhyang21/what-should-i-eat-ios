import MapKit
import SwiftUI
import WSIEData
import WSIEDesign
import WSIEServices

/// Places on the map and the card under it (DesignDoc.md, Nearby). While a
/// refinement runs, the card keeps its heading and skeleton rows stand in
/// for the places.
struct NearbyResultsScreen: View {
    let model: NearbyModel
    let results: PlaceResults

    var body: some View {
        let rows = model.rows(of: results)
        WSIEMapCardShell {
            NearbyMap(pins: rows.enumerated().compactMap { NearbyMapPin(place: $0.element, number: $0.offset + 1) })
        } card: {
            NearbyResultsCard(model: model, results: results, rows: rows)
        }
    }
}

/// The card: heading, where, refine chips, up to three rows, then the
/// lines that keep places apart from any menu claim.
struct NearbyResultsCard: View {
    let model: NearbyModel
    let results: PlaceResults
    let rows: [Place]
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s4) {
            NearbyCloseButton(model: model)
            VStack(alignment: .leading, spacing: WSIESpace.s1) {
                Text(model.isSearching
                    ? NearbyCopy.finding
                    : NearbyCopy.heading(results, dishName: model.route.dishName, shown: rows.count))
                    .wsieText(WSIEType.title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(model.isSearching ? NearbyID.searching : NearbyID.results)
                if let subheading = NearbyCopy.subheading(results) {
                    Text(subheading)
                        .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                }
                if let term = NearbyCopy.termLine(results) {
                    Text(term)
                        .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                }
            }
            HStack(spacing: WSIESpace.s2) {
                Text(NearbyCopy.nearLine(results.origin))
                    .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                WSIETextButton(NearbyCopy.change) { model.sheet = .typePlace }
                    .accessibilityLabel(NearbyCopy.changePlace)
            }
            Group {
                WSIEChipRow(
                    label: NearbyCopy.refine,
                    items: model.chips(for: results),
                    undoTitle: model.undoStack.isEmpty ? nil : NearbyCopy.undo,
                    onUndo: undo,
                    onTap: tap
                )
                .padding(.horizontal, -WSIESize.screenMargin)
                if model.isSearching {
                    WSIEPlaceRowSkeleton(accessibilityLabel: NearbyCopy.finding)
                } else {
                    places
                }
            }
            .disabled(model.isSearching)
            NearbyNotes(results: results)
            TourEndLine()
        }
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            if results.source != .yelp {
                WSIESourceHeader(NearbyCopy.sourceHeader(results.source))
            }
            let nearest = NearbyModel.nearest(rows)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, place in
                NearbyPlaceRow(
                    model: model, results: results, place: place, number: index + 1, isNearest: place.id == nearest)
            }
        }
    }

    private func tap(_ item: WSIEChipItem) {
        guard let kind = NearbyChipKind(rawValue: item.id) else { return }
        haptics?.play(.refineChip)
        if let refinement = kind.refinement {
            Task { await model.refine(refinement) }
        } else {
            model.anotherPlace()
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
            directionsLabel: NearbyCopy.directionsLabel(place),
            onDirections: directions,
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
            Task {
                let done = await model.toggleSave(place)
                haptics?.play(done ? .save : .errorShown)
            }
        }
    }

    private func directions() {
        haptics?.play(.directions)
        Task { await model.openDirections(place) }
    }
}

/// Yelp's display line for one row: Yelp's stars, the review count and the
/// logo, which links to the business. The components set their own ids
/// (`WSIEYelpID`); nothing here tags them.
struct NearbyYelpLine: View {
    let model: NearbyModel
    let place: Place
    let business: WSIEYelpBusinessLink

    var body: some View {
        WSIEProviderAttribution(
            reviewCount: place.rating?.reviewCount.map { NearbyCopy.reviewCount($0) }, link: nil, linkTitle: nil
        ) {
            if let rating = place.rating {
                WSIEYelpStars(rating: rating.stars)
            }
        } logo: {
            WSIEYelpLogo(business: business)
                .environment(\.openURL, OpenURLAction { _ in
                    Task { await model.providerLinkOpened(.yelp) }
                    return .systemAction
                })
        }
    }
}

/// Under the rows: what the search could not apply, and that a place is a
/// suggestion, never a menu or allergen claim (docs/app-spec.md, 5).
struct NearbyNotes: View {
    let results: PlaceResults

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            if let unapplied = NearbyCopy.unappliedLine(
                refinements: results.unappliedRefinements, qualifiers: results.unappliedQualifiers) {
                Text(unapplied)
                    .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            }
            Text(NearbyCopy.suggestionsNote)
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
        }
    }
}

/// "Close", at the top of every Nearby screen.
struct NearbyCloseButton: View {
    let model: NearbyModel

    var body: some View {
        WSIETextButton(NearbyCopy.close) { model.close() }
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

/// The Apple map behind the card, framed on the pins. No points of
/// interest of its own, so only our places show.
struct NearbyMap: View {
    let pins: [NearbyMapPin]
    @State private var position: MapCameraPosition = .automatic

    var body: some View {
        Map(position: $position) {
            ForEach(pins) { pin in
                Annotation(pin.name, coordinate: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude)) {
                    WSIEMapPin(number: pin.number)
                        .accessibilityLabel(pin.name)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onChange(of: pins) { position = .automatic }
    }
}
