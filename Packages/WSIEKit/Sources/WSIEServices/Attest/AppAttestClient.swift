import CryptoKit
import DeviceCheck
import Foundation
import Security

/// App Attest for `wsie_nearby`, in grace mode: any failure returns no
/// headers and the search goes out unattested.
///
/// Flow: generate a Secure Enclave key once, have Apple attest it, register
/// it with `wsie_nearby` (`op: "attest"`), then sign each search body with
/// it. Being an actor does not stop two first searches from each minting a
/// key: an actor lets a second call in while the first waits on Apple. The
/// caller serializes instead (`YelpEdgeProvider` runs every search through
/// one process-wide gate), so the server's five registrations an hour are
/// not spent on keys thrown away.
///
/// Needs the App Attest entitlement
/// (`com.apple.developer.devicecheck.appattest-environment`) on the app
/// target; without it `isSupported` is false and searches go unattested.
public actor AppAttestClient: AppAttesting {
    /// Apple's servers and then ours, without holding a search for long.
    static let registrationTimeout: TimeInterval = 20
    static let keychainService = "com.immform.whatshouldieat.appattest"
    static let keychainAccount = "wsie_nearby"

    private let config: EdgeConfig?
    private let transport: any Transport
    private let clock: any ServiceClock

    public init(config: EdgeConfig?, transport: any Transport, clock: any ServiceClock = SystemClock()) {
        self.config = config
        self.transport = transport
        self.clock = clock
    }

    public func invalidate() async {
        deleteState()
    }

    public func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] {
        // False on every simulator.
        guard let config, Self.isSupported else { return [:] }

        var state: AttestState
        if let stored = loadState() {
            state = stored
        } else {
            guard let keyID = try? await Self.generateKey() else { return [:] }
            state = AttestState(keyID: keyID, registered: false)
            save(state)
        }

        if !state.registered {
            switch await register(state, installID: installID, config: config) {
            case .registered:
                state.registered = true
                save(state)
            case .rejected:
                deleteState()
                return [:]
            case .retryLater:
                return [:]
            }
        }

        // The server hashes the bytes it receives, so these must be the bytes
        // that go out.
        guard let assertion = try? await Self.generateAssertion(
            state.keyID, clientDataHash: Data(SHA256.hash(data: body))
        ) else {
            // The key can no longer sign (`DCError.invalidKey` or worse).
            deleteState()
            return [:]
        }
        return [
            AttestHeaders.keyID: state.keyID,
            AttestHeaders.assertion: assertion.base64EncodedString(),
        ]
    }

    private enum Registration {
        case registered
        /// The key is no good; drop it.
        case rejected
        /// Nothing settled; keep the key and try on the next search.
        case retryLater
    }

    private func register(_ state: AttestState, installID: InstallID, config: EdgeConfig) async -> Registration {
        // The server allows 300 s of clock skew, so read the time last.
        let timestamp = Int(clock.now().timeIntervalSince1970)
        let clientDataHash = Data(SHA256.hash(data: Data("\(installID.value)|\(timestamp)".utf8)))

        let attestation: Data
        do {
            attestation = try await Self.attestKey(state.keyID, clientDataHash: clientDataHash)
        } catch let error as DCError where error.code == .serverUnavailable {
            // Apple's advice for this one error: try again later with the
            // same key.
            return .retryLater
        } catch {
            return .rejected
        }
        let payload = AttestRegistrationBody(
            installId: installID.value,
            keyId: state.keyID,
            attestation: attestation.base64EncodedString(),
            timestamp: timestamp
        )
        guard let body = try? EdgeJSON.encode(payload) else { return .retryLater }
        let request = config.request(function: YelpEdgeProvider.functionName, body: body, timeout: Self.registrationTimeout)
        // A 204 with no body: only the status matters.
        guard let response = try? await transport.send(request).1 else { return .retryLater }

        switch response.statusCode {
        case 204:
            return .registered
        case 429:
            // Minting another key would spend another registration.
            return .retryLater
        case 400..<500:
            return .rejected
        default:
            return .retryLater
        }
    }

    // `DCAppAttestService` never touches the actor: only strings and bytes
    // come back.

    private static var isSupported: Bool {
        DCAppAttestService.shared.isSupported
    }

    private static func generateKey() async throws -> String {
        try await DCAppAttestService.shared.generateKey()
    }

    private static func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
    }

    private static func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
    }

    // MARK: - Keychain

    /// Which key is held and whether the server has it.
    private struct AttestState: Codable {
        var keyID: String
        var registered: Bool
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
    }

    private func loadState() -> AttestState? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return try? JSONDecoder().decode(AttestState.self, from: data)
    }

    /// This device only: an attested key means nothing on other hardware.
    private func save(_ state: AttestState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let query = baseQuery()
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecSuccess { return }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(insert as CFDictionary, nil)
    }

    private func deleteState() {
        _ = SecItemDelete(baseQuery() as CFDictionary)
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
