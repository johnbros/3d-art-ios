import Foundation

/// An object keeps its ID for life, in every saved version and every export. That is what
/// lets an edit made in another program find its way back to the right object.
public typealias ObjectID = UUID

public struct SceneObject: Equatable, Codable, Sendable, Identifiable {
    public let id: ObjectID
    public var name: String
    /// Moves, turns and scales along with this object.
    public var parent: ObjectID?
    public var transform: Transform
    public var isVisible: Bool
    public var isLocked: Bool
    public var content: Content

    public enum Content: Equatable, Codable, Sendable {
        /// The points and faces live in the document's `meshes`, under the same ID.
        case mesh
        case drawing(Drawing)
        case light(Light)
        case camera(Lens)
        /// Only holds other objects together.
        case group
    }

    public init(
        id: ObjectID = ObjectID(), name: String, parent: ObjectID? = nil,
        transform: Transform = .identity, content: Content
    ) {
        self.id = id; self.name = name; self.parent = parent
        self.transform = transform; self.content = content
        isVisible = true
        isLocked = false
    }
}

/// Lines drawn in space. The center line and its thickness are what is kept, so a line can
/// still be edited after something solid has been made from it.
public struct Drawing: Equatable, Codable, Sendable {
    public struct Point: Equatable, Codable, Sendable {
        public var position: Vec3
        public var radius: Float

        public init(position: Vec3, radius: Float) {
            self.position = position; self.radius = radius
        }
    }

    public struct Line: Equatable, Codable, Sendable {
        public var points: [Point]
        public var color: PointColor
        public var isClosed: Bool

        public init(points: [Point], color: PointColor, isClosed: Bool = false) {
            self.points = points; self.color = color; self.isClosed = isClosed
        }
    }

    public var lines: [Line]

    public init(lines: [Line] = []) { self.lines = lines }
}

public struct Light: Equatable, Codable, Sendable {
    public enum Shape: String, Codable, Sendable { case sun, lamp, spot, panel }
    public var shape: Shape
    /// Linear red, green and blue.
    public var color: Vec3
    public var intensity: Float
    /// Bigger lights throw softer shadows.
    public var size: Float

    public init(shape: Shape, color: Vec3 = .one, intensity: Float = 1, size: Float = 0.1) {
        self.shape = shape; self.color = color; self.intensity = intensity; self.size = size
    }
}

public struct Lens: Equatable, Codable, Sendable {
    /// Vertical field of view in radians.
    public var fieldOfView: Float

    public init(fieldOfView: Float = 0.7) { self.fieldOfView = fieldOfView }
}

/// Everything in a piece of art except the points of its meshes. It is small, so undo can
/// keep whole copies of it.
public struct Scene: Equatable, Codable, Sendable {
    public var objects: [SceneObject]
    public var motion: Motion

    public init(objects: [SceneObject] = [], motion: Motion = Motion()) {
        self.objects = objects; self.motion = motion
    }

    public subscript(id: ObjectID) -> SceneObject? {
        get { objects.first { $0.id == id } }
        set {
            let i = objects.firstIndex { $0.id == id }
            switch (i, newValue) {
            case (let i?, let object?): objects[i] = object
            case (let i?, nil): objects.remove(at: i)
            case (nil, let object?): objects.append(object)
            case (nil, nil): break
            }
        }
    }

    /// An object's place in the world, with every parent applied.
    public func worldMatrix(of id: ObjectID, at time: Double? = nil) -> Mat4 {
        var result = Mat4.identity
        var next: ObjectID? = id
        // The limit ends the walk if a damaged file has a loop of parents.
        for _ in 0...objects.count {
            guard let current = next, let object = self[current] else { break }
            let transform = time.map { motion.transform(of: current, at: $0, rest: object.transform) }
                ?? object.transform
            result = transform.matrix * result
            next = object.parent
        }
        return result
    }
}

/// Movement over time.
public struct Motion: Equatable, Codable, Sendable {
    public struct Key: Equatable, Codable, Sendable {
        public var time: Double
        public var transform: Transform

        public init(time: Double, transform: Transform) {
            self.time = time; self.transform = transform
        }
    }

    /// Keys for one object, in order of time.
    public struct Track: Equatable, Codable, Sendable {
        public var object: ObjectID
        public private(set) var keys: [Key]

        public init(object: ObjectID, keys: [Key]) {
            self.object = object
            self.keys = keys.sorted { $0.time < $1.time }
        }

        /// Replaces a key already at that time.
        public mutating func set(_ key: Key) {
            keys.removeAll { $0.time == key.time }
            keys.insert(key, at: keys.firstIndex { $0.time > key.time } ?? keys.count)
        }

        /// Eases in and out between keys and holds still outside them.
        public func transform(at time: Double) -> Transform? {
            guard let first = keys.first, let last = keys.last else { return nil }
            if time <= first.time { return first.transform }
            if time >= last.time { return last.transform }
            let i = keys.firstIndex { $0.time > time }!
            let a = keys[i - 1], b = keys[i]
            let t = smoothstep(0, 1, Float((time - a.time) / (b.time - a.time)))
            return Transform(
                position: mix(a.transform.position, b.transform.position, t),
                rotation: .slerp(a.transform.rotation, b.transform.rotation, t),
                scale: mix(a.transform.scale, b.transform.scale, t))
        }
    }

    /// In seconds.
    public var duration: Double
    public var tracks: [Track]

    public init(duration: Double = 2, tracks: [Track] = []) {
        self.duration = duration; self.tracks = tracks
    }

    public func transform(of id: ObjectID, at time: Double, rest: Transform) -> Transform {
        tracks.first { $0.object == id }?.transform(at: time) ?? rest
    }
}
