import Foundation
import Synchronization

/// The wall clock, injected so tests and the UI tour can fix the time.
public protocol ServiceClock: Sendable {
    func now() -> Date
}

public struct SystemClock: ServiceClock {
    public init() {}
    public func now() -> Date { Date() }
}

/// Seconds on a clock that never jumps: for "how long since", never for
/// "what time is it". A person changing the phone's time cannot stretch or
/// cut a lifetime measured on it.
public protocol ElapsedClock: Sendable {
    /// Seconds since an arbitrary fixed start.
    func elapsed() -> TimeInterval
}

/// `ContinuousClock`: monotonic, and keeps counting while the phone sleeps.
public struct SystemElapsedClock: ElapsedClock {
    private let start = ContinuousClock.now

    public init() {}

    public func elapsed() -> TimeInterval {
        start.duration(to: .now) / .seconds(1)
    }
}

/// An elapsed clock that moves only when told to.
public final class FixedElapsedClock: ElapsedClock {
    private let seconds = Mutex<TimeInterval>(0)

    public init() {}

    public func elapsed() -> TimeInterval {
        seconds.withLock { $0 }
    }

    public func advance(by delta: TimeInterval) {
        seconds.withLock { $0 += delta }
    }
}

/// A clock that stays where it is put. `advance(by:)` moves it.
public final class FixedClock: ServiceClock {
    private let current: Mutex<Date>

    public init(_ date: Date) {
        current = Mutex(date)
    }

    public func now() -> Date {
        current.withLock { $0 }
    }

    public func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    public func set(_ date: Date) {
        current.withLock { $0 = date }
    }
}
