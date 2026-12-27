import SwiftUI

/// Button sizes. `large` fills the width at `buttonHeight`; `compact` hugs
/// its label at the 44 pt tap target.
public nonisolated enum WSIEButtonSize: Sendable, Hashable {
    case large, compact
}

/// The accessibility identifier every `WSIEPrimaryButton` carries. The
/// screenshot tour accepts the primary button's light-mode outline finding
/// on any screen by this prefix (`UITests/AuditComponents.json`). The design
/// lint lets this file alone set it, once.
public nonisolated enum WSIEPrimaryID {
    public static let prefix = "wsie.primary"

    /// `prefix`, or `prefix.<id>` when the caller names the button.
    public static func identifier(_ id: String?) -> String {
        id.map { "\(prefix).\($0)" } ?? prefix
    }
}

/// The one "go" on a screen. Never two on one screen. There is no disabled
/// look: hide an action that cannot run; where a field blocks it, the
/// field's own message says why, in 3 words or fewer.
public struct WSIEPrimaryButton: View {
    private let title: String
    private let systemImage: String?
    private let size: WSIEButtonSize
    private let isLoading: Bool
    private let identifier: String?
    private let action: () -> Void

    /// - Parameter isLoading: keeps the label and swaps the trailing icon for
    ///   a spinner. The button stays tappable; use it only where a second tap is safe.
    /// - Parameter identifier: names the button for tests and the audit; it
    ///   follows `WSIEPrimaryID.prefix`. Pass it here: the design lint refuses
    ///   an identifier chained onto the button, which would replace the prefix.
    public init(
        _ title: String,
        systemImage: String? = nil,
        size: WSIEButtonSize = .large,
        isLoading: Bool = false,
        identifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.isLoading = isLoading
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIEButtonLabel(title: title, systemImage: systemImage, size: size, color: WSIEColor.onAccent, isLoading: isLoading)
        }
        .buttonStyle(WSIEPressStyle(.primary))
        .accessibilityIdentifier(WSIEPrimaryID.identifier(identifier))
    }
}

/// Quiet actions: "Try again", "Type a place".
public struct WSIESecondaryButton: View {
    private let title: String
    private let systemImage: String?
    private let size: WSIEButtonSize
    private let action: () -> Void

    public init(_ title: String, systemImage: String? = nil, size: WSIEButtonSize = .large, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIEButtonLabel(title: title, systemImage: systemImage, size: size, color: WSIEColor.textPrimary, isLoading: false)
        }
        .buttonStyle(WSIEPressStyle(.secondary))
    }
}

/// A symbol-only button at the 44 pt tap target: Directions on a place row.
/// The symbol has no words, so `accessibilityLabel` is required and says the
/// whole action ("Directions to Thai Basil Kitchen"). `isPrimary` draws it as
/// the screen's one primary action; otherwise it is secondary.
public struct WSIEIconButton: View {
    private let systemImage: String
    private let accessibilityLabel: String
    private let isPrimary: Bool
    private let action: () -> Void

    public init(systemImage: String, accessibilityLabel: String, isPrimary: Bool, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.isPrimary = isPrimary
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIESymbol(systemImage, style: WSIEType.button, color: isPrimary ? WSIEColor.onAccent : WSIEColor.textPrimary)
                .frame(minWidth: WSIESize.minTapTarget, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(isPrimary ? .primary : .secondary))
        .accessibilityLabel(accessibilityLabel)
    }
}

/// A secondary icon button that opens a system menu: "More" on a saved
/// meal. 44 pt, and `accessibilityLabel` names the whole target ("More for
/// Thai Basil Kitchen"). `items` are plain system `Button`s; one that
/// deletes takes `role: .destructive`.
public struct WSIEIconMenu<Items: View>: View {
    private let systemImage: String
    private let accessibilityLabel: String
    private let items: Items

    public init(systemImage: String, accessibilityLabel: String, @ViewBuilder items: () -> Items) {
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.items = items()
    }

    public var body: some View {
        Menu {
            items
        } label: {
            WSIESymbol(systemImage, style: WSIEType.button, color: WSIEColor.textPrimary)
                .frame(minWidth: WSIESize.minTapTarget, minHeight: WSIESize.minTapTarget)
        }
        .menuStyle(.button)
        .buttonStyle(WSIEPressStyle(.secondary))
        .accessibilityLabel(accessibilityLabel)
    }
}

/// "Undo", "Not now": an `accentText` label with no fill.
public struct WSIETextButton: View {
    private let title: String
    private let systemImage: String?
    private let action: () -> Void

    public init(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIETextButtonLabel(title: title, systemImage: systemImage)
        }
        .buttonStyle(WSIEPressStyle(.plain))
    }
}

/// "Privacy policy": a web page opened in the browser, drawn as a
/// `WSIETextButton`. VoiceOver reads it as a link.
public struct WSIETextLink: View {
    private let title: String
    private let destination: URL

    public init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    public var body: some View {
        Link(destination: destination) {
            WSIETextButtonLabel(title: title, systemImage: nil)
        }
    }
}

private struct WSIETextButtonLabel: View {
    let title: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: WSIESpace.s1) {
            if let systemImage {
                WSIESymbol(systemImage, style: WSIEType.callout, color: WSIEColor.accentText)
            }
            Text(title)
                .wsieText(WSIEType.callout, color: WSIEColor.accentText)
        }
        .padding(.horizontal, WSIESpace.s2)
        .frame(minWidth: WSIESize.minTapTarget, minHeight: WSIESize.minTapTarget)
    }
}

struct WSIEButtonLabel: View {
    let title: String
    let systemImage: String?
    let size: WSIEButtonSize
    let color: Color
    let isLoading: Bool

    var body: some View {
        HStack(spacing: WSIESpace.s2) {
            Text(title)
                .wsieText(WSIEType.button, color: color)
                .multilineTextAlignment(.center)
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(color)
            } else if let systemImage {
                WSIESymbol(systemImage, style: WSIEType.button, color: color)
            }
        }
        .padding(.horizontal, size == .large ? WSIESpace.s6 : WSIESpace.s4)
        .padding(.vertical, WSIESpace.s2)
        .frame(
            maxWidth: size == .large ? .infinity : nil,
            minHeight: size == .large ? WSIESize.buttonHeight : WSIESize.minTapTarget
        )
    }
}
