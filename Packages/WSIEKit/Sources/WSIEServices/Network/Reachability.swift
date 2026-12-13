import Foundation
import Network
import Synchronization

/// Whether the phone has a usable network path right now.
public protocol ReachabilityProviding: Sendable {
    /// True until the system says otherwise: an unknown path counts as
    /// online, and a request that then fails reports offline on its own.
    func isOnline() async -> Bool
}

/// `NWPathMonitor` behind the protocol. Make one per app and keep it.
public final class NetworkReachability: ReachabilityProviding {
    /// A class so the monitor's handler can hold it without holding `self`.
    private final class State: Sendable {
        let online = Mutex<Bool>(true)
    }

    private let monitor: NWPathMonitor
    private let state = State()

    public init() {
        monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [state] path in
            let satisfied = path.status == .satisfied
            state.online.withLock { $0 = satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "wsie.reachability", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    public func isOnline() async -> Bool {
        state.online.withLock { $0 }
    }
}

/// A fixed answer, for tests and the UI tour.
public final class FixedReachability: ReachabilityProviding {
    private let online: Mutex<Bool>

    public init(online: Bool) {
        self.online = Mutex(online)
    }

    public func isOnline() async -> Bool { online.withLock { $0 } }

    public func set(online value: Bool) {
        online.withLock { $0 = value }
    }
}
