/// What a brush does to the points under it.
public enum BrushKind: String, CaseIterable, Codable, Sendable {
    /// Adds clay along the stroke, or digs it away.
    case build
    /// Evens out bumps.
    case smooth
    /// Picks the surface up and moves it with the finger.
    case grab
    /// Cuts a narrow line, or raises a ridge.
    case crease
    /// Presses toward a flat plane.
    case flatten
    /// Swells outward in every direction, or shrinks.
    case inflate
    /// Covers a part so that no other brush changes it, or uncovers it.
    case protect
    /// Lays color on.
    case paint
    /// Blends colors that meet.
    case soften

    /// The ones that change the form, in the order they are offered.
    public static let sculpting: [BrushKind] = [.build, .smooth, .grab, .crease, .flatten, .inflate, .protect]

    /// Whether the form stays as it is.
    var isForColor: Bool { self == .paint || self == .soften }

    /// Whether pulling the other way means something for this brush.
    public var canReverse: Bool {
        switch self {
        case .build, .crease, .inflate, .protect: true
        case .smooth, .grab, .flatten, .paint, .soften: false
        }
    }
}

public struct Brush: Equatable, Codable, Sendable {
    public var kind: BrushKind
    /// Radius on screen, in points. It stays the same size as you zoom, so zooming in makes
    /// the brush finer on the model.
    public var screenRadius: Float
    /// 0 to 1.
    public var strength: Float
    public var reversed: Bool

    public static let radiusRange: ClosedRange<Float> = 6...120

    public init(kind: BrushKind, screenRadius: Float = 34, strength: Float = 0.5, reversed: Bool = false) {
        self.kind = kind; self.screenRadius = screenRadius
        self.strength = strength; self.reversed = reversed
    }

    public static func standard(_ kind: BrushKind) -> Brush {
        switch kind {
        case .build: Brush(kind: kind, screenRadius: 34, strength: 0.5)
        case .smooth: Brush(kind: kind, screenRadius: 40, strength: 0.5)
        case .grab: Brush(kind: kind, screenRadius: 70, strength: 1)
        case .crease: Brush(kind: kind, screenRadius: 20, strength: 0.5)
        case .flatten: Brush(kind: kind, screenRadius: 40, strength: 0.5)
        case .inflate: Brush(kind: kind, screenRadius: 40, strength: 0.5)
        case .protect: Brush(kind: kind, screenRadius: 34, strength: 1)
        case .paint: Brush(kind: kind, screenRadius: 18, strength: 1)
        case .soften: Brush(kind: kind, screenRadius: 30, strength: 0.8)
        }
    }
}

/// How strongly a brush acts at a given distance: full in the middle, easing to nothing at
/// the rim.
@inline(__always)
func falloff(distanceSquared d2: Float, radius: Float) -> Float {
    let t = max(0, 1 - d2 / (radius * radius))
    return t * t
}
