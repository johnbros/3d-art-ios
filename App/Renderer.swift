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
    private let modelPipeline: any MTLRenderPipelineState
    private let backgroundPipeline: any MTLRenderPipelineState
    private let ringPipeline: any MTLRenderPipelineState
    private let outlinePipeline: any MTLRenderPipelineState
    private let floorPipeline: any MTLRenderPipelineState
    private let glassPipeline: any MTLRenderPipelineState
    /// Only says how near something see-through is, without showing it.
    private let coverPipeline: any MTLRenderPipelineState
    private let sheetPipeline: any MTLRenderPipelineState
    private let sunPipeline: any MTLRenderPipelineState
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

    /// One object in one place, ready to draw.
    private struct Item {
        var mesh: GPUMesh
        var points: any MTLBuffer
        var indices: any MTLBuffer
        var matrix: Mat4
        var isOutlined = false
        var fade: Float = 0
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

        func pipeline(_ vertex: String, _ fragment: String, blends: Bool, shows: Bool = true) -> (any MTLRenderPipelineState)? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = Self.samples
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            let color = d.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = blends
            if !shows { color.writeMask = [] }
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> (any MTLDepthStencilState)? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: d)
        }
        let sunOnly = MTLRenderPipelineDescriptor()
        sunOnly.vertexFunction = library.makeFunction(name: "sunVertex")
        sunOnly.depthAttachmentPixelFormat = .depth32Float
        let shadowMap = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
        shadowMap.usage = [.renderTarget, .shaderRead]
        shadowMap.storageMode = .private
        guard let model = pipeline("modelVertex", "modelFragment", blends: false),
            let glass = pipeline("modelVertex", "modelFragment", blends: true),
            let cover = pipeline("modelVertex", "modelFragment", blends: false, shows: false),
            let background = pipeline("backgroundVertex", "backgroundFragment", blends: false),
            let ring = pipeline("ringVertex", "ringFragment", blends: true),
            let outline = pipeline("outlineVertex", "outlineFragment", blends: false),
            let floor = pipeline("floorVertex", "floorFragment", blends: true),
            let sheet = pipeline("sheetVertex", "sheetFragment", blends: true),
            let sun = try? device.makeRenderPipelineState(descriptor: sunOnly),
            let shadows = device.makeTexture(descriptor: shadowMap),
            let lower = depth(.less, writes: true),
            let nearer = depth(.greater, writes: true),
            // What covered its own place still has to show.
            let peek = depth(.greaterEqual, writes: false),
            let overwrite = depth(.always, writes: true),
            let ignore = depth(.always, writes: false)
        else { return nil }
        modelPipeline = model
        glassPipeline = glass
        coverPipeline = cover
        backgroundPipeline = background
        ringPipeline = ring
        outlinePipeline = outline
        floorPipeline = floor
        sheetPipeline = sheet
        sunPipeline = sun
        self.shadows = shadows
        self.lower = lower
        self.nearer = nearer
        self.peek = peek
        self.overwrite = overwrite
        self.ignore = ignore
    }

    func draw(_ session: SculptSession, bubble: Bubble?, in view: MTKView) {
        guard session.viewport.size.x > 0 else { return }
        inFlight.wait()
        let slot = frame % Self.framesInFlight
        let items = gather(session, slot, isPlain: false)

        let camera = session.camera, viewport = session.viewport
        let size = Vec2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        var uniforms = Self.uniforms(camera, viewport, size)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
            let commands = queue.makeCommandBuffer(),
            drawShadows(&uniforms, session, items, commands),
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
        if session.mode == .shapes || session.document.scene.floor != nil { uniforms.floor = floor(session) }
        drawPicture(uniforms, session: session, items: items, lineScale: 1, encoder)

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
                uniforms, session: session, items: items,
                lineScale: 1 / Float(bubble.magnification), encoder)
        }
        encoder.endEncoding()
        commands.present(drawable)
        let done = inFlight, time = gpuSeconds
        commands.addCompletedHandler { @Sendable buffer in
            time.value.withLock { $0 = buffer.gpuEndTime - buffer.gpuStartTime }
            done.signal()
        }
        commands.commit()
    }

    /// A finished picture of the whole piece, without handles or outlines. The view keeps its
    /// angle and is framed to fit.
    ///
    /// - Parameter moment: how far through a video of the piece turning around, from 0 to 1.
    func picture(of session: SculptSession, width: Int, height: Int, moment: Float? = nil) -> CGImage? {
        let isPlace = session.document.scene.floor != nil
        var box = session.sceneBounds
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
        drawPicture(
            uniforms, session: nil, items: items, lineScale: 1, encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }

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

    /// Brings every mesh on the graphics chip up to date and lists what to draw.
    private func gather(_ session: SculptSession, _ slot: Int, isPlain: Bool) -> [Item] {
        let scene = session.document.scene, meshes = session.document.meshes
        gpuMeshes = gpuMeshes.filter { meshes[$0.key] === $0.value.source }
        var items: [Item] = []
        for object in scene.objects where object.isVisible {
            guard let mesh = meshes[object.id] else { continue }
            if gpuMeshes[object.id] == nil { gpuMeshes[object.id] = GPUMesh(mesh, device: device) }
            guard let onChip = gpuMeshes[object.id] else { continue }
            guard let now = onChip.update(slot) else { continue }
            let isActive = object.id == session.activeID
            for matrix in scene.places(of: object.id) {
                var item = Item(mesh: onChip, points: now.points, indices: now.indices, matrix: matrix)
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

    /// The floor sits under everything, and holds still while something is being dragged.
    private func floor(_ session: SculptSession) -> Vec4 {
        if !session.isMoving || lastFloor == .zero {
            let level = session.document.scene.floor
            var box = session.sceneBounds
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
        _ frame: inout FrameUniforms, _ session: SculptSession, _ items: [Item], _ commands: any MTLCommandBuffer
    ) -> Bool {
        let box = session.sceneBounds
        guard session.document.scene.floor != nil, !box.isEmpty else { return true }
        let radius = max(box.radius * 1.02, 0.01), middle = box.center
        let way = Vec3(0.5, 1, 0.35).normalized()
        let across = Vec3(0, 0, -1).cross(way).normalized(), upward = way.cross(across)
        let a = across / radius, u = upward / radius, w = way * (-0.5 / radius)
        frame.sunFromWorld = Mat4(
            Vec4(a.x, u.x, w.x, 0), Vec4(a.y, u.y, w.y, 0), Vec4(a.z, u.z, w.z, 0),
            Vec4(-a.dot(middle), -u.dot(middle), 0.5 - w.dot(middle), 1))
        frame.sun = Vec4(way, radius * 2 / Float(shadows.width))

        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = shadows
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(sunPipeline)
        encoder.setDepthStencilState(lower)
        encoder.setCullMode(.none)
        for item in items where !item.mesh.hasGlass {
            frame.worldFromObject = item.matrix
            encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            encoder.setVertexBuffer(item.points, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: item.mesh.source.triangleCount * 3, indexType: .uint32,
                indexBuffer: item.indices, indexBufferOffset: 0)
        }
        encoder.endEncoding()
        frame.worldFromObject = .identity
        return true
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
        _ frame: FrameUniforms, session: SculptSession?, items: [Item], lineScale: Float,
        _ encoder: any MTLRenderCommandEncoder
    ) {
        var frame = frame
        func send() {
            let size = MemoryLayout<FrameUniforms>.stride
            encoder.setVertexBytes(&frame, length: size, index: 1)
            encoder.setFragmentBytes(&frame, length: size, index: 1)
        }
        send()
        encoder.setFragmentTexture(shadows, index: 0)
        encoder.setRenderPipelineState(backgroundPipeline)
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
                send()
                // A twin is a reflection, which flips which way around its triangles go.
                encoder.setFrontFacing(item.matrix.isReflection != farSide ? .clockwise : .counterClockwise)
                encoder.setVertexBuffer(item.points, offset: 0, index: 0)
                for run in item.mesh.source.visibleRuns(frame.clipFromWorld * item.matrix) {
                    encoder.drawIndexedPrimitives(
                        type: .triangle, indexCount: run.count * 3, indexType: .uint32,
                        indexBuffer: item.indices, indexBufferOffset: run.lowerBound * 12)
                }
            }
        }
        encoder.setRenderPipelineState(modelPipeline)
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
            encoder.setRenderPipelineState(outlinePipeline)
            drawItems(outlined, farSide: true)
        }
        if frame.floor.z > 0 {
            encoder.setRenderPipelineState(floorPipeline)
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
            encoder.setRenderPipelineState(glassPipeline)
            encoder.setDepthStencilState(peek)
            encoder.setCullMode(.back)
            for item in clear {
                drawItems([item], farSide: true)
                drawItems([item], farSide: false)
            }
            frame.glass.x = 0
        }

        if let sheet = session?.sheet {
            encoder.setRenderPipelineState(sheetPipeline)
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

        guard let session, let cursor = session.cursor, let spot = cursor.surface else { return }
        encoder.setRenderPipelineState(ringPipeline)
        encoder.setDepthStencilState(ignore)
        encoder.setCullMode(.none)
        drawRing(spot, opacity: 0.95, session, lineScale, encoder)
        if let other = cursor.mirrored { drawRing(other, opacity: 0.3, session, lineScale, encoder) }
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
