/// Whether a nearby search is running, so lookups by ref can step aside
/// (app spec 6.3).
///
/// `RestaurantSearchCoordinator` runs each search inside `marking(_:)`, the
/// only way to mark one, so no path can begin a mark and forget to end it;
/// `LivePlaceLookup` waits for `idle()` before it takes its turn at the
/// request gate. A lookup
/// already at the gate finishes first, so a search waits behind at most
/// one lookup call. The composition root gives both the same instance.
public actor SearchActivity {
    private var running = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiter = 0

    public init() {}

    /// Searches running now; for tests.
    var searchesRunning: Int { running }

    /// Lookups waiting in `idle()`; for tests.
    var waiterCount: Int { waiters.count }

    /// Runs `search` marked as running: the mark starts before it and ends
    /// after it, whether it returns or throws.
    nonisolated func marking<T: Sendable>(_ search: @Sendable () async throws -> T) async rethrows -> T {
        await begin()
        do {
            let value = try await search()
            await end()
            return value
        } catch {
            await end()
            throw error
        }
    }

    private func begin() {
        running += 1
    }

    private func end() {
        running -= 1
        guard running == 0 else { return }
        let woken = waiters.values
        waiters.removeAll()
        for waiter in woken { waiter.resume() }
    }

    /// Returns once no search is running, or at once when the task is
    /// cancelled: the caller checks for that right after.
    func idle() async {
        guard running > 0 else { return }
        let id = nextWaiter
        nextWaiter += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.wake(id) }
        }
    }

    private func wake(_ id: Int) {
        waiters.removeValue(forKey: id)?.resume()
    }
}
