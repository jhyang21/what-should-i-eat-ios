import SwiftUI
import UIKit

// All motion goes through this file. It is the only code in the app that
// reads Reduce Motion (DesignDoc.md, section 4); other WSIEDesign views read
// it through `@WSIEReduceMotion`, and scripts/lint_design.py fails on any
// other reader. Features name a motion or a transition; under Reduce Motion
// every one of them becomes a crossfade of `WSIEDuration.reducedFade`, and
// the press sink becomes a `tap`-length change of fill.

/// The Reduce Motion setting, for WSIEDesign views that resolve a motion.
@propertyWrapper
struct WSIEReduceMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var value

    init() {}

    var wrappedValue: Bool { value }
}

/// A named motion. Features ask for one of these, never for a curve.
public nonisolated enum WSIEMotion: Sendable, Hashable, CaseIterable {
    /// Press sink and release.
    case press
    /// Picked answer leaves; the next pair arrives.
    case choice
    /// The placemat grows in.
    case plate
    /// Food layers and So far stickers.
    case drop
    /// Sheets.
    case sheet
    /// A color change on touch.
    case tap
    /// Text and secondary content.
    case fade

    /// The curve this motion uses, with or without Reduce Motion.
    public func curve(reduceMotion: Bool) -> WSIEMotionCurve {
        if reduceMotion {
            switch self {
            case .press, .tap: return .easeInOut(WSIEDuration.tap)
            default: return .easeInOut(WSIEDuration.reducedFade)
            }
        }
        switch self {
        case .press: return .spring(WSIESpring.press)
        case .choice: return .spring(WSIESpring.choice)
        case .plate: return .spring(WSIESpring.plate)
        case .drop: return .spring(WSIESpring.drop)
        case .sheet: return .spring(WSIESpring.sheet)
        case .tap: return .easeOut(WSIEDuration.tap)
        case .fade: return .easeOut(WSIEDuration.fade)
        }
    }
}

/// A resolved curve. Plain data so tests can check the Reduce Motion mapping.
public nonisolated enum WSIEMotionCurve: Sendable, Hashable {
    case spring(WSIESpringSpec)
    case easeOut(TimeInterval)
    case easeInOut(TimeInterval)

    public var animation: Animation {
        switch self {
        case .spring(let spec): return spec.animation
        case .easeOut(let duration): return .easeOut(duration: duration)
        case .easeInOut(let duration): return .easeInOut(duration: duration)
        }
    }

    /// Settling time in seconds, for sequencing work after the motion.
    public var duration: TimeInterval {
        switch self {
        case .spring(let spec): return spec.duration
        case .easeOut(let duration), .easeInOut(let duration): return duration
        }
    }
}

public extension View {
    /// Animates changes to `value` with a named motion.
    func wsieAnimation<V: Equatable>(_ motion: WSIEMotion, value: V) -> some View {
        modifier(WSIEAnimationModifier(motion: motion, value: value))
    }
}

struct WSIEAnimationModifier<V: Equatable>: ViewModifier {
    let motion: WSIEMotion
    let value: V
    @WSIEReduceMotion private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(motion.curve(reduceMotion: reduceMotion).animation, value: value)
    }
}

/// Runs a state change inside a named motion, like `withAnimation`.
@discardableResult
public func withWSIEAnimation<Result>(_ motion: WSIEMotion, _ body: () throws -> Result) rethrows -> Result {
    let curve = motion.curve(reduceMotion: UIAccessibility.isReduceMotionEnabled)
    return try withAnimation(curve.animation, body)
}

// MARK: - Transitions

/// How a view looks at one end of a named transition. Pure, for tests.
public nonisolated struct WSIETransitionShape: Sendable, Hashable {
    public nonisolated enum Kind: Sendable, Hashable {
        /// A dish replaces another: grows from `WSIEMove.dishFrom` and fades.
        case dishReveal
        /// A chip or sticker comes or goes: scales from `WSIEMove.chipFrom` and fades.
        case chipChange
        /// The next question rises from below; the old one leaves upward.
        case questionAdvance
    }

    public nonisolated enum Phase: Sendable, Hashable {
        case appearing, shown, disappearing
    }

    public let opacity: Double
    public let scale: CGFloat
    public let offsetY: CGFloat

    public init(kind: Kind, phase: Phase, reduceMotion: Bool) {
        guard phase != .shown else {
            self.init(opacity: 1, scale: 1, offsetY: 0)
            return
        }
        guard !reduceMotion else {
            self.init(opacity: 0, scale: 1, offsetY: 0)
            return
        }
        switch kind {
        case .dishReveal:
            self.init(opacity: 0, scale: WSIEMove.dishFrom, offsetY: 0)
        case .chipChange:
            self.init(opacity: 0, scale: WSIEMove.chipFrom, offsetY: 0)
        case .questionAdvance:
            let shift = WSIEMove.questionShift
            self.init(opacity: 0, scale: 1, offsetY: phase == .appearing ? shift : -shift)
        }
    }

    init(opacity: Double, scale: CGFloat, offsetY: CGFloat) {
        self.opacity = opacity
        self.scale = scale
        self.offsetY = offsetY
    }
}

struct WSIETransitionEffect: ViewModifier {
    let kind: WSIETransitionShape.Kind
    let phase: WSIETransitionShape.Phase
    @WSIEReduceMotion private var reduceMotion

    func body(content: Content) -> some View {
        let shape = WSIETransitionShape(kind: kind, phase: phase, reduceMotion: reduceMotion)
        content
            .opacity(shape.opacity)
            .scaleEffect(shape.scale)
            .offset(y: shape.offsetY)
    }
}

extension TransitionPhase {
    var wsiePhase: WSIETransitionShape.Phase {
        switch self {
        case .willAppear: return .appearing
        case .identity: return .shown
        case .didDisappear: return .disappearing
        }
    }
}

/// `.transition(.wsieDishReveal)`. Pair with `withWSIEAnimation(.plate)`.
public struct WSIEDishRevealTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(WSIETransitionEffect(kind: .dishReveal, phase: phase.wsiePhase))
    }
}

/// `.transition(.wsieChipChange)`. Pair with `withWSIEAnimation(.drop)`.
public struct WSIEChipChangeTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(WSIETransitionEffect(kind: .chipChange, phase: phase.wsiePhase))
    }
}

/// `.transition(.wsieQuestionAdvance)`. Pair with `withWSIEAnimation(.choice)`.
public struct WSIEQuestionAdvanceTransition: Transition {
    public init() {}
    public func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(WSIETransitionEffect(kind: .questionAdvance, phase: phase.wsiePhase))
    }
}

public extension Transition where Self == WSIEDishRevealTransition {
    static var wsieDishReveal: WSIEDishRevealTransition { WSIEDishRevealTransition() }
}

public extension Transition where Self == WSIEChipChangeTransition {
    static var wsieChipChange: WSIEChipChangeTransition { WSIEChipChangeTransition() }
}

public extension Transition where Self == WSIEQuestionAdvanceTransition {
    static var wsieQuestionAdvance: WSIEQuestionAdvanceTransition { WSIEQuestionAdvanceTransition() }
}
