import Foundation

/// The one door to the network. Everything in this module that speaks HTTP
/// takes a `Transport`, so tests hand in a stub and no test opens a socket.
public protocol Transport: Sendable {
    /// Sends one request. Throws `URLError` (or `CancellationError`) when no
    /// HTTP answer came back; any status code, 5xx included, is an answer.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The real network: one ephemeral session, no waiting for connectivity. An
/// offline user should see the offline state now, not after a timeout.
public struct URLSessionTransport: Transport {
    private let session: URLSession

    public init(session: URLSession = URLSessionTransport.makeSession()) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    /// The session's idle timeout, for a request that sets none. Search
    /// (12 s), telemetry (15 s) and attest registration (20 s) set
    /// `URLRequest.timeoutInterval`, and a request's own value wins unless it
    /// is exactly 60 s, which URLSession reads as unset (docs/compile-risk.md;
    /// a test keeps every edge timeout off 60).
    public static let requestTimeout: TimeInterval = 15

    /// No cookies, no cache, no credential store: nothing from a response is
    /// kept on disk, which also keeps Yelp content out of `URLCache`.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        return URLSession(configuration: configuration)
    }
}

/// How a transport failure reads to the rest of the module.
enum NetworkFailureKind: Sendable, Equatable {
    case offline
    case timeout
    case cancelled
    case other

    init(_ error: any Error) {
        if error is CancellationError {
            self = .cancelled
            return
        }
        guard let urlError = error as? URLError else {
            self = .other
            return
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive:
            self = .offline
        case .timedOut:
            self = .timeout
        case .cancelled:
            self = .cancelled
        default:
            self = .other
        }
    }

    /// What a provider throws for this failure.
    var providerError: any Error {
        switch self {
        case .cancelled: return CancellationError()
        case .offline: return ProviderFailure.offline
        case .timeout: return ProviderFailure.timeout
        case .other: return ProviderFailure.unavailable
        }
    }
}

/// The JSON every edge request body is written in. Sorted keys, so the same
/// value always gives the same bytes (an App Attest assertion signs them).
enum EdgeJSON {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}
