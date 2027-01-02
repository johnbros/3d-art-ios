#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The part of the screen the model is drawn on, in points.
public struct Viewport: Equatable, Sendable {
    public var size: Vec2
    /// Space covered by controls. The model is centered in what is left.
    public var topInset: Float
    public var bottomInset: Float

    public init(size: Vec2, topInset: Float = 0, bottomInset: Float = 0) {
        self.size = size; self.topInset = topInset; self.bottomInset = bottomInset
    }

    public var center: Vec2 {
        Vec2(size.x / 2, topInset + max(0, size.y - topInset - bottomInset) / 2)
    }
}

/// A camera that circles a point. Up stays up, which is easier to keep track of than free
/// rotation.
public struct OrbitCamera: Equatable, Codable, Sendable {
    /// The point it circles and looks at.
    public var target: Vec3
    public var distance: Float
    /// Turn around the vertical axis, in radians. Zero looks at the front.
    public var yaw: Float
    /// Tilt, in radians. Positive looks down from above.
    public var pitch: Float
    /// How many times farther away the eye is than `distance`, with a lens that makes up for it.
    /// At 1 near things look bigger, as they do to an eye. At `flatLens` they hardly do, so what is
    /// in line looks in line, whatever its depth.
    public var lens: Float = 1

    public static let flatLens: Float = 120

    /// Vertical field of view for the whole height of the screen.
    public static let fieldOfView: Float = 45 * .pi / 180
    public static let distanceRange: ClosedRange<Float> = 0.02...200
    /// Radians for each point a finger moves. Crossing the screen is about half a turn.
    static let turnRate: Float = 0.008

    public init(target: Vec3 = .zero, distance: Float = 5, yaw: Float = 0.5, pitch: Float = 0.25) {
        self.target = target; self.distance = distance; self.yaw = yaw; self.pitch = pitch
    }

    /// Anything added after the first version of the file has a value to fall back on.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = try c.decode(Vec3.self, forKey: .target)
        distance = try c.decode(Float.self, forKey: .distance)
        yaw = try c.decode(Float.self, forKey: .yaw)
        pitch = try c.decode(Float.self, forKey: .pitch)
        lens = try c.decodeIfPresent(Float.self, forKey: .lens) ?? 1
    }

    /// Straight from one side or from above, give or take nothing.
    public var isStraight: Bool {
        let quarter = (yaw / (.pi / 2)).rounded() * .pi / 2
        return abs(yaw - quarter) < 1e-4 && (abs(pitch) < 1e-4 || abs(abs(pitch) - .pi / 2) < 1e-4)
    }

    /// Whether near and far look the same size.
    public var isFlat: Bool { lens > 2 }

    /// Where a place with a floor is first seen from.
    public static let overAPlace = OrbitCamera(distance: 12, yaw: 0.6, pitch: 0.42)

    /// Points toward the viewer.
    public var back: Vec3 { Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) }
    public var right: Vec3 { Vec3(cos(yaw), 0, -sin(yaw)) }
    public var up: Vec3 { back.cross(right) }
    public var position: Vec3 { target + back * (distance * lens) }

    public var viewMatrix: Mat4 {
        let r = right, u = up, b = back, p = position
        return Mat4(
            Vec4(r.x, u.x, b.x, 0), Vec4(r.y, u.y, b.y, 0), Vec4(r.z, u.z, b.z, 0),
            Vec4(-r.dot(p), -u.dot(p), -b.dot(p), 1))
    }

    private static func focal(_ viewport: Viewport) -> Float {
        viewport.size.y / 2 / tan(fieldOfView / 2)
    }

    private func focal(_ viewport: Viewport) -> Float { Self.focal(viewport) * lens }

    /// Depth runs from 1 at the near plane to 0 at infinity, which keeps precision even when
    /// zoomed far in.
    public func projectionMatrix(_ viewport: Viewport) -> Mat4 {
        let f = focal(viewport), size = viewport.size
        let shift = Vec2(
            viewport.center.x / size.x * 2 - 1, 1 - viewport.center.y / size.y * 2)
        let near = distance * lens * 0.02
        return Mat4(
            Vec4(2 * f / size.x, 0, 0, 0), Vec4(0, 2 * f / size.y, 0, 0),
            Vec4(-shift.x, -shift.y, 0, -1), Vec4(0, 0, near, 0))
    }

    /// The projection for the bubble: `magnification` times closer, centered on `point`.
    public func bubbleProjection(
        _ viewport: Viewport, around point: Vec2, diameter: Float, magnification: Float
    ) -> Mat4 {
        let s = viewport.size * (magnification / diameter)
        let n = Vec2(point.x / viewport.size.x * 2 - 1, 1 - point.y / viewport.size.y * 2)
        let crop = Mat4(
            Vec4(s.x, 0, 0, 0), Vec4(0, s.y, 0, 0), Vec4(0, 0, 1, 0),
            Vec4(-n.x * s.x, -n.y * s.y, 0, 1))
        return crop * projectionMatrix(viewport)
    }

    /// The line of sight through a place on the screen.
    public func ray(through point: Vec2, _ viewport: Viewport) -> Ray {
        let f = focal(viewport), d = point - viewport.center
        return Ray(
            origin: position, direction: (right * (d.x / f) - up * (d.y / f) - back).normalized())
    }

    /// Where a place in the world lands on the screen, or nil when it is behind the camera.
    public func project(_ p: Vec3, _ viewport: Viewport) -> Vec2? {
        let d = p - position, depth = -d.dot(back)
        guard depth > 0 else { return nil }
        let f = focal(viewport)
        return viewport.center + Vec2(d.dot(right), -d.dot(up)) * (f / depth)
    }

    /// World size of one screen point at the depth of `p`.
    public func worldPerPoint(at p: Vec3, _ viewport: Viewport) -> Float {
        max(0, -(p - position).dot(back)) / focal(viewport)
    }

    /// Where the sight line through `point` crosses the plane through `anchor` that faces
    /// the camera.
    public func unproject(_ point: Vec2, facingPlaneThrough anchor: Vec3, _ viewport: Viewport) -> Vec3 {
        let ray = ray(through: point, viewport)
        let along = ray.direction.dot(back)
        guard abs(along) > 1e-6 else { return anchor }
        return ray.at((anchor - ray.origin).dot(back) / along)
    }

    // MARK: Moving

    /// Looking down steeper than this, turning sideways would only spin the picture like a plate.
    /// The view straight from above is still there to choose.
    static let steepest: Float = 1.15

    public mutating func orbit(by drag: Vec2) {
        yaw -= drag.x * Self.turnRate
        let tilt = drag.y * Self.turnRate
        guard abs(pitch) > Self.steepest else {
            pitch = clamp(pitch + tilt, -Self.steepest, Self.steepest)
            return
        }
        // Coming from straight above, it tips back as it starts to turn, rather than all at once.
        let over = max(0, abs(pitch) - Self.steepest - max(abs(tilt), abs(drag.x) * Self.turnRate))
        pitch = (pitch < 0 ? -1 : 1) * (Self.steepest + over)
    }

    /// Slides the view so the model follows the fingers.
    public mutating func pan(by drag: Vec2, _ viewport: Viewport) {
        let k = worldPerPoint(at: target, viewport)
        target += right * (-drag.x * k) + up * (drag.y * k)
    }

    /// Moves closer (`scale` above 1) while whatever is under `point` stays under it.
    public mutating func zoom(by scale: Float, around point: Vec2, _ viewport: Viewport) {
        guard scale > 0, scale.isFinite else { return }
        let before = unproject(point, facingPlaneThrough: target, viewport)
        distance = clamp(
            distance / scale, Self.distanceRange.lowerBound, Self.distanceRange.upperBound)
        let after = unproject(point, facingPlaneThrough: target, viewport)
        target += before - after
    }

    /// The same angle, backed off until `bounds` fits between the controls.
    ///
    /// - Parameter isWide: leave room for the corners, which a room reaches and a single form
    ///   rarely does.
    /// - Parameter headroom: points to leave free above it.
    /// - Parameter sideroom: points to leave free on each side.
    public func framing(
        _ bounds: Bounds, _ viewport: Viewport, isWide: Bool = false, headroom: Float = 0, sideroom: Float = 0
    ) -> OrbitCamera {
        var c = self
        c.target = bounds.center
        let half = bounds.size * 0.5
        let free = viewport.size.y - viewport.topInset - viewport.bottomInset - headroom
        let f = Self.focal(viewport), wide = f / (max(viewport.size.x - 2 * sideroom, 1) / 2), tall = f / (max(free, 1) / 2)
        var distance: Float = 0.01
        if isWide {
            // Far enough that every corner is inside the edges.
            for i in 0..<8 {
                let p = half * Vec3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                distance = max(distance, p.dot(back) / lens + max(abs(p.dot(right)) * wide, abs(p.dot(up)) * tall))
            }
        } else {
            /// How far the ball-like form that just fits in the bounds reaches along a direction.
            func reach(_ way: Vec3) -> Float { (way * half).length }
            distance = max(reach(right) * wide, reach(up) * tall) * 1.1 + reach(back) * 0.3 / lens
        }
        c.distance = clamp(distance, Self.distanceRange.lowerBound, Self.distanceRange.upperBound)
        // Aiming a little high puts everything a little low.
        c.target += c.up * (headroom / 2 * c.distance / Self.focal(viewport))
        return c
    }

    /// The view for one moment of a video that shows something from all around.
    ///
    /// - Parameters:
    ///   - isPlace: for a room, which has walls. The view swings from side to side and doesn't
    ///     go behind them.
    ///   - moment: from 0 to 1. Where it ends is where it began, so it can play over and over.
    public func turning(around bounds: Bounds, _ viewport: Viewport, isPlace: Bool, at moment: Float) -> OrbitCamera {
        func angle(_ t: Float) -> Float { isPlace ? sin(t * 2 * .pi) * 0.5 : t * 2 * .pi }
        func view(_ t: Float) -> OrbitCamera {
            var c = self
            c.lens = 1
            c.yaw += angle(t)
            return c.framing(bounds, viewport, isWide: isPlace)
        }
        var c = view(moment)
        // As far away as the widest view needs, all the way through, so it doesn't pump in and out.
        c.distance = (0..<32).map { view(Float($0) / 32).distance }.max()!
        return c
    }

    /// The same angle, moved in on one spot.
    public func focusing(on p: Vec3) -> OrbitCamera {
        var c = self
        c.target = p
        c.distance = max(Self.distanceRange.lowerBound, distance * 0.45)
        return c
    }

    /// Partway between two views, for a smooth move.
    public static func blend(_ a: OrbitCamera, _ b: OrbitCamera, _ t: Float) -> OrbitCamera {
        var turn = (b.yaw - a.yaw).truncatingRemainder(dividingBy: 2 * .pi)
        if turn > .pi { turn -= 2 * .pi }
        if turn < -.pi { turn += 2 * .pi }
        var c = OrbitCamera(
            target: mix(a.target, b.target, t),
            // Even steps of zoom look smoother than even steps of distance.
            distance: a.distance * pow(b.distance / a.distance, t),
            yaw: a.yaw + turn * t, pitch: mix(a.pitch, b.pitch, t))
        c.lens = a.lens * pow(b.lens / a.lens, t)
        return c
    }
}

/// Places the bubble that shows what the finger covers.
public enum BubbleLayout {
    /// The bubble's center: above the finger, or beside it when there is no room above.
    public static func center(finger: Vec2, diameter: Float, in viewport: Viewport) -> Vec2 {
        let r = diameter / 2, margin: Float = 12
        let clearance = r + 62
        let left = r + margin, right = viewport.size.x - r - margin
        let top = viewport.topInset + r + margin
        if finger.y - clearance >= top {
            return Vec2(clamp(finger.x, left, right), finger.y - clearance)
        }
        // Near the top: go to whichever side has more room, level with the finger.
        let side = finger.x < viewport.size.x / 2 ? finger.x + clearance : finger.x - clearance
        return Vec2(clamp(side, left, right), max(finger.y, top))
    }
}
