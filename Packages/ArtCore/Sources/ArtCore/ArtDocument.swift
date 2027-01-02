import Foundation

/// One piece of art: its scene, its meshes, and the way back through every change.
///
/// Every change goes through `perform`, through a stroke that ends in `record`, or through a
/// drag that shows with `preview` and ends in `keepPreview`, so nothing can happen for good
/// that undo doesn't know about.
public final class ArtDocument {
    public private(set) var scene: Scene
    public private(set) var meshes: [ObjectID: SculptMesh]
    /// Goes up with every change, undo and redo included.
    public private(set) var revision = 0

    /// What has gone to Blender and come back. Sending isn't part of undo, but bringing in is.
    public var ledger = Exchange.Ledger() { didSet { if ledger != oldValue { revision += 1 } } }

    private var past: [Entry] = []
    private var future: [Entry] = []
    /// Oldest changes are forgotten past this much memory.
    public var undoByteLimit = 384 << 20

    private struct Entry {
        var change: Change
        var byteCount: Int
    }

    public enum Change {
        case sculpt(ObjectID, SculptDelta)
        /// Gives an object a whole new mesh, or takes its mesh away.
        case mesh(ObjectID, SculptMesh?)
        case scene(Scene)
        case ledger(Exchange.Ledger)
        /// Several changes that undo together.
        case group([Change])

        var byteCount: Int {
            switch self {
            case .sculpt(_, let delta): delta.byteCount
            case .mesh(_, let mesh): mesh?.approximateByteCount ?? 0
            case .scene(let scene): scene.objects.count * 512
            case .ledger(let ledger): ledger.shapes.count * 1024
            case .group(let changes): changes.reduce(0) { $0 + $1.byteCount }
            }
        }
    }

    public init(scene: Scene = Scene(), meshes: [ObjectID: SculptMesh] = [:]) {
        self.scene = scene
        self.meshes = meshes
    }

    /// A new piece with one shape in it.
    public convenience init(shape: StartingShape, detail: Int = 64) {
        let object = SceneObject(name: shape.rawValue.capitalized, content: .mesh)
        self.init(
            scene: Scene(objects: [object]),
            meshes: [object.id: SculptMesh(shape.makeMesh(detail: detail))])
    }

    /// Makes a change that isn't worth a step of its own. It undoes together with the next one.
    func prepare(_ change: Change) {
        let back = apply(change)
        prepared = prepared.map { .group([back, $0]) } ?? back
    }

    /// Takes back what `prepare` did, when nothing came after it.
    func dropPrepared() {
        guard let change = prepared else { return }
        prepared = nil
        _ = apply(change)
    }

    private var prepared: Change?

    public var canUndo: Bool { !past.isEmpty }
    /// How many changes could be undone.
    public var stepCount: Int { past.count }
    public var canRedo: Bool { !future.isEmpty }
    public var undoByteCount: Int { (past + future).reduce(0) { $0 + $1.byteCount } }

    public func perform(_ change: Change) {
        remember(apply(change))
        followMotion()
    }

    /// While animating, a change of place is a pose and not a new place to start from.
    var isAnimating = false

    private func followMotion() { if !isAnimating { scene = scene.followed() } }

    /// Records a stroke that has already happened.
    public func record(_ delta: SculptDelta, on id: ObjectID) {
        revision += 1
        remember(.sculpt(id, delta))
    }

    /// Shows a scene while a finger is still deciding. Nothing is remembered until
    /// `keepPreview`.
    public func preview(_ scene: Scene) {
        revision += 1
        self.scene = scene
    }

    /// Places and poses what moves as it is at a moment. Nothing changes by that, since where
    /// things are follows from the motion, so it neither counts as an edit nor needs saving.
    func pose(_ scene: Scene) {
        guard scene != self.scene else { return }
        poseCount += 1
        self.scene = scene
    }

    func looksDifferent() { poseCount += 1 }

    /// Goes up whenever things are shown posed in another way, for what is kept from picture to
    /// picture.
    public private(set) var poseCount = 0

    /// Shows a mesh while a finger is still deciding, in the same way.
    func preview(_ mesh: SculptMesh?, of id: ObjectID) {
        revision += 1
        meshes[id] = mesh
    }

    /// Makes what is being shown a real change, which undo takes back to `before`.
    ///
    /// - Parameter old: the meshes as they were, for those that were replaced meanwhile.
    public func keepPreview(since before: Scene, meshes old: [ObjectID: SculptMesh] = [:]) {
        guard scene != before || !old.isEmpty else { return }
        revision += 1
        remember(old.isEmpty ? .scene(before) : .group(old.map { .mesh($0.key, $0.value) } + [.scene(before)]))
        followMotion()
    }

    public func undo() {
        dropPrepared()
        guard let entry = past.popLast() else { return }
        let back = apply(entry.change)
        future.append(Entry(change: back, byteCount: back.byteCount))
    }

    public func redo() {
        dropPrepared()
        guard let entry = future.popLast() else { return }
        let back = apply(entry.change)
        past.append(Entry(change: back, byteCount: back.byteCount))
    }

    private func remember(_ last: Change) {
        let change = prepared.map { Change.group([last, $0]) } ?? last
        prepared = nil
        future.removeAll()
        past.append(Entry(change: change, byteCount: change.byteCount))
        forgetUndo(past: undoByteLimit)
    }

    /// Lets go of the oldest changes, for when memory runs short. The latest can always be undone,
    /// however big it is.
    public func forgetUndo(past limit: Int) {
        var total = undoByteCount
        func drop(_ steps: inout [Entry], keeping least: Int) {
            var count = 0
            while total > limit, count < steps.count - least {
                total -= steps[count].byteCount
                count += 1
            }
            steps.removeFirst(count)
        }
        // First what was undone longest ago, which takes the most steps to get back to.
        drop(&future, keeping: 0)
        drop(&past, keeping: 1)
    }

    /// Makes a change and returns the one that takes it back.
    private func apply(_ change: Change) -> Change {
        revision += 1
        switch change {
        case .sculpt(let id, let delta):
            guard let mesh = meshes[id] else { return change }
            return .sculpt(id, mesh.exchange(delta))
        case .mesh(let id, let mesh):
            let old = meshes[id]
            meshes[id] = mesh
            return .mesh(id, old)
        case .ledger(let new):
            let old = ledger
            ledger = new.takingBack(old)
            return .ledger(old)
        case .scene(let new):
            let old = scene
            scene = new
            return .scene(old)
        case .group(let changes):
            return .group(changes.map(apply).reversed())
        }
    }
}

extension SculptMesh {
    /// Roughly what this mesh takes up in memory.
    public var approximateByteCount: Int {
        pointCount * 64 + triangleIndices.count * 8 + neighbors.items.count * 4
            + faceCount * 20
    }
}
