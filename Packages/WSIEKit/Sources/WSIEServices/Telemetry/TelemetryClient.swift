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
    /// No Supabase URL or anon key in this build, or the gateway refused the
    /// key (a 401); the queue is kept.
    case notConfigured
    /// The server or network failed; the batch waits for the next flush.
    case deferred
}

/// Queues events in memory and posts them to `wsie_event` in batches.
///
/// - The off switch (`setEnabled(false)`) drops everything queued and stops
///   recording; nothing is sent while off. Once it returns, no event from
///   before it is sent or queued again, even by a flush already under way
///   and even if the switch goes back on first: a flush notes the
///   `consentEpoch` it took each batch in, and every request checks it as
///   it goes out. A request already sent may still complete. "Delete
///   everything" relies on this (app-spec 2.1).
/// - Offline, events wait. Past `queueCapacity` the oldest go first, and
///   events too old for the server are dropped before sending.
/// - A batch keeps its `batchId` across retries, so a retry after a lost
///   answer is not stored twice. After `maxBatchAttempts` server failures it
///   is dropped; a 429 stops sending for its `Retry-After`; a 401 (the
///   gateway refusing the anon key) keeps it and does not count.
/// - Event times are clamped to the server's clock (its `Date` header) when
///   the phone's clock runs ahead, since one future time gets the whole
///   batch refused.
/// - Every change to the queue is saved to `store`, and a new client starts
///   from what it holds, pending batch and `batchId` included, if the same
///   install stored it: the stored queue carries the install's tag, and a
///   client of another install drops it. The default store is memory only;
///   the app passes `DataTelemetryQueueStore` (WSIEFeatures/Shell).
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
    /// Server failures (5xx and other unexpected answers) a batch may get
    /// before it is dropped, so a batch the server cannot take does not hold
    /// back every later event. Network failures, 401 and 429 do not count:
    /// they say nothing about the batch.
    ///
    /// Owner: services. Provisional: five flushes span more than one launch,
    /// which covers a short outage. Removal condition: when `wsie_event`
    /// answers a batch it can never store with 400, not 5xx, this may drop
    /// to a smaller number; set it from the server's error rates once
    /// telemetry ships.
    static let maxBatchAttempts = 5
    /// How far past the server's clock an event time may be sent. The
    /// server refuses the whole batch for one time more than 5 minutes
    /// (`MAX_FUTURE_MS`) past its own clock; one minute under it covers the
    /// time between the server stamping `Date` and it checking the next
    /// batch. Owner: services. Changes with `MAX_FUTURE_MS`.
    static let futureAllowance: TimeInterval = 4 * 60

    private let config: EdgeConfig?
    private let installID: InstallID
    /// `installID`'s tag, on every queue this client stores.
    private let install: InstallTag
    private let appVersion: String
    private let transport: any Transport
    private let reachability: any ReachabilityProviding
    private let clock: any ServiceClock
    private let store: any TelemetryQueueStoring

    private var enabled: Bool
    /// Goes up on every off. A batch taken in an earlier epoch was dropped
    /// by that off, whatever the switch says now.
    private var consentEpoch = 0
    private var queue: [TelemetryEvent]
    private var pending: TelemetryBatch?
    private var isFlushing = false
    /// Set by a 429: no request in this span of the phone's clock.
    private var rateLimit: Range<Date>?
    /// Device clock minus server clock, from the last `Date` header seen.
    private var serverClockLead: TimeInterval?

    /// - Parameters:
    ///   - appVersion: as `AppVersion.current()` gives it; anything the
    ///     server would refuse is sent as "0".
    ///   - enabled: the person's setting at launch. Off clears `store`.
    ///   - store: where the queue is kept between launches.
    public init(
        config: EdgeConfig?,
        installID: InstallID,
        appVersion: String,
        transport: any Transport,
        reachability: any ReachabilityProviding,
        clock: any ServiceClock = SystemClock(),
        enabled: Bool,
        store: any TelemetryQueueStoring = InMemoryTelemetryQueueStore()
    ) {
        self.config = config
        self.installID = installID
        self.appVersion = AppVersion.sanitized(appVersion)
        self.transport = transport
        self.reachability = reachability
        self.clock = clock
        self.store = store
        self.enabled = enabled
        let install = InstallTag(installID)
        self.install = install

        let stored = enabled ? store.loadTelemetryQueue() : nil
        let restored = TelemetryQueueSnapshot.restore(stored, install: install)
        // Off, or bytes this client cannot use: another install's queue
        // (app spec 2.1, "Install-bound state") or one it cannot read.
        if !enabled || (stored != nil && restored == nil) { store.saveTelemetryQueue(nil) }
        self.pending = restored?.pending
        self.queue = Self.trimmed(restored?.queued ?? [], pending: restored?.pending)
    }

    /// `queue` with its oldest events dropped, so it and `pending` together
    /// hold at most `queueCapacity`.
    private static func trimmed(_ queue: [TelemetryEvent], pending: TelemetryBatch?) -> [TelemetryEvent] {
        Array(queue.suffix(max(0, queueCapacity - (pending?.events.count ?? 0))))
    }

    public var isEnabled: Bool { enabled }

    /// Events waiting, including a batch sent but not yet confirmed.
    public var queuedCount: Int { queue.count + (pending?.events.count ?? 0) }

    /// Turning it off drops every queued event at once, stored ones too.
    public func setEnabled(_ on: Bool) {
        enabled = on
        if !on {
            consentEpoch += 1
            queue.removeAll()
            pending = nil
        }
        save()
    }

    public func record(_ event: TelemetryEvent) {
        guard enabled else { return }
        queue = Self.trimmed(queue + [event], pending: pending)
        save()
    }

    /// Writes the queue and pending batch to `store`; nil when both are
    /// empty or the switch is off.
    private func save() {
        guard enabled, !queue.isEmpty || pending != nil else {
            store.saveTelemetryQueue(nil)
            return
        }
        store.saveTelemetryQueue(TelemetryQueueSnapshot(install: install, queued: queue, pending: pending).encoded())
    }

    /// Sends what is queued, batch by batch, until the queue is empty or a
    /// batch fails. One flush runs at a time; a second call meanwhile
    /// returns `.deferred`.
    @discardableResult
    public func flush() async -> TelemetryFlushOutcome {
        guard enabled else { return .disabled }
        guard let config else { return .notConfigured }
        guard !isFlushing, !isRateLimited else { return .deferred }
        isFlushing = true
        defer { isFlushing = false }

        var accepted = 0
        var sentAny = false
        // Once a batch went up, the flush reports that over why it stopped.
        func finish(_ otherwise: TelemetryFlushOutcome) -> TelemetryFlushOutcome {
            sentAny ? .sent(accepted: accepted) : otherwise
        }
        while let batch = nextBatch() {
            let epoch = consentEpoch
            guard await reachability.isOnline() else { return finish(.offline) }
            let outcome = await send(batch, takenIn: epoch, config: config)
            // The switch may have been turned off while the request was out.
            guard enabled else { return .disabled }
            switch outcome {
            case .stored(let count):
                accepted += count
                sentAny = true
                pending = nil
                save()
            case .refused:
                // A batch the server refuses will be refused on every retry.
                pending = nil
                save()
            case .withdrawn:
                // Off and on again meanwhile: go on with what came after.
                continue
            case .retryLater:
                return finish(.deferred)
            case .serverFailed:
                if epoch == consentEpoch {
                    var next = batch
                    next.attempts += 1
                    pending = next.attempts < Self.maxBatchAttempts ? next : nil
                    save()
                }
                return finish(.deferred)
            case .rateLimited(let wait):
                let now = clock.now()
                // Clamped here so no `Retry-After` can make the range trap.
                let serverNow = now.addingTimeInterval(-(serverClockLead ?? 0))
                rateLimit = now..<now.addingTimeInterval(RateLimitWait.clamped(wait, serverNow: serverNow))
                return finish(.deferred)
            case .keyRefused:
                // About the build's key, not this batch: keep it, uncounted.
                return finish(.notConfigured)
            case .offline:
                return finish(.offline)
            }
        }
        return finish(.nothingToSend)
    }

    /// A 429's wait still holds. A wait is a span from the 429, not a time
    /// of day: a clock moved back before the 429 ends it. A smaller step
    /// back adds no more than the time already waited.
    private var isRateLimited: Bool {
        rateLimit?.contains(clock.now()) == true
    }

    // MARK: - Batching

    private func nextBatch() -> TelemetryBatch? {
        let oldest = clock.now().addingTimeInterval(-Self.maxEventAge)
        if let current = pending {
            // Resent as it was, under the same batchId. If any event aged out
            // the server would refuse the batch, and it may already be
            // stored, so it goes.
            if current.events.allSatisfy({ $0.timestamp >= oldest }) { return current }
            pending = nil
        }
        queue.removeAll { $0.timestamp < oldest }
        guard !queue.isEmpty else {
            save()
            return nil
        }
        let events = Array(queue.prefix(Self.batchSize))
        queue.removeFirst(events.count)
        let batch = TelemetryBatch(batchID: UUID().uuidString.lowercased(), events: events)
        pending = batch
        // Saved before it goes out, so a relaunch resends it under this ID.
        save()
        return batch
    }

    private enum SendOutcome {
        case stored(Int)
        case refused
        /// The switch went off after the batch was taken; nothing was sent
        /// this time.
        case withdrawn
        /// An answer other than 200, 400, 401 or 429; counts against the
        /// batch.
        case serverFailed
        /// No answer (a network failure other than offline); does not count.
        case retryLater
        /// A 429, with the seconds to wait.
        case rateLimited(TimeInterval)
        /// A 401. `wsie_event` has no App Attest, so only the gateway sends
        /// one: it refused the anon key. Says nothing about the batch.
        case keyRefused
        case offline
    }

    private func send(_ batch: TelemetryBatch, takenIn epoch: Int, config: EdgeConfig) async -> SendOutcome {
        guard let body = encoded(batch) else { return .refused }
        let outcome = await post(body, takenIn: epoch, config: config)
        // A phone clock running fast gets the batch refused for a future
        // time, and the first answer is where the client learns it. If that
        // answer changes the times sent, try once more with them. This also
        // covers a clock moved forward after the lead was learned; the cost
        // is one extra request on a 400 from a fast phone.
        if case .refused = outcome, let clamped = encoded(batch), clamped != body {
            return await post(clamped, takenIn: epoch, config: config)
        }
        return outcome
    }

    /// The request body, each event time clamped to what the server's clock
    /// allows.
    private func encoded(_ batch: TelemetryBatch) -> Data? {
        let limit = latestAllowedTimestamp
        let events = limit.map { limit in batch.events.map { $0.clamped(notAfter: limit) } } ?? batch.events
        let body = EventBatchBody(installId: installID.value, appVersion: appVersion, batchId: batch.batchID, events: events)
        return try? EdgeJSON.encode(body)
    }

    /// The latest event time the server takes, or nil when the phone's clock
    /// is not known to run ahead of the server's.
    private var latestAllowedTimestamp: Date? {
        guard let serverClockLead, serverClockLead > 0 else { return nil }
        return clock.now().addingTimeInterval(Self.futureAllowance - serverClockLead)
    }

    private func post(_ body: Data, takenIn epoch: Int, config: EdgeConfig) async -> SendOutcome {
        // The switch may have gone off, and on again, while the flush
        // waited (on reachability, or on the answer before a resend).
        guard epoch == consentEpoch else { return .withdrawn }
        let request = config.request(function: Self.functionName, body: body, timeout: Self.timeout)
        do {
            let (responseData, response) = try await transport.send(request)
            if let serverNow = HTTPTiming.serverDate(response) {
                serverClockLead = clock.now().timeIntervalSince(serverNow)
            }
            switch response.statusCode {
            case 200:
                let answer = try? JSONDecoder().decode(EventBatchAnswer.self, from: responseData)
                return .stored(answer?.accepted ?? 0)
            case EdgeError.badRequest.status:
                return .refused
            case EdgeError.attestFailed.status:
                // Whatever the body: `wsie_event` has no App Attest.
                return .keyRefused
            case EdgeError.rateLimited.status:
                return .rateLimited(RateLimitWait.asked(by: response, now: clock.now()))
            default:
                return .serverFailed
            }
        } catch {
            return NetworkFailureKind(error) == .offline ? .offline : .retryLater
        }
    }

}

/// One batch for `wsie_event`. `batchID` stays with it across retries and
/// relaunches, so the server stores it once.
struct TelemetryBatch: Sendable, Equatable {
    let batchID: String
    let events: [TelemetryEvent]
    /// Server failures so far; at `TelemetryClient.maxBatchAttempts` the
    /// batch is dropped.
    var attempts = 0
}

/// The `wsie_event` request: these four fields and nothing else.
struct EventBatchBody: Encodable {
    let installId: String
    let appVersion: String
    let batchId: String
    let events: [TelemetryEvent]
}

/// The one field read from a 200 answer.
struct EventBatchAnswer: Decodable {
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
