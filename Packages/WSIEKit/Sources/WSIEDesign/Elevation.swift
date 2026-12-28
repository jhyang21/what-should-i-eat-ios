import SwiftUI

public extension View {
    /// Applies one `WSIEShadow` style. Only on a filled shape, right after
    /// its `.fill`: on a view with content, each text and image inside casts
    /// a shadow of its own (DesignDoc.md, section 1; the lint checks this).
    func wsieShadow(_ style: WSIEShadowStyle) -> some View {
        shadow(color: style.color, radius: style.radius, x: style.x, y: style.y)
    }
}
