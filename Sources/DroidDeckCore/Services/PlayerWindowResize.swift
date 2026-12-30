import Foundation

/// Screen coordinates are captured once per drag. AppKit may change both
/// dimensions to satisfy the aspect ratio, even for a single-edge drag.
struct PlayerWindowResize {
    private let start: CGRect
    private let horizontalAnchor: CGFloat
    private let dragsTopOrBottom: Bool

    init(frame: CGRect, pointer: CGPoint) {
        start = frame
        let margin: CGFloat = 18
        if pointer.x <= frame.minX + margin {
            horizontalAnchor = 1
        } else if pointer.x >= frame.maxX - margin {
            horizontalAnchor = 0
        } else {
            horizontalAnchor = 0.5
        }
        dragsTopOrBottom = pointer.y <= frame.minY + margin || pointer.y >= frame.maxY - margin
    }

    func originX(width: CGFloat, centered: Bool) -> CGFloat {
        start.minX + (start.width - width) * (centered ? 0.5 : horizontalAnchor)
    }

    func canvasHeight(proposed: CGSize, aspect: CGFloat) -> CGFloat {
        if horizontalAnchor == 0.5 { return proposed.height }
        if !dragsTopOrBottom { return proposed.width / aspect }
        // Project a corner drag onto the aspect-ratio diagonal. Comparing
        // successive deltas would switch axes as the cursor crosses it.
        return (aspect * proposed.width + proposed.height) / (aspect * aspect + 1)
    }
}
