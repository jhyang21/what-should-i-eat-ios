import Testing

/// How a test in this target waits for a step that another task takes: it
/// checks `reached` every `interval` and sleeps in between, so the task it
/// waits for gets the core, and the sleep throws once a time limit cancels
/// the test. `scripts/lint_test_waits.py` refuses a loop of `Task.yield()`
/// in the Swift tests, and a loop of sleeps outside a `Wait.swift`; it also
/// keeps every `Wait.swift` the same (no test-support target is shared by
/// the kit's test targets and the app tests).
///
/// A wait does not raise the priority of the task it waits for, and a busy
/// CI runner can start a low-priority task seconds late. Start such a task
/// at `.userInitiated`, not `.utility`.
enum Wait {
    /// Short next to any step's own time, so on an idle main actor a wait
    /// ends within a few milliseconds of its step. Owner: the Swift tests;
    /// no removal condition. Raise it only if CI shows the polling itself
    /// slowing a run.
    static let interval: Duration = .milliseconds(10)
    /// The sleep between checks, added up, before a step counts as never
    /// taken. Far above any step's time in CI; and inside the one-minute
    /// time limit of the suites that hold a step open, so such a step fails
    /// here, named, unless other work held the test up for most of that
    /// minute.
    /// Owner: the Swift tests; no removal condition. Raise it only if a CI
    /// run shows a step that takes over a tenth of it.
    static let deadline: Duration = .seconds(10)

    /// Returns once `reached()` is true; at `deadline`, records an issue
    /// that names `step` at the caller's line and throws. A parallel run
    /// queues every main-actor test at once, and a step that needs the main
    /// actor waits behind them all. So each check is followed by a turn on
    /// the main actor, and only the sleeps count: the step gets as many
    /// turns there as the wait does. Only `WaitTests` passes `within`.
    static func until(
        _ step: String,
        within deadline: Duration = deadline,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ reached: @Sendable () async -> Bool
    ) async throws {
        for _ in 0..<Int(deadline / interval) {
            if await reached() { return }
            try await Task.sleep(for: interval)
            await MainActor.run {}
        }
        try #require(await reached(), "never reached: \(step)", sourceLocation: sourceLocation)
    }
}
