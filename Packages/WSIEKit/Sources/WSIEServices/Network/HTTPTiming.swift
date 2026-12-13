import Foundation

/// The two headers the client reads for timing: `Date` and `Retry-After`.
enum HTTPTiming {
    /// The server's clock when it answered, from the `Date` header (IMF
    /// fixdate, "Fri, 15 Jan 2027 08:00:00 GMT"). Nil when absent or odd.
    static func serverDate(_ response: HTTPURLResponse) -> Date? {
        response.value(forHTTPHeaderField: "Date").flatMap(parseDate)
    }

    /// Seconds to wait from `Retry-After`, either form (delay seconds or a
    /// date), or nil when absent or odd. Never negative.
    static func retryAfter(_ response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces)
        else { return nil }
        if let seconds = Int(raw) { return TimeInterval(max(0, seconds)) }
        return parseDate(raw).map { max(0, $0.timeIntervalSince(now)) }
    }

    static func parseDate(_ text: String) -> Date? {
        // A new formatter per call: `DateFormatter` is not `Sendable`, and
        // this runs once per response.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}
