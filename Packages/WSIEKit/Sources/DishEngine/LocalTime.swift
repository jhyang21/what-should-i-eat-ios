import Foundation

/// Local wall-clock facts for one instant in one time zone.
///
/// Built from the caller's `now` and `TimeZone` only: the engine never reads
/// the system clock. It avoids `Calendar`, whose behaviour differs between
/// Foundation on Linux, Windows and Apple platforms; the only platform call is
/// `TimeZone.secondsFromGMT(for:)`. The rest is integer arithmetic.
public struct LocalTime: Sendable, Hashable, Codable {
    /// Days since 1970-01-01 in local time.
    public let dayNumber: Int
    /// 0 ..< 1440.
    public let minuteOfDay: Int
    /// 1 = Sunday ... 7 = Saturday.
    public let weekday: Int
    /// 1 ... 12.
    public let month: Int
    public let year: Int
    public let day: Int

    public init(_ date: Date, _ timeZone: TimeZone) {
        let offset = timeZone.secondsFromGMT(for: date)
        let utc = Int64((date.timeIntervalSince1970).rounded(.down))
        let local = utc + Int64(offset)
        let days = Int(floorDiv(local, 86_400))
        let secondOfDay = Int(local - Int64(days) * 86_400)
        dayNumber = days
        minuteOfDay = secondOfDay / 60
        // 1970-01-01 was a Thursday (weekday 5).
        weekday = Int(floorMod(Int64(days) + 4, 7)) + 1
        let civil = LocalTime.civil(fromDays: days)
        year = civil.year
        month = civil.month
        day = civil.day
    }

    public var isWeekend: Bool { weekday == 1 || weekday == 7 }

    /// Hours as a fraction, e.g. 7.5 for 07:30.
    public var hour: Double { Double(minuteOfDay) / 60 }

    /// Howard Hinnant's days-to-civil algorithm (proleptic Gregorian).
    static func civil(fromDays days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }
}

private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

private func floorMod(_ a: Int64, _ b: Int64) -> Int64 {
    a - floorDiv(a, b) * b
}
