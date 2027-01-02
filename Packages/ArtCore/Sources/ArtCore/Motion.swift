import Foundation

/// Movement over time.
///
/// Every object that moves has a few moments, called keys, where someone placed it or posed
/// it. Everything between them is worked out.
public struct Motion: Equatable, Codable, Sendable {
    /// How an object is at one moment.
    public struct Key: Equatable, Codable, Sendable {
        public var time: Double
        public var transform: Transform
        /// How far each bone is turned from where it was put in. Those left out aren't turned.
        public var turns: [UUID: Quat]

        public init(time: Double, transform: Transform, turns: [UUID: Quat] = [:]) {
            self.time = time; self.transform = transform; self.turns = turns
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode(Double.self, forKey: .time)
            transform = try c.decode(Transform.self, forKey: .transform)
            turns = try c.decodeIfPresent([UUID: Quat].self, forKey: .turns) ?? [:]
        }
    }

    public enum Pace: String, Codable, Sendable {
        /// Starts and stops gently, and flows through what is between.
        case smooth
        /// The same speed all the way, as for a wheel.
        case steady
    }

    /// Keys for one object, in order of time.
    public struct Track: Equatable, Codable, Sendable {
        public var object: ObjectID
        public private(set) var keys: [Key]
        public var pace: Pace

        public init(object: ObjectID, keys: [Key], pace: Pace = .smooth) {
            self.object = object
            self.keys = keys.sorted { $0.time < $1.time }
            self.pace = pace
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                object: try c.decode(ObjectID.self, forKey: .object), keys: try c.decode([Key].self, forKey: .keys),
                pace: try c.decodeIfPresent(Pace.self, forKey: .pace) ?? .smooth)
        }

        /// Two moments closer than this are the same one.
        static let close = 0.02

        /// Replaces a key already at that time.
        public mutating func set(_ key: Key) {
            remove(at: key.time)
            keys.insert(key, at: keys.firstIndex { $0.time > key.time } ?? keys.count)
        }

        public mutating func remove(at time: Double) { keys.removeAll { abs($0.time - time) < Self.close } }

        public func key(at time: Double) -> Key? { keys.first { abs($0.time - time) < Self.close } }

        /// Changes every key in the same way.
        public mutating func change(_ body: (inout Key) -> Void) {
            for i in keys.indices { body(&keys[i]) }
        }

        /// How the object is at a moment. It holds still before the first key and after the last.
        public func pose(at time: Double) -> Key? {
            guard let first = keys.first, let last = keys.last else { return nil }
            if time <= first.time { return Key(time: time, transform: first.transform, turns: first.turns) }
            if time >= last.time { return Key(time: time, transform: last.transform, turns: last.turns) }
            let i = keys.firstIndex { $0.time > time }!
            let near = (max(0, i - 2)...min(keys.count - 1, i + 1)).map { keys[$0] }
            let at = Curve(times: near.map(\.time), time: time, segment: i - 1 - max(0, i - 2), isSteady: pace == .steady)
            func vector(_ part: (Key) -> Vec3) -> Vec3 {
                let v = near.map(part)
                return Vec3(at(v.map(\.x)), at(v.map(\.y)), at(v.map(\.z)))
            }
            func turn(_ part: (Key) -> Quat) -> Quat {
                // The same turn can be written two ways. The short way round needs them alike.
                var q = near.map(part)
                for k in q.indices.dropFirst() where q[k].dot(q[k - 1]) < 0 {
                    q[k] = Quat(x: -q[k].x, y: -q[k].y, z: -q[k].z, w: -q[k].w)
                }
                if pace == .steady { return .slerp(q[at.segment], q[at.segment + 1], at.share) }
                return Quat(x: at(q.map(\.x)), y: at(q.map(\.y)), z: at(q.map(\.z)), w: at(q.map(\.w))).normalized
            }
            var result = Key(time: time, transform: Transform(
                position: vector(\.transform.position), rotation: turn(\.transform.rotation), scale: vector(\.transform.scale)))
            for bone in Set(near.flatMap(\.turns.keys)) { result.turns[bone] = turn { $0.turns[bone] ?? .identity } }
            return result
        }

        public func transform(at time: Double) -> Transform? { pose(at: time)?.transform }
    }

    /// A curve through a few values that never swings past them: it eases to a stop where the
    /// values turn back, and flows on where they don't.
    private struct Curve {
        var times: [Double]
        var segment: Int
        var share: Float
        private var length: Float
        private var isSteady: Bool

        init(times: [Double], time: Double, segment: Int, isSteady: Bool) {
            self.times = times; self.segment = segment; self.isSteady = isSteady
            length = Float(times[segment + 1] - times[segment])
            share = Float(time - times[segment]) / max(length, 1e-6)
        }

        func callAsFunction(_ v: [Float]) -> Float {
            let a = v[segment], b = v[segment + 1]
            if isSteady { return a + (b - a) * share }
            func slope(_ k: Int) -> Float { (v[k + 1] - v[k]) / max(Float(times[k + 1] - times[k]), 1e-6) }
            func tangent(_ k: Int) -> Float {
                guard k > 0, k < v.count - 1 else { return 0 }
                let before = slope(k - 1), after = slope(k)
                // Halfway between the two, and no steeper than either allows.
                return before * after <= 0 ? 0 : 2 * before * after / (before + after)
            }
            let t = share, t2 = t * t, t3 = t2 * t
            return a * (2 * t3 - 3 * t2 + 1) + tangent(segment) * length * (t3 - 2 * t2 + t)
                + b * (3 * t2 - 2 * t3) + tangent(segment + 1) * length * (t3 - t2)
        }
    }

    /// In seconds.
    public var duration: Double
    public var tracks: [Track]

    public static let durations: ClosedRange<Double> = 1...10

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let seconds = try c.decode(Double.self, forKey: .duration)
        // A damaged file must not make time stand still.
        duration = seconds.isFinite ? max(0.1, seconds) : 2
        tracks = try c.decode([Track].self, forKey: .tracks)
    }

    public init(duration: Double = 2, tracks: [Track] = []) {
        self.duration = duration; self.tracks = tracks
    }

    public var isEmpty: Bool { tracks.allSatisfy(\.keys.isEmpty) }
    /// Whether there is anything to play. One pose alone only holds still.
    public var moves: Bool { tracks.contains { $0.keys.count > 1 } }

    public subscript(id: ObjectID) -> Track? {
        get { tracks.first { $0.object == id } }
        set {
            tracks.removeAll { $0.object == id }
            if let newValue, !newValue.keys.isEmpty { tracks.append(newValue) }
        }
    }

    public func transform(of id: ObjectID, at time: Double, rest: Transform) -> Transform {
        self[id]?.transform(at: time) ?? rest
    }
}

/// Bones inside a shape. Each turns about its head and takes along what hangs on it.
public struct Skeleton: Equatable, Codable, Sendable {
    public struct Bone: Equatable, Codable, Sendable, Identifiable {
        public var id: UUID
        public var parent: UUID?
        /// Where it starts and ends before anything is posed, in the shape's own space.
        public var head, tail: Vec3
        /// The one just like it on the other side.
        public var twin: UUID?
        /// How far it is turned now.
        public var turn: Quat

        public init(id: UUID = UUID(), parent: UUID? = nil, head: Vec3, tail: Vec3, twin: UUID? = nil, turn: Quat = .identity) {
            self.id = id; self.parent = parent; self.head = head; self.tail = tail; self.twin = twin; self.turn = turn
        }
    }

    /// Parents always come before what hangs on them.
    public var bones: [Bone]

    public static let limit = 64

    public init(bones: [Bone] = []) { self.bones = bones }

    public subscript(id: UUID) -> Bone? {
        get { bones.first { $0.id == id } }
        set {
            guard let i = bones.firstIndex(where: { $0.id == id }) else { return }
            if let newValue { bones[i] = newValue } else { bones.remove(at: i) }
        }
    }

    /// Takes a bone away with everything that hangs on it.
    public mutating func remove(_ id: UUID) {
        var gone: Set = [id]
        for b in bones { if let p = b.parent, gone.contains(p) { gone.insert(b.id) } }
        bones.removeAll { gone.contains($0.id) }
        for i in bones.indices { if let t = bones[i].twin, gone.contains(t) { bones[i].twin = nil } }
    }

    /// Where each bone takes what belongs to it, in the order of `bones`.
    public var matrices: [Mat4] {
        var result: [Mat4] = []
        var index: [UUID: Int] = [:]
        for (i, b) in bones.enumerated() {
            let about = Transform(position: b.head, rotation: b.turn).matrix * Transform(position: b.head * -1).matrix
            result.append(b.parent.flatMap { index[$0] }.map { result[$0] * about } ?? about)
            index[b.id] = i
        }
        return result
    }

    public var turns: [UUID: Quat] {
        get { Dictionary(uniqueKeysWithValues: bones.filter { $0.turn != .identity }.map { ($0.id, $0.turn) }) }
        set { for i in bones.indices { bones[i].turn = newValue[bones[i].id] ?? .identity } }
    }

    /// The same bones with nothing posed.
    public var atRest: Skeleton {
        var s = self
        s.turns = [:]
        return s
    }
}

extension Scene {
    /// Brings everything else about an object along when its points are about to be made this
    /// much larger, so that it looks the same.
    mutating func movePoints(of id: ObjectID, by s: Vec3) {
        guard var object = self[id] else { return }
        object.transform.scale = object.transform.scale / s
        object.arch = object.arch?.scaled(by: s)
        object.filling = object.filling?.moved(by: Mat4(Vec4(1 / s.x, 0, 0, 0), Vec4(0, 1 / s.y, 0, 0), Vec4(0, 0, 1 / s.z, 0), Vec4(0, 0, 0, 1)))
        if let bones = object.skeleton?.bones.indices {
            for i in bones {
                object.skeleton!.bones[i].head = object.skeleton!.bones[i].head * s
                object.skeleton!.bones[i].tail = object.skeleton!.bones[i].tail * s
            }
        }
        self[id] = object
        motion[id]?.change { $0.transform.scale = $0.transform.scale / s }
    }

    /// Puts the twin's side in the object's own place, for when the twin is the one to keep.
    mutating func swapSides(of id: ObjectID) {
        func flip(_ q: Quat) -> Quat { Quat(x: q.x, y: -q.y, z: -q.z, w: q.w) }
        func flip(_ t: Transform) -> Transform {
            Transform(position: t.position.mirroredX, rotation: flip(t.rotation), scale: t.scale)
        }
        guard var object = self[id] else { return }
        object.transform = flip(object.transform)
        object.arch = object.arch?.mirroredX
        object.filling = object.filling?.moved(by: .mirrorX)
        if let bones = object.skeleton?.bones.indices {
            for i in bones {
                object.skeleton!.bones[i].head = object.skeleton!.bones[i].head.mirroredX
                object.skeleton!.bones[i].tail = object.skeleton!.bones[i].tail.mirroredX
                object.skeleton!.bones[i].turn = flip(object.skeleton!.bones[i].turn)
            }
        }
        self[id] = object
        motion[id]?.change { key in
            key.transform = flip(key.transform)
            key.turns = key.turns.mapValues(flip)
        }
    }

    /// The bones and the motion that an object would have if its points were put where they are
    /// in the world, for something new that is made out of it. Nil when it has neither, or has a
    /// twin, which would need them too.
    func carried(from id: ObjectID) -> (skeleton: Skeleton?, track: Motion.Track?)? {
        guard let object = self[id], object.parent == nil, !isPair(id), object.skeleton != nil || motion[id] != nil else { return nil }
        let start = motion[id]?.keys.first?.transform ?? object.transform, r = start.rotation, back = r.inverse
        func turned(_ q: Quat) -> Quat { (r * q * back).normalized }
        var skeleton = object.skeleton?.atRest
        for i in skeleton?.bones.indices ?? 0..<0 {
            skeleton!.bones[i].head = start.matrix.transformPoint(skeleton!.bones[i].head)
            skeleton!.bones[i].tail = start.matrix.transformPoint(skeleton!.bones[i].tail)
        }
        guard var track = motion[id] else { return (skeleton, nil) }
        let isStraight = abs(abs(r.w) - 1) < 1e-4
        track.change { key in
            let turn = (key.transform.rotation * back).normalized
            var grown = key.transform.scale / start.scale
            // Sizes go along an object's own directions, which the new one doesn't have.
            if !isStraight { grown = Vec3(repeating: (grown.x + grown.y + grown.z) / 3) }
            key.transform = Transform(
                position: key.transform.position - turn.rotate(start.position * grown), rotation: turn, scale: grown)
            key.turns = key.turns.mapValues(turned)
        }
        return (skeleton, track)
    }

    /// Places and poses everything as it is at a moment.
    public func posed(at time: Double) -> Scene {
        var scene = self
        for i in scene.objects.indices where scene.objects[i].skeleton != nil { scene.objects[i].skeleton!.turns = [:] }
        for track in motion.tracks {
            guard let pose = track.pose(at: time), let i = scene.objects.firstIndex(where: { $0.id == track.object })
            else { continue }
            scene.objects[i].transform = pose.transform
            scene.objects[i].skeleton?.turns = pose.turns
        }
        return scene
    }

    /// Brings the motion along after things were changed outside of animating: what was moved
    /// makes its whole way from the new place, and what was deleted is forgotten.
    func followed() -> Scene {
        guard !motion.isEmpty else { return self }
        var scene = self
        scene.motion.tracks.removeAll { self[$0.object] == nil }
        for i in scene.motion.tracks.indices {
            guard let to = self[scene.motion.tracks[i].object]?.transform, let from = scene.motion.tracks[i].keys.first?.transform,
                to != from
            else { continue }
            let q = (to.rotation * from.rotation.inverse).normalized
            func share(_ a: Float, _ b: Float) -> Float { abs(b) > 1e-9 ? a / b : 1 }
            let grown = Vec3(
                share(to.scale.x, from.scale.x), share(to.scale.y, from.scale.y), share(to.scale.z, from.scale.z))
            var isFirst = true
            scene.motion.tracks[i].change { key in
                defer { isFirst = false }
                key.transform = isFirst ? to : Transform(
                    position: to.position + q.rotate(key.transform.position - from.position),
                    rotation: (q * key.transform.rotation).normalized, scale: key.transform.scale * grown)
            }
        }
        return scene
    }

    /// As everything is for working on its shape: where it starts, with no bone turned.
    public var atRest: Scene {
        var scene = posed(at: 0)
        for i in scene.objects.indices { scene.objects[i].skeleton?.turns = [:] }
        return scene
    }
}
