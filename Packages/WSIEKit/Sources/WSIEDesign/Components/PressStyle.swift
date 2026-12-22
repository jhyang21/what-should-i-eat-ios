import SwiftUI

/// The one press feedback (DesignDoc.md, section 2): on touch down a surface
/// sinks `WSIESpring.pressDepth` on the press spring and its shadow goes to
/// `WSIEShadow.pressed`. Under Reduce Motion nothing moves; the fill changes
/// over a `tap` instead. Every WSIEDesign button uses this style, and
/// features never animate a press by hand.
public struct WSIEPressStyle: ButtonStyle {
    /// What the pressed thing looks like at rest.
    public nonisolated enum Surface: Sendable, Hashable {
        /// `accentFill` with the accent edge and button shadow.
        case primary
        /// `surface` with a `control` outline.
        case secondary
        /// No fill; for text buttons and the plate button.
        case plain
        /// A segment of a segmented control; `isSelected` adds the
        /// `selected` fill. At rest an unselected one has no fill, and
        /// `surface` while pressed under Reduce Motion.
        case segment(isSelected: Bool)
        /// A raised card or tile; `isSelected` adds the selected outline.
        case card(radius: CGFloat, isSelected: Bool)
        /// A chip; `isSelected` swaps to the `selected` fill.
        case chip(isSelected: Bool)
    }

    private let surface: Surface

    public init(_ surface: Surface) {
        self.surface = surface
    }

    public func makeBody(configuration: Configuration) -> some View {
        WSIEPressBody(surface: surface, isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct WSIEPressBody<Label: View>: View {
    let surface: WSIEPressStyle.Surface
    let isPressed: Bool
    let label: Label
    @WSIEReduceMotion private var reduceMotion
    @Environment(\.wsieForcePressed) private var forcePressed

    private var pressed: Bool { isPressed || forcePressed }

    var body: some View {
        label
            .background { background }
            .contentShape(shape)
            .offset(y: pressed && !reduceMotion ? WSIESpring.pressDepth : 0)
            .animation(WSIEMotion.press.curve(reduceMotion: reduceMotion).animation, value: pressed)
            .modifier(WSIEForcedPressHint(isOn: forcePressed))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    private var radius: CGFloat {
        switch surface {
        case .primary, .secondary, .segment: return WSIERadius.button
        case .chip: return WSIERadius.chip
        case .card(let radius, _): return radius
        case .plain: return 0
        }
    }

    @ViewBuilder private var background: some View {
        switch surface {
        case .primary:
            shape
                .fill(pressed ? WSIEColor.accentFillPressed : WSIEColor.accentFill)
                // Light mode shows the edge; in dark mode accentEdge is transparent.
                .overlay { shape.strokeBorder(WSIEColor.accentEdge, lineWidth: WSIESize.accentEdgeWidth) }
                .wsieShadow(pressed ? WSIEShadow.pressed : WSIEShadow.button)
        case .secondary:
            shape
                .fill(restingFill)
                .overlay { shape.strokeBorder(WSIEColor.control, lineWidth: WSIESize.controlOutlineWidth) }
        case .plain:
            Color.clear
        case .segment(let isSelected):
            if isSelected {
                shape.fill(WSIEColor.selected)
            } else if pressed && reduceMotion {
                shape.fill(WSIEColor.surface)
            } else {
                Color.clear
            }
        case .card(_, let isSelected):
            shape
                .fill(restingFill)
                .overlay {
                    if isSelected {
                        shape.strokeBorder(WSIEColor.selected, lineWidth: WSIESize.selectedEdgeWidth)
                    }
                }
                .wsieShadow(pressed ? WSIEShadow.pressed : WSIEShadow.card)
        case .chip(let isSelected):
            if isSelected {
                shape.fill(WSIEColor.selected)
            } else {
                shape
                    .fill(restingFill)
                    .overlay { shape.strokeBorder(WSIEColor.control, lineWidth: WSIESize.controlOutlineWidth) }
            }
        }
    }

    /// `surface`, or `surfaceSunken` while pressed under Reduce Motion (the
    /// change that stands in for the sink).
    private var restingFill: Color {
        pressed && reduceMotion ? WSIEColor.surfaceSunken : WSIEColor.surface
    }
}

/// Tells VoiceOver that a button drawn pressed by `wsieForcePressed` is a
/// held-down copy. Adds nothing otherwise, so a caller's own hint stands.
private struct WSIEForcedPressHint: ViewModifier {
    static let hint = "Shown pressed"
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.accessibilityHint(Self.hint)
        } else {
            content
        }
    }
}

private nonisolated struct WSIEForcePressedKey: EnvironmentKey {
    static let defaultValue = false
}

nonisolated extension EnvironmentValues {
    /// Draws every WSIEDesign button as pressed, with the hint "Shown
    /// pressed". For the gallery only.
    var wsieForcePressed: Bool {
        get { self[WSIEForcePressedKey.self] }
        set { self[WSIEForcePressedKey.self] = newValue }
    }
}
