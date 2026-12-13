import Foundation

/// The time source for every timestamp the store writes. Inject a fixed
/// clock in tests and UI fixtures; only `system` reads the device clock.
public struct WallClock: Sendable {
    private let read: @Sendable () -> Date

    public init(_ now: @escaping @Sendable () -> Date) {
        read = now
    }

    public func now() -> Date { read() }

    public static let system = WallClock { Date() }

    public static func fixed(_ date: Date) -> WallClock {
        WallClock { date }
    }
}
