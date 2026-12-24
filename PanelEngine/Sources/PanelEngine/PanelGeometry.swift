import CoreGraphics

/// The part of a view that the panel fills, and the panel's size and safe area in pixels.
///
/// An iPhone Duo keeps a strip clear on one side only, and turning it over moves the strip to the other
/// side. The servers know nothing of the strip: the panel is that much narrower, and only the place of its
/// picture changes. So turning the phone over needs no other panel.
///
/// Panels are designed for landscape. In a tall window the panel has the size the window would have on its
/// side, and its picture is shown smaller. A phone that stands half open, like a small laptop, has a tall
/// window too: the picture is on the upper half, which stands.
public struct PanelArea: Equatable, Sendable {
    /// In points.
    public let frame: CGRect
    /// In pixels, as the servers want them.
    public let width: Int
    public let height: Int
    public let safeTop: Int
    public let safeBottom: Int
    /// The same on both sides.
    public let safeSide: Int
    public let isTall: Bool

    /// The view's size and safe area are in points, `scale` is the screen's pixels per point.
    /// `fold` is the top of a fold across the view, while the device is folded there.
    public init(view: CGSize, safeTop: CGFloat = 0, safeBottom: CGFloat = 0,
                safeLeft: CGFloat, safeRight: CGFloat, fold: CGFloat? = nil, scale: CGFloat) {
        let left = Int(safeLeft * scale), right = Int(safeRight * scale)
        let strip = abs(left - right)
        let across = max(0, Int(view.width * scale) - strip), down = Int(view.height * scale)
        isTall = down > across
        (width, height) = isTall ? (down, across) : (across, down)
        // Also in a tall window, where they are not needed: turned on its side, the panel needs them.
        self.safeTop = Int(safeTop * scale)
        self.safeBottom = Int(safeBottom * scale)
        safeSide = isTall ? 0 : min(left, right)
        let top = isTall ? safeTop : 0
        let bottom = isTall ? fold ?? view.height - safeBottom : view.height
        frame = CGRect(x: CGFloat(left - min(left, right)) / scale, y: top,
                       width: max(0, view.width - CGFloat(strip) / scale), height: max(0, bottom - top))
    }
}

/// The size and safe area that a device asks its servers for, in pixels.
///
/// A server draws for one size, and another size restarts the panel. So a device asks for the largest size
/// it was seen with, and shows the picture smaller where there is less room: on the outer screen of an
/// iPhone Duo, or in a part of an iPad's screen. Folding it, or dragging a window's edge, restarts nothing.
public struct PanelSize: Equatable, Sendable, Codable {
    public let width: Int
    public let height: Int
    public let safeTop: Int
    public let safeBottom: Int
    public let safeSide: Int

    public init(_ area: PanelArea) {
        width = area.width
        height = area.height
        safeTop = area.safeTop
        safeBottom = area.safeBottom
        safeSide = area.safeSide
    }

    private var pixels: Int { width * height }

    /// What to ask for in `area`, when `known` is the largest size so far. Nil before the first layout.
    public static func wanted(in area: PanelArea, known: PanelSize?) -> PanelSize? {
        let now = PanelSize(area)
        guard now.width > 0, now.height > 0 else { return nil }
        guard let known, known.pixels >= now.pixels else { return now }
        return known
    }

    /// What to remember after `area` was on screen for a while. The safe area may change with a new version
    /// of iOS. A tall window does not show the one that counts.
    public static func remembered(after area: PanelArea, known: PanelSize?) -> PanelSize? {
        guard let wanted = wanted(in: area, known: known) else { return known }
        let now = PanelSize(area)
        return !area.isTall && (now.width, now.height) == (wanted.width, wanted.height) ? now : wanted
    }
}

/// Where the panel's picture sits inside its area: whole, centred, and as large as fits.
public struct PanelGeometry: Equatable, Sendable {
    public let picture: CGSize
    public let frame: CGRect

    /// `scale` is the screen's pixels per point. A picture of the area's own size is shown pixel for pixel.
    public init?(picture: CGSize, area: CGRect, scale: CGFloat) {
        let view = area.size
        guard picture.width > 0, picture.height > 0, view.width > 0, view.height > 0, scale > 0 else { return nil }
        self.picture = picture
        var ratio = min(view.width / picture.width, view.height / picture.height)
        // Sizes reach the server as whole pixels, so allow one pixel before scaling and blurring.
        if abs(picture.width - view.width * scale) <= 1, abs(picture.height - view.height * scale) <= 1 {
            ratio = 1 / scale
        }
        let size = CGSize(width: picture.width * ratio, height: picture.height * ratio)
        func aligned(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
        frame = CGRect(x: area.minX + aligned((view.width - size.width) / 2),
                       y: area.minY + aligned((view.height - size.height) / 2),
                       width: size.width, height: size.height)
    }

    /// The panel pixel under a point of the view, or nil outside the picture.
    public func pixel(at point: CGPoint) -> (x: Int, y: Int)? {
        let x = ((point.x - frame.minX) * picture.width / frame.width).rounded(.down)
        let y = ((point.y - frame.minY) * picture.height / frame.height).rounded(.down)
        guard x >= 0, y >= 0, x < picture.width, y < picture.height else { return nil }
        return (Int(x), Int(y))
    }

    /// The point of the view in the middle of a panel pixel. A touch at the pixel's corner may be rounded to its neighbour.
    public func middle(ofPixel pixel: CGPoint) -> CGPoint {
        place(CGRect(x: pixel.x.rounded(.down) + 0.5, y: pixel.y.rounded(.down) + 0.5, width: 0, height: 0)).origin
    }

    /// Where a part of the picture is in the view.
    public func place(_ part: CGRect) -> CGRect {
        let ratio = frame.width / picture.width
        return CGRect(x: frame.minX + part.minX * ratio, y: frame.minY + part.minY * ratio,
                      width: part.width * ratio, height: part.height * ratio)
    }
}
