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
        /// Which of a row or a ring.
        public var copy = 0
        public var matrix: Mat4
        public var mesh: SculptMesh.Snapshot
        public var moves: Moves?
    }

    /// How a part moves over time.
    public struct Moves: Sendable {
        /// Where it is at every frame, the twin where the twin is.
        var matrices: [Mat4]
        var bones: (skeleton: Skeleton, skin: BoneSkin, turns: [[UUID: Quat]])?
    }

    static let framesPerSecond = 30

    /// Everything that shows, ready to be written on another thread.
    ///
    /// - Parameter skins: for what has bones. Without one it is written as it stands.
    public static func parts(of document: ArtDocument, skins: [ObjectID: BoneSkin] = [:]) -> [Part] {
        let scene = document.scene.atRest
        let frames = scene.motion.isEmpty ? 0 : Int((scene.motion.duration * Double(framesPerSecond)).rounded())
        let times = (0...frames).map { Double($0) / Double(framesPerSecond) }
        // What an object hangs on can move it too.
        func isMoving(_ object: SceneObject) -> Bool {
            var next: SceneObject? = object
            // The limit ends the walk if a damaged file has a loop of parents.
            for _ in 0...scene.objects.count {
                guard let object = next else { return false }
                if scene.motion[object.id] != nil { return true }
                next = object.parent.flatMap { scene[$0] }
            }
            return false
        }
        return scene.objects.filter { $0.isVisible && $0.light == nil }.flatMap { object -> [Part] in
            guard let mesh = document.meshes[object.id] else { return [] }
            let snapshot = mesh.snapshot()
            // Where each is at every frame, in the same order.
            let ways = frames > 0 && isMoving(object) ? times.map { scene.placings(of: object.id, at: $0) } : []
            return scene.placings(of: object.id).enumerated().map { i, place in
                var part = Part(
                    id: object.id, name: object.name + (place.copy == 0 ? "" : " \(place.copy + 1)"), isTwin: place.isTwin, copy: place.copy,
                    matrix: place.matrix, mesh: snapshot)
                if frames > 0, isMoving(object) {
                    part.moves = Moves(matrices: ways.map { $0[i].matrix })
                    if let skeleton = object.skeleton, let skin = skins[object.id] {
                        part.moves!.bones = (skeleton, skin, times.map { scene.motion[object.id]?.pose(at: $0)?.turns ?? [:] })
                    }
                }
                return part
            }
        }
    }

    /// Everything in a piece as one mesh, for placing it in another.
    public static func gathered(_ parts: [Part]) -> Mesh {
        .gathered(parts.map { $0.mesh.makeMesh().transformed(by: $0.matrix) })
    }

    /// The same as it is posed where its motion begins, bends and all. Slow when it has bones.
    public static func gatheredAsPosed(_ document: ArtDocument) -> Mesh? {
        let parts = parts(of: document), posed = document.scene.posed(at: 0)
        guard !parts.isEmpty else { return nil }
        return .gathered(parts.map { part in
            var mesh = part.mesh.makeMesh()
            if let bones = posed[part.id]?.skeleton, !bones.turns.isEmpty {
                let weights = BoneSkin(part.mesh, bones.atRest).saved(part.mesh), matrices = bones.matrices
                for i in mesh.positions.indices { mesh.positions[i] = weights[i].move(mesh.positions[i], by: matrices) }
            }
            return mesh.transformed(by: part.matrix)
        })
    }

    /// Size in the real world of one unit here. A new shape is two units tall, so it stands
    /// about as tall as a coffee mug when placed on a table.
    public static let metersPerUnit = 0.06

    /// A model as text, with the picture it is painted with, if it needs one.
    public struct Model: Sendable {
        public var text: Data
        public var paint: Pixels?
        /// What the text calls the picture.
        public static let paintName = "textures/paint.png"
    }

    /// What a face is made of. Everything with the same one shares a material.
    private struct Material: Hashable {
        /// Nil when the color comes from the picture.
        var color: PointColor?
        var finish: Finish
    }

    /// A single model standing on the ground, for sending to people.
    public static func model(_ parts: [Part], name: String) -> Model {
        var box = Bounds.empty
        var baked: [(part: Part, mesh: Mesh, isPlain: Bool)] = []
        for part in parts {
            let raw = part.mesh.makeMesh(), placed = raw.transformed(by: part.matrix)
            box.add(placed.bounds)
            // What moves is written in its own space. A twin is turned inside out here, because
            // not every program does that by itself.
            let mesh = part.moves == nil ? placed : part.isTwin ? raw.transformed(by: .mirrorX) : raw
            let isPlain = mesh.hasPlainFaces
            // A picture has room for four corners a face.
            baked.append((part, isPlain ? mesh : mesh.withSmallFaces(), isPlain))
        }
        let foot = Vec3(box.center.x, box.isEmpty ? 0 : box.min.y, box.center.z)
        let painted = baked.filter { !$0.isPlain }.reduce(0) { $0 + $1.mesh.faceCount }
        var atlas = painted > 0 ? PaintAtlas(faces: painted) : nil

        var out = Text()
        let frames = parts.compactMap { $0.moves?.matrices.count }.max() ?? 0
        let clock = frames == 0 ? "" : """

                startTimeCode = 0
                endTimeCode = \(frames - 1)
                timeCodesPerSecond = \(framesPerSecond)
                framesPerSecond = \(framesPerSecond)
            """
        out.add("""
            #usda 1.0
            (
                defaultPrim = "Art"
                metersPerUnit = \(metersPerUnit)
                upAxis = "Y"\(clock)
            )

            def Xform "Art" (
                kind = "component"
                displayName = \(quoted(name))
            )
            {

            """)
        var names = Names()
        var materials: [Material: String] = [:], order: [Material] = []
        for (part, mesh, isPlain) in baked {
            var groups: [Material: Int] = [:], list: [Material] = []
            let owner = (0..<mesh.faceCount).map { f -> Int in
                let v = Int(mesh.face(f).first!)
                let m = Material(color: isPlain ? mesh.colors[v] : nil, finish: Finish(mesh.surfaces[v]))
                if let known = groups[m] { return known }
                groups[m] = list.count
                list.append(m)
                return list.count - 1
            }
            if list.isEmpty { list = [Material(color: Mesh.clayColor, finish: .clay)] }
            for m in list where materials[m] == nil {
                materials[m] = "Surface\(materials.count + 1)"
                order.append(m)
            }
            let called = names.make(part.name + (part.isTwin ? " mirrored" : ""))
            if let moves = part.moves {
                let path = "/Art/\(called)"
                out.add("    def \(moves.bones == nil ? "Xform" : "SkelRoot") \"\(called)\" (\n        displayName = \(quoted(part.name))\n    )\n    {\n")
                out.add("        matrix4d xformOp:transform.timeSamples = {\n")
                let move = Transform(position: foot * -1).matrix
                for (i, m) in moves.matrices.enumerated() {
                    out.add("            \(i): ")
                    out.add(move * m * (part.isTwin ? .mirrorX : .identity))
                    out.add(",\n")
                }
                out.add("        }\n        uniform token[] xformOpOrder = [\"xformOp:transform\"]\n")
                if let bones = moves.bones { write(bones.skeleton, turns: bones.turns, isTwin: part.isTwin, at: path, to: &out) }
            }
            out.add("    def Mesh \"\(part.moves == nil ? called : "Shape")\" (\n")
            let skins = part.moves?.bones != nil
            out.add("        prepend apiSchemas = [\"MaterialBindingAPI\"\(skins ? ", \"SkelBindingAPI\"" : "")]\n        displayName = \(quoted(part.name))\n    )\n    {\n")
            write(mesh, movedBy: part.moves == nil ? foot * -1 : .zero, to: &out)
            if let bones = part.moves?.bones {
                write(bones.skin.saved(part.mesh), to: &out)
                out.add("        rel skel:skeleton = </Art/\(called)/Bones>\n")
            }
            if !isPlain { atlas!.add(mesh, to: &out) }
            if list.count == 1 {
                out.add("        rel material:binding = </Art/Materials/\(materials[list[0]]!)>\n")
            } else {
                // One surface for each material, and a list of the faces it covers.
                var faces = [[Int]](repeating: [], count: list.count)
                for (f, o) in owner.enumerated() { faces[o].append(f) }
                out.add("        uniform token subsetFamily:materialBind:familyType = \"partition\"\n")
                for (i, m) in list.enumerated() {
                    out.add("        def GeomSubset \"Color\(i + 1)\" (\n            prepend apiSchemas = [\"MaterialBindingAPI\"]\n        )\n        {\n")
                    out.add("            uniform token elementType = \"face\"\n            uniform token familyName = \"materialBind\"\n            int[] indices = [")
                    for (k, f) in faces[i].enumerated() {
                        if k > 0 { out.add(",") }
                        out.add(f)
                    }
                    out.add("]\n            rel material:binding = </Art/Materials/\(materials[m]!)>\n        }\n")
                }
            }
            out.add(part.moves == nil ? "    }\n\n" : "    }\n    }\n\n")
        }
        out.add("    def Scope \"Materials\"\n    {\n")
        for m in order { write(m, named: materials[m]!, to: &out) }
        out.add("    }\n}\n")
        return Model(text: Data(out.bytes), paint: atlas?.pixels)
    }

    /// Bones with their turns at every frame. Each joint stands where its bone starts.
    private static func write(
        _ skeleton: Skeleton, turns: [[UUID: Quat]], isTwin: Bool, at path: String, to out: inout Text
    ) {
        func side(_ p: Vec3) -> Vec3 { isTwin ? p.mirroredX : p }
        var names: [UUID: String] = [:]
        for (i, b) in skeleton.bones.enumerated() {
            names[b.id] = (b.parent.flatMap { names[$0] }.map { $0 + "/" } ?? "") + "Bone\(i + 1)"
        }
        let joints = "uniform token[] joints = [" + skeleton.bones.map { "\"\(names[$0.id]!)\"" }.joined(separator: ", ") + "]\n"
        let steps = skeleton.bones.map { b in side(b.head - (b.parent.flatMap { skeleton[$0]?.head } ?? .zero)) }
        func list<T>(_ name: String, _ items: [T], _ add: (inout Text, T) -> Void) {
            out.add(name)
            for (i, item) in items.enumerated() {
                if i > 0 { out.add(", ") }
                add(&out, item)
            }
            out.add("]")
        }
        out.add("        def Skeleton \"Bones\" (\n            prepend apiSchemas = [\"SkelBindingAPI\"]\n        )\n        {\n            \(joints)")
        list("            uniform matrix4d[] bindTransforms = [", skeleton.bones) { $0.add(Transform(position: side($1.head)).matrix) }
        list("\n            uniform matrix4d[] restTransforms = [", steps) { $0.add(Transform(position: $1).matrix) }
        out.add("\n            rel skel:animationSource = <\(path)/Bones/Moves>\n\n            def SkelAnimation \"Moves\"\n            {\n                \(joints)")
        list("                float3[] translations = [", steps) { $0.add($1) }
        list("\n                half3[] scales = [", steps) { out, _ in out.add("(1,1,1)") }
        out.add("\n                quatf[] rotations.timeSamples = {\n")
        for (i, now) in turns.enumerated() {
            list("                    \(i): [", skeleton.bones) { out, b in
                let q = now[b.id] ?? .identity
                out.add("("); out.add(q.w); out.add(", "); out.add(q.x); out.add(", ")
                out.add(isTwin ? -q.y : q.y); out.add(", "); out.add(isTwin ? -q.z : q.z); out.add(")")
            }
            out.add(",\n")
        }
        out.add("                }\n            }\n        }\n\n")
    }

    private static func write(_ weights: [BoneSkin.Weights], to out: inout Text) {
        out.add("        int[] primvars:skel:jointIndices = [")
        for (i, w) in weights.enumerated() {
            for k in 0..<4 { if i + k > 0 { out.add(",") }; out.add(Int(w.bones[k])) }
        }
        out.add("] (\n            elementSize = 4\n            interpolation = \"vertex\"\n        )\n        float[] primvars:skel:jointWeights = [")
        for (i, w) in weights.enumerated() {
            for k in 0..<4 { if i + k > 0 { out.add(",") }; out.add(w.share(k)) }
        }
        out.add("] (\n            elementSize = 4\n            interpolation = \"vertex\"\n        )\n")
        out.add("        matrix4d primvars:skel:geomBindTransform = ( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, 0, 1) )\n")
    }

    /// What shines by itself does so in its own color.
    private static func emission(_ m: Material) -> String {
        guard m.finish == .glow else { return " = (0, 0, 0)" }
        guard let color = m.color else { return " = (0.9, 0.7, 0.4)" }
        let c = linear(color)
        return " = (\(c.x), \(c.y), \(c.z))"
    }

    private static func write(_ m: Material, named name: String, to out: inout Text) {
        let path = "/Art/Materials/\(name)", s = m.finish.surface
        out.add("""
                    def Material "\(name)"
                    {
                        token outputs:surface.connect = <\(path)/Shader.outputs:surface>

                        def Shader "Shader"
                        {
                            uniform token info:id = "UsdPreviewSurface"

            """)
        if let color = m.color {
            let c = linear(color)
            out.add("                color3f inputs:diffuseColor = (\(c.x), \(c.y), \(c.z))\n")
        } else {
            out.add("                color3f inputs:diffuseColor.connect = <\(path)/Paint.outputs:rgb>\n")
        }
        out.add("""
                            float inputs:metallic = \(Float(s.metallic) / 255)
                            float inputs:roughness = \(max(0.05, Float(s.roughness) / 255))
                            color3f inputs:emissiveColor\(emission(m))
                            float inputs:opacity = \(1 - Float(s.clearness) / 255 * 0.8)
                            token outputs:surface
                        }

            """)
        if m.color == nil {
            out.add("""

                        def Shader "Place"
                        {
                            uniform token info:id = "UsdPrimvarReader_float2"
                            string inputs:varname = "st"
                            float2 outputs:result
                        }

                        def Shader "Paint"
                        {
                            uniform token info:id = "UsdUVTexture"
                            asset inputs:file = @\(Model.paintName)@
                            token inputs:sourceColorSpace = "sRGB"
                            float2 inputs:st.connect = <\(path)/Place.outputs:result>
                            token inputs:wrapS = "clamp"
                            token inputs:wrapT = "clamp"
                            float3 outputs:rgb
                        }

                """)
        }
        out.add("        }\n\n")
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

        /// USD writes the directions as rows.
        mutating func add(_ m: Mat4) {
            add("( ")
            for (i, c) in [m.c0, m.c1, m.c2, m.c3].enumerated() {
                if i > 0 { add(", ") }
                bytes.append(UInt8(ascii: "("))
                for k in 0..<4 { if k > 0 { bytes.append(UInt8(ascii: ",")) }; add(c[k]) }
                bytes.append(UInt8(ascii: ")"))
            }
            add(" )")
        }

        mutating func add(_ p: Vec2) {
            bytes.append(UInt8(ascii: "("))
            add(p.x); bytes.append(UInt8(ascii: ",")); add(p.y)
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

/// A picture in memory: four bytes for each dot, from the top left.
public struct Pixels: Sendable {
    public var width: Int
    public var height: Int
    public var bytes: [UInt8]

    /// As a PNG with nothing squeezed. The app makes smaller ones, and tests can use this.
    func png() -> Data {
        func chunk(_ kind: String, _ body: Data) -> Data {
            func number(_ v: Int) -> Data { Data([UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
            let named = Data(kind.utf8) + body
            return number(body.count) + named + number(Int(Checksum.crc32(named)))
        }
        func big(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        var raw: [UInt8] = []
        raw.reserveCapacity((width * 4 + 1) * height)
        for y in 0..<height {
            raw.append(0)
            raw += bytes[y * width * 4..<(y + 1) * width * 4]
        }
        var body = Data([0x78, 0x01])
        var a: UInt32 = 1, b: UInt32 = 0
        for v in raw { a = (a + UInt32(v)) % 65521; b = (b + a) % 65521 }
        var at = 0
        while at < raw.count {
            let n = min(65535, raw.count - at)
            body.append(contentsOf: [at + n == raw.count ? 1 : 0, UInt8(n & 255), UInt8(n >> 8), UInt8(~n & 255), UInt8(~n >> 8 & 255)])
            body.append(contentsOf: raw[at..<at + n])
            at += n
        }
        body.append(contentsOf: big(Int(b << 16 | a)))
        return Data([137, 80, 78, 71, 13, 10, 26, 10])
            + chunk("IHDR", Data(big(width) + big(height) + [8, 6, 0, 0, 0])) + chunk("IDAT", body) + chunk("IEND", Data())
    }
}

/// Turns colors on points into a picture, because pictures are the one way of coloring a model
/// that every viewer shows. Each face gets a small square of its own, and the blend between its
/// corners is laid out in it.
struct PaintAtlas {
    private(set) var pixels: Pixels
    /// Dots along one side of a face's square.
    private let side: Int
    private var next = 0

    init(faces: Int) {
        // Squares are laid out so that faces near each other in the list stay near each other
        // in the picture, which keeps it clean when seen from afar.
        var wide = 1, tall = 1
        while wide * tall < faces { if wide <= tall { wide *= 2 } else { tall *= 2 } }
        side = wide <= 1024 ? 4 : 2
        pixels = Pixels(
            width: wide * side, height: tall * side, bytes: Array(repeating: 255, count: wide * tall * side * side * 4))
    }

    /// Paints every face of the mesh, and writes where each corner is in the picture.
    mutating func add(_ mesh: Mesh, to out: inout USDWriter.Text) {
        out.add("        texCoord2f[] primvars:st = [")
        let span = Float(side - 1), last = side - 1
        let w = Float(pixels.width), h = Float(pixels.height)
        for f in 0..<mesh.faceCount {
            let corners = mesh.face(f)
            func color(_ k: Int) -> Vec4 {
                let c = mesh.colors[Int(corners[corners.startIndex + k])]
                return Vec4(Float(c.x), Float(c.y), Float(c.z), 255)
            }
            var left = 0, top = 0
            for bit in 0..<16 {
                left |= (next >> (2 * bit) & 1) << bit
                top |= (next >> (2 * bit + 1) & 1) << bit
            }
            next += 1
            left *= side; top *= side
            // Corners go round the square. A triangle leaves out the last, and the rest of its
            // square goes on with the colors of the edge next to it.
            let a = color(0), b = color(1), c = color(2), d = corners.count == 4 ? color(3) : nil
            for y in 0..<side {
                for x in 0..<side {
                    let u = Float(x) / span, v = Float(y) / span
                    let mixed = d.map { (a * (1 - u) + b * u) * (1 - v) + ($0 * (1 - u) + c * u) * v }
                        ?? (u >= v ? a * (1 - u) + b * (u - v) + c * v : a * (1 - (u + v) / 2) + c * ((u + v) / 2))
                    let at = ((top + y) * pixels.width + left + x) * 4
                    for k in 0..<4 { pixels.bytes[at + k] = UInt8(clamp(mixed[k], 0, 255).rounded()) }
                }
            }
            let places = [(0, 0), (last, 0), (last, last), (0, last)]
            for k in 0..<corners.count {
                let (x, y) = places[min(k, 3)]
                if f > 0 || k > 0 { out.add(",") }
                out.add(Vec2((Float(left + x) + 0.5) / w, 1 - (Float(top + y) + 0.5) / h))
            }
        }
        out.add("] (\n            interpolation = \"faceVarying\"\n        )\n")
    }
}

extension Mesh {
    /// The same mesh with faces of more than four corners cut up into triangles.
    func withSmallFaces() -> Mesh {
        guard (0..<faceCount).contains(where: { face($0).count > 4 }) else { return self }
        var out = self
        out.faceOffsets = [0]
        out.corners = []
        for f in 0..<faceCount {
            let c = Array(face(f))
            let parts = c.count > 4 ? (1..<(c.count - 1)).map { [c[0], c[$0], c[$0 + 1]] } : [c]
            for part in parts {
                out.corners += part
                out.faceOffsets.append(UInt32(out.corners.count))
            }
        }
        return out
    }

    /// Whether every face has one color all over, and there are few enough of them to list.
    var hasPlainFaces: Bool {
        var seen = Set<PointColor>()
        for f in 0..<faceCount {
            let c = face(f), first = colors[Int(c.first!)]
            guard c.allSatisfy({ colors[Int($0)] == first }) else { return false }
            seen.insert(first)
            guard seen.count <= 64 else { return false }
        }
        return true
    }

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
