import SwiftUI
import UIKit
import WSIEDesign
import WSIEServices

/// Every Nearby screen that is not places on a map: the ask, the location
/// problems, offline, empty and no service (DesignDoc.md, Empty and error
/// states). One line each, and a way forward besides "Close".
struct NearbyStateScreen: View {
    enum Kind {
        case asking(LocationNeed)
        /// Any state but `.results`.
        case shown(NearbyState)
    }

    let model: NearbyModel
    let kind: Kind
    @Environment(\.openURL) private var openURL
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                NearbyCloseButton(model: model)
                VStack(spacing: WSIESpace.s4) {
                    WSIEStateView(
                        title: title,
                        symbol: symbol,
                        chips: chips,
                        onChip: { _ in undo() },
                        primary: actions.primary,
                        secondary: actions.secondary,
                        tags: { NearbyTags(model: model) }
                    )
                    if isDenied {
                        // Denied: the field itself, not a button to it.
                        // Settings is the other way forward.
                        NearbyPlaceForm(model: model)
                        WSIESecondaryButton(NearbyCopy.openSettings, action: openSettings)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(readyID)
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }

    private var isDenied: Bool {
        if case .shown(.locationNeeded(.denied)) = kind { true } else { false }
    }

    private var title: String {
        switch kind {
        case let .asking(need), let .shown(.locationNeeded(need)): NearbyCopy.locationTitle(need)
        case .shown(.offline): NearbyCopy.offline
        case .shown(.empty): NearbyCopy.empty
        case .shown(.providerDown), .shown(.results): NearbyCopy.cantSearch
        }
    }

    /// Offline shows its symbol in place of the empty plate.
    private var symbol: String? {
        if case .shown(.offline) = kind { WSIEIcon.offline } else { nil }
    }

    /// Undo on any outcome with a step to take back: a refinement that
    /// found nothing, or a tag taken off while offline.
    private var chips: [WSIEChipItem] {
        guard case .shown = kind, !model.undoStack.isEmpty else { return [] }
        return [WSIEChipItem(id: Self.undoChip, title: NearbyCopy.undo)]
    }

    private static let undoChip = "undo"

    /// One action, and a second only when it is another way forward.
    /// "Close" at the top already goes back to the dish.
    private var actions: (primary: WSIEStateAction?, secondary: WSIEStateAction?) {
        let typePlace = WSIEStateAction(NearbyCopy.typePlaceTitle) { model.sheet = .typePlace }
        let useLocation = WSIEStateAction(NearbyCopy.useMyLocation) { Task { await model.useMyLocation() } }
        let tryAgain = WSIEStateAction(NearbyCopy.tryAgain) { Task { await model.retry() } }
        switch kind {
        case .asking, .shown(.locationNeeded(.notDetermined)):
            return (useLocation, typePlace)
        case .shown(.locationNeeded(.denied)):
            return (nil, nil)
        case .shown(.locationNeeded(.restricted)), .shown(.empty):
            return (typePlace, nil)
        case .shown(.locationNeeded(.unavailable)):
            return (tryAgain, typePlace)
        case .shown(.locationNeeded(.placeNotFound)), .shown(.locationNeeded(.placeLookupFailed)):
            return (typePlace, useLocation)
        case .shown(.offline), .shown(.providerDown), .shown(.results):
            return (tryAgain, nil)
        }
    }

    private var readyID: String {
        switch kind {
        case .asking: NearbyID.asking
        case .shown(.locationNeeded): NearbyID.locationNeeded
        case .shown(.offline): NearbyID.offline
        case .shown(.empty): NearbyID.empty
        case .shown(.providerDown), .shown(.results): NearbyID.providerDown
        }
    }

    private func undo() {
        haptics?.play(.undo)
        Task { await model.undo() }
    }

    /// Back from Settings, the cover's `becameActive` searches again if
    /// location is now allowed.
    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

/// The first search, before any place: skeleton rows and nothing else.
/// VoiceOver reads them as "Finding places".
struct NearbyLoadingScreen: View {
    let model: NearbyModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                NearbyCloseButton(model: model)
                WSIEPlaceRowSkeleton(accessibilityLabel: NearbyCopy.finding)
                    .accessibilityIdentifier(NearbyID.searching)
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }
}

/// The type-a-place sheet: a title, Cancel and the place form.
struct NearbyTypePlace: View {
    @Bindable var model: NearbyModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s4) {
                HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
                    Text(NearbyCopy.typePlaceTitle)
                        .wsieText(WSIEType.title)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(NearbyID.typePlace)
                    Spacer(minLength: 0)
                    WSIETextButton(NearbyCopy.cancel) { model.sheet = nil }
                        .accessibilityIdentifier(NearbyID.close)
                }
                NearbyPlaceForm(model: model)
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }
}

/// A city or ZIP code, and its search: in the type-a-place sheet, and in
/// place of a button on the location-denied screen. In the sheet the button
/// stays busy while the search runs; the denied screen gives way to the
/// loading screen. When the typed place was not found, the field
/// says so and keeps the text, so one fix is one edit. When the lookup
/// failed, the button is "Try again" and "Use my location" is offered.
struct NearbyPlaceForm: View {
    @Bindable var model: NearbyModel

    var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s4) {
            WSIETextField(
                NearbyCopy.typePlaceLabel, text: $model.typedText, prompt: NearbyCopy.typePlacePrompt,
                id: NearbyID.typePlaceField, message: problem.map { .problem(NearbyCopy.locationTitle($0)) },
                submitLabel: .search, onSubmit: search)
            WSIEPrimaryButton(
                lookupFailed ? NearbyCopy.tryAgain : NearbyCopy.search,
                isLoading: model.isFindingTypedPlace, action: search)
            if lookupFailed {
                WSIESecondaryButton(NearbyCopy.useMyLocation) { Task { await model.useMyLocation() } }
            }
        }
    }

    private var typed: String {
        model.typedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Why the form shows again: the typed place was not found, or the
    /// lookup failed.
    private var problem: LocationNeed? {
        switch model.phase {
        case let .shown(.locationNeeded(need)) where need.isTypedPlaceProblem: need
        default: nil
        }
    }

    private var lookupFailed: Bool {
        if case .placeLookupFailed = problem { true } else { false }
    }

    private func search() {
        let text = typed
        guard !text.isEmpty else { return }
        Task { await model.searchTyped(text) }
    }
}

private extension View {
    /// The margins of every Nearby page but the map.
    func nearbyPageMargins() -> some View {
        padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
