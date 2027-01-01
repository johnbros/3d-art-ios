import Foundation

/// Writes a scene as USD text, the format Blender, Messages and most 3D programs share.
///
/// The app turns the text into USD's compact form before sending it. Keeping the writing
/// here, in plain Swift, means it can be checked against the standard USD tools without a
/// phone.
public enum USDWriter {
    /// One object as it appears in one place.
    public struct Part: Sendable {
        public var id: ObjectID
        public var name: String
        public var isTwin: Bool
        public var matrix: Mat4
        public var mesh: SculptMesh.Snapshot
    }

    /// Everything that shows, ready to be written on another thread.
    public static func parts(of document: ArtDocument) -> [Part] {
        document.scene.objects.filter(\.isVisible).flatMap { object -> [Part] in
            guard let mesh = document.meshes[object.id] else { return [] }
            let snapshot = mesh.snapshot()
            return document.scene.places(of: object.id).enumerated().map { i, matrix in
                Part(id: object.id, name: object.name, isTwin: i == 1, matrix: matrix, mesh: snapshot)
            }
        }
    }

    /// Everything in a piece as one mesh, for placing it in another.
    public static func gathered(_ parts: [Part]) -> Mesh {
        .gathered(parts.map { $0.mesh.makeMesh().transformed(by: $0.matrix) })
    }

    /// Size in the real world of one unit here. A new shape is two units tall, so it stands
    /// about as tall as a coffee mug when placed on a table.
    public static let metersPerUnit = 0.06

    /// A single model standing on the ground, for sending to people.
    public static func model(_ parts: [Part], name: String) -> Data {
        var box = Bounds.empty
        var baked: [(Part, Mesh)] = []
        for part in parts {
            let mesh = part.mesh.makeMesh().transformed(by: part.matrix)
            box.add(mesh.bounds)
            baked.append((part, mesh))
        }
        let foot = Vec3(box.center.x, box.isEmpty ? 0 : box.min.y, box.center.z)

        var out = Text()
        out.add("""
            #usda 1.0
            (
                defaultPrim = "Art"
                metersPerUnit = \(metersPerUnit)
                upAxis = "Y"
            )

            def Xform "Art" (
                kind = "component"
                displayName = \(quoted(name))
            )
            {

            """)
        var names = Names()
        var materials: [PointColor: String] = [:]
        for (part, mesh) in baked {
            let color = mesh.colors.first ?? Mesh.clayColor
            let material = materials[color] ?? "Surface\(materials.count + 1)"
            materials[color] = material
            out.add("    def Mesh \"\(names.make(part.name + (part.isTwin ? " mirrored" : "")))\" (\n")
            out.add("        prepend apiSchemas = [\"MaterialBindingAPI\"]\n        displayName = \(quoted(part.name))\n    )\n    {\n")
            write(mesh, movedBy: foot * -1, to: &out)
            out.add("        rel material:binding = </Art/Materials/\(material)>\n    }\n\n")
        }
        out.add("    def Scope \"Materials\"\n    {\n")
        for (color, material) in materials.sorted(by: { $0.value < $1.value }) {
            let c = linear(color)
            out.add("""
                        def Material "\(material)"
                        {
                            token outputs:surface.connect = </Art/Materials/\(material)/Shader.outputs:surface>

                            def Shader "Shader"
                            {
                                uniform token info:id = "UsdPreviewSurface"
                                color3f inputs:diffuseColor = (\(c.x), \(c.y), \(c.z))
                                float inputs:metallic = 0
                                float inputs:roughness = 0.55
                                token outputs:surface
                            }
                        }

                """)
        }
        out.add("    }\n}\n")
        return Data(out.bytes)
    }

    private static func write(_ mesh: Mesh, movedBy move: Vec3, to out: inout Text) {
        let b = mesh.bounds
        out.add("        uniform token subdivisionScheme = \"none\"\n        float3[] extent = [")
        out.add(b.min + move); out.add(", "); out.add(b.max + move)
        out.add("]\n        int[] faceVertexCounts = [")
        for f in 0..<mesh.faceCount {
            if f > 0 { out.add(",") }
            out.add(Int(mesh.faceOffsets[f + 1] - mesh.faceOffsets[f]))
        }
        out.add("]\n        int[] faceVertexIndices = [")
        for (i, c) in mesh.corners.enumerated() {
            if i > 0 { out.add(",") }
            out.add(Int(c))
        }
        out.add("]\n        point3f[] points = [")
        for (i, p) in mesh.positions.enumerated() {
            if i > 0 { out.add(",") }
            out.add(p + move)
        }
        out.add("]\n        normal3f[] normals = [")
        for (i, n) in mesh.smoothNormals().enumerated() {
            if i > 0 { out.add(",") }
            out.add(n)
        }
        out.add("] (\n            interpolation = \"vertex\"\n        )\n")
    }

    static func linear(_ c: PointColor) -> Vec3 {
        func channel(_ v: UInt8) -> Float {
            let s = Float(v) / 255
            return s <= 0.04045 ? s / 12.92 : Float(Foundation.pow(Double((s + 0.055) / 1.055), 2.4))
        }
        return Vec3(channel(c.x), channel(c.y), channel(c.z))
    }

    static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars where c.value >= 32 {
            if c == "\"" || c == "\\" { out += "\\" }
            out.unicodeScalars.append(c)
        }
        return out + "\""
    }

    /// USD allows only letters, digits and underscores in a name, and no repeats.
    struct Names {
        /// The writer keeps one name for itself.
        private var taken: Set = ["Materials"]

        mutating func make(_ wish: String) -> String {
            var name = String(wish.unicodeScalars.map { c -> Character in
                (c.isASCII && (c.properties.isAlphabetic || c.properties.numericType != nil)) ? Character(c) : "_"
            })
            if name.isEmpty || name.first!.isNumber { name = "_" + name }
            var free = name, n = 2
            while !taken.insert(free).inserted { free = "\(name)_\(n)"; n += 1 }
            return free
        }
    }

    /// Text built as bytes. Numbers are most of a file, so they are written directly.
    struct Text {
        private(set) var bytes: [UInt8] = []

        mutating func add(_ s: String) { bytes.append(contentsOf: s.utf8) }

        mutating func add(_ p: Vec3) {
            bytes.append(UInt8(ascii: "("))
            add(p.x); bytes.append(UInt8(ascii: ",")); add(p.y); bytes.append(UInt8(ascii: ",")); add(p.z)
            bytes.append(UInt8(ascii: ")"))
        }

        mutating func add(_ v: Int) {
            guard v > 0 else {
                if v < 0 { bytes.append(UInt8(ascii: "-")); add(-v) } else { bytes.append(UInt8(ascii: "0")) }
                return
            }
            let start = bytes.count
            var v = v
            while v > 0 { bytes.append(UInt8(ascii: "0") + UInt8(v % 10)); v /= 10 }
            bytes[start...].reverse()
        }

        /// Millionths are finer than anything a model this size can show.
        mutating func add(_ v: Float) {
            guard abs(v) < 1_000_000 else { return add("\(v)") }
            let whole = Int((Double(v) * 1_000_000).rounded())
            if whole < 0 { bytes.append(UInt8(ascii: "-")) }
            let size = abs(whole)
            add(size / 1_000_000)
            var rest = size % 1_000_000
            guard rest > 0 else { return }
            bytes.append(UInt8(ascii: "."))
            var unit = 100_000
            while rest > 0 {
                bytes.append(UInt8(ascii: "0") + UInt8(rest / unit))
                rest %= unit; unit /= 10
            }
        }
    }
}

extension Mesh {
    public func smoothNormals() -> [Vec3] {
        var sums = [Vec3](repeating: .zero, count: positions.count)
        for f in 0..<faceCount {
            let c = face(f), a = positions[Int(c.first!)]
            for k in c.indices.dropFirst().dropLast() {
                let n = (positions[Int(c[k])] - a).cross(positions[Int(c[k + 1])] - a)
                sums[Int(c.first!)] += n; sums[Int(c[k])] += n; sums[Int(c[k + 1])] += n
            }
        }
        return sums.map { $0.normalized() }
    }
}

/// Packs files the way a USDZ needs them: a zip with nothing squeezed, where each file starts
/// at a multiple of 64 bytes so it can be read in place.
public enum USDZ {
    public static func package(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        func put(_ v: UInt16, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for (name, data) in files {
            let start = out.count, sum = Checksum.crc32(data), title = Data(name.utf8)
            // An extra field takes up the slack. It needs four bytes for its own header.
            var slack = (64 - (start + 30 + title.count) % 64) % 64
            if slack > 0, slack < 4 { slack += 64 }
            func common(_ d: inout Data) {
                put(UInt16(20), &d); put(UInt16(0), &d); put(UInt16(0), &d)
                // The first day a zip can say, so the same art always makes the same file.
                put(UInt16(0), &d); put(UInt16(0x21), &d)
                put(sum, &d); put(UInt32(data.count), &d); put(UInt32(data.count), &d)
                put(UInt16(title.count), &d)
            }
            put(UInt32(0x0403_4b50), &out); common(&out); put(UInt16(slack), &out)
            out.append(title)
            if slack > 0 {
                put(UInt16(0x1986), &out); put(UInt16(slack - 4), &out)
                out.append(Data(count: slack - 4))
            }
            out.append(data)
            put(UInt32(0x0201_4b50), &directory); put(UInt16(20), &directory); common(&directory)
            put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt16(0), &directory)
            put(UInt16(0), &directory); put(UInt32(0), &directory); put(UInt32(start), &directory)
            directory.append(title)
        }
        let start = out.count
        out.append(directory)
        put(UInt32(0x0605_4b50), &out); put(UInt16(0), &out); put(UInt16(0), &out)
        put(UInt16(files.count), &out); put(UInt16(files.count), &out)
        put(UInt32(directory.count), &out); put(UInt32(start), &out); put(UInt16(0), &out)
        return out
    }
}
