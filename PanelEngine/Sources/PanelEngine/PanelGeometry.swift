import CoreGraphics

/// Where the panel's picture sits inside a view: whole, centred, and as large as fits.
public struct PanelGeometry: Equatable, Sendable {
    public let picture: CGSize
    public let frame: CGRect

    /// `scale` is the screen's pixels per point. A picture of the view's own size is shown pixel for pixel.
    public init?(picture: CGSize, view: CGSize, scale: CGFloat) {
        guard picture.width > 0, picture.height > 0, view.width > 0, view.height > 0, scale > 0 else { return nil }
        self.picture = picture
        var ratio = min(view.width / picture.width, view.height / picture.height)
        // Sizes reach the server as whole pixels, so allow one pixel before scaling and blurring.
        if abs(picture.width - view.width * scale) <= 1, abs(picture.height - view.height * scale) <= 1 {
            ratio = 1 / scale
        }
        let size = CGSize(width: picture.width * ratio, height: picture.height * ratio)
        func aligned(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
        frame = CGRect(x: aligned((view.width - size.width) / 2), y: aligned((view.height - size.height) / 2),
                       width: size.width, height: size.height)
    }

    /// The panel pixel under a point of the view, or nil outside the picture.
    public func pixel(at point: CGPoint) -> (x: Int, y: Int)? {
        let x = ((point.x - frame.minX) * picture.width / frame.width).rounded(.down)
        let y = ((point.y - frame.minY) * picture.height / frame.height).rounded(.down)
        guard x >= 0, y >= 0, x < picture.width, y < picture.height else { return nil }
        return (Int(x), Int(y))
    }
}
