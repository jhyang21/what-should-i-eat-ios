import Synchronization
import Testing

/// `Wait.until`'s deadline. One copy of the tests: `lint_test_waits.py`
/// keeps every `Wait.swift` the same.
@Suite(.timeLimit(.minutes(1)))
nonisolated struct WaitTests {
    /// This suite runs beside the main-actor tests, not in `MainActorTests`,
    /// so a step that needs a few turns on the main actor can come long
    /// after the deadline's length and still not be late.
    @Test func timeTheMainActorWasBusyDoesNotCount() async throws {
        let step = Step()
        let deadline: Duration = .milliseconds(100)
        Task { @MainActor in
            for _ in 0..<3 {
                let end = ContinuousClock.now + deadline * 2
                while ContinuousClock.now < end {}
                // Gives the turn up, as a search between its steps does; at
                // the wait's own priority, so a busy pool holds up both.
                await Task.detached(priority: Task.currentPriority) {}.value
            }
            step.take()
        }
        try await Wait.until("a step behind a busy main actor", within: deadline) { step.taken }
    }

    @Test func aStepThatNeverComesFailsNamed() async throws {
        try await withKnownIssue {
            try await Wait.until("no such step", within: .milliseconds(20)) { false }
        } matching: { issue in
            issue.description.contains("never reached: no such step")
        }
    }
}

/// Read off the main actor, so reading it does not wait for its turn there.
private final class Step: Sendable {
    private let state = Mutex(false)
    var taken: Bool { state.withLock { $0 } }
    func take() { state.withLock { $0 = true } }
}
