// Keeping shapes together as they are, and taking them apart again.
//
// Joining makes one skin out of several shapes, which is right for a creature and wrong for a
// column or a chair: their edges would melt. Kept together, each part stays exactly as it is, and
// all of them move, copy and repeat as one.

extension SculptSession {
    /// Everything that keeping together needs, safe to hand to another thread.
    public struct TogetherPlan: Sendable {
        public var objects: [ObjectID]
        var parts: [(name: String, parts: [SceneObject.Part]?, mesh: SculptMesh.Snapshot, places: [Mat4])]
        var isAlike: Bool
        var revision: Int

        public struct Built: Sendable {
            var mesh: SculptMesh
            var middle: Vec3
            var parts: [SceneObject.Part]
        }

        /// The slow part.
        public func build() -> Built {
            var list: [SceneObject.Part] = []
            let meshes = parts.flatMap { part -> [Mesh] in
                let mesh = part.mesh.makeMesh()
                return part.places.map { place in
                    // One that was put together itself can still be taken apart into its own parts,
                    // as long as nobody has added points to it since.
                    if let inner = part.parts, inner.reduce(0, { $0 + $1.pointCount }) == mesh.positions.count {
                        list += inner
                    } else {
                        list.append(.init(name: part.name, pointCount: mesh.positions.count))
                    }
                    return mesh.transformed(by: place)
                }
            }
            let whole = Mesh.gathered(meshes), box = whole.bounds
            // It is held by the middle of its foot, which is where it stands.
            let middle = Vec3(isAlike ? 0 : box.center.x, box.min.y, box.center.z)
            return Built(mesh: SculptMesh(whole.transformed(by: Transform(position: middle * -1).matrix)), middle: middle, parts: list)
        }
    }

    public func planTogether() -> TogetherPlan? {
        finishTouch()
        guard let joining, !joining.isEmpty else { return nil }
        let objects = [activeID] + document.scene.objects.map(\.id).filter(joining.contains)
        return TogetherPlan(
            objects: objects,
            parts: objects.compactMap { id in
                guard let object = document.scene[id], let mesh = document.meshes[id] else { return nil }
                return (object.name, object.parts, mesh.snapshot(), document.scene.places(of: id))
            },
            isAlike: document.scene.floor == nil && objects.allSatisfy(isAlikeOnBothSides), revision: document.revision)
    }

    /// Puts the whole in place of its parts, unless the art changed meanwhile.
    public func finishTogether(_ plan: TogetherPlan, with built: TogetherPlan.Built) -> Bool {
        finishTouch()
        joining = nil
        guard plan.revision == document.revision, let first = document.scene[plan.objects[0]] else { return false }
        var scene = document.scene
        // Named after what there is most of it, which is what carries the rest.
        let name = plan.objects.compactMap { id in document.scene[id].map { ($0.name, bounds(where: { $0 == id }).size) } }
            .max { $0.1.x * $0.1.y * $0.1.z < $1.1.x * $1.1.y * $1.1.z }?.0 ?? first.name
        var object = SceneObject(
            name: name, transform: Transform(position: built.middle), mirrors: plan.isAlike, content: .mesh)
        object.parts = built.parts
        let gone = Set(plan.objects), place = scene.objects.firstIndex { gone.contains($0.id) } ?? scene.objects.count
        scene.objects.removeAll { gone.contains($0.id) }
        scene.motion.tracks.removeAll { gone.contains($0.object) }
        scene.objects.insert(object, at: min(place, scene.objects.count))
        for i in scene.objects.indices where scene.objects[i].parent.map(gone.contains) == true { scene.objects[i].parent = nil }
        document.perform(.group(plan.objects.map { .mesh($0, nil) } + [.mesh(object.id, built.mesh), .scene(scene)]))
        activeID = object.id
        isPicked = mode == .shapes
        isOnTwin = false
        practiced.insert(.together)
        return true
    }

    public var canTakeApart: Bool { mode == .shapes && isPicked && !isKeptStill && (activeObject?.parts?.count ?? 0) > 1 }

    /// Makes every part a shape of its own again, where it is now and with what was done to it.
    public func takeApart() {
        finishTouch()
        guard let object = activeObject, let parts = object.parts, parts.count > 1, let mesh = mesh?.makeMesh() else { return }
        // Which part each point belongs to. Points that came later belong to what they hang on.
        var group = mesh.positions.indices.map { $0 }
        func root(_ v: Int) -> Int {
            var v = v
            while group[v] != v { group[v] = group[group[v]]; v = group[v] }
            return v
        }
        for f in 0..<mesh.faceCount {
            let c = mesh.face(f), a = root(Int(c.first!))
            var low = a
            for v in c.dropFirst() {
                let b = root(Int(v))
                if b != low { let (x, y) = (min(low, b), max(low, b)); group[y] = x; low = x }
            }
        }
        var ends: [Int] = [], sum = 0
        for p in parts { sum += p.pointCount; ends.append(sum) }
        func part(of v: Int) -> Int { min(ends.firstIndex { root(v) < $0 } ?? parts.count - 1, parts.count - 1) }
        let owner = mesh.positions.indices.map(part)
        var new = [UInt32](repeating: 0, count: mesh.positions.count), pieces = parts.map { _ in Mesh(positions: [], faceOffsets: [0], corners: []) }
        for (v, p) in owner.enumerated() {
            new[v] = UInt32(pieces[p].positions.count)
            pieces[p].positions.append(mesh.positions[v]); pieces[p].colors.append(mesh.colors[v]); pieces[p].surfaces.append(mesh.surfaces[v])
        }
        for f in 0..<mesh.faceCount {
            let c = mesh.face(f), p = owner[Int(c.first!)]
            pieces[p].corners += c.map { new[Int($0)] }
            pieces[p].faceOffsets.append(UInt32(pieces[p].corners.count))
        }
        var scene = document.scene, changes: [ArtDocument.Change] = [.mesh(object.id, nil)], made: [SceneObject] = []
        let place = scene.objects.firstIndex { $0.id == object.id } ?? 0
        scene.objects.removeAll { $0.id == object.id }
        scene.motion.tracks.removeAll { $0.object == object.id }
        for (piece, part) in zip(pieces, parts) where piece.faceCount > 0 {
            let box = piece.bounds, middle = Vec3(object.mirrors && abs(box.center.x) < 1e-4 ? 0 : box.center.x, box.min.y, box.center.z)
            var t = object.transform
            t.position = t.matrix.transformPoint(middle)
            var one = SceneObject(name: scene.freeName(part.name), parent: object.parent, transform: t, mirrors: object.mirrors, content: .mesh)
            if var repeats = object.repeats {
                // Each goes on standing around the same middle.
                if case .ring(let way) = repeats.way { repeats.way = .ring(toCenter: object.transform.position + way - t.position) }
                repeats.isUneven = false
                one.repeats = repeats
            }
            scene.objects.append(one)
            made.append(one)
            changes.append(.mesh(one.id, SculptMesh(piece.transformed(by: Transform(position: middle * -1).matrix))))
        }
        // In the same place in the list.
        scene.objects.removeLast(made.count)
        scene.objects.insert(contentsOf: made, at: min(place, scene.objects.count))
        document.perform(.group(changes + [.scene(scene)]))
        if let first = made.first { activeID = first.id }
        isPicked = false
        isOnTwin = false
    }
}

extension SculptMesh {
    /// Every point joined to the one nearest to a place, and to those, and so on.
    func shell(at place: Vec3) -> Set<UInt32> {
        var start: (Float, Int)?
        for c in chunks(near: place, radius: bounds.radius * 2) {
            for v in chunks[c].points {
                let d = positions[v].distanceSquared(place)
                if d < start?.0 ?? .infinity { start = (d, v) }
            }
        }
        guard let start else { return [] }
        var found: Set<UInt32> = [UInt32(start.1)], edge = [UInt32(start.1)]
        while let v = edge.popLast() { for u in neighbors[Int(v)] where found.insert(u).inserted { edge.append(u) } }
        return found
    }
}
