import Foundation

/// What a finger does to a painting.
public enum PaintOverBrush: String, CaseIterable, Codable, Sendable {
    /// Thick paint that shows the hairs of the brush.
    case paint
    /// Dry and grainy, for stone, dirt and worn wood.
    case rough
    /// A spray without an edge.
    case soft
    /// Goes over what is there with strokes of its own colors, so a picture turns into a painting.
    case brushwork
    /// Darkens.
    case shadow
    /// Adds light, like a glow or a beam.
    case light
    /// Haze that lies behind what is nearer.
    case mist
    case leaves
    case sparks
    /// Pulls wet paint along.
    case smudge
    case erase

    /// Whether the color in hand matters to it.
    public var usesColor: Bool {
        switch self {
        case .brushwork, .shadow, .smudge, .erase: false
        default: true
        }
    }

    /// Whether it can be kept inside the thing it started on. Light and air go everywhere.
    public var staysInside: Bool {
        switch self {
        case .light, .mist, .leaves, .sparks: false
        default: true
        }
    }

    /// Whether it takes something from what is already there: its color, or how bright it is.
    var looksBelow: Bool {
        switch self {
        case .smudge, .brushwork, .rough, .leaves: true
        default: false
        }
    }

    /// How far apart the presses are, as a share of the radius.
    var spacing: Float {
        switch self {
        case .paint, .brushwork: 0.05
        case .rough: 0.10
        case .soft, .erase, .shadow, .light: 0.12
        case .mist: 0.16
        case .leaves: 0.20
        case .sparks: 0.45
        case .smudge: 0.07
        }
    }
}

/// How a brush is set. Each one remembers its own.
public struct PaintOverSettings: Equatable, Codable, Sendable {
    public var color: PointColor
    /// In points on the screen, so zooming in makes finer marks.
    public var radius: Float
    public var strength: Float

    public init(color: PointColor, radius: Float, strength: Float) {
        self.color = color; self.radius = radius; self.strength = strength
    }

    public static let radiusRange: ClosedRange<Float> = 2...130

    /// What looks good at the first try.
    public static func standard(_ brush: PaintOverBrush) -> PaintOverSettings {
        func set(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ radius: Float, _ strength: Float) -> PaintOverSettings {
            PaintOverSettings(color: PointColor(r, g, b, 255), radius: radius, strength: strength)
        }
        return switch brush {
        case .paint: set(206, 150, 98, 18, 0.95)
        case .rough: set(150, 128, 104, 26, 0.85)
        case .soft: set(120, 150, 170, 44, 0.45)
        case .brushwork: set(255, 255, 255, 16, 1)
        case .shadow: set(20, 22, 40, 40, 0.5)
        case .light: set(255, 196, 120, 46, 0.5)
        case .mist: set(186, 202, 214, 70, 0.5)
        case .leaves: set(92, 124, 52, 30, 0.95)
        case .sparks: set(255, 168, 70, 50, 0.9)
        case .smudge: set(255, 255, 255, 24, 0.7)
        case .erase: set(255, 255, 255, 24, 1)
        }
    }
}

// MARK: Noise

/// Evenly spread numbers that look like chance and are the same every time.
struct Dice {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> Float {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }

    mutating func roll(_ range: ClosedRange<Float>) -> Float { range.lowerBound + next() * (range.upperBound - range.lowerBound) }
}

/// A square of smooth noise that repeats every 256 steps, as quick to read as noise can be.
struct NoiseField: Sendable {
    private static let size = 256
    private let values: [Float]
    static let shared = NoiseField()

    private init() {
        var dice = Dice(7)
        values = (0..<Self.size * Self.size).map { _ in dice.next() }
    }

    /// From 0 to 1, one bump to a step.
    @inline(__always)
    func at(_ x: Float, _ y: Float) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down)
        var u = x - fx, v = y - fy
        u = u * u * (3 - 2 * u)
        v = v * v * (3 - 2 * v)
        let m = Self.size - 1, xi = Int(truncatingIfNeeded: Int32(truncatingIfNeeded: Int(fx))), yi = Int(fy)
        let x0 = xi & m, x1 = (xi + 1) & m, y0 = (yi & m) * Self.size, y1 = ((yi + 1) & m) * Self.size
        return values.withUnsafeBufferPointer { n in
            let a = n[y0 + x0] + (n[y0 + x1] - n[y0 + x0]) * u
            let b = n[y1 + x0] + (n[y1 + x1] - n[y1 + x0]) * u
            return a + (b - a) * v
        }
    }

    /// Several sizes of bumps on top of each other.
    @inline(__always)
    func cloud(_ x: Float, _ y: Float) -> Float {
        at(x, y) * 0.5 + at(x * 2.03 + 17, y * 2.03 + 5) * 0.27 + at(x * 4.1 + 31, y * 4.1 + 59) * 0.15
            + at(x * 8.3 + 7, y * 8.3 + 83) * 0.08
    }
}
