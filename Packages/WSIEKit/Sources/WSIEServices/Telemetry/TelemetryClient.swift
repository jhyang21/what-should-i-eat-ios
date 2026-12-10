import Foundation

/// Where features send product metrics. Fakes record; the app uses
/// `TelemetryClient`.
public protocol TelemetryRecording: Sendable {
    func record(_ event: TelemetryEvent) async
}

/// What one `flush()` did.
public enum TelemetryFlushOutcome: Sendable, Hashable {
    /// Batches went up; `accepted` counts new rows the server stored.
    case sent(accepted: Int)
    case nothingToSend
    case disabled
    case offline
    case notConfigured
    /// The server or network failed; the batch waits for the next flush.
    case deferred
}

/// Queues events in memory and posts them to `wsie_event` in batches.
///
/// - The off switch (`setEnabled(false)`) drops everything queued and stops
///   recording; nothing is sent while off.
/// - Offline, events wait. Past `queueCapacity` the oldest go first, and
///   events too old for the server are dropped before sending.
/// - A batch keeps its `batchId` across retries, so a retry after a lost
///   answer is not stored twice.
/// - The queue lives in memory only: a relaunch starts empty.
public actor TelemetryClient: TelemetryRecording {
    static let functionName = "wsie_event"
    /// The server's `MAX_EVENTS` per request.
    public static let batchSize = 50
    /// Events kept while offline. Ten full batches.
    public static let queueCapacity = 500
    /// The server refuses events over 30 days old; a day's margin covers
    /// clock drift.
    static let maxEventAge: TimeInterval = 29 * 24 * 60 * 60
    static let timeout: TimeInterval = 15

    private let config: EdgeConfig?
    private let installID: InstallID
    private let appVersion: String
    private let transport: any Transport
    private let reachability: any ReachabilityProviding
    private let clock: any ServiceClock

    private var enabled: Bool
    private var queue: [TelemetryEvent] = []
    private var pending: (batchID: String, events: [TelemetryEvent])?
    private var isFlushing = false

    /// - Parameters:
    ///   - appVersion: as `AppVersion.current()` gives it; anything the
    ///     server would refuse is sent as "0".
    ///   - enabled: the person's setting at launch.
    public init(
        config: EdgeConfig?,
        installID: InstallID,
        appVersion: String,
        transport: any Transport,
        reachability: any ReachabilityProviding,
        clock: any ServiceClock = SystemClock(),
        enabled: Bool
    ) {
        self.config = config
        self.installID = installID
        self.appVersion = AppVersion.sanitized(appVersion)
        self.transport = transport
        self.reachability = reachability
        self.clock = clock
        self.enabled = enabled
    }

    public var isEnabled: Bool { enabled }

    /// Events waiting, including a batch sent but not yet confirmed.
    public var queuedCount: Int { queue.count + (pending?.events.count ?? 0) }

    /// Turning it off drops every queued event at once.
    public func setEnabled(_ on: Bool) {
        enabled = on
        if !on {
            queue.removeAll()
            pending = nil
        }
    }

    public func record(_ event: TelemetryEvent) {
        guard enabled else { return }
        queue.append(event)
        let overflow = queuedCount - Self.queueCapacity
        if overflow > 0 { queue.removeFirst(min(overflow, queue.count)) }
    }

    /// Sends what is queued, batch by batch, until the queue is empty or a
    /// batch fails. One flush runs at a time; a second call meanwhile
    /// returns `.deferred`.
    @discardableResult
    public func flush() async -> TelemetryFlushOutcome {
        guard enabled else { return .disabled }
        guard let config else { return .notConfigured }
        guard !isFlushing else { return .deferred }
        isFlushing = true
        defer { isFlushing = false }

        var accepted = 0
        var sentAny = false
        while let batch = nextBatch() {
            guard await reachability.isOnline() else { return sentAny ? .sent(accepted: accepted) : .offline }
            let outcome = await send(batch, config: config)
            // The switch may have been turned off while the request was out.
            guard enabled else { return .disabled }
            switch outcome {
            case .stored(let count):
                accepted += count
                sentAny = true
                pending = nil
            case .refused:
                // A batch the server refuses will be refused on every retry.
                pending = nil
            case .retryLater:
                return sentAny ? .sent(accepted: accepted) : .deferred
            case .offline:
                return sentAny ? .sent(accepted: accepted) : .offline
            }
        }
        return sentAny ? .sent(accepted: accepted) : .nothingToSend
    }

    // MARK: - Batching

    private func nextBatch() -> (batchID: String, events: [TelemetryEvent])? {
        let oldest = clock.now().addingTimeInterval(-Self.maxEventAge)
        if let current = pending {
            // Resent as it was, under the same batchId. If any event aged out
            // the server would refuse the batch, and it may already be
            // stored, so it goes.
            if current.events.allSatisfy({ $0.timestamp >= oldest }) { return current }
            pending = nil
        }
        queue.removeAll { $0.timestamp < oldest }
        guard !queue.isEmpty else { return nil }
        let events = Array(queue.prefix(Self.batchSize))
        queue.removeFirst(events.count)
        let batch = (batchID: UUID().uuidString.lowercased(), events: events)
        pending = batch
        return batch
    }

    private enum SendOutcome {
        case stored(Int)
        case refused
        case retryLater
        case offline
    }

    private func send(_ batch: (batchID: String, events: [TelemetryEvent]), config: EdgeConfig) async -> SendOutcome {
        let body = EventBatchBody(installId: installID.value, appVersion: appVersion, batchId: batch.batchID, events: batch.events)
        guard let data = try? Self.encode(body) else { return .refused }
        let request = config.request(function: Self.functionName, body: data, timeout: Self.timeout)
        do {
            let (responseData, response) = try await transport.send(request)
            switch response.statusCode {
            case 200:
                let answer = try? JSONDecoder().decode(EventBatchAnswer.self, from: responseData)
                return .stored(answer?.accepted ?? 0)
            case 400:
                return .refused
            default:
                return .retryLater
            }
        } catch {
            return NetworkFailureKind(error) == .offline ? .offline : .retryLater
        }
    }

    static func encode(_ body: EventBatchBody) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }
}

/// The `wsie_event` request: these four fields and nothing else.
struct EventBatchBody: Encodable {
    let installId: String
    let appVersion: String
    let batchId: String
    let events: [TelemetryEvent]
}

struct EventBatchAnswer: Decodable {
    let ok: Bool
    let accepted: Int
}

/// Keeps events in memory, for tests, previews and the UI tour.
public actor RecordingTelemetry: TelemetryRecording {
    public private(set) var events: [TelemetryEvent] = []

    public init() {}

    public func record(_ event: TelemetryEvent) {
        events.append(event)
    }
}
