import SwiftUI

/// When each part of the dish reveal moves, and which haptics play
/// (DesignDoc.md, The reveal). Times count from the tap that chose the dish.
///
/// Features build one per reveal and hand it to `.wsieRevealStep` and
/// `.wsieRevealHaptics`. Those modifiers apply Reduce Motion; a feature never
/// passes it in.
public nonisolated struct WSIERevealTimeline: Sendable, Hashable {
    /// The parts of the answer card, in the order they arrive.
    public nonisolated enum Element: Sendable, Hashable {
        /// The placemat and vessel back.
        case placemat
        /// Topping in slot `n`.
        case topping(Int)
        /// The vessel front (bowl lip, bun top).
        case vesselFront
        /// One line of text.
        case text(TextLine)
        /// Chips, alternatives and the primary button.
        case controls
    }

    /// The answer card's text, in the order it lands. `WSIEReveal.textSteps`
    /// must equal the case count (a test checks).
    public nonisolated enum TextLine: Int, Sendable, Hashable, CaseIterable {
        case eyebrow
        /// The dish name with its native name. `dishRevealed` plays when it lands.
        case name
        case reason
        case diet
    }

    /// One haptic at one time.
    public nonisolated struct Beat: Sendable, Hashable {
        public let time: TimeInterval
        public let event: WSIEHapticEvent
    }

    public let toppingCount: Int
    public let growsPlacemat: Bool
    public let reduceMotion: Bool

    /// - Parameters:
    ///   - toppingCount: toppings on the dish; clamped to the vessel's slots.
    ///   - growsPlacemat: false when a refine replaces the dish on a placemat
    ///     already on screen ("layers only, no placemat grow").
    ///   - reduceMotion: leave false; the modifiers set it from the environment.
    public init(toppingCount: Int, growsPlacemat: Bool = true, reduceMotion: Bool = false) {
        self.toppingCount = min(max(toppingCount, 0), WSIEReveal.toppingSlots)
        self.growsPlacemat = growsPlacemat
        self.reduceMotion = reduceMotion
    }

    /// The same timeline with Reduce Motion applied or not.
    public func resolved(reduceMotion: Bool) -> WSIERevealTimeline {
        WSIERevealTimeline(toppingCount: toppingCount, growsPlacemat: growsPlacemat, reduceMotion: reduceMotion)
    }

    /// Seconds from the tap until this element starts to move.
    public func delay(for element: Element) -> TimeInterval {
        guard !reduceMotion else { return 0 }
        let lead = growsPlacemat ? 0 : WSIEReveal.toppingStart
        let early = TimeInterval(WSIEReveal.toppingSlots - toppingCount) * WSIEDuration.stagger
        let time: TimeInterval
        switch element {
        case .placemat:
            time = WSIEReveal.placematStart
        case .topping(let slot):
            time = WSIEReveal.toppingStart + TimeInterval(min(max(slot, 0), WSIEReveal.toppingSlots - 1)) * WSIEDuration.stagger
        case .vesselFront:
            time = WSIEReveal.toppingStart + TimeInterval(toppingCount) * WSIEDuration.stagger
        case .text(let line):
            time = WSIEReveal.textStart - early + TimeInterval(line.rawValue) * WSIEReveal.textGap
        case .controls:
            time = WSIEReveal.controlsStart - early
        }
        return max(0, time - lead)
    }

    /// The motion an element moves on.
    public func motion(for element: Element) -> WSIEMotion {
        switch element {
        case .placemat: return .plate
        case .topping: return .drop
        case .vesselFront, .text, .controls: return .fade
        }
    }

    /// How an element looks before it arrives.
    func hiddenShape(for element: Element) -> WSIETransitionShape {
        guard !reduceMotion else { return WSIETransitionShape(opacity: 0, scale: 1, offsetY: 0) }
        switch element {
        case .placemat:
            return growsPlacemat
                ? WSIETransitionShape(opacity: 0, scale: WSIEReveal.placematFrom, offsetY: 0)
                : WSIETransitionShape(opacity: 1, scale: 1, offsetY: 0)
        case .topping:
            return WSIETransitionShape(opacity: 0, scale: WSIEReveal.toppingFrom, offsetY: -WSIEReveal.toppingDrop)
        case .vesselFront, .controls:
            return WSIETransitionShape(opacity: 0, scale: 1, offsetY: 0)
        case .text:
            return WSIETransitionShape(opacity: 0, scale: 1, offsetY: WSIEReveal.textRise)
        }
    }

    /// Haptics in time order. Under Reduce Motion only `dishRevealed` plays.
    public var beats: [Beat] {
        let nameLands = delay(for: .text(.name)) + WSIEMotion.fade.curve(reduceMotion: reduceMotion).duration
        guard !reduceMotion else {
            return [Beat(time: nameLands, event: .dishRevealed)]
        }
        var beats: [Beat] = []
        if growsPlacemat {
            beats.append(Beat(time: delay(for: .placemat), event: .plateLanded))
        }
        for slot in 0..<toppingCount {
            beats.append(Beat(time: delay(for: .topping(slot)), event: .foodLayer))
        }
        beats.append(Beat(time: nameLands, event: .dishRevealed))
        return beats.sorted { $0.time < $1.time }
    }

    /// Seconds from the tap until nothing moves.
    public var totalDuration: TimeInterval {
        var elements: [Element] = [.placemat, .vesselFront, .controls]
        elements += TextLine.allCases.map { Element.text($0) }
        elements += (0..<toppingCount).map { Element.topping($0) }
        return elements.map { element in
            delay(for: element) + motion(for: element).curve(reduceMotion: reduceMotion).duration
        }.max() ?? 0
    }
}

public extension View {
    /// Hides this part of the answer card until `isRevealed`, then brings it
    /// in at its time on the timeline. Under Reduce Motion every part
    /// crossfades in together.
    func wsieRevealStep(_ element: WSIERevealTimeline.Element, of timeline: WSIERevealTimeline, isRevealed: Bool) -> some View {
        modifier(WSIERevealStepModifier(element: element, timeline: timeline, isRevealed: isRevealed))
    }

    /// Plays the reveal's haptics on the timeline once `isRevealed` turns true,
    /// once per reveal: a view that comes back on screen still revealed (a
    /// pushed screen popped) plays nothing. Needs a `WSIEHaptics` host above
    /// (`.wsieHaptics(_:)`); silent without one.
    func wsieRevealHaptics(_ timeline: WSIERevealTimeline, isRevealed: Bool) -> some View {
        modifier(WSIERevealHapticsModifier(timeline: timeline, isRevealed: isRevealed))
    }

    /// Calls `action` once the reveal has finished on screen: the timeline's
    /// length after `isRevealed` turns true, or the short crossfade under
    /// Reduce Motion. A feature moves on (announces, shows the next step)
    /// here, so it never holds a timer or reads the setting itself. Called
    /// once per reveal: not again when the view comes back on screen still
    /// revealed, and not if `isRevealed` turns false first or the view
    /// leaves before the end (it then waits again when the view returns).
    func wsieRevealSettled(
        _ timeline: WSIERevealTimeline,
        isRevealed: Bool,
        perform action: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(WSIERevealSettledModifier(timeline: timeline, isRevealed: isRevealed, action: action))
    }
}

struct WSIERevealStepModifier: ViewModifier {
    let element: WSIERevealTimeline.Element
    let timeline: WSIERevealTimeline
    let isRevealed: Bool
    @WSIEReduceMotion private var reduceMotion

    func body(content: Content) -> some View {
        let plan = timeline.resolved(reduceMotion: reduceMotion)
        let hidden = plan.hiddenShape(for: element)
        let animation = plan.motion(for: element).curve(reduceMotion: reduceMotion).animation
            .delay(plan.delay(for: element))
        content
            .opacity(isRevealed ? 1 : hidden.opacity)
            .scaleEffect(isRevealed ? 1 : hidden.scale)
            .offset(y: isRevealed ? 0 : hidden.offsetY)
            // Going back to hidden is instant, so a replay starts clean.
            .animation(isRevealed ? animation : nil, value: isRevealed)
    }
}

/// Work a reveal owes once: the haptics, the settled action. `.task` runs
/// again each time the view appears, so a view that comes back still
/// revealed (a pop back, a closed sheet) must not redo it.
struct WSIERevealOnce: Equatable {
    private(set) var done = false

    /// Called as the view's task starts. Whether the work is still owed:
    /// only while revealed and not yet done. Hiding clears it, so the
    /// next reveal does it again.
    mutating func owed(isRevealed: Bool) -> Bool {
        guard isRevealed else {
            done = false
            return false
        }
        return !done
    }

    /// The work ran to its end. Work cut short (the view left, the reveal
    /// was hidden) stays owed.
    mutating func finish() {
        done = true
    }
}

struct WSIERevealHapticsModifier: ViewModifier {
    let timeline: WSIERevealTimeline
    let isRevealed: Bool
    @WSIEReduceMotion private var reduceMotion
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?
    @State private var once = WSIERevealOnce()

    func body(content: Content) -> some View {
        content.task(id: isRevealed) {
            guard once.owed(isRevealed: isRevealed), let haptics else { return }
            var elapsed: TimeInterval = 0
            for beat in timeline.resolved(reduceMotion: reduceMotion).beats {
                if beat.time > elapsed {
                    try? await Task.sleep(for: .seconds(beat.time - elapsed))
                }
                guard !Task.isCancelled else { return }
                elapsed = beat.time
                haptics.play(beat.event)
            }
            once.finish()
        }
    }
}

struct WSIERevealSettledModifier: ViewModifier {
    let timeline: WSIERevealTimeline
    let isRevealed: Bool
    let action: @MainActor () -> Void
    @WSIEReduceMotion private var reduceMotion
    @State private var once = WSIERevealOnce()

    func body(content: Content) -> some View {
        content.task(id: isRevealed) {
            guard once.owed(isRevealed: isRevealed) else { return }
            try? await Task.sleep(for: .seconds(timeline.resolved(reduceMotion: reduceMotion).totalDuration))
            guard !Task.isCancelled else { return }
            once.finish()
            action()
        }
    }
}
