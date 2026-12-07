import CoreGraphics

/// One crop on the composited frame, in top-left normalized coordinates.
public struct VideoCrop: Equatable, Sendable {
    public static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
    public let rect: CGRect

    public init?(rect: CGRect) {
        guard [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite) else { return nil }
        let clipped = rect.intersection(Self.fullFrame)
        guard !clipped.isEmpty, clipped != Self.fullFrame else { return nil }
        self.rect = clipped
    }

    public func pixelRect(in frame: CGSize) -> CGRect {
        // Even dimensions keep the crop encodable with subsampled chroma.
        // Snap both edges so the same rectangle can be shown in the player.
        func edges(_ lower: CGFloat, _ upper: CGFloat, limit: CGFloat) -> (CGFloat, CGFloat) {
            let last = (limit / 2).rounded(.down) * 2
            let start = min(last - 2, (lower * limit / 2).rounded() * 2)
            let end = max(start + 2, min(last, (upper * limit / 2).rounded() * 2))
            return (start, end)
        }
        guard frame.width >= 2, frame.height >= 2 else { return CGRect(origin: .zero, size: frame) }
        let (left, right) = edges(rect.minX, rect.maxX, limit: frame.width)
        let (top, bottom) = edges(rect.minY, rect.maxY, limit: frame.height)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
