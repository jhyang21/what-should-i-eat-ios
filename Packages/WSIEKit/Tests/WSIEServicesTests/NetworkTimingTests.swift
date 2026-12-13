import Foundation
import Testing
@testable import WSIEServices

/// The serial gate, the timing headers and the timeouts the edge calls set.
@Suite(.timeLimit(.minutes(1)))
struct NetworkTimingTests {
    @Test func aWaiterCancelledBehindAHeldGateSendsNothing() async throws {
        let gate = SerialGate()
        let holding = Latch()
        let release = Latch()
        let transport = StubTransport(always: StubTransport.status(200))
        let request = URLRequest(url: URL(string: "https://example.supabase.co/functions/v1/wsie_nearby")!)

        let first = Task {
            try await gate.run {
                holding.open()
                await release.wait()
            }
        }
        await holding.wait()
        let second = Task {
            try await gate.run { _ = try await transport.send(request) }
        }
        second.cancel()
        release.open()

        try await first.value
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(transport.callCount == 0)
    }

    @Test func theServerDateHeaderIsRead() throws {
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://example.supabase.co")!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Date": "Fri, 15 Jan 2027 08:00:00 GMT"]
        ))
        #expect(HTTPTiming.serverDate(response) == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test(arguments: [
        ("120", 120.0),
        ("0", 0.0),
        ("-5", 0.0),
        ("Fri, 15 Jan 2027 08:01:00 GMT", 60.0),
        ("soon", nil),
    ] as [(String, TimeInterval?)])
    func retryAfterTakesSecondsOrADate(_ header: String, _ expected: TimeInterval?) throws {
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://example.supabase.co")!, statusCode: 429, httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": header]
        ))
        #expect(HTTPTiming.retryAfter(response, now: Date(timeIntervalSince1970: 1_800_000_000)) == expected)
    }

    @Test func noEdgeTimeoutIsSixtySeconds() {
        // URLSession reads a request timeout of exactly 60 s as unset and
        // uses the session's instead (docs/compile-risk.md).
        let timeouts = [
            YelpEdgeProvider.timeout,
            TelemetryClient.timeout,
            AppAttestClient.registrationTimeout,
            URLSessionTransport.requestTimeout,
        ]
        #expect(!timeouts.contains(60))
    }

    @Test func theTimeoutIsSetOnTheRequest() {
        let request = TestValues.config.request(function: "wsie_event", body: Data(), timeout: 12)
        #expect(request.timeoutInterval == 12)
    }
}
