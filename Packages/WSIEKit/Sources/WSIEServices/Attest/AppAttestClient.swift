import CryptoKit
import DeviceCheck
import Foundation
import Security

/// App Attest for `wsie_nearby`, in grace mode: any failure returns no
/// headers and the search goes out unattested.
///
/// Flow: at launch `prepare` makes a Secure Enclave key, has Apple attest
/// it and registers it with `wsie_nearby` (`op: "attest"`). Each search
/// then signs its body with the registered key. A search never registers
/// and never waits for a registration in flight: it goes without headers.
///
/// After any rejection (Apple refused the key, the server refused the
/// registration or an assertion, or the key can no longer sign) the key is
/// dropped and nothing is tried, and no headers are sent, for
/// `rejectionBackoff`. The back-off is kept in the Keychain with the key, so
/// a relaunch does not reset it.
///
/// The Keychain outlives "Delete everything" and an uninstall, so the state
/// carries a one-way tag of the install that wrote it (`InstallTag`). Under
/// any other install the client treats it as absent: it signs nothing with
/// that key and registers a new one, so the server never sees two install
/// ids on one key (app spec 2.1, "Install-bound state"). Every write goes
/// through `AttestStateSlot`, which writes only while the stored state
/// still carries the install tag the caller read, so a call that resumes
/// after a wipe (an assertion, a
/// registration, a refusal of the old install) cannot replace the new
/// install's state.
///
/// A cancelled `prepare` starts no request: it checks before it begins and
/// again just before the registration goes out, so a cancel that lands
/// while Apple attests the key sends nothing. A request already sent may
/// complete. "Delete everything" relies on this (app-spec 2.1): the app
/// shell cancels the registration of the old install id before the wipe.
///
/// Needs the App Attest entitlement
/// (`com.apple.developer.devicecheck.appattest-environment`) on the app
/// target; without it `isSupported` is false and searches go unattested.
public actor AppAttestClient: AppAttesting {
    /// Apple's servers and then ours. Off the search path, so it may be long.
    static let registrationTimeout: TimeInterval = 20
    /// How long a rejection stops every try.
    ///
    /// Owner: services. Provisional: under grace an unattested search costs
    /// nothing, so a day only stops a refused device from minting a key on
    /// every launch (the server allows five registrations an hour).
    /// Removal condition: in the release before `WSIE_ATTEST_MODE` moves to
    /// `enforce`, set this to one hour (supabase/README.md, setup step 2).
    /// Under enforce a device in back-off gets no Yelp results, so a day is
    /// too long; an hour is one registration try an hour per device, inside
    /// the server's five.
    static let rejectionBackoff: TimeInterval = 24 * 60 * 60

    private let config: EdgeConfig?
    private let transport: any Transport
    private let clock: any ServiceClock
    private let keys: any AttestKeyService
    private let slot: AttestStateSlot
    private var preparing = false

    public init(config: EdgeConfig?, transport: any Transport, clock: any ServiceClock = SystemClock()) {
        self.init(config: config, transport: transport, clock: clock,
                  keys: DeviceCheckKeys(), store: KeychainAttestStateStore())
    }

    init(
        config: EdgeConfig?,
        transport: any Transport,
        clock: any ServiceClock,
        keys: any AttestKeyService,
        store: any AttestStateStoring
    ) {
        self.config = config
        self.transport = transport
        self.clock = clock
        self.keys = keys
        self.slot = AttestStateSlot(store)
    }

    public func prepare(installID: InstallID) async {
        // `isSupported` is false on every simulator.
        guard let config, keys.isSupported, !preparing, !Task.isCancelled else { return }
        let install = InstallTag(installID)
        let found = slot.storedInstall
        var state = storedState(for: install)
        guard !state.isUsable, !isBackingOff(state) else { return }
        preparing = true
        defer { preparing = false }

        let keyID: String
        if let stored = state.keyID {
            // Kept from a registration that did not settle.
            keyID = stored
        } else {
            guard let made = try? await keys.generateKey() else {
                reject(install, over: found)
                return
            }
            keyID = made
            state = AttestState(install: install, keyID: made)
            guard slot.save(state, over: found) else { return }
        }

        // From here the slot holds this install's state, unless a wipe
        // cleared it while the registration was out.
        switch await register(keyID, installID: installID, config: config) {
        case .registered:
            state.registered = true
            slot.save(state, over: install)
        case .rejected:
            reject(install, over: install)
        case .retryLater:
            // Keep the key; the next launch tries again with it.
            break
        }
    }

    public func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] {
        let install = InstallTag(installID)
        let state = storedState(for: install)
        guard config != nil, keys.isSupported, state.isUsable, let keyID = state.keyID else { return [:] }

        // The server hashes the bytes it receives, so these must be the bytes
        // that go out.
        guard let assertion = try? await keys.generateAssertion(keyID, clientDataHash: Data(SHA256.hash(data: body))) else {
            // The key can no longer sign (`DCError.invalidKey` or worse).
            reject(install, over: install)
            return [:]
        }
        return [
            AttestHeaders.keyID: keyID,
            AttestHeaders.assertion: assertion.base64EncodedString(),
        ]
    }

    /// A refusal can only follow headers signed with state of this install,
    /// so it rejects only that state: a late refusal of the old install
    /// leaves the new install's key alone.
    public func invalidate(installID: InstallID) async {
        let install = InstallTag(installID)
        reject(install, over: install)
    }

    public func forget() async {
        slot.clear()
    }

    /// The stored state if `install` wrote it, else a new one: another
    /// install's key must never sign for this one, and state with no tag
    /// comes from an older build (app spec 2.1, "Install-bound state").
    /// Another install's back-off goes with its key.
    private func storedState(for install: InstallTag) -> AttestState {
        guard let stored = slot.load(), stored.install == install else { return AttestState(install: install) }
        return stored
    }

    /// Drops the key and starts the back-off, for `install`, if the slot
    /// still holds the state of `seen`.
    private func reject(_ install: InstallTag, over seen: InstallTag?) {
        slot.save(AttestState(install: install, notBefore: clock.now().addingTimeInterval(Self.rejectionBackoff)), over: seen)
    }

    /// A `notBefore` further off than one back-off means the clock was moved
    /// back since it was set; that ends the back-off rather than stretching it.
    private func isBackingOff(_ state: AttestState) -> Bool {
        guard let notBefore = state.notBefore else { return false }
        let remaining = notBefore.timeIntervalSince(clock.now())
        return remaining > 0 && remaining <= Self.rejectionBackoff
    }

    private enum Registration {
        case registered
        /// The key is no good; drop it and back off.
        case rejected
        /// Nothing settled; keep the key for the next launch.
        case retryLater
    }

    private func register(_ keyID: String, installID: InstallID, config: EdgeConfig) async -> Registration {
        // The server allows 300 s of clock skew, so read the time last.
        let timestamp = Int(clock.now().timeIntervalSince1970)
        let clientDataHash = Data(SHA256.hash(data: Data("\(installID.value)|\(timestamp)".utf8)))

        let attestation: Data
        do {
            attestation = try await keys.attestKey(keyID, clientDataHash: clientDataHash)
        } catch let error as DCError where error.code == .serverUnavailable {
            // Apple's advice for this one error: try again later with the
            // same key.
            return .retryLater
        } catch {
            return .rejected
        }
        let payload = AttestRegistrationBody(
            installId: installID.value,
            keyId: keyID,
            attestation: attestation.base64EncodedString(),
            timestamp: timestamp
        )
        guard let body = try? EdgeJSON.encode(payload) else { return .retryLater }
        // Cancelled while Apple attested the key: keep the key, send nothing.
        guard !Task.isCancelled else { return .retryLater }
        let request = config.request(function: YelpEdgeProvider.functionName, body: body, timeout: Self.registrationTimeout)
        guard let (data, response) = try? await transport.send(request) else { return .retryLater }

        switch response.statusCode {
        case 204:
            return .registered
        case EdgeError.rateLimited.status:
            // Minting another key would spend another registration.
            return .retryLater
        case EdgeError.attestFailed.status where EdgeError.code(in: data) != .attestFailed:
            // The gateway refused the anon key; the attest key was never
            // looked at.
            return .retryLater
        case 400..<500:
            return .rejected
        default:
            return .retryLater
        }
    }
}

/// The registration request `wsie_nearby` takes.
struct AttestRegistrationBody: Encodable {
    let op = "attest"
    let installId: String
    let keyId: String
    let attestation: String
    let timestamp: Int
}

/// What is kept between launches: which install it belongs to, which key is
/// held, whether the server has it, and when trying is allowed again after
/// a rejection.
struct AttestState: Codable, Equatable {
    /// The install that wrote it; nil from builds before the tag. Only
    /// state with the current install's tag is used.
    var install: InstallTag?
    var keyID: String?
    var registered = false
    /// No registration and no headers before this time.
    var notBefore: Date?

    /// A registered key to sign with.
    var isUsable: Bool { registered && keyID != nil }
}

// MARK: - Seams (DeviceCheck and the Keychain, so tests use neither)

/// The `DCAppAttestService` calls, as plain values.
protocol AttestKeyService: Sendable {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

/// The client's only way to the stored `AttestState`. A write lands only
/// if the stored state still carries the tag the caller last saw (nil:
/// none, or a state from before the tag). The client awaits Apple and the
/// server between its read and its write, and a wipe and the next
/// install's `prepare` can run in that gap; this check keeps the late
/// write off the next install's state (app spec 2.1, "Install-bound
/// state"). The actor serializes every call, so nothing runs between the
/// check and the write.
struct AttestStateSlot: Sendable {
    private let store: any AttestStateStoring

    init(_ store: any AttestStateStoring) {
        self.store = store
    }

    func load() -> AttestState? { store.load() }

    /// The tag of the stored state; nil when there is none or it has none.
    var storedInstall: InstallTag? { store.load()?.install }

    /// Writes `state` if the stored state's tag is `seen`; true if it did.
    @discardableResult
    func save(_ state: AttestState, over seen: InstallTag?) -> Bool {
        guard storedInstall == seen else { return false }
        store.save(state)
        return true
    }

    func clear() { store.clear() }
}

/// Where `AttestState` is kept. It outlives "Delete everything" if `clear`
/// fails, and an uninstall, so the state carries its install's tag. Only
/// `AttestStateSlot` calls it.
protocol AttestStateStoring: Sendable {
    func load() -> AttestState?
    func save(_ state: AttestState)
    func clear()
}

/// `DCAppAttestService.shared`. Only strings and bytes come back.
struct DeviceCheckKeys: AttestKeyService {
    var isSupported: Bool { DCAppAttestService.shared.isSupported }

    func generateKey() async throws -> String {
        try await DCAppAttestService.shared.generateKey()
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
    }
}

/// One generic-password item, this device only: an attested key means
/// nothing on other hardware.
struct KeychainAttestStateStore: AttestStateStoring {
    static let service = "com.immform.whatshouldieat.appattest"
    static let account = "wsie_nearby"

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    func load() -> AttestState? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return try? JSONDecoder().decode(AttestState.self, from: data)
    }

    func save(_ state: AttestState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let query = baseQuery
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecSuccess { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(insert as CFDictionary, nil)
    }

    func clear() {
        _ = SecItemDelete(baseQuery as CFDictionary)
    }
}
