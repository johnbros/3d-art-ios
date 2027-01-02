import ArtCore
import MetalKit
import SwiftUI

/// The painting, and the fingers on it.
struct PaintOverCanvas: UIViewRepresentable {
    let studio: PaintOverStudio
    /// How much of the screen the controls cover, top and bottom.
    let topInset: CGFloat
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> PaintOverCanvasView { PaintOverCanvasView(studio: studio) }

    func updateUIView(_ view: PaintOverCanvasView, context: Context) { view.insets = (Float(topInset), Float(bottomInset)) }
}

final class PaintOverCanvasView: MTKView, MTKViewDelegate {
    private let studio: PaintOverStudio
    private var painting: PaintOver { studio.painting }
    private var size: Vec2 { Vec2(Float(painting.width), Float(painting.height)) }

    private var queue: (any MTLCommandQueue)?
    private var pipeline: (any MTLRenderPipelineState)?
    private var picture: (any MTLTexture)?
    /// The picture isn't written to while it is being drawn.
    private let drawing = DispatchSemaphore(value: 1)

    private var fingers = TouchInterpreter()
    private var viewport = Viewport(size: .zero)
    private var sight = PaintOverSight()
    private var hasSight = false
    /// A move of the view that is under way.
    private var jump: (from: PaintOverSight, to: PaintOverSight, start: Double)?
    private var tip: Vec2?
    /// The last tap left a mark, which the second tap of two takes back.
    private var hasJustDabbed = false
    private var restingFrames = 0

    var insets: (top: Float, bottom: Float) = (0, 0) {
        didSet { if insets != oldValue { fitViewport() } }
    }

    // Matches PaintedPlace in PaintOver.metal.
    private struct Place {
        var box: Vec4
        var screen: Vec4
        var circle: Vec4
    }

    init(studio: PaintOverStudio) {
        self.studio = studio
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm_srgb
        clearColor = MTLClearColor(red: 0.008, green: 0.008, blue: 0.011, alpha: 1)
        queue = device?.makeCommandQueue()
        let library = device?.makeDefaultLibrary(), d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library?.makeFunction(name: "paintedVertex")
        d.fragmentFunction = library?.makeFunction(name: "paintedFragment")
        d.colorAttachments[0].pixelFormat = colorPixelFormat
        pipeline = try? device?.makeRenderPipelineState(descriptor: d)
        let t = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: studio.painting.width, height: studio.painting.height, mipmapped: false)
        t.usage = .shaderRead
        t.storageMode = .shared
        picture = device?.makeTexture(descriptor: t)
        studio.painting.markAll()
        delegate = self
        isMultipleTouchEnabled = true
        preferredFramesPerSecond = 120
        isAccessibilityElement = true
        accessibilityLabel = "Painting"
        accessibilityIdentifier = "painting"
        accessibilityTraits = .allowsDirectInteraction
        studio.wake = { [weak self] in self?.wakeUp() }
        studio.showWhole = { [weak self] in
            guard let self else { return }
            go(to: .whole(size, in: viewport))
        }
    }

    required init(coder: NSCoder) { fatalError("Made in code only") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitViewport()
    }

    private func fitViewport() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        viewport = Viewport(
            size: Vec2(Float(bounds.width), Float(bounds.height)), topInset: insets.top, bottomInset: insets.bottom)
        if !hasSight || insets == (0, 0) {
            sight = .whole(size, in: viewport)
            hasSight = insets != (0, 0)
        }
        wakeUp()
    }

    func wakeUp() {
        restingFrames = 0
        isPaused = false
    }

    private func go(to new: PaintOverSight) {
        jump = (sight, new, CACurrentMediaTime())
        wakeUp()
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { wakeUp() }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        for action in fingers.tick(time: now) { act(action) }
        if let jump {
            let t = min(1, Float((now - jump.start) / 0.28))
            sight = .blend(jump.from, jump.to, t * t * (3 - 2 * t))
            if t >= 1 { self.jump = nil }
        }
        painting.showStroke()
        let loupe = makeLoupe()
        studio.show(
            ring: tip.map { (CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)), studio.tool == .pick ? 9 : CGFloat(studio.setting.radius)) },
            loupe: loupe)
        guard viewport.size.x > 0, let picture, let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
            let commands = queue?.makeCommandBuffer()
        else { return }
        drawing.wait()
        upload(to: picture)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            drawing.signal()
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(picture, index: 0)
        let pixels = Float(drawableSize.width) / viewport.size.x
        func show(_ sight: PaintOverSight, circle: Vec4) {
            let box = size * sight.scale
            var place = Place(
                box: Vec4(sight.corner.x, sight.corner.y, box.x, box.y), screen: Vec4(viewport.size.x, viewport.size.y, pixels, 0),
                circle: circle)
            encoder.setVertexBytes(&place, length: MemoryLayout<Place>.stride, index: 0)
            encoder.setFragmentBytes(&place, length: MemoryLayout<Place>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        show(sight, circle: .zero)
        if let loupe, let tip {
            var closer = sight
            let center = Vec2(Float(loupe.center.x), Float(loupe.center.y)), times = Float(loupe.magnification)
            closer.scale *= times
            closer.corner = center + (sight.corner - tip) * times
            show(closer, circle: Vec4(center.x * pixels, center.y * pixels, Float(loupe.diameter) / 2 * pixels, 0))
        }
        encoder.endEncoding()
        commands.present(drawable)
        let drawing = drawing
        commands.addCompletedHandler { @Sendable _ in drawing.signal() }
        commands.commit()
        // Rests when nothing moves, to save battery.
        restingFrames = jump != nil || !fingers.isIdle ? 0 : restingFrames + 1
        if restingFrames > 3 { isPaused = true }
    }

    /// Sends only the squares that changed.
    private func upload(to picture: any MTLTexture) {
        let changes = painting.takeChanges()
        guard !changes.isEmpty else { return }
        painting.compose(changes) { square, dots in
            picture.replace(
                region: MTLRegionMake2D(square.x, square.y, square.width, square.height), mipmapLevel: 0, withBytes: dots,
                bytesPerRow: square.width * 4)
        }
    }

    /// Shows what a small brush does under the finger.
    private func makeLoupe() -> Renderer.Bubble? {
        guard let tip, studio.tool == .pick || studio.setting.radius < 20 else { return nil }
        let diameter: Float = 104, center = BubbleLayout.center(finger: tip, diameter: diameter, in: viewport)
        return Renderer.Bubble(
            center: CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)), diameter: CGFloat(diameter), magnification: 1.6)
    }

    // MARK: Fingers

    private func act(_ action: TouchAction) {
        switch action {
        case .strokeBegan(let p):
            hasJustDabbed = false
            jump = nil
            tip = p
            if studio.tool == .pick { studio.pick(at: sight.toPicture(p)) } else { studio.begin(at: sight.toPicture(p), scale: sight.scale) }
        case .strokeMoved(let p):
            tip = p
            if studio.tool == .pick { studio.pick(at: sight.toPicture(p)) } else { painting.moveStroke(to: sight.toPicture(p)) }
        case .strokeEnded, .strokeCancelled:
            tip = nil
            if studio.tool == .pick { studio.tool = .brush } else { studio.end(isCancelled: action == .strokeCancelled) }
        case .tap(let p):
            if studio.tool == .pick {
                studio.pick(at: sight.toPicture(p))
                studio.tool = .brush
            } else {
                let before = painting.revision
                studio.begin(at: sight.toPicture(p), scale: sight.scale)
                studio.end()
                hasJustDabbed = painting.revision != before
            }
        case .doubleTap(let p):
            if hasJustDabbed { studio.undo() }
            hasJustDabbed = false
            go(to: sight.jumped(to: p, size, in: viewport))
        case .panZoom(let drag, let scale, let center):
            jump = nil
            sight.move(by: drag, zoom: scale, around: center, size, in: viewport)
        case .undo: studio.undo()
        case .redo: studio.redo()
        case .orbit: break
        }
    }

    private func sample(_ touch: UITouch, id: UITouch) -> TouchSample {
        let p = touch.preciseLocation(in: self)
        return TouchSample(id: ObjectIdentifier(id).hashValue, point: Vec2(Float(p.x), Float(p.y)), time: touch.timestamp)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            for action in fingers.began(sample(touch, id: touch), isOnModel: { _ in true }) { act(action) }
        }
        wakeUp()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            for part in event?.coalescedTouches(for: touch) ?? [touch] {
                for action in fingers.moved(sample(part, id: touch)) { act(action) }
            }
        }
        wakeUp()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { for action in fingers.ended(sample(touch, id: touch)) { act(action) } }
        wakeUp()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for action in fingers.cancelled() { act(action) }
        tip = nil
        wakeUp()
    }
}
