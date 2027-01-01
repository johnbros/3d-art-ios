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
    private let nearer: any MTLDepthStencilState
    private let overwrite: any MTLDepthStencilState
    private let ignore: any MTLDepthStencilState

    private let inFlight = DispatchSemaphore(value: Renderer.framesInFlight)
    private var frame = 0
    private var gpuMesh: GPUMesh?
    private let gpuSeconds = GPUTime()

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
        let indices: any MTLBuffer
        let points: [any MTLBuffer]
        private var drawnRevision: [UInt64]

        init?(_ mesh: SculptMesh, device: any MTLDevice) {
            guard mesh.triangleCount > 0,
                let indices = mesh.triangleIndices.withUnsafeBytes({
                    device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
                })
            else { return nil }
            var points: [any MTLBuffer] = []
            for _ in 0..<Renderer.framesInFlight {
                guard let buffer = device.makeBuffer(
                    length: mesh.pointCount * MemoryLayout<PackedVertex>.stride,
                    options: .storageModeShared)
                else { return nil }
                points.append(buffer)
            }
            source = mesh
            self.indices = indices
            self.points = points
            drawnRevision = Array(repeating: 0, count: Renderer.framesInFlight)
        }

        /// Copies over only the chunks that changed since this buffer was last used.
        func update(_ slot: Int) -> any MTLBuffer {
            let seen = drawnRevision[slot]
            if seen != source.revision {
                let out = points[slot].contents().assumingMemoryBound(to: PackedVertex.self)
                for (i, chunk) in source.chunks.enumerated() where chunk.revision > seen {
                    source.pack(chunk: i, into: out)
                }
                drawnRevision[slot] = source.revision
            }
            return points[slot]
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

        func pipeline(_ vertex: String, _ fragment: String, blends: Bool) -> (any MTLRenderPipelineState)? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = Self.samples
            d.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            let color = d.colorAttachments[0]!
            color.pixelFormat = view.colorPixelFormat
            color.isBlendingEnabled = blends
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
        guard let model = pipeline("modelVertex", "modelFragment", blends: false),
            let background = pipeline("backgroundVertex", "backgroundFragment", blends: false),
            let ring = pipeline("ringVertex", "ringFragment", blends: true),
            let nearer = depth(.greater, writes: true),
            let overwrite = depth(.always, writes: true),
            let ignore = depth(.always, writes: false)
        else { return nil }
        modelPipeline = model
        backgroundPipeline = background
        ringPipeline = ring
        self.nearer = nearer
        self.overwrite = overwrite
        self.ignore = ignore
    }

    func draw(_ session: SculptSession, bubble: Bubble?, in view: MTKView) {
        guard let mesh = session.mesh, session.viewport.size.x > 0 else { return }
        if gpuMesh?.source !== mesh { gpuMesh = GPUMesh(mesh, device: device) }
        guard let gpuMesh else { return }

        inFlight.wait()
        let slot = frame % Self.framesInFlight
        frame += 1
        let points = gpuMesh.update(slot)

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
            let commands = queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else {
            inFlight.signal()
            return
        }

        let camera = session.camera, viewport = session.viewport
        let object = session.document.scene.worldMatrix(of: session.activeID)
        let inverse = object.affineInverse
        var uniforms = FrameUniforms(
            clipFromWorld: camera.projectionMatrix(viewport) * camera.viewMatrix,
            worldFromObject: object,
            worldNormalFromObject: Mat4(
                Vec4(inverse.c0.x, inverse.c1.x, inverse.c2.x, 0),
                Vec4(inverse.c0.y, inverse.c1.y, inverse.c2.y, 0),
                Vec4(inverse.c0.z, inverse.c1.z, inverse.c2.z, 0), Vec4(0, 0, 0, 1)),
            eye: Vec4(camera.position, 1),
            keyLight: Vec4((camera.right * -0.55 + camera.up * 0.75 + camera.back * 0.6).normalized(), 0),
            up: Vec4(camera.up, 0), circle: .zero)
        drawPicture(uniforms, session: session, mesh: gpuMesh, points: points, lineScale: 1, encoder)

        if let bubble, let cursor = session.cursor {
            // The same picture again, closer, inside a circle.
            let pixels = Float(view.drawableSize.width) / viewport.size.x
            let radius = Float(bubble.diameter) / 2 * pixels
            let middle = Vec2(Float(bubble.center.x), Float(bubble.center.y)) * pixels
            uniforms.clipFromWorld = camera.bubbleProjection(
                viewport, around: cursor.point, diameter: Float(bubble.diameter),
                magnification: Float(bubble.magnification)) * camera.viewMatrix
            uniforms.circle = Vec4(middle.x, middle.y, radius, 0)
            encoder.setViewport(MTLViewport(
                originX: Double(middle.x - radius), originY: Double(middle.y - radius),
                width: Double(radius * 2), height: Double(radius * 2), znear: 0, zfar: 1))
            drawPicture(
                uniforms, session: session, mesh: gpuMesh, points: points,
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

    private func drawPicture(
        _ frame: FrameUniforms, session: SculptSession, mesh: GPUMesh, points: any MTLBuffer,
        lineScale: Float, _ encoder: any MTLRenderCommandEncoder
    ) {
        var frame = frame
        let size = MemoryLayout<FrameUniforms>.stride
        encoder.setVertexBytes(&frame, length: size, index: 1)
        encoder.setFragmentBytes(&frame, length: size, index: 1)

        encoder.setRenderPipelineState(backgroundPipeline)
        encoder.setDepthStencilState(overwrite)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(modelPipeline)
        encoder.setDepthStencilState(nearer)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        encoder.setVertexBuffer(points, offset: 0, index: 0)
        let clipFromObject = frame.clipFromWorld * frame.worldFromObject
        for run in mesh.source.visibleRuns(clipFromObject) {
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: run.count * 3, indexType: .uint32,
                indexBuffer: mesh.indices, indexBufferOffset: run.lowerBound * 12)
        }

        guard let cursor = session.cursor, let spot = cursor.surface else { return }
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
