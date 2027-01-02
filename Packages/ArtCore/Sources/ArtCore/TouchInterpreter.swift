/// One finger at one moment.
public struct TouchSample: Equatable, Sendable {
    public var id: Int
    public var point: Vec2
    public var time: Double

    public init(id: Int, point: Vec2, time: Double) {
        self.id = id; self.point = point; self.time = time
    }
}

/// What the fingers mean.
public enum TouchAction: Equatable, Sendable {
    case strokeBegan(Vec2)
    case strokeMoved(Vec2)
    case strokeEnded
    /// The stroke turned out to be the first finger of a two-finger gesture.
    case strokeCancelled
    case orbit(Vec2)
    case panZoom(drag: Vec2, scale: Float, center: Vec2)
    /// A quick touch. The second one of a double tap arrives as `doubleTap` instead.
    case tap(Vec2)
    case doubleTap(Vec2)
    case undo
    case redo
}

/// Decides whether fingers are sculpting, turning the model, moving the view, or asking for
/// undo. Later modes use this same interpreter, so gestures mean the same thing in all of
/// them.
///
/// - One finger on the model works on it. One finger beside the model turns it.
/// - Two fingers slide and zoom.
/// - Two-finger tap is undo, three-finger tap is redo, double tap moves in.
public struct TouchInterpreter: Sendable {
    private enum State: Sendable {
        case idle
        /// A finger is on the model, and it is too early to tell a stroke from a tap or the
        /// first finger of two.
        case undecided(buffer: [Vec2])
        case stroking(travel: Float, last: Vec2)
        case turning(last: Vec2)
        case moving(center: Vec2, spread: Float, started: Bool)
        /// Waiting for every finger to lift.
        case waiting
    }

    private var state = State.idle
    private var fingers: [TouchSample] = []
    private var firstTouch: TouchSample?
    private var mostFingers = 0
    private var wandered = false
    private var lastTap: TouchSample?

    /// Movement that turns a touch into a drag.
    static let slop: Float = 5
    /// Holding still this long starts a stroke.
    static let holdTime = 0.14
    static let tapTime = 0.3
    /// A stroke shorter than this gives way when a second finger lands.
    static let giveWayDistance: Float = 14
    /// A longer one stays when the system takes the finger away.
    static let keepDistance: Float = 60

    public init() {}

    public var isIdle: Bool { fingers.isEmpty }

    /// - Parameter isOnModel: whether a place on the screen is over the model.
    public mutating func began(_ sample: TouchSample, isOnModel: (Vec2) -> Bool) -> [TouchAction] {
        var actions: [TouchAction] = []
        fingers.append(sample)
        mostFingers = max(mostFingers, fingers.count)
        switch state {
        case .idle:
            firstTouch = sample
            mostFingers = 1
            wandered = false
            state = isOnModel(sample.point)
                ? .undecided(buffer: [sample.point]) : .turning(last: sample.point)
        case .undecided, .turning:
            state = startMoving()
        case .stroking(let travel, _) where travel < Self.giveWayDistance:
            actions.append(.strokeCancelled)
            state = startMoving()
        case .stroking:
            // A resting thumb or palm mid-stroke changes nothing.
            break
        case .moving:
            // A third finger stops the view moving: it is a tap, or nothing.
            state = startMoving()
        case .waiting:
            break
        }
        return actions
    }

    public mutating func moved(_ sample: TouchSample) -> [TouchAction] {
        guard let i = fingers.firstIndex(where: { $0.id == sample.id }) else { return [] }
        fingers[i] = sample
        switch state {
        case .undecided(var buffer):
            buffer.append(sample.point)
            guard (sample.point - buffer[0]).length > Self.slop else {
                state = .undecided(buffer: buffer)
                return []
            }
            return beginStroke(buffer)
        case .stroking(let travel, let last):
            guard sample.id == firstTouch?.id else { return [] }
            state = .stroking(travel: travel + (sample.point - last).length, last: sample.point)
            return [.strokeMoved(sample.point)]
        case .turning(let last):
            if !wandered {
                guard let start = firstTouch, (sample.point - start.point).length > Self.slop else {
                    return []
                }
                wandered = true
            }
            state = .turning(last: sample.point)
            return [.orbit(sample.point - last)]
        case .moving(let center, let spread, let started):
            guard fingers.count == 2 else { return [] }
            let now = pinch()
            if !started {
                guard (now.center - center).length + abs(now.spread - spread) / 2 > Self.slop else {
                    return []
                }
                wandered = true
                state = .moving(center: now.center, spread: now.spread, started: true)
                return []
            }
            state = .moving(center: now.center, spread: now.spread, started: true)
            return [.panZoom(
                drag: now.center - center, scale: now.spread / max(spread, 1), center: now.center)]
        case .idle, .waiting:
            return []
        }
    }

    public mutating func ended(_ sample: TouchSample) -> [TouchAction] {
        guard let i = fingers.firstIndex(where: { $0.id == sample.id }) else { return [] }
        fingers.remove(at: i)
        var actions: [TouchAction] = []
        switch state {
        case .undecided(let buffer):
            // So quick that it was over before it was seen to move.
            if (sample.point - buffer[0]).length > Self.slop {
                actions = beginStroke(buffer + [sample.point]) + [.strokeEnded]
            } else {
                actions = tap(sample)
            }
            state = .waiting
        case .stroking(_, let last):
            if sample.id == firstTouch?.id {
                actions = sample.point == last ? [.strokeEnded] : [.strokeMoved(sample.point), .strokeEnded]
                state = .waiting
            }
        case .turning(let last):
            if !wandered, let start = firstTouch, (sample.point - start.point).length > Self.slop { wandered = true }
            actions = !wandered ? tap(sample) : sample.point == last ? [] : [.orbit(sample.point - last)]
            state = .waiting
        case .moving:
            state = .waiting
        case .idle, .waiting:
            break
        }
        if fingers.isEmpty {
            if mostFingers >= 2, !wandered, let first = firstTouch,
                sample.time - first.time < Self.tapTime, actions.isEmpty
            {
                if mostFingers == 2 { actions.append(.undo) }
                if mostFingers == 3 { actions.append(.redo) }
            }
            state = .idle
            firstTouch = nil
        }
        return actions
    }

    /// The system took the touches away, for a phone call or a swipe home.
    public mutating func cancelled() -> [TouchAction] {
        defer {
            state = .idle
            fingers = []
            firstTouch = nil
            lastTap = nil
        }
        // What has come this far was meant, and a call in the middle of it shouldn't undo it.
        if case .stroking(let travel, _) = state { return [travel < Self.keepDistance ? .strokeCancelled : .strokeEnded] }
        return []
    }

    /// Call every frame, so a finger held still starts a stroke.
    public mutating func tick(time: Double) -> [TouchAction] {
        guard case .undecided(let buffer) = state, let first = firstTouch,
            time - first.time >= Self.holdTime
        else { return [] }
        return beginStroke(buffer)
    }

    private mutating func beginStroke(_ buffer: [Vec2]) -> [TouchAction] {
        var travel: Float = 0
        for (a, b) in zip(buffer, buffer.dropFirst()) { travel += (b - a).length }
        wandered = true
        lastTap = nil
        state = .stroking(travel: travel, last: buffer.last!)
        return [.strokeBegan(buffer[0])] + buffer.dropFirst().map { .strokeMoved($0) }
    }

    private mutating func tap(_ sample: TouchSample) -> [TouchAction] {
        guard let first = firstTouch, sample.time - first.time < Self.tapTime else { return [] }
        if let last = lastTap, sample.time - last.time < 0.4, (sample.point - last.point).length < 36 {
            lastTap = nil
            return [.doubleTap(sample.point)]
        }
        lastTap = sample
        return [.tap(sample.point)]
    }

    private func startMoving() -> State {
        let p = pinch()
        return .moving(center: p.center, spread: p.spread, started: false)
    }

    private func pinch() -> (center: Vec2, spread: Float) {
        guard fingers.count >= 2 else { return (fingers.first?.point ?? .zero, 1) }
        let a = fingers[0].point, b = fingers[1].point
        return ((a + b) / 2, max((a - b).length, 1))
    }
}
