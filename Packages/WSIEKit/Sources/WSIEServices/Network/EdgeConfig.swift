import Foundation

/// Where the `wsie_*` edge functions live and the anon key that opens them.
///
/// The composition root builds one from the app's Info.plist (CI fills
/// `SupabaseURL` and `SupabaseAnonKey` from repo secrets). A build without
/// them gets `nil`, and every caller treats that as "missing key": search
/// goes to Apple Maps and telemetry stays queued.
public struct EdgeConfig: Sendable, Hashable {
    public let baseURL: URL
    public let anonKey: String

    public init?(baseURL: URL, anonKey: String) {
        guard baseURL.scheme == "https", baseURL.host() != nil else { return nil }
        let key = anonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isUsable(key) else { return nil }
        self.baseURL = baseURL
        self.anonKey = key
    }

    /// Reads `SupabaseURL` and `SupabaseAnonKey`. Placeholders from
    /// `Secrets.example.xcconfig` and unexpanded `$(…)` values count as
    /// missing.
    public init?(infoDictionary: [String: Any]?) {
        guard let rawURL = infoDictionary?["SupabaseURL"] as? String,
              let rawKey = infoDictionary?["SupabaseAnonKey"] as? String,
              Self.isUsable(rawURL),
              let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        self.init(baseURL: url, anonKey: rawKey)
    }

    public func functionURL(_ name: String) -> URL {
        baseURL.appending(path: "functions/v1/\(name)")
    }

    /// A POST with the JSON body and the headers both functions expect. Every
    /// edge request is built here.
    ///
    /// The key goes on `apikey` only, never as `Authorization: Bearer`: there
    /// are no user accounts, so there is no user token, and the gateway may
    /// refuse a key sent as a bearer token (supabase/README.md, "Contract").
    /// Of `attestHeaders`, only the two App Attest names are set, so nothing
    /// passed in can replace the key or add another header.
    func request(
        function name: String,
        body: Data,
        timeout: TimeInterval,
        attestHeaders: [String: String] = [:]
    ) -> URLRequest {
        var request = URLRequest(url: functionURL(name), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        for name in [AttestHeaders.keyID, AttestHeaders.assertion] {
            if let value = attestHeaders[name] { request.setValue(value, forHTTPHeaderField: name) }
        }
        return request
    }

    private static func isUsable(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.contains("$(") && trimmed != "replace-me"
            && !trimmed.contains("xyz.supabase.co")
    }
}

/// The edge functions' error body: `{ "error": "<code>" }`. A lookup's
/// `upstream` may add a `reason` (`UpstreamReason`). The reason is kept as
/// text and read only if it is text, so no reason, known or not, can stop
/// the code from decoding.
struct EdgeErrorBody: Decodable {
    let error: EdgeError
    let reason: String?

    private enum CodingKeys: String, CodingKey { case error, reason }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.decode(EdgeError.self, forKey: .error)
        reason = try? container.decode(String.self, forKey: .reason)
    }
}

/// The reasons a lookup's `upstream` may carry: each says the failure is
/// about the service, not the business asked (docs/app-spec.md 6.3, R2).
/// `ContractTests` holds them to supabase/contract.json, as the server's
/// `contract_test.ts` holds `UPSTREAM_REASONS`.
enum UpstreamReason: String, CaseIterable, Sendable {
    /// Yelp answered 429, or the function's Yelp day budget is spent.
    case yelpRateLimited = "yelp_rate_limited"
    /// Yelp refused the function's key: a 401 only, as a 403 may be one
    /// business (supabase/README.md, "place lookup").
    case yelpKeyRefused = "yelp_key_refused"
    /// Yelp did not answer the function in time, or could not be reached.
    case yelpUnreachable = "yelp_unreachable"

    /// The failure a lookup throws for it. Each is one `LivePlaceLookup`
    /// sorts with the service.
    var failure: ProviderFailure {
        switch self {
        case .yelpRateLimited: .rateLimited
        case .yelpKeyRefused: .notConfigured
        case .yelpUnreachable: .timeout
        }
    }

    /// The reason an `upstream` body names. Nil for any other body, and for
    /// a reason this build does not know: that answer stays a plain
    /// `upstream`.
    static func reason(in data: Data) -> UpstreamReason? {
        guard let body = try? JSONDecoder().decode(EdgeErrorBody.self, from: data), body.error == .upstream
        else { return nil }
        return body.reason.flatMap(UpstreamReason.init(rawValue:))
    }
}

/// The only error codes the edge functions return, each with its one status.
/// `ContractTests` holds them to supabase/contract.json, as the server's
/// `contract_test.ts` holds `ERROR_STATUS`.
enum EdgeError: String, CaseIterable, Sendable, Decodable {
    case badRequest = "bad_request"
    case attestFailed = "attest_failed"
    case rateLimited = "rate_limited"
    case upstream
    case notConfigured = "not_configured"

    var status: Int {
        switch self {
        case .badRequest: 400
        case .attestFailed: 401
        case .rateLimited: 429
        case .upstream: 502
        case .notConfigured: 503
        }
    }

    /// The code an answer's body names, if it is an error body. The gateway's
    /// own refusals have another shape, so they give nil.
    static func code(in data: Data) -> EdgeError? {
        (try? JSONDecoder().decode(EdgeErrorBody.self, from: data))?.error
    }
}

/// The app's version as both edge functions accept it: "1.2.3 (45)".
public enum AppVersion {
    public static func current(bundle: Bundle = .main) -> String {
        let info = bundle.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return sanitized("\(short) (\(build))")
    }

    /// Anything that does not match the server's pattern becomes "0", so one
    /// odd build string cannot get every telemetry batch refused.
    public static func sanitized(_ value: String) -> String {
        value.wholeMatch(of: /\d{1,4}(\.\d{1,4}){0,3}( \(\d{1,7}\))?/) != nil ? value : "0"
    }
}
