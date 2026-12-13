import SwiftUI

public extension View {
    /// Applies one `WSIEShadow` style.
    func wsieShadow(_ style: WSIEShadowStyle) -> some View {
        shadow(color: style.color, radius: style.radius, x: style.x, y: style.y)
    }
}
