import SwiftUI

// The haptics player (DesignDoc.md, section 5). Features name an event:
// `haptics.play(.answerPicked)`. The player plays it through SwiftUI's
// `sensoryFeedback`, not UIKit generators: UIImpactFeedbackGenerator(style:)
// is deprecated from iOS 17.5 in favour of a view-bound initializer, and
// SwiftUI owns the view. The system Haptics setting turns them all off.

/// What the phone plays, as plain data, so tests can check the mapping
/// without comparing `SensoryFeedback` values.
public nonisolated enum WSIEHapticRecipe: Sendable, Hashable {
    public nonisolated enum Weight: Sendable, Hashable { case light, medium, heavy }
    public nonisolated enum Flexibility: Sendable, Hashable { case soft, rigid }

    case selection
    case weight(Weight, intensity: Double)
    case flexibility(Flexibility, intensity: Double)
    case success, warning, error

    var sensoryFeedback: SensoryFeedback {
        switch self {
        case .selection: return .selection
        case .weight(.light, let intensity): return .impact(weight: .light, intensity: intensity)
        case .weight(.medium, let intensity): return .impact(weight: .medium, intensity: intensity)
        case .weight(.heavy, let intensity): return .impact(weight: .heavy, intensity: intensity)
        case .flexibility(.soft, let intensity): return .impact(flexibility: .soft, intensity: intensity)
        case .flexibility(.rigid, let intensity): return .impact(flexibility: .rigid, intensity: intensity)
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}

public nonisolated extension WSIEHapticFeedback {
    /// The token's feedback as a recipe.
    var recipe: WSIEHapticRecipe {
        switch self {
        case .selection: return .selection
        case .impact(.light, let intensity): return .weight(.light, intensity: intensity)
        case .impact(.medium, let intensity): return .weight(.medium, intensity: intensity)
        case .impact(.heavy, let intensity): return .weight(.heavy, intensity: intensity)
        case .impact(.soft, let intensity): return .flexibility(.soft, intensity: intensity)
        case .impact(.rigid, let intensity): return .flexibility(.rigid, intensity: intensity)
        case .notification(.success): return .success
        case .notification(.warning): return .warning
        case .notification(.error): return .error
        }
    }
}

/// Plays haptic events. Make one in the app, attach it with
/// `.wsieHaptics(_:)` at the root, and read it in features with
/// `@Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?`.
@Observable
public final class WSIEHaptics {
    /// Bumps on every play; the host plays `feedback` when it changes.
    public private(set) var tick = 0
    /// The last event asked for, played or not. For tests.
    public private(set) var lastEvent: WSIEHapticEvent?
    private(set) var feedback: SensoryFeedback = .selection
    private let isEnabled: Bool

    /// - Parameter isEnabled: false for previews, tests and the gallery.
    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    public func play(_ event: WSIEHapticEvent) {
        lastEvent = event
        guard isEnabled else { return }
        feedback = event.feedback.recipe.sensoryFeedback
        tick &+= 1
    }
}

public extension View {
    /// Puts the player in the environment and plays what it is asked to.
    func wsieHaptics(_ haptics: WSIEHaptics) -> some View {
        modifier(WSIEHapticsHost(haptics: haptics))
    }
}

struct WSIEHapticsHost: ViewModifier {
    let haptics: WSIEHaptics

    func body(content: Content) -> some View {
        content
            .environment(haptics)
            .sensoryFeedback(haptics.feedback, trigger: haptics.tick)
    }
}
