// STAND-IN for UIKit, written from memory. It lets scripts/typecheck_features.py compile
// the feature code where Apple's SDK is missing. It proves nothing about UIKit: a name or
// a signature here may be wrong. Never cite it, and never retire a docs/compile-risk.md
// entry because code compiles against it. Add only what the code calls, no wider.

@_exported import Foundation
@MainActor open class UIApplication { public static let openSettingsURLString = "app-settings:"
    public struct OpenExternalURLOptionsKey: Hashable, Sendable {}
    public static let shared = UIApplication()
    public func open(_ u: URL, options: [OpenExternalURLOptionsKey: Any] = [:]) async -> Bool { false }
}
@MainActor public enum UIAccessibility { public static var isReduceMotionEnabled: Bool { false } }
public enum UIUserInterfaceStyle: Sendable { case unspecified, light, dark }
public struct UITraitCollection: Sendable { public let userInterfaceStyle = UIUserInterfaceStyle.light }
public final class UIColor: Sendable {
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public init(dynamicProvider: @escaping @Sendable (UITraitCollection) -> UIColor) {}
}
