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
