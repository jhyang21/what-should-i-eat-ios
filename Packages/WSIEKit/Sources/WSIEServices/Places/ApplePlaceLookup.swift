import Foundation
import WSIEData
#if canImport(MapKit)
import MapKit
import Synchronization
#endif

/// One Apple Maps place by its id. Split out so `ApplePlaceLookup` is
/// tested without MapKit.
public protocol MapItemLookingUp: Sendable {
    /// The place Apple files under `id`, or nil when Apple cannot even read
    /// `id` as a place id. Throws what MapKit throws, unchanged;
    /// `ApplePlaceLookup` maps it (`MapKitErrors`), so a stub can throw
    /// MapKit's own errors.
    func mapItem(id: String) async throws -> LocalSearchHit?
}

/// A saved Apple Maps place again, by its Apple place id.
///
/// Nil when Apple no longer knows the place (MapKit's "not found"), when
/// the id is not one Apple can read, and when the item has no name. The
/// place carries the asked ref, even when Apple now files it under a newer
/// id, and no distance.
public struct ApplePlaceLookup: ProviderPlaceLookup {
    public let source = PlaceSource.apple

    private let local: any MapItemLookingUp

    public init(local: any MapItemLookingUp) {
        self.local = local
    }

    public func place(_ ref: PlaceRef) async throws -> Place? {
        // A ref of another source is a caller bug; nothing to ask.
        guard ref.source == source else { throw ProviderFailure.badRequest }
        guard !ref.isSynthetic else { return nil }
        let hit: LocalSearchHit?
        do {
            hit = try await local.mapItem(id: ref.id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Nil: MapKit's way of saying it has no such place.
            guard let failure = MapKitErrors.failure(for: error) else { return nil }
            throw failure
        }
        guard let hit, !TextShape.isBlank(hit.name) else { return nil }
        return Place(
            ref: ref,
            name: hit.name,
            distanceMeters: nil,
            coordinate: hit.coordinate.isValid ? hit.coordinate : nil,
            address: hit.address,
            link: hit.website
        )
    }
}

#if canImport(MapKit)
extension ApplePlaceLookup {
    /// Looks places up with MapKit.
    public init() {
        self.init(local: MapKitMapItemLookup())
    }
}

/// `MKMapItemRequest` by place id.
public struct MapKitMapItemLookup: MapItemLookingUp {
    public init() {}

    public func mapItem(id: String) async throws -> LocalSearchHit? {
        try await Self.run(id)
    }

    @MainActor
    private static func run(_ id: String) async throws -> LocalSearchHit? {
        // Typed as optional so this reads the same whether the SDK's
        // initializer can fail or not (docs/compile-risk.md). An id Apple
        // cannot read is no place, never a crash.
        let identifier: MKMapItem.Identifier? = MKMapItem.Identifier(rawValue: id)
        guard let identifier else { return nil }
        let call = MapItemCall(MKMapItemRequest(mapItemIdentifier: identifier))
        let found = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                call.start(continuation)
            }
        } onCancel: {
            call.cancel()
        }
        return found.flatMap { LocalSearchHit(mapItem: $0.item) }
    }
}

/// An `MKMapItem` handed from MapKit's completion handler back to the main
/// actor. Only read there.
private struct FoundMapItem: @unchecked Sendable {
    let item: MKMapItem
}

/// One `MKMapItemRequest` between a checked continuation and task
/// cancellation. The continuation resumes exactly once: with the item, the
/// error, or `CancellationError` when the task was cancelled first, even
/// before the request started.
///
/// `@unchecked Sendable`: `request` is touched only on the main actor
/// (`start` and `cancelRequest` run there); `state` is behind a `Mutex`.
private final class MapItemCall: @unchecked Sendable {
    private enum State {
        case ready
        case waiting(CheckedContinuation<FoundMapItem?, any Error>)
        case cancelled
        case finished
    }

    private let request: MKMapItemRequest
    private let state = Mutex<State>(.ready)

    init(_ request: MKMapItemRequest) {
        self.request = request
    }

    @MainActor
    func start(_ continuation: CheckedContinuation<FoundMapItem?, any Error>) {
        let cancelledFirst = state.withLock { state -> Bool in
            if case .cancelled = state {
                state = .finished
                return true
            }
            state = .waiting(continuation)
            return false
        }
        if cancelledFirst {
            continuation.resume(throwing: CancellationError())
            return
        }
        // `@Sendable`, so the handler is not main-actor code: MapKit may call
        // it on any thread, and a main-actor closure called off the main
        // thread traps at run time (docs/compile-risk.md).
        request.getMapItem { @Sendable [self] item, error in
            if let item {
                finish(.success(FoundMapItem(item: item)))
            } else if let error {
                finish(.failure(error))
            } else {
                // Neither item nor error: as good as "not found".
                finish(.success(nil))
            }
        }
    }

    /// From any thread: ends the wait at once, then stops the request on
    /// the main actor.
    func cancel() {
        let waiting = state.withLock { state -> CheckedContinuation<FoundMapItem?, any Error>? in
            switch state {
            case .ready:
                state = .cancelled
                return nil
            case .waiting(let continuation):
                state = .finished
                return continuation
            case .cancelled, .finished:
                return nil
            }
        }
        waiting?.resume(throwing: CancellationError())
        Task { @MainActor in self.cancelRequest() }
    }

    @MainActor
    private func cancelRequest() {
        request.cancel()
    }

    private func finish(_ result: Result<FoundMapItem?, any Error>) {
        let waiting = state.withLock { state -> CheckedContinuation<FoundMapItem?, any Error>? in
            guard case .waiting(let continuation) = state else { return nil }
            state = .finished
            return continuation
        }
        waiting?.resume(with: result)
    }
}
#endif
