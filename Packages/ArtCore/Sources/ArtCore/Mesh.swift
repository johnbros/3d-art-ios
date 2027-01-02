/// Color stored on a point, 8 bits a channel, in sRGB. The fourth channel is unused.
public typealias PointColor = SIMD4<UInt8>

/// How the surface behaves at a point, 8 bits each.
public struct PointSurface: Equatable, Sendable {
    public var roughness: UInt8
    public var metallic: UInt8
    /// 255 protects the point from every brush.
    public var mask: UInt8
    /// 255 lets light straight through, which is what glass needs.
    public var clearness: UInt8
    /// 255 shines by itself, and lights what is around it in a scene.
    public var glow: UInt8
    /// What it is made of: one of `Pattern`, by number.
    public var pattern: UInt8
    /// How big its stones, bricks or planks are. See `Pattern.size(_:)`.
    public var grain: UInt8
    /// How worn and dirty it is.
    public var wear: UInt8

    public init(
        roughness: UInt8 = 150, metallic: UInt8 = 0, mask: UInt8 = 0, clearness: UInt8 = 0, glow: UInt8 = 0, pattern: UInt8 = 0,
        grain: UInt8 = 0, wear: UInt8 = 0
    ) {
        self.roughness = roughness; self.metallic = metallic
        self.mask = mask; self.clearness = clearness; self.glow = glow
        self.pattern = pattern; self.grain = grain; self.wear = wear
    }

    public static let clay = PointSurface()
}

/// A mesh the way it is saved and exported: faces with any number of sides, and everything
/// painted on it stored per point.
///
/// Point order never changes unless the topology does, so a file that leaves the app and
/// comes back can be matched up point by point.
public struct Mesh: Equatable, Sendable {
    public var positions: [Vec3]
    /// Face `f` uses `corners[faceOffsets[f]..<faceOffsets[f + 1]]`, counter-clockwise seen
    /// from outside.
    public var faceOffsets: [UInt32]
    public var corners: [UInt32]
    public var colors: [PointColor]
    public var surfaces: [PointSurface]

    static let farthest: Float = 100_000
    static let mostTriangles = 4_000_000

    public static let clayColor = PointColor(196, 176, 160, 255)

    public init(
        positions: [Vec3], faceOffsets: [UInt32], corners: [UInt32],
        colors: [PointColor]? = nil, surfaces: [PointSurface]? = nil
    ) {
        self.positions = positions
        self.faceOffsets = faceOffsets
        self.corners = corners
        self.colors = colors ?? Array(repeating: Self.clayColor, count: positions.count)
        self.surfaces = surfaces ?? Array(repeating: .clay, count: positions.count)
    }

    public init(positions: [Vec3], faces: [[UInt32]]) {
        var offsets: [UInt32] = [0], corners: [UInt32] = []
        for face in faces {
            corners += face
            offsets.append(UInt32(corners.count))
        }
        self.init(positions: positions, faceOffsets: offsets, corners: corners)
    }

    public var faceCount: Int { max(0, faceOffsets.count - 1) }
    public var triangleCount: Int { max(0, corners.count - 2 * faceCount) }

    public func face(_ f: Int) -> ArraySlice<UInt32> {
        corners[Int(faceOffsets[f])..<Int(faceOffsets[f + 1])]
    }

    public var bounds: Bounds {
        var b = Bounds.empty
        for p in positions { b.add(p) }
        return b
    }

    /// Several meshes side by side in one, in order. Nothing is joined or removed.
    public static func gathered(_ meshes: [Mesh]) -> Mesh {
        var out = Mesh(positions: [], faceOffsets: [0], corners: [])
        for mesh in meshes {
            let firstPoint = UInt32(out.positions.count), firstCorner = UInt32(out.corners.count)
            out.positions += mesh.positions
            out.colors += mesh.colors
            out.surfaces += mesh.surfaces
            out.corners += mesh.corners.map { $0 + firstPoint }
            out.faceOffsets += mesh.faceOffsets.dropFirst().map { $0 + firstCorner }
        }
        return out
    }

    public enum Problem: Error, Equatable {
        case attributeCount, faceOffsets, faceSize, cornerOutOfRange, notFinite, tooLarge
    }

    /// Checks everything the rest of the core relies on. Anything read from disk goes
    /// through this first, because a bad index would read outside the arrays.
    public func validate() throws(Problem) {
        guard positions.count < Int(UInt32.max), corners.count < Int(UInt32.max) else {
            throw .tooLarge
        }
        guard colors.count == positions.count, surfaces.count == positions.count else {
            throw .attributeCount
        }
        guard faceOffsets.first == 0, Int(faceOffsets.last!) == corners.count else {
            throw .faceOffsets
        }
        for f in 0..<faceCount {
            guard faceOffsets[f + 1] >= faceOffsets[f] else { throw .faceOffsets }
            guard faceOffsets[f + 1] - faceOffsets[f] >= 3 else { throw .faceSize }
        }
        let count = UInt32(positions.count)
        for c in corners where c >= count { throw .cornerOutOfRange }
        guard triangleCount <= Self.mostTriangles else { throw .tooLarge }
        // Much farther out, lengths and areas no longer fit in a number.
        for p in positions where !(abs(p.x) <= Self.farthest && abs(p.y) <= Self.farthest && abs(p.z) <= Self.farthest) {
            throw .notFinite
        }
    }
}
