import DishEngine
import Foundation
import Observation
import os
import WSIEData
import WSIEDesign
import WSIEServices

/// What Nearby shows (docs/app-spec.md, 2.2).
enum NearbyPhase {
    /// The ask screen, before any system prompt.
    case asking(LocationNeed)
    /// A search runs. After results, their card stays, with skeleton
    /// rows in place of the places; its other lines keep the old search's
    /// text. Else the loading screen. `previous` is the state the search
    /// started from.
    case searching(previous: NearbyState?)
    case shown(NearbyState)
}

extension LocationNeed {
    /// The typed place was not found, or the lookup failed: the
    /// type-a-place sheet stays up with the text kept.
    var isTypedPlaceProblem: Bool {
        switch self {
        case .placeNotFound, .placeLookupFailed: true
        case .notDetermined, .denied, .restricted, .unavailable: false
        }
    }
}

nonisolated extension NearbyRequest {
    /// The search after a chip: Open now turns off when on; any other
    /// refinement goes through `refined` (docs/app-spec.md, 2.2).
    func toggling(_ refinement: PlaceRefinement, current: Place?) -> NearbyRequest {
        guard refinement == .openNow, filters.openNow else { return refined(refinement, current: current) }
        return without(.openNow)
    }
}

/// One undo step: the search and the place in focus before an act
/// (docs/app-spec.md, 2.2).
nonisolated struct NearbyStep: Sendable {
    let request: NearbyRequest
    let focus: Place.ID?
}

/// A refine chip on the results card: a search change, or Another place,
/// which moves the focus without a search.
nonisolated enum NearbyChipKind: Hashable, Sendable {
    case refine(PlaceRefinement)
    case anotherPlace

    /// Every chip kind.
    static let all: [NearbyChipKind] = PlaceRefinement.allCases.map(Self.refine) + [.anotherPlace]

    /// The chip's `WSIEChipItem` id.
    var id: String {
        switch self {
        case .refine(.closer): "closer"
        case .refine(.cheaper): "cheaper"
        case .refine(.openNow): "openNow"
        case .anotherPlace: "anotherPlace"
        }
    }

    /// The kind whose chip has `id`; nil for any other id.
    init?(id: String) {
        guard let kind = Self.all.first(where: { $0.id == id }) else { return nil }
        self = kind
    }
}

/// One per `NearbyRoute`: the search, its refinements with undo, the
/// place in focus, saves and directions (docs/app-spec.md, 2.2 and 2.4).
///
/// Holds one `PlaceResults` at a time, inside `phase`. Each search gets a
/// generation; an answer from an older one is dropped. Closing the cover
/// cancels the search in flight, so no provider is asked after it.
///
/// Its filters and chosen origin go to the shell as a `NearbySaved`
/// through `save`, once per change, and come back as `restored` after a
/// relaunch (2.5, "Nearby's slot").
@Observable
final class NearbyModel {
    private(set) var phase: NearbyPhase = .searching(previous: nil)
    var sheet: NearbySheet?
    /// The type-a-place field. Kept when the place was not found.
    var typedText = ""
    /// The search shown or running. After results its origin is the
    /// resolved point, so a refinement never asks for the location again.
    private(set) var request: NearbyRequest
    /// The origin the person chose: nil for the current location, else the
    /// typed place. Unlike `request.origin`, never the resolved point.
    private(set) var typedOrigin: String?
    /// The first row's place; "Another place" moves it.
    private(set) var focus: Place.ID?
    private(set) var undoStack: [NearbyStep] = []
    /// Places of the shown rows saved with this dish.
    private(set) var saved: Set<PlaceRef> = []
    let route: NearbyRoute
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents

    @ObservationIgnored private var searchTask: Task<NearbyState?, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let save: @MainActor (NearbySaved) -> Void
    /// The value the shell holds: `restored`, then each one handed to `save`.
    @ObservationIgnored private var lastSaved: NearbySaved?

    private static let log = Logger(subsystem: "com.immform.whatshouldieat", category: "nearby")
    private static let millisecondsPerSecond = 1_000.0 // design-lint: allow a unit conversion, not a size

    /// Starts from `restored` when the shell kept one for this route.
    init(
        route: NearbyRoute, deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        restored: NearbySaved?, save: @escaping @MainActor (NearbySaved) -> Void
    ) {
        self.route = route
        self.deps = deps
        self.router = router
        self.events = events
        self.save = save
        lastSaved = restored
        typedOrigin = restored?.typedOrigin
        typedText = restored?.typedOrigin ?? ""
        request = NearbyRequest(
            search: route.search, origin: restored?.origin ?? .currentLocation,
            filters: restored?.filters ?? .default)
    }

    // MARK: Acts

    /// The first step: the ask screen if the search needs the
    /// location and the app has never asked, else the search. Never
    /// prompts.
    func start() async {
        saveIfChanged()
        if typedOrigin == nil, await deps.location.authorization() == .notDetermined {
            phase = .asking(.notDetermined)
            return
        }
        await run(request, focus: nil)
    }

    /// "Use my location": asks the system once if it never has, then
    /// searches from the phone's location with no refinements.
    func useMyLocation() async {
        sheet = nil
        if await deps.location.authorization() == .notDetermined {
            _ = await deps.location.requestAuthorization()
        }
        undoStack = []
        typedOrigin = nil
        await run(NearbyRequest(search: route.search, origin: .currentLocation), focus: nil)
    }

    /// From the type-a-place sheet: a new search near `text` with no
    /// refinements. The sheet stays up, its button busy, until the answer
    /// comes; `show` closes it unless the place was not found or the
    /// lookup failed.
    func searchTyped(_ text: String) async {
        typedText = text
        undoStack = []
        typedOrigin = text
        await run(NearbyRequest(search: route.search, origin: .typed(text)), focus: nil)
    }

    /// "Try again": the same search.
    func retry() async {
        await run(request, focus: focus)
    }

    /// Closer, Cheaper, or Open now on or off. Does nothing when the
    /// search would not change, or when no results are shown.
    func refine(_ refinement: PlaceRefinement) async {
        guard let results = shownResults, changes(refinement, in: results) else { return }
        let next = request.toggling(refinement, current: focusedPlace(in: results))
        undoStack.append(NearbyStep(request: request, focus: focus))
        await run(next, focus: focus)
    }

    /// Takes a refinement off and searches again: its tag's act. The
    /// filters outlive the cover's undo steps, so the tag is the way off
    /// after a relaunch. Does nothing for a refinement with no tag.
    func remove(_ refinement: PlaceRefinement) async {
        guard tags.contains(where: { $0.removes == refinement }) else { return }
        undoStack.append(NearbyStep(request: request, focus: focus))
        await run(request.without(refinement), focus: focus)
    }

    /// "Another place": the next place takes the first row. No search.
    func anotherPlace() {
        guard let results = shownResults, let current = focusedPlace(in: results),
              let next = results.place(after: current) else { return }
        undoStack.append(NearbyStep(request: request, focus: focus))
        focus = next.id
    }

    /// Takes back the last act: moves the focus back, or runs the search
    /// before it.
    func undo() async {
        guard let step = undoStack.popLast() else { return }
        if step.request == request, shownResults != nil {
            focus = step.focus
            return
        }
        await run(step.request, focus: step.focus)
    }

    /// The app came back to the front, maybe from Settings. When the
    /// screen says location is denied or restricted and the app may now
    /// use it, the same search runs again. Otherwise nothing happens, so
    /// no state flickers.
    func becameActive() async {
        guard case let .shown(.locationNeeded(need)) = phase, need == .denied || need == .restricted,
              await deps.location.authorization() == .authorized else { return }
        await run(request, focus: nil)
    }

    /// Closes the cover. The search in flight stops first.
    func close() {
        cancelSearch()
        router.closeNearby()
    }

    /// Stops the search in flight; its answer, if any, is dropped. The
    /// cover calls it when it goes.
    func cancelSearch() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
    }

    /// Saves or unsaves `place` with this dish, then tells Meals
    /// (`events.mealsChanged`). False when the write failed: the toggle
    /// stays as it was and Meals hears nothing.
    func toggleSave(_ place: Place) -> Bool {
        guard let ref = place.savableRef else { return false }
        do {
            if saved.contains(ref) {
                try deps.store.savedMeals.remove(dishId: route.dishId, place: ref)
                saved.remove(ref)
                events.mealsChanged += 1
            } else {
                let result = try deps.store.savedMeals.save(
                    dishId: route.dishId, place: ref, sessionId: route.sessionId, mode: route.mode)
                saved.insert(ref)
                events.mealsChanged += 1
                if result.isNew { record(.mealSaved) }
            }
            return true
        } catch {
            Self.log.error("save or unsave failed: \(String(describing: error))")
            return false
        }
    }

    /// Directions in Apple Maps, by the travel mode the row shows. Logs the
    /// event and attaches the place to the history entry first; a failed
    /// write is logged and never blocks. `directionsOpened` goes only when
    /// Apple Maps opened. False when nothing opened.
    @discardableResult
    func openDirections(_ place: Place) async -> Bool {
        let mode = NearbyCopy.travelMode(distanceMeters: place.distanceMeters)
        guard let url = DirectionsLink.url(for: place, mode: mode) else { return false }
        do {
            try deps.store.events.record(.directions, dishId: route.dishId, sessionId: route.sessionId, mode: route.mode)
        } catch {
            Self.log.error("directions event not written: \(String(describing: error))")
        }
        if let ref = place.savableRef {
            do {
                try deps.store.history.attachPlace(ref, to: route.historyEntryId)
            } catch {
                Self.log.error("place not attached: \(String(describing: error))")
            }
        }
        guard await deps.directions.open(url) else { return false }
        record(.directionsOpened, source: place.source)
        return true
    }

    /// A link to the provider's page was opened.
    func providerLinkOpened(_ source: PlaceSource) {
        record(.placeOpened, source: source)
    }

    // MARK: What the screen shows

    var shownResults: PlaceResults? {
        if case let .shown(.results(results)) = phase { results } else { nil }
    }

    var isSearching: Bool {
        if case .searching = phase { true } else { false }
    }

    /// A search near a typed place runs: the type-a-place sheet's button
    /// is busy.
    var isFindingTypedPlace: Bool {
        guard case .searching = phase, case .typed = request.origin else { return false }
        return true
    }

    /// Up to three places from the focus, in wrap order (docs/app-spec.md, 2.2).
    func rows(of results: PlaceResults) -> [Place] {
        let places = results.places
        let start = focus.flatMap { id in places.firstIndex { $0.id == id } } ?? places.startIndex
        return Array((places[start...] + places[..<start]).prefix(WSIEPlaceRowSkeleton.rowCount))
    }

    /// The row whose Directions is primary: the closest one shown.
    static func nearest(_ rows: [Place]) -> Place.ID? {
        rows.min { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }?.id
    }

    /// True when `refine(_:)` would run a new search: the provider that
    /// answered can apply the refinement, and the search would differ.
    private func changes(_ refinement: PlaceRefinement, in results: PlaceResults) -> Bool {
        results.supportedRefinements.contains(refinement)
            && request.toggling(refinement, current: focusedPlace(in: results)) != request
    }

    /// The refine chips for `results`: those that would run a new search.
    /// Open now is a toggle, so it stays while the provider supports it.
    /// Another place shows only when some place is off the rows.
    func chips(for results: PlaceResults) -> [WSIEChipItem] {
        var chips = PlaceRefinement.allCases.filter { changes($0, in: results) }.map { refinement in
            WSIEChipItem(
                id: NearbyChipKind.refine(refinement).id, title: NearbyCopy.title(refinement),
                isSelected: refinement == .openNow ? request.filters.openNow : nil)
        }
        if results.places.count > WSIEPlaceRowSkeleton.rowCount {
            chips.append(WSIEChipItem(id: NearbyChipKind.anotherPlace.id, title: NearbyCopy.anotherPlace))
        }
        return chips
    }

    /// The tags on the outcome shown. One rule for every screen: each
    /// refinement in force has a tag that takes it off (`remove`), struck
    /// when the provider that answered could not apply it. Results also
    /// say whose places they are and which diet words were dropped. None
    /// while asking or searching: there is no outcome yet.
    var tags: [NearbyCopy.Tag] {
        guard case let .shown(state) = phase else { return [] }
        switch state {
        case let .results(results):
            return NearbyCopy.tags(results, restrictions: deps.catalogue.vocabulary.restrictions)
        case let .empty(results):
            return NearbyCopy.refinementTags(results.filters, dropped: results.unappliedRefinements)
        case .locationNeeded, .offline, .providerDown:
            // No provider answered, so none dropped anything.
            return NearbyCopy.refinementTags(request.filters, dropped: [])
        }
    }

    /// The problem the screen shows, for the `errorShown` haptic
    /// (DesignDoc.md, Empty and error states); the cover plays it when the
    /// key changes to a new one.
    var errorKey: String? {
        Self.errorKey(of: phase)
    }

    /// Location denied, offline, or no provider answered; nil on empty
    /// states and on any results, a fallback's too: the user has places,
    /// and the "Apple Maps" tag is the whole signal. A search keeps the key of
    /// the state it started from, so a retry or refinement that lands on
    /// the same problem plays nothing.
    static func errorKey(of phase: NearbyPhase) -> String? {
        let state: NearbyState
        switch phase {
        case let .shown(shown): state = shown
        case let .searching(previous: previous?): state = previous
        case .searching(previous: nil), .asking: return nil
        }
        switch state {
        case .locationNeeded(.denied): return "denied"
        case .offline: return "offline"
        case .providerDown: return "providerDown"
        case .results, .empty, .locationNeeded: return nil
        }
    }

    /// What the shell keeps of this search (2.5, "Nearby's slot").
    var savedValue: NearbySaved {
        NearbySaved(typedOrigin: typedOrigin, filters: request.filters)
    }

    /// The phase in the words of 4.2, for a fixture that missed its state.
    var stateName: String {
        switch phase {
        case let .asking(need): "asking(\(need))"
        case let .searching(previous): previous == nil ? "searching" : "searching, previous rows"
        case let .shown(state): Self.name(of: state)
        }
    }

    // MARK: Inside

    private func focusedPlace(in results: PlaceResults) -> Place? {
        rows(of: results).first
    }

    /// Runs `next` in a task of its own, so `cancelSearch()` stops it even
    /// when the caller's task goes on. A cancelled or outdated search
    /// changes nothing.
    private func run(_ next: NearbyRequest, focus wanted: Place.ID?) async {
        cancelSearch()
        let mine = generation
        let previous: NearbyState? = switch phase {
        case let .shown(state): state
        case let .searching(previous: state): state
        case .asking: nil
        }
        request = next
        saveIfChanged()
        phase = .searching(previous: previous)
        let started = deps.clock.now()
        let places = deps.places
        let task = Task { try? await places.search(next) }
        searchTask = task
        let state = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard let state, mine == generation, !Task.isCancelled else { return }
        searchTask = nil
        show(state, focus: wanted, started: started)
    }

    private func show(_ state: NearbyState, focus wanted: Place.ID?, started: Date) {
        let typedPlaceProblem = if case let .locationNeeded(need) = state { need.isTypedPlaceProblem } else { false }
        if case .typed = request.origin, !typedPlaceProblem { sheet = nil }
        switch state {
        case let .results(results):
            pin(results)
            focus = wanted.flatMap { id in results.places.contains { $0.id == id } ? id : nil }
                ?? results.places.first?.id
            loadSaved(results.places)
            phase = .shown(state)
            let seconds = deps.clock.now().timeIntervalSince(started)
            let milliseconds = Int((seconds * Self.millisecondsPerSecond).rounded())
            record(.placesShown, source: results.source, rung: results.rung,
                   milliseconds: min(max(milliseconds, 0), TelemetryEvent.maxMilliseconds))
        case let .empty(results):
            pin(results)
            focus = nil
            phase = .shown(state)
        case let .locationNeeded(.placeNotFound(text)), let .locationNeeded(.placeLookupFailed(text)):
            typedText = text
            phase = .shown(state)
            sheet = .typePlace
        case .locationNeeded, .offline, .providerDown:
            phase = .shown(state)
        }
    }

    /// Hands `savedValue` to the shell when it differs from what the shell
    /// holds. The one save point.
    private func saveIfChanged() {
        let value = savedValue
        guard value != lastSaved else { return }
        lastSaved = value
        save(value)
    }

    /// Keeps the resolved point, so the next refinement searches the same
    /// place without asking the location or the geocoder again.
    private func pin(_ results: PlaceResults) {
        request = NearbyRequest(search: request.search, origin: .resolved(results.origin), filters: request.filters)
    }

    private func loadSaved(_ places: [Place]) {
        var found = Set<PlaceRef>()
        for ref in places.compactMap(\.savableRef) {
            do {
                if try deps.store.savedMeals.meal(dishId: route.dishId, place: ref) != nil { found.insert(ref) }
            } catch {
                Self.log.error("saved meal not read: \(String(describing: error))")
            }
        }
        saved = found
    }

    /// Every Nearby event carries the dish and the mode. A nil event is a
    /// bug (docs/app-spec.md, 2.4).
    private func record(
        _ type: TelemetryEventType, source: PlaceSource? = nil, rung: Int? = nil, milliseconds: Int? = nil
    ) {
        guard let event = TelemetryEvent(
            type, at: deps.clock.now(), dishID: deps.knownDishIDs.id(route.dishId),
            mode: TelemetryMode(rawValue: route.mode.rawValue), milliseconds: milliseconds, rung: rung, source: source
        ) else {
            assertionFailure("Nearby built a \(type.rawValue) event the server refuses")
            return
        }
        deps.telemetry.record(event)
    }

    private static func name(of state: NearbyState) -> String {
        switch state {
        case let .results(results):
            "results from \(results.source.rawValue)" + (results.isFallback ? ", fallback" : "")
                + ((results.rung ?? 0) > 0 ? ", rung \(results.rung ?? 0)" : "")
        case .empty: "empty"
        case .offline: "offline"
        case let .locationNeeded(need): "locationNeeded(\(need))"
        case .providerDown: "providerDown"
        }
    }
}
