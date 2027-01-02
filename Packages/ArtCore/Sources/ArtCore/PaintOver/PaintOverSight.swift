/// How a painting lies on the screen: how large, and where its top left corner is.
public struct PaintOverSight: Equatable, Sendable {
    /// Points on the screen for each dot of the picture.
    public var scale: Float = 1
    public var corner = Vec2.zero

    public init() {}

    /// All of the picture, as large as fits between the controls.
    public static func whole(_ picture: Vec2, in viewport: Viewport) -> PaintOverSight {
        var s = PaintOverSight()
        let margin: Float = 10
        let free = Vec2(viewport.size.x - margin * 2, viewport.size.y - viewport.topInset - viewport.bottomInset - margin * 2)
        s.scale = max(min(free.x / max(picture.x, 1), free.y / max(picture.y, 1)), 1e-4)
        s.corner = viewport.center - picture * (s.scale / 2)
        return s
    }

    public func toPicture(_ point: Vec2) -> Vec2 { (point - corner) / scale }
    public func toScreen(_ place: Vec2) -> Vec2 { place * scale + corner }

    /// Slides and zooms with two fingers. It never gets much smaller than whole, nor so large that
    /// single dots fill the screen, and some of it always stays in view.
    public mutating func move(by drag: Vec2, zoom: Float, around point: Vec2, _ picture: Vec2, in viewport: Viewport) {
        guard zoom > 0, zoom.isFinite else { return }
        let whole = Self.whole(picture, in: viewport), held = toPicture(point - drag)
        scale = clamp(scale * zoom, whole.scale * 0.8, max(whole.scale, 8))
        corner = point - held * scale
        let size = picture * scale, middle = viewport.center, reach = (size + (whole.scale * picture)) * 0.5 - 60
        let off = corner + size / 2 - middle
        corner += Vec2(clamp(off.x, -max(reach.x, 0), max(reach.x, 0)), clamp(off.y, -max(reach.y, 0), max(reach.y, 0))) - off
    }

    /// Moved in on one spot, or back out to all of it.
    public func jumped(to point: Vec2, _ picture: Vec2, in viewport: Viewport) -> PaintOverSight {
        let whole = Self.whole(picture, in: viewport)
        guard scale < whole.scale * 1.3 else { return whole }
        var s = self
        let place = toPicture(point)
        s.scale = whole.scale * 2.6
        s.corner = viewport.center - place * s.scale
        return s
    }

    public static func blend(_ a: PaintOverSight, _ b: PaintOverSight, _ t: Float) -> PaintOverSight {
        var s = a
        s.scale = a.scale + (b.scale - a.scale) * t
        s.corner = a.corner + (b.corner - a.corner) * t
        return s
    }
}
