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

/// How long to obey a 429 from a `wsie_*` function. One rule for every edge
/// client: telemetry (`TelemetryClient`) and lookups by ref
/// (`LivePlaceLookup`).
///
/// Both functions' windows run from a minute to the UTC day, and their
/// `Retry-After` is the seconds until the full window ends
/// (supabase/README.md, "Rate limits").
enum RateLimitWait {
    /// The wait when a 429 has no usable `Retry-After`: one minute, the
    /// shortest window of `wsie_event` and `wsie_nearby`. Owner: services;
    /// changes with those functions' windows.
    static let defaultRetryAfter: TimeInterval = 60
    /// Slack past the end of the UTC day for a 429's wait.
    ///
    /// The longest window is the UTC day, so a true `Retry-After` never runs
    /// past the day's end on the server's clock. The client only estimates
    /// that clock: `Date` is whole seconds and stamped after `Retry-After`
    /// was set, and without it the phone's clock, which may run ahead, stands
    /// in. The margin keeps those errors from cutting a true wait short. Its
    /// size matters little: it binds only a `Retry-After` past the day's
    /// end, and a wait cut short costs one refused request, which charges no
    /// limit.
    ///
    /// Owner: services. Changes when a `wsie_*` function gets a window
    /// longer than a UTC day.
    static let dayEndMargin: TimeInterval = 5 * 60
    static let secondsPerDay: TimeInterval = 24 * 60 * 60

    /// `wait`, never negative and never past the end of the server's UTC day
    /// plus `dayEndMargin`. A longer `Retry-After` cannot be true, so one bad
    /// header cannot stop requests for days.
    static func clamped(_ wait: TimeInterval, serverNow: Date) -> TimeInterval {
        max(0, min(wait, secondsUntilUTCDayEnds(serverNow) + dayEndMargin))
    }

    /// The wait a 429 asks for, unclamped: its `Retry-After`, or
    /// `defaultRetryAfter` without one.
    static func asked(by response: HTTPURLResponse, now: Date) -> TimeInterval {
        HTTPTiming.retryAfter(response, now: now) ?? defaultRetryAfter
    }

    /// `asked(by:now:)`, clamped on the server's clock (its `Date` header;
    /// the phone's `now` without one).
    static func wait(after response: HTTPURLResponse, now: Date) -> TimeInterval {
        clamped(asked(by: response, now: now), serverNow: HTTPTiming.serverDate(response) ?? now)
    }

    /// Unix time counts no leap seconds, so every UTC day is exactly
    /// `secondsPerDay` long and starts at a whole multiple of it.
    static func secondsUntilUTCDayEnds(_ date: Date) -> TimeInterval {
        let seconds = date.timeIntervalSince1970
        let dayStart = (seconds / secondsPerDay).rounded(.down) * secondsPerDay
        return dayStart + secondsPerDay - seconds
    }
}
