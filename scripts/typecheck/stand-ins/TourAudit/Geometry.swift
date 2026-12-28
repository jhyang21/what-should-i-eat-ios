// STAND-IN for the CGPoint, CGSize and CGRect that Apple's Foundation gives a file with no CoreGraphics import, written from memory
// and from the macOS runs in docs/compile-risk.md, "Foundation-only targets on Apple". This platform's Foundation gives CoreGraphics'
// additions too; these names shadow its own, so scripts/typecheck_features.py fails on code that needs `==`, `minX` or `width`. It
// proves nothing about CoreGraphics: never retire an entry because code compiles against it. Never add a member CoreGraphics gives.

import Foundation

public struct CGPoint: Sendable {
    public var x: CGFloat
    public var y: CGFloat

    public init(x: CGFloat, y: CGFloat) {
        self.x = x
        self.y = y
    }
}

public struct CGSize: Sendable {
    public var width: CGFloat
    public var height: CGFloat

    public init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }
}

public struct CGRect: Sendable {
    public var origin: CGPoint
    public var size: CGSize

    public init(origin: CGPoint, size: CGSize) {
        self.origin = origin
        self.size = size
    }
}
