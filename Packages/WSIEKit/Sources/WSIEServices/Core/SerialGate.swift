/// Runs async work one piece at a time, in arrival order.
///
/// An actor alone does not do this: it lets a second call in while the first
/// is suspended on the network. App Attest needs it, because each
/// assertion's counter must reach the server in the order it was made.
actor SerialGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Callers waiting for their turn; for tests.
    var waitingCount: Int { waiters.count }

    /// Throws `CancellationError` without running `work` when the caller was
    /// cancelled while it waited its turn: a search the person left must not
    /// spend a request.
    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await work()
    }

    private func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            // The gate stays busy and passes straight to the next caller.
            waiters.removeFirst().resume()
        }
    }
}
