import SwiftUI

/// Button sizes. `large` fills the width at `buttonHeight`; `compact` hugs
/// its label at the 44 pt tap target (Directions on a place row).
public nonisolated enum WSIEButtonSize: Sendable, Hashable {
    case large, compact
}

/// The one "go" on a screen. Never two on one screen. There is no disabled
/// state: hide an action that cannot run, or say why in text.
public struct WSIEPrimaryButton: View {
    private let title: String
    private let systemImage: String?
    private let size: WSIEButtonSize
    private let isLoading: Bool
    private let action: () -> Void

    /// - Parameter isLoading: keeps the label and swaps the trailing icon for
    ///   a spinner. The button stays tappable; use it only where a second tap is safe.
    public init(
        _ title: String,
        systemImage: String? = nil,
        size: WSIEButtonSize = .large,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.size = size
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIEButtonLabel(title: title, systemImage: systemImage, size: size, color: WSIEColor.onAccent, isLoading: isLoading)
        }
        .buttonStyle(WSIEPressStyle(.primary))
    }
}

/// Quiet actions: "Directions" on the second and third place, "Try again".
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
        .buttonStyle(WSIEPressStyle(.plain))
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
