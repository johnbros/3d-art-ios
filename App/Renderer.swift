import ArtCore
import MetalKit
import Synchronization

/// Draws the model, the brush ring and the bubble. It reads the session and never changes
/// the art.
final class Renderer {
    /// Frames the graphics chip may be working on while the next one is prepared.
    private static let framesInFlight = 3
    private static let samples = 4

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let live: Pipelines
    private let fine: Pipelines
    /// Only says how near something see-through is, without showing it.
    private let coverPipeline: any MTLRenderPipelineState
    private let sunPipeline: any MTLRenderPipelineState
    private let lampPipeline: any MTLRenderPipelineState
    /// The same for what has glass in it, a little slower.
    private let sunGlassPipeline: any MTLRenderPipelineState
    private let lampGlassPipeline: any MTLRenderPipelineState
    private let addPipeline: any MTLRenderPipelineState
    private let copyPipeline: any MTLRenderPipelineState
    /// Write down what is where instead of drawing it.
    private let mapPipeline: any MTLRenderPipelineState
    private let mapFloorPipeline: any MTLRenderPipelineState
    private let domeShadows: any MTLTexture
    private let lampShadows: [any MTLTexture]
    /// What the lamps' shadows were last drawn for.
    private var lampShadowsFor: Int?
    private weak var lampShadowsIn: ArtDocument?
    /// How far everything is from the sun, for shadows.
    private let shadows: any MTLTexture
    private let lower: any MTLDepthStencilState
    private let nearer: any MTLDepthStencilState
    private let peek: any MTLDepthStencilState
    private let overwrite: any MTLDepthStencilState
    private let ignore: any MTLDepthStencilState

    private let inFlight = DispatchSemaphore(value: Renderer.framesInFlight)
    private var frame = 0
    private var gpuMeshes: [ObjectID: GPUMesh] = [:]
    /// How bones move each shape, as last worked out.
    private var skins: [ObjectID: (name: UUID, weights: any MTLBuffer, slopes: any MTLBuffer)] = [:]
    private var liveLine: GPUMesh?
    private let gpuSeconds = GPUTime()
    private var lastFloor = Vec4.zero

    /// How long the graphics chip spent on a recent frame.
    var lastGPUSeconds: Double { gpuSeconds.value.withLock { $0 } }

    /// The bubble to draw, in screen points.
    struct Bubble: Equatable {
        var center: CGPoint
        var diameter: CGFloat
        var magnification: CGFloat
    }

    // These match the structs of the same names in Shaders.metal.
    private struct FrameUniforms {
        var clipFromWorld: Mat4
        var worldFromObject: Mat4
        var worldNormalFromObject: Mat4
        var eye: Vec4
        var keyLight: Vec4
        var up: Vec4
        var circle: Vec4
        var look = Vec4.zero
        var tint = Vec4.zero
        var floor = Vec4.zero
        var sunFromWorld = Mat4.identity
        var sun = Vec4.zero
        var glass = Vec4.zero
    }

    private struct Lighting {
        var sun = Vec4.zero, above = Vec4.zero, horizon = Vec4.zero, below = Vec4.zero
        var corner = Vec4.zero, across = Vec4.zero, upward = Vec4.zero
        var lamps = (Vec4.zero, Vec4.zero, Vec4.zero, Vec4.zero)
        var lampColors = (Vec4.zero, Vec4.zero, Vec4.zero, Vec4.zero)
        var settings = Vec4.zero
        var domeFromWorld = Mat4.identity
        var dome = Vec4.zero
    }

    /// The pipelines that draw a picture. A finished one is added up in finer steps than the
    /// screen shows, which needs a set of its own.
    private struct Pipelines {
        var model, glass, background, outline, floor, ring, sheet: any MTLRenderPipelineState
    }

    /// One object in one place, ready to draw.
    private struct Item {
        /// Nil for a line that isn't part of the art yet.
        var object: ObjectID?
        var mesh: GPUMesh
        var points: any MTLBuffer
        var indices: any MTLBuffer
        var matrix: Mat4
        var isOutlined = false
        var fade: Float = 0
        /// Set for a lamp, which shines in this color.
        var glow: Vec3?
        /// Set for something whose bones are turned.
        var bones: Bones?
        var castsShadow: Bool { glow == nil }

        /// The parts that may be in the picture. What is bent may be anywhere, so it is always
        /// drawn whole.
        func runs(_ clipFromObject: Mat4) -> [Range<Int>] {
            bones == nil ? mesh.source.visibleRuns(clipFromObject) : [0..<mesh.source.triangleCount]
        }

        func send(to encoder: any MTLRenderCommandEncoder) {
            encoder.setVertexBuffer(points, offset: 0, index: 0)
            var count = UInt32(bones?.count ?? 0), none = Mat4.identity
            // Something has to be there even when it isn't looked at.
            encoder.setVertexBuffer(bones?.weights ?? points, offset: 0, index: 2)
            encoder.setVertexBuffer(bones?.slopes ?? points, offset: 0, index: 5)
            if let bones {
                encoder.setVertexBuffer(bones.matrices, offset: 0, index: 3)
            } else {
                encoder.setVertexBytes(&none, length: MemoryLayout<Mat4>.stride, index: 3)
            }
            encoder.setVertexBytes(&count, length: 4, index: 4)
        }
    }

    private struct Bones {
        var weights: any MTLBuffer
        var slopes: any MTLBuffer
        var matrices: any MTLBuffer
        var count: Int
    }

    private struct RingUniforms {
        var center: Vec4
        var across: Vec4
        var upward: Vec4
        var color: Vec4
        var thickness: Vec4
    }

    /// The mesh on the graphics chip: one copy of the points per frame in flight, so a stroke
    /// never writes to points that are still being drawn.
    private final class GPUMesh {
        let source: SculptMesh
        private var slots: [Slot]
        private let device: any MTLDevice
        /// Chunks with something see-through in them.
        private var glass: Set<Int> = []
        var hasGlass: Bool { !glass.isEmpty }

        /// One copy for each frame that may still be on its way to the screen.
        private struct Slot {
            var points: any MTLBuffer
            var indices: any MTLBuffer
            var drawn: UInt64 = 0
        }

        /// - Parameter copies: one is enough for a mesh that is replaced, never changed.
        init?(_ mesh: SculptMesh, device: any MTLDevice, copies: Int = Renderer.framesInFlight) {
            guard mesh.triangleCount > 0 else { return nil }
            source = mesh
            self.device = device
            slots = []
            for _ in 0..<copies {
                guard let points = Self.points(for: mesh.pointCount, device),
                    let indices = Self.indices(for: mesh.triangleCount, device)
                else { return nil }
                slots.append(Slot(points: points, indices: indices))
            }
        }

        private static func points(for count: Int, _ device: any MTLDevice) -> (any MTLBuffer)? {
            device.makeBuffer(length: count * MemoryLayout<PackedVertex>.stride, options: .storageModeShared)
        }

        private static func indices(for triangles: Int, _ device: any MTLDevice) -> (any MTLBuffer)? {
            device.makeBuffer(length: triangles * 12, options: .storageModeShared)
        }

        /// Copies over only the chunks that changed since this copy was last used. Nil only
        /// when the phone is out of memory.
        func update(_ slot: Int) -> (points: any MTLBuffer, indices: any MTLBuffer)? {
            var s = slots[slot]
            guard s.drawn != source.revision else { return (s.points, s.indices) }
            // Brushes add points. Some room to spare keeps that from happening every frame.
            if s.points.length < source.pointCount * MemoryLayout<PackedVertex>.stride
                || s.indices.length < source.triangleCount * 12
            {
                guard let points = Self.points(for: source.pointCount * 5 / 4, device),
                    let indices = Self.indices(for: source.triangleCount * 5 / 4, device)
                else { return nil }
                s = Slot(points: points, indices: indices)
            }
            let out = s.points.contents().assumingMemoryBound(to: PackedVertex.self)
            let triangles = s.indices.contents()
            source.triangleIndices.withUnsafeBytes { from in
                for (i, chunk) in source.chunks.enumerated() {
                    if chunk.revision > s.drawn {
                        source.pack(chunk: i, into: out)
                        if source.surfaces[chunk.points].contains(where: { $0.clearness > 12 }) {
                            glass.insert(i)
                        } else {
                            glass.remove(i)
                        }
                    }
                    if chunk.triangleRevision > s.drawn, !chunk.triangles.isEmpty {
                        let range = chunk.triangles.lowerBound * 12..<chunk.triangles.upperBound * 12
                        triangles.advanced(by: range.lowerBound)
                            .copyMemory(from: from.baseAddress! + range.lowerBound, byteCount: range.count)
                    }
                }
            }
            glass = glass.filter { $0 < source.chunks.count }
            s.drawn = source.revision
            slots[slot] = s
            return (s.points, s.indices)
        }
    }

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(),
            let queue = device.makeCommandQueue(),
            let library = device.makeDefaultLibrary()
        else { return nil }
        self.device = device
        self.queue = queue

        view.device = device
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = Self.samples
        // Zero is infinitely far away.
        view.clearDepth = 0
        #if !targetEnvironment(simulator)
        // Never read after the frame, so it needs no real memory. The simulator can't do this.
        view.depthStencilStorageMode = .memoryless
        #endif
        view.framebufferOnly = true

        func pipeline(
            _ vertex: String, _ fragment: String?, blends: Bool, color format: MTLPixelFormat = .bgra8Unorm_srgb,
            samples: Int = Renderer.samples, adds: Bool = false, shows: Bool = true, depth: MTLPixelFormat = .depth32Float
        ) -> (any MTLRenderPipelineState)? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = fragment.flatMap(library.makeFunction)
            d.rasterSampleCount = samples
            d.depthAttachmentPixelFormat = depth
            if format != .invalid {
                let color = d.colorAttachments[0]!
                color.pixelFormat = format
                color.isBlendingEnabled = blends
                if !shows { color.writeMask = [] }
                color.sourceRGBBlendFactor = adds ? .one : .sourceAlpha
                color.destinationRGBBlendFactor = adds ? .one : .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = adds ? .one : .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func set(_ format: MTLPixelFormat, _ samples: Int) -> Pipelines? {
            guard let model = pipeline("modelVertex", "modelFragment", blends: false, color: format, samples: samples),
                let glass = pipeline("modelVertex", "modelFragment", blends: true, color: format, samples: samples),
                let background = pipeline("backgroundVertex", "backgroundFragment", blends: false, color: format, samples: samples),
                let outline = pipeline("outlineVertex", "outlineFragment", blends: false, color: format, samples: samples),
                let floor = pipeline("floorVertex", "floorFragment", blends: true, color: format, samples: samples),
                let ring = pipeline("ringVertex", "ringFragment", blends: true, color: format, samples: samples),
                let sheet = pipeline("sheetVertex", "sheetFragment", blends: true, color: format, samples: samples)
            else { return nil }
            return Pipelines(
                model: model, glass: glass, background: background, outline: outline, floor: floor, ring: ring, sheet: sheet)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> (any MTLDepthStencilState)? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        func map(_ kind: MTLTextureType, _ size: Int) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor()
            d.textureType = kind
            d.pixelFormat = .depth32Float
            d.width = size
            d.height = size
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        let lampShadows = (0..<SculptSession.lampLimit).compactMap { _ in map(.typeCube, 512) }
        guard let live = set(view.colorPixelFormat, Self.samples), let fine = set(.rgba16Float, 1),
            let cover = pipeline("modelVertex", "modelFragment", blends: false, color: view.colorPixelFormat, shows: false),
            let sun = pipeline("sunVertex", nil, blends: false, color: .invalid, samples: 1),
            let lamp = pipeline("lampVertex", nil, blends: false, color: .invalid, samples: 1),
            let sunGlass = pipeline("sunVertex", "shadowFragment", blends: false, color: .invalid, samples: 1),
            let lampGlass = pipeline("lampVertex", "shadowFragment", blends: false, color: .invalid, samples: 1),
            let add = pipeline("backgroundVertex", "addFragment", blends: true, color: .rgba16Float, samples: 1, adds: true, depth: .invalid),
            let copy = pipeline("backgroundVertex", "copyFragment", blends: false, samples: 1, depth: .invalid),
            let mapModel = pipeline("modelVertex", "mapFragment", blends: false, color: .rg32Float, samples: 1),
            let mapFloor = pipeline("floorVertex", "mapFloorFragment", blends: false, color: .rg32Float, samples: 1),
            let shadows = map(.type2D, 2048), let domeShadows = map(.type2D, 2048),
            lampShadows.count == SculptSession.lampLimit,
            let lower = depth(.less, writes: true),
            let nearer = depth(.greater, writes: true),
            // What covered its own place still has to show.
            let peek = depth(.greaterEqual, writes: false),
            let overwrite = depth(.always, writes: true),
            let ignore = depth(.always, writes: false)
        else { return nil }
        self.live = live
        self.fine = fine
        coverPipeline = cover
        sunPipeline = sun
        lampPipeline = lamp
        sunGlassPipeline = sunGlass
        lampGlassPipeline = lampGlass
        addPipeline = add
        copyPipeline = copy
        mapPipeline = mapModel
        mapFloorPipeline = mapFloor
        self.domeShadows = domeShadows
        self.lampShadows = lampShadows
        self.shadows = shadows
        self.lower = lower
        self.nearer = nearer
        self.peek = peek
        self.overwrite = overwrite
        self.ignore = ignore
    }

    func draw(_ session: SculptSession, bubble: Bubble?, side: SideWindow?, in view: MTKView) {
        guard session.viewport.size.x > 0 else { return }
        inFlight.wait()
        let slot = frame % Self.framesInFlight
        let items = gather(session, slot, isPlain: false)

        let camera = session.camera, viewport = session.viewport
        let size = Vec2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        var uniforms = Self.uniforms(camera, viewport, size)
        var lighting = session.mode == .scene
            ? lighting(session.look, session, camera, viewport, showing: (viewport.size / 2, viewport.size)) : Lighting()
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
            let commands = queue.makeCommandBuffer(),
            drawShadows(&uniforms, session, items, commands), drawLampShadows(&lighting, session, items, commands),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else {
            inFlight.signal()
            return
        }
        // Only now, so a frame that couldn't be drawn doesn't use up a turn.
        frame += 1

        let pixels = size.x / viewport.size.x
        uniforms.look.y = 2.5 * pixels
        uniforms.circle.w = session.hidesProtected ? 1 : 0
        if session.mode == .shapes || session.mode == .animate || session.mode == .scene || session.document.scene.floor != nil {
            uniforms.floor = floor(session)
        }
        drawPicture(uniforms, lighting, session: session, items: items, lineScale: 1, encoder)

        if let bubble, let cursor = session.cursor {
            // The same picture again, closer, inside a circle.
            let radius = Float(bubble.diameter) / 2 * pixels
            let middle = Vec2(Float(bubble.center.x), Float(bubble.center.y)) * pixels
            uniforms.clipFromWorld = camera.bubbleProjection(
                viewport, around: cursor.point, diameter: Float(bubble.diameter),
                magnification: Float(bubble.magnification)) * camera.viewMatrix
            uniforms.circle = Vec4(middle.x, middle.y, radius, uniforms.circle.w)
            encoder.setViewport(MTLViewport(
                originX: Double(middle.x - radius), originY: Double(middle.y - radius),
                width: Double(radius * 2), height: Double(radius * 2), znear: 0, zfar: 1))
            drawPicture(
                uniforms, lighting, session: session, items: items,
                lineScale: 1 / Float(bubble.magnification), encoder)
        }
        if let side { drawFromTheSide(side, uniforms, lighting, session, items, pixels, encoder) }
        encoder.endEncoding()
        commands.present(drawable)
        let done = inFlight, time = gpuSeconds
        commands.addCompletedHandler { @Sendable buffer in
            time.value.withLock { $0 = buffer.gpuEndTime - buffer.gpuStartTime }
            done.signal()
        }
        commands.commit()
    }

    /// The whole picture once more, as someone standing to the right would see it.
    private func drawFromTheSide(
        _ window: SideWindow, _ frame: FrameUniforms, _ lighting: Lighting, _ session: SculptSession, _ items: [Item],
        _ pixels: Float, _ encoder: any MTLRenderCommandEncoder
    ) {
        let diameter = Float(SideWindow.diameter), radius = diameter / 2 * pixels
        let middle = Vec2(Float(window.center.x), Float(window.center.y)) * pixels
        let square = Viewport(size: Vec2(diameter, diameter)), view = Self.uniforms(window.view.camera, square, square.size * pixels)
        var frame = frame
        frame.clipFromWorld = view.clipFromWorld
        frame.eye = view.eye
        frame.keyLight = view.keyLight
        frame.up = view.up
        frame.circle = Vec4(middle.x, middle.y, radius, frame.circle.w)
        encoder.setViewport(MTLViewport(
            originX: Double(middle.x - radius), originY: Double(middle.y - radius),
            width: Double(radius * 2), height: Double(radius * 2), znear: 0, zfar: 1))
        drawPicture(
            frame, lighting, session: nil, items: items.filter { !window.view.hidden.contains($0.object ?? ObjectID()) },
            lineScale: 1, encoder)
    }

    /// A finished picture of the whole piece, without handles or outlines. The view keeps its
    /// angle and is framed to fit.
    ///
    /// - Parameter moment: how far through a video of the piece turning around, from 0 to 1.
    func picture(of session: SculptSession, width: Int, height: Int, moment: Float? = nil) -> CGImage? {
        let isPlace = session.document.scene.floor != nil
        var box = moment == nil ? session.sceneBounds : session.motionBounds
        if isPlace, box.isEmpty { box = Bounds(min: Vec3(-2, 0, -2), max: Vec3(2, 1, 2)) }
        guard !box.isEmpty, width > 0, height > 0 else { return nil }
        let viewport = Viewport(size: Vec2(Float(width), Float(height)))
        let camera = moment.map { session.camera.turning(around: box, viewport, isPlace: isPlace, at: $0) }
            ?? session.camera.framing(box, viewport, isWide: isPlace)

        func texture(_ format: MTLPixelFormat, samples: Int, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = samples > 1 ? .private : .shared
            return device.makeTexture(descriptor: d)
        }
        guard let canvas = texture(.bgra8Unorm_srgb, samples: Self.samples, .renderTarget),
            let depth = texture(.depth32Float, samples: Self.samples, .renderTarget),
            let result = texture(.bgra8Unorm_srgb, samples: 1, [.renderTarget, .shaderRead])
        else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = canvas
        pass.colorAttachments[0].resolveTexture = result
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare

        inFlight.wait()
        let slot = frame % Self.framesInFlight
        frame += 1
        defer { inFlight.signal() }
        let items = gather(session, slot, isPlain: true)
        var uniforms = Self.uniforms(camera, viewport, viewport.size)
        guard let commands = queue.makeCommandBuffer(),
            drawShadows(&uniforms, session, items, commands),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        uniforms.circle.w = -1
        if isPlace { uniforms.floor = floor(session) }
        drawPicture(uniforms, Lighting(), session: nil, items: items, lineScale: 1, encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }

        return Self.image(from: result)
    }

    private static func image(from result: any MTLTexture) -> CGImage? {
        let width = result.width, height = result.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        result.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// How the bones of an object move it now. Nil when nothing is bent, or not worked out yet.
    private func bones(of object: SceneObject, _ session: SculptSession) -> Bones? {
        guard let skeleton = object.skeleton, skeleton.bones.contains(where: { $0.turn != .identity }),
            let skin = session.skin(of: object.id), !skin.weights.isEmpty
        else { return nil }
        if skins[object.id]?.name != skin.name {
            guard let buffer = device.makeBuffer(
                bytes: skin.weights, length: skin.weights.count * MemoryLayout<BoneSkin.Weights>.stride, options: .storageModeShared),
                let slopes = device.makeBuffer(
                    bytes: skin.slopes, length: skin.slopes.count * MemoryLayout<BoneSkin.Slopes>.stride, options: .storageModeShared)
            else { return nil }
            skins[object.id] = (skin.name, buffer, slopes)
        }
        let matrices = skeleton.matrices
        guard let skin = skins[object.id],
            let buffer = device.makeBuffer(
                bytes: matrices, length: matrices.count * MemoryLayout<Mat4>.stride, options: .storageModeShared)
        else { return nil }
        return Bones(weights: skin.weights, slopes: skin.slopes, matrices: buffer, count: matrices.count)
    }

    /// Brings every mesh on the graphics chip up to date and lists what to draw.
    private func gather(_ session: SculptSession, _ slot: Int, isPlain: Bool) -> [Item] {
        let scene = session.document.scene, meshes = session.document.meshes
        gpuMeshes = gpuMeshes.filter { meshes[$0.key] === $0.value.source }
        skins = skins.filter { scene[$0.key]?.skeleton != nil }
        var items: [Item] = []
        for object in scene.objects where object.isVisible {
            // Lamps show where they can be picked up, and never in a picture.
            if object.light != nil, isPlain || session.mode != .scene { continue }
            guard let mesh = meshes[object.id] else { continue }
            if gpuMeshes[object.id] == nil { gpuMeshes[object.id] = GPUMesh(mesh, device: device) }
            guard let onChip = gpuMeshes[object.id] else { continue }
            guard let now = onChip.update(slot) else { continue }
            let isActive = object.id == session.activeID, bent = bones(of: object, session)
            for matrix in scene.places(of: object.id) {
                var item = Item(object: object.id, mesh: onChip, points: now.points, indices: now.indices, matrix: matrix)
                item.bones = bent
                if let light = object.light { item.glow = light.color }
                if !isPlain, session.mode == .scene || session.mode == .animate {
                    item.isOutlined = isActive && session.isPicked && !session.isPlaying && session.boneLines.isEmpty
                }
                if !isPlain, session.mode == .shapes {
                    if let joining = session.joining {
                        item.isOutlined = isActive || joining.contains(object.id)
                        item.fade = item.isOutlined ? 0 : 0.75
                    } else {
                        item.isOutlined = isActive && session.isPicked
                    }
                }
                items.append(item)
            }
        }
        // The line under the finger isn't part of the art yet.
        if let line = session.lineMesh, !isPlain {
            if liveLine?.source !== line { liveLine = GPUMesh(line, device: device, copies: 1) }
            if let liveLine, let now = liveLine.update(0) {
                items.append(Item(mesh: liveLine, points: now.points, indices: now.indices, matrix: .identity))
            }
        } else {
            liveLine = nil
        }
        return items
    }

    private func gatherBetweenFrames(_ session: SculptSession) -> [Item] {
        inFlight.wait()
        defer { inFlight.signal() }
        return gather(session, frame % Self.framesInFlight, isPlain: true)
    }

    /// The floor sits under everything, and holds still while something is being dragged.
    private func floor(_ session: SculptSession) -> Vec4 {
        if !session.isMoving || lastFloor == .zero {
            let level = session.document.scene.floor
            var box = session.restingBounds
            if level != nil { box.add(Bounds(min: Vec3(-3, 0, -3), max: Vec3(3, 1, 3))) }
            guard !box.isEmpty else { return lastFloor }
            // Squares come in whole steps, so they don't swim as the scene grows.
            let spacing = pow(2, (log2(max(box.radius, 0.05)) - 1.5).rounded())
            // The last number makes it a solid floor, not just lines to judge distance by.
            lastFloor = Vec4(level ?? box.min.y, spacing, max(box.radius * 5, spacing * 8), level == nil ? 0 : 1)
        }
        return lastFloor
    }

    /// Draws everything as the sun sees it. Only a place has a sun: a form being sculpted reads
    /// best in light that never changes. Returns false if it couldn't be drawn.
    private func drawShadows(
        _ frame: inout FrameUniforms, _ session: SculptSession, _ items: [Item], _ commands: any MTLCommandBuffer,
        toSun: Vec3? = nil
    ) -> Bool {
        guard session.document.scene.floor != nil || session.mode == .scene || toSun != nil else { return true }
        let way = toSun ?? session.look.toSun
        guard let (matrix, sample) = farLight(way, over: session) else {
            // Nothing throws a shadow, but the light still comes from somewhere.
            frame.sun = Vec4(way, 0)
            return true
        }
        frame.sunFromWorld = matrix
        frame.sun = Vec4(way, sample)
        return drawFarShadows(into: shadows, frame, items, commands)
    }

    /// Looks at everything from a light that is far away.
    private func farLight(_ way: Vec3, over session: SculptSession) -> (matrix: Mat4, sample: Float)? {
        let box = session.sceneBounds
        guard !box.isEmpty else { return nil }
        let radius = max(box.radius * 1.02, 0.01), middle = box.center
        let across = (abs(way.y) > 0.999 ? Vec3(1, 0, 0) : Vec3(0, 1, 0).cross(way)).normalized(), upward = way.cross(across)
        let a = across / radius, u = upward / radius, w = way * (-0.5 / radius)
        return (Mat4(
            Vec4(a.x, u.x, w.x, 0), Vec4(a.y, u.y, w.y, 0), Vec4(a.z, u.z, w.z, 0),
            Vec4(-a.dot(middle), -u.dot(middle), 0.5 - w.dot(middle), 1)), radius * 2 / Float(shadows.width))
    }

    private func drawFarShadows(
        into map: any MTLTexture, _ frame: FrameUniforms, _ items: [Item], _ commands: any MTLCommandBuffer
    ) -> Bool {
        var frame = frame
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = map
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setDepthStencilState(lower)
        encoder.setCullMode(.none)
        for item in items where item.castsShadow {
            encoder.setRenderPipelineState(item.mesh.hasGlass ? sunGlassPipeline : sunPipeline)
            frame.worldFromObject = item.matrix
            encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            item.send(to: encoder)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: item.mesh.source.triangleCount * 3, indexType: .uint32,
                indexBuffer: item.indices, indexBufferOffset: 0)
        }
        encoder.endEncoding()
        return true
    }

    // MARK: Scene light

    /// - Parameter frame: the part of the screen that fills the picture.
    private func lighting(
        _ look: Look, _ session: SculptSession, _ camera: OrbitCamera, _ viewport: Viewport,
        showing frame: (center: Vec2, size: Vec2), lampNudge: Vec3 = .zero
    ) -> Lighting {
        let colors = look.colors
        var light = Lighting()
        light.sun = Vec4(colors.sun, 1)
        light.above = Vec4(colors.above, 0)
        light.horizon = Vec4(colors.horizon, 0)
        light.below = Vec4(colors.below, 0)
        // Lines of sight, all reaching the same distance ahead so they can be blended.
        func sight(_ x: Float, _ y: Float) -> Vec3 {
            let d = camera.ray(through: frame.center + frame.size * Vec2(x, y), viewport).direction
            return d / -d.dot(camera.back)
        }
        let corner = sight(-0.5, 0.5)
        light.corner = Vec4(corner, 0)
        light.across = Vec4(sight(0.5, 0.5) - corner, 0)
        light.upward = Vec4(sight(-0.5, -0.5) - corner, 0)
        light.settings.z = look.sky == .studio ? 1 : 0

        let box = session.sceneBounds, near = max(box.isEmpty ? 0 : box.radius * 0.01, 1e-3)
        var places: [Vec4] = [], shades: [Vec4] = []
        for object in session.document.scene.objects where object.isVisible {
            guard let lamp = object.light, places.count < SculptSession.lampLimit else { continue }
            let m = session.document.scene.worldMatrix(of: object.id)
            places.append(Vec4(Vec3(m.c3.x, m.c3.y, m.c3.z) + lampNudge * lamp.size, near))
            // Right next to a lamp is bright, but not endlessly so.
            shades.append(Vec4(lamp.color * lamp.intensity, lamp.intensity * 0.06))
        }
        light.settings.x = Float(places.count)
        places += Array(repeating: .zero, count: SculptSession.lampLimit - places.count)
        shades += Array(repeating: .zero, count: SculptSession.lampLimit - shades.count)
        light.lamps = (places[0], places[1], places[2], places[3])
        light.lampColors = (shades[0], shades[1], shades[2], shades[3])
        return light
    }

    /// Looks around from every lamp, in six directions each, unless nothing has changed.
    private func drawLampShadows(
        _ light: inout Lighting, _ session: SculptSession, _ items: [Item], _ commands: any MTLCommandBuffer,
        always: Bool = false
    ) -> Bool {
        let count = Int(light.settings.x)
        guard count > 0 else { return true }
        let now = session.document.revision + session.document.poseCount
        if !always, lampShadowsIn === session.document, lampShadowsFor == now { return true }
        lampShadowsIn = session.document
        lampShadowsFor = always ? nil : now
        // The order and the ways up are the ones cube maps always have.
        let sides: [(ahead: Vec3, up: Vec3)] = [
            (Vec3(1, 0, 0), Vec3(0, 1, 0)), (Vec3(-1, 0, 0), Vec3(0, 1, 0)), (Vec3(0, 1, 0), Vec3(0, 0, -1)),
            (Vec3(0, -1, 0), Vec3(0, 0, 1)), (Vec3(0, 0, 1), Vec3(0, 1, 0)), (Vec3(0, 0, -1), Vec3(0, 1, 0)),
        ]
        let places = [light.lamps.0, light.lamps.1, light.lamps.2, light.lamps.3]
        for i in 0..<count {
            let p = Vec3(places[i].x, places[i].y, places[i].z), near = places[i].w
            for (k, side) in sides.enumerated() {
                let f = side.ahead, u = side.up, r = u.cross(f)
                // Nearest is 1 and endlessly far is 0, as in the main picture.
                let look = Mat4(
                    Vec4(r.x, u.x, 0, f.x), Vec4(r.y, u.y, 0, f.y), Vec4(r.z, u.z, 0, f.z),
                    Vec4(-r.dot(p), -u.dot(p), near, -f.dot(p)))
                let pass = MTLRenderPassDescriptor()
                pass.depthAttachment.texture = lampShadows[i]
                pass.depthAttachment.slice = k
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.clearDepth = 0
                pass.depthAttachment.storeAction = .store
                guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
                encoder.setDepthStencilState(nearer)
                encoder.setCullMode(.none)
                for item in items where item.castsShadow {
                    encoder.setRenderPipelineState(item.mesh.hasGlass ? lampGlassPipeline : lampPipeline)
                    var matrix = look * item.matrix
                    encoder.setVertexBytes(&matrix, length: MemoryLayout<Mat4>.stride, index: 1)
                    item.send(to: encoder)
                    for run in item.runs(matrix) {
                        encoder.drawIndexedPrimitives(
                            type: .triangle, indexCount: run.count * 3, indexType: .uint32,
                            indexBuffer: item.indices, indexBufferOffset: run.lowerBound * 12)
                    }
                }
                encoder.endEncoding()
            }
        }
        return true
    }

    // MARK: Finished pictures

    /// A picture with soft shadows, light from the whole sky and smooth edges. It is added up
    /// from many quick ones, each with the sun, the lamps, a part of the sky and the view moved
    /// by a hair.
    ///
    /// - Parameter progress: told how far along it is, from 0 to 1.
    func finishedPicture(
        of session: SculptSession, from view: PaintOverView, longSide: Int = 2400, rounds: Int = 12,
        progress: (Double) -> Void
    ) async -> CGImage? {
        let ratio = view.shape.ratio
        let width = ratio >= 1 ? longSide : Int(Float(longSide) * ratio), height = ratio >= 1 ? Int(Float(longSide) / ratio) : longSide
        let camera = view.camera, viewport = view.viewport, shown = viewport.frame(view.shape)
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage, isShared: Bool = false) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = usage
            d.storageMode = isShared ? .shared : .private
            return device.makeTexture(descriptor: d)
        }
        // Adding many small numbers to a growing one loses their last digits, which would show
        // as bands in a smooth sky. So every few are added up on their own first.
        let few = 8, passes = rounds * few
        guard let one = texture(.rgba16Float, [.renderTarget, .shaderRead]), let some = texture(.rgba16Float, [.renderTarget, .shaderRead]),
            let sum = texture(.rgba16Float, [.renderTarget, .shaderRead]),
            let depth = texture(.depth32Float, .renderTarget), let result = texture(.bgra8Unorm_srgb, [.renderTarget, .shaderRead], isShared: true)
        else { return nil }

        let items = gatherBetweenFrames(session)
        let ground = floor(session)
        let look = session.look, toSun = look.toSun
        let sunAcross = (abs(toSun.y) > 0.999 ? Vec3(1, 0, 0) : Vec3(0, 1, 0).cross(toSun)).normalized(), sunUpward = toSun.cross(sunAcross)

        var sent: [any MTLCommandBuffer] = []
        for i in 0..<passes {
            // Evenly spread numbers that never line up with one another.
            let a = Self.spread(i, 2), b = Self.spread(i, 3), c = Self.spread(i, 5), d = Self.spread(i, 7)
            let nudge = Vec2((a - 0.5) * 2 / Float(width), (b - 0.5) * 2 / Float(height))
            let turn = a * 2 * .pi, off = b.squareRoot() * 0.03
            let way = (toSun + sunAcross * (cos(turn) * off) + sunUpward * (sin(turn) * off)).normalized()
            let high = c, round = d * 2 * .pi, flat = (1 - high * high).squareRoot()
            let dome = Vec3(cos(round) * flat, high, sin(round) * flat)

            guard let commands = queue.makeCommandBuffer() else { return nil }
            var uniforms = Self.uniforms(camera, viewport, Vec2(Float(width), Float(height)))
            uniforms.clipFromWorld = camera.projection(viewport, showing: shown, nudge: nudge) * camera.viewMatrix
            uniforms.circle.w = -1
            uniforms.floor = ground
            var light = lighting(
                look, session, camera, viewport, showing: shown,
                lampNudge: Vec3(Self.spread(i / 4, 2) - 0.5, Self.spread(i / 4, 3) - 0.5, Self.spread(i / 4, 5) - 0.5) * 2)
            light.settings.y = 1
            guard drawShadows(&uniforms, session, items, commands, toSun: way) else { return nil }
            if let (matrix, sample) = farLight(dome, over: session) {
                light.domeFromWorld = matrix
                light.dome = Vec4(dome, sample)
                var view = uniforms
                view.sunFromWorld = matrix
                guard drawFarShadows(into: domeShadows, view, items, commands) else { return nil }
            }
            if i % 4 == 0 { guard drawLampShadows(&light, session, items, commands, always: true) else { return nil } }

            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = one
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.storeAction = .dontCare
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            drawPicture(uniforms, light, session: nil, items: items, lineScale: 1, encoder, with: fine)
            encoder.endEncoding()
            guard cover(some, from: one, addPipeline, share: 1 / Float(few), isFirst: i % few == 0, commands) else { return nil }
            if i % few == few - 1 {
                guard cover(sum, from: some, addPipeline, share: 1 / Float(rounds), isFirst: i < few, commands) else { return nil }
            }
            sent.append(commands)
            // Lets the phone keep up, and the screen show how far it is.
            if i % 4 == 3 {
                guard await finish(commands), sent.allSatisfy({ $0.status == .completed }) else { return nil }
                sent = []
                progress(Double(i + 1) / Double(passes))
            } else {
                commands.commit()
            }
        }
        guard let commands = queue.makeCommandBuffer(), cover(result, from: sum, copyPipeline, share: 1, isFirst: true, commands)
        else { return nil }
        return await finish(commands) ? Self.image(from: result) : nil
    }

    /// Which thing of the scene each dot of a finished picture shows, and how far away it is. Things
    /// that belong together count as one.
    func pictureMap(of session: SculptSession, from view: PaintOverView, width: Int, height: Int) async -> PictureMap? {
        func texture(_ format: MTLPixelFormat, _ mode: MTLStorageMode) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = mode
            return device.makeTexture(descriptor: d)
        }
        guard let seen = texture(.rg32Float, .shared), let depth = texture(.depth32Float, .private),
            let commands = queue.makeCommandBuffer()
        else { return nil }
        let items = gatherBetweenFrames(session), viewport = view.viewport
        var frame = Self.uniforms(view.camera, viewport, Vec2(Float(width), Float(height)))
        frame.clipFromWorld = view.camera.projection(viewport, showing: viewport.frame(view.shape)) * view.camera.viewMatrix
        frame.floor = floor(session)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = seen
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(mapPipeline)
        encoder.setDepthStencilState(nearer)
        encoder.setCullMode(.back)
        let size = MemoryLayout<FrameUniforms>.stride, scene = session.document.scene
        var numbers: [ObjectID: Int] = [:]
        for item in items {
            guard var id = item.object else { continue }
            while let parent = scene[id]?.parent { id = parent }
            // More things than there are numbers share them, which only matters where two of them touch.
            let number = numbers[id] ?? 1 + numbers.count % 250
            numbers[id] = number
            frame.worldFromObject = item.matrix
            frame.look.x = Float(number)
            encoder.setVertexBytes(&frame, length: size, index: 1)
            encoder.setFragmentBytes(&frame, length: size, index: 1)
            encoder.setFrontFacing(item.matrix.isReflection ? .clockwise : .counterClockwise)
            item.send(to: encoder)
            for run in item.runs(frame.clipFromWorld * item.matrix) {
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: run.count * 3, indexType: .uint32,
                    indexBuffer: item.indices, indexBufferOffset: run.lowerBound * 12)
            }
        }
        if frame.floor.z > 0 {
            frame.look.x = 255
            encoder.setRenderPipelineState(mapFloorPipeline)
            encoder.setDepthStencilState(peek)
            encoder.setCullMode(.none)
            encoder.setVertexBytes(&frame, length: size, index: 1)
            encoder.setFragmentBytes(&frame, length: size, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        guard await finish(commands) else { return nil }
        let dots = [SIMD2<Float>](unsafeUninitializedCapacity: width * height) { out, count in
            seen.getBytes(
                out.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            count = width * height
        }
        return await Self.map(dots, width, height)
    }

    @concurrent nonisolated private static func map(_ dots: [SIMD2<Float>], _ width: Int, _ height: Int) async -> PictureMap {
        dots.withUnsafeBufferPointer { PictureMap(width: width, height: height, seen: $0) }
    }

    /// Sends work off and waits for it to be done, without holding up the screen.
    private func finish(_ commands: any MTLCommandBuffer) async -> Bool {
        await withCheckedContinuation { done in
            commands.addCompletedHandler { @Sendable _ in done.resume() }
            commands.commit()
        }
        return commands.status == .completed
    }

    /// Draws one texture over all of another.
    private func cover(
        _ target: any MTLTexture, from source: any MTLTexture, _ pipeline: any MTLRenderPipelineState, share: Float,
        isFirst: Bool, _ commands: any MTLCommandBuffer
    ) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = isFirst ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var share = share
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&share, length: 4, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    /// The digits of a number in some base, turned around behind the point.
    private static func spread(_ i: Int, _ base: Int) -> Float {
        var n = i + 1, share: Float = 1, sum: Float = 0
        while n > 0 {
            share /= Float(base)
            sum += Float(n % base) * share
            n /= base
        }
        return sum
    }

    private static func uniforms(_ camera: OrbitCamera, _ viewport: Viewport, _ pixels: Vec2) -> FrameUniforms {
        FrameUniforms(
            clipFromWorld: camera.projectionMatrix(viewport) * camera.viewMatrix,
            worldFromObject: .identity, worldNormalFromObject: .identity,
            eye: Vec4(camera.position, 1),
            keyLight: Vec4((camera.right * -0.55 + camera.up * 0.75 + camera.back * 0.6).normalized(), 0),
            up: Vec4(camera.up, 0), circle: .zero, look: Vec4(0, 0, pixels.x, pixels.y),
            tint: Vec4(1.0, 0.36, 0.03, 1))
    }

    private func drawPicture(
        _ frame: FrameUniforms, _ lighting: Lighting, session: SculptSession?, items: [Item], lineScale: Float,
        _ encoder: any MTLRenderCommandEncoder, with chosen: Pipelines? = nil
    ) {
        let pipelines = chosen ?? live
        var frame = frame, lighting = lighting
        encoder.setFragmentBytes(&lighting, length: MemoryLayout<Lighting>.stride, index: 2)
        encoder.setFragmentTexture(domeShadows, index: 1)
        for (i, map) in lampShadows.enumerated() { encoder.setFragmentTexture(map, index: 2 + i) }
        func send() {
            let size = MemoryLayout<FrameUniforms>.stride
            encoder.setVertexBytes(&frame, length: size, index: 1)
            encoder.setFragmentBytes(&frame, length: size, index: 1)
        }
        send()
        encoder.setFragmentTexture(shadows, index: 0)
        encoder.setRenderPipelineState(pipelines.background)
        encoder.setDepthStencilState(overwrite)
        encoder.setCullMode(.none)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        func drawItems(_ list: [Item], farSide: Bool) {
            for item in list {
                let inverse = item.matrix.affineInverse
                frame.worldFromObject = item.matrix
                frame.worldNormalFromObject = Mat4(
                    Vec4(inverse.c0.x, inverse.c1.x, inverse.c2.x, 0),
                    Vec4(inverse.c0.y, inverse.c1.y, inverse.c2.y, 0),
                    Vec4(inverse.c0.z, inverse.c1.z, inverse.c2.z, 0), Vec4(0, 0, 0, 1))
                frame.look.x = item.fade
                let tint = frame.tint
                if !farSide, let glow = item.glow { frame.glass.y = 1; frame.tint = Vec4(glow, 1) }
                defer { frame.glass.y = 0; frame.tint = tint }
                send()
                // A twin is a reflection, which flips which way around its triangles go.
                encoder.setFrontFacing(item.matrix.isReflection != farSide ? .clockwise : .counterClockwise)
                item.send(to: encoder)
                for run in item.runs(frame.clipFromWorld * item.matrix) {
                    encoder.drawIndexedPrimitives(
                        type: .triangle, indexCount: run.count * 3, indexType: .uint32,
                        indexBuffer: item.indices, indexBufferOffset: run.lowerBound * 12)
                }
            }
        }
        encoder.setRenderPipelineState(pipelines.model)
        encoder.setDepthStencilState(nearer)
        encoder.setCullMode(.back)
        drawItems(items, farSide: false)
        let outlined = items.filter(\.isOutlined)
        if !outlined.isEmpty {
            // The outline is all that sticks out behind the near side, so glass needs one too.
            let clear = outlined.filter(\.mesh.hasGlass)
            if !clear.isEmpty {
                frame.glass.x = 1
                encoder.setRenderPipelineState(coverPipeline)
                drawItems(clear, farSide: false)
                frame.glass.x = 0
            }
            encoder.setRenderPipelineState(pipelines.outline)
            drawItems(outlined, farSide: true)
        }
        if frame.floor.z > 0 {
            encoder.setRenderPipelineState(pipelines.floor)
            encoder.setDepthStencilState(peek)
            encoder.setCullMode(.none)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        // Glass goes over everything else, the far side of each thing before its near side.
        let eye = Vec3(frame.eye.x, frame.eye.y, frame.eye.z)
        let clear = items.filter(\.mesh.hasGlass)
            .map { ($0, ($0.matrix.transformPoint($0.mesh.source.bounds.center) - eye).lengthSquared) }
            .sorted { $0.1 > $1.1 }.map(\.0)
        if !clear.isEmpty {
            frame.glass.x = 1
            encoder.setRenderPipelineState(pipelines.glass)
            encoder.setDepthStencilState(peek)
            encoder.setCullMode(.back)
            for item in clear {
                drawItems([item], farSide: true)
                drawItems([item], farSide: false)
            }
            frame.glass.x = 0
        }

        if let sheet = session?.sheet {
            encoder.setRenderPipelineState(pipelines.sheet)
            encoder.setDepthStencilState(peek)
            encoder.setCullMode(.none)
            var place = RingUniforms(
                center: Vec4(sheet.center, 1), across: Vec4(sheet.across * sheet.size, 0),
                upward: Vec4(sheet.upward * sheet.size, 0), color: Vec4(0.75, 0.82, 1, 1), thickness: .zero)
            let size = MemoryLayout<RingUniforms>.stride
            encoder.setVertexBytes(&place, length: size, index: 0)
            encoder.setFragmentBytes(&place, length: size, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if let glass = session?.glass, let session { drawGlass(glass.pane, around: glass.tip, isWide: glass.isWide, session, frame, encoder) }

        guard let session, let cursor = session.cursor, let spot = cursor.surface else { return }
        encoder.setRenderPipelineState(pipelines.ring)
        encoder.setDepthStencilState(ignore)
        encoder.setCullMode(.none)
        drawRing(spot, opacity: 0.95, session, lineScale, encoder)
        if let other = cursor.mirrored { drawRing(other, opacity: 0.3, session, lineScale, encoder) }
    }

    /// The pane the finger slides along, fading out around it. What is nearer than the pane hides
    /// it, and what is farther shows through.
    private func drawGlass(
        _ pane: Pane, around tip: Vec3, isWide: Bool, _ session: SculptSession, _ frame: FrameUniforms, _ encoder: any MTLRenderCommandEncoder
    ) {
        encoder.setRenderPipelineState(live.sheet)
        encoder.setDepthStencilState(peek)
        encoder.setCullMode(.none)
        let size = 150 * session.camera.worldPerPoint(at: tip, session.viewport), times: Float = isWide ? 2.4 : 1
        // Its squares stay where they are while it follows the finger.
        func slide(_ way: Vec3) -> Float { (tip.dot(way) / size * 4).truncatingRemainder(dividingBy: 1) }
        var place = RingUniforms(
            center: Vec4(tip, 1), across: Vec4(pane.across * size * times, 0), upward: Vec4(pane.upward * size * times, 0),
            color: Vec4(0.75, 0.82, 1, 1), thickness: Vec4(4 * times, slide(pane.across), slide(pane.upward), 0))
        let length = MemoryLayout<RingUniforms>.stride
        encoder.setVertexBytes(&place, length: length, index: 0)
        encoder.setFragmentBytes(&place, length: length, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func drawRing(
        _ spot: SculptSession.Cursor.Spot, opacity: Float, _ session: SculptSession,
        _ lineScale: Float, _ encoder: any MTLRenderCommandEncoder
    ) {
        let n = spot.normal
        let across = (abs(n.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)).cross(n).normalized()
        let upward = n.cross(across)
        let line = 1.8 * lineScale * session.camera.worldPerPoint(at: spot.position, session.viewport)
        var ring = RingUniforms(
            center: Vec4(spot.position, 1), across: Vec4(across * spot.radius, 0),
            upward: Vec4(upward * spot.radius, 0), color: Vec4(1, 0.96, 0.9, opacity),
            thickness: Vec4(line / max(spot.radius, 1e-6), 0, 0, 0))
        let size = MemoryLayout<RingUniforms>.stride
        encoder.setVertexBytes(&ring, length: size, index: 0)
        encoder.setFragmentBytes(&ring, length: size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 130)
    }
}

/// Written by the graphics chip's callback, read by the screen.
nonisolated private final class GPUTime: Sendable {
    let value = Mutex(0.0)
}
