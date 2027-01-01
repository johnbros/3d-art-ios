/// Turns the jumpy trail of a finger into evenly spaced places to press the brush.
public struct StrokePath: Sendable {
    /// How far the brush trails behind the finger, 0 to just under 1. More is steadier.
    public var steadiness: Float
    /// Screen distance between presses.
    public var spacing: Float

    private var finger: Vec2
    private var tip: Vec2
    private var untilNext: Float

    public init(start: Vec2, spacing: Float, steadiness: Float = 0.45) {
        self.steadiness = steadiness
        self.spacing = max(spacing, 0.25)
        finger = start
        tip = start
        untilNext = self.spacing
    }

    /// Takes the finger's next place and returns the presses it leads to.
    public mutating func move(to point: Vec2) -> [Vec2] {
        finger = point
        return advance(to: tip + (point - tip) * (1 - steadiness))
    }

    /// The finger lifted: the brush catches up to where it was.
    public mutating func finish() -> [Vec2] { advance(to: finger) }

    private mutating func advance(to end: Vec2) -> [Vec2] {
        var presses: [Vec2] = []
        let way = end - tip, length = way.length
        guard length > 0 else { return presses }
        var along = untilNext
        while along <= length {
            presses.append(tip + way * (along / length))
            along += spacing
        }
        untilNext = along - length
        tip = end
        return presses
    }
}
