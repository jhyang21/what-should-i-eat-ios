import SwiftUI
import UIKit
import WSIEDesign
import WSIEServices

/// Every Nearby screen that is not places on a map: the ask, the location
/// problems, offline, empty and no service (DesignDoc.md, Empty and error
/// states). Each has a way forward and "Close".
struct NearbyStateScreen: View {
    enum Kind {
        case asking(LocationNeed)
        /// Any state but `.results`.
        case shown(NearbyState)
    }

    let model: NearbyModel
    let kind: Kind
    @Environment(\.openURL) private var openURL

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                NearbyCloseButton(model: model)
                WSIEStateView(
                    title: lines.title,
                    message: lines.message,
                    chips: chips,
                    onChip: { _ in Task { await model.undo() } },
                    primary: actions.primary,
                    secondary: actions.secondary
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(readyID)
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }

    private var lines: NearbyCopy.Lines {
        switch kind {
        case let .asking(need): NearbyCopy.location(need)
        case let .shown(.locationNeeded(need)): NearbyCopy.location(need)
        case .shown(.offline): NearbyCopy.offline
        case .shown(.empty): NearbyCopy.empty(dishName: model.route.dishName)
        case .shown(.providerDown), .shown(.results): NearbyCopy.providerDown
        }
    }

    /// Undo on an empty result, so a refinement that found nothing can be
    /// taken back.
    private var chips: [WSIEChipItem] {
        guard case .shown(.empty) = kind, !model.undoStack.isEmpty else { return [] }
        return [WSIEChipItem(id: Self.undoChip, title: NearbyCopy.undo)]
    }

    private static let undoChip = "undo"

    private var actions: (primary: WSIEStateAction?, secondary: WSIEStateAction?) {
        let typePlace = WSIEStateAction(NearbyCopy.typePlaceTitle) { model.sheet = .typePlace }
        let useLocation = WSIEStateAction(NearbyCopy.useMyLocation) { Task { await model.useMyLocation() } }
        let tryAgain = WSIEStateAction(NearbyCopy.tryAgain) { Task { await model.retry() } }
        let anotherDish = WSIEStateAction(NearbyCopy.anotherDish) { model.close() }
        switch kind {
        case .asking, .shown(.locationNeeded(.notDetermined)):
            return (useLocation, typePlace)
        case .shown(.locationNeeded(.denied)):
            return (typePlace, WSIEStateAction(NearbyCopy.openSettings, action: openSettings))
        case .shown(.locationNeeded(.restricted)):
            return (typePlace, nil)
        case .shown(.locationNeeded(.unavailable)):
            return (tryAgain, typePlace)
        case .shown(.locationNeeded(.placeNotFound)), .shown(.locationNeeded(.placeLookupFailed)):
            return (typePlace, useLocation)
        case .shown(.offline):
            return (tryAgain, nil)
        case .shown(.empty):
            return (WSIEStateAction(NearbyCopy.typeAnotherPlace) { model.sheet = .typePlace }, anotherDish)
        case .shown(.providerDown), .shown(.results):
            return (tryAgain, anotherDish)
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

    /// Back from Settings, the cover's `becameActive` searches again if
    /// location is now allowed.
    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

/// The first search, before any place: skeleton rows under "Finding places".
struct NearbyLoadingScreen: View {
    let model: NearbyModel

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                NearbyCloseButton(model: model)
                Text(NearbyCopy.finding)
                    .wsieText(WSIEType.title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(NearbyID.searching)
                WSIEPlaceRowSkeleton(accessibilityLabel: NearbyCopy.finding)
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }
}

/// The type-a-place sheet: a city, ZIP code or address. It stays up while
/// its search runs, the Search button busy. When the typed place was not
/// found, it says so under the field and keeps the text, so one fix is
/// one edit.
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
                }
                WSIETextField(
                    NearbyCopy.typePlaceLabel, text: $model.typedText, prompt: NearbyCopy.typePlacePrompt,
                    id: NearbyID.typePlaceField, message: problem.map { .problem(NearbyCopy.sentence($0)) },
                    submitLabel: .search, onSubmit: search)
                WSIEPrimaryButton(NearbyCopy.search, isLoading: model.isFindingTypedPlace, action: search)
                if case .shown(.locationNeeded(.placeLookupFailed)) = model.phase {
                    WSIESecondaryButton(NearbyCopy.useMyLocation) { Task { await model.useMyLocation() } }
                }
                TourEndLine()
            }
            .nearbyPageMargins()
        }
    }

    private var typed: String {
        model.typedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Why the sheet opened again: the typed place was not found, or the
    /// lookup failed.
    private var problem: NearbyCopy.Lines? {
        switch model.phase {
        case let .shown(.locationNeeded(need)) where need.isTypedPlaceProblem: NearbyCopy.location(need)
        default: nil
        }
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
