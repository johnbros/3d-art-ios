import ArtCore
import MetalKit
import SwiftUI

/// The picture, and the fingers on it.
struct Canvas: UIViewRepresentable {
    let studio: Studio
    /// How much of the screen the controls cover, top and bottom.
    let topInset: CGFloat
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> CanvasView { CanvasView(studio: studio) }

    func updateUIView(_ view: CanvasView, context: Context) {
        view.insets = (Float(topInset), Float(bottomInset))
        view.wakeUp()
    }
}

final class CanvasView: MTKView, MTKViewDelegate {
    private let studio: Studio
    private var renderer: Renderer?
    /// Frames drawn since anything last moved.
    private var restingFrames = 0

    var insets: (top: Float, bottom: Float) = (0, 0) {
        didSet { if insets != oldValue { fitViewport() } }
    }

    // For the speed readout.
    private var frameTimes: [Double] = []
    private var lastReadout = 0.0

    init(studio: Studio) {
        self.studio = studio
        super.init(frame: .zero, device: nil)
        renderer = Renderer(view: self)
        delegate = self
        isMultipleTouchEnabled = true
        preferredFramesPerSecond = 120
        isAccessibilityElement = true
        accessibilityLabel = "Model"
        accessibilityIdentifier = "canvas"
        accessibilityTraits = .allowsDirectInteraction
        studio.wake = { [weak self] in self?.wakeUp() }
        studio.takePicture = { [weak self] width, height in
            guard let self else { return nil }
            return renderer?.picture(of: self.studio.session, width: width, height: height)
        }
        studio.finishPicture = { [weak self] shape, progress in
            guard let self else { return nil }
            return await renderer?.finishedPicture(of: self.studio.session, shape: shape, progress: progress)
        }
        studio.takeVideoPicture = { [weak self] side, moment in
            guard let self else { return nil }
            return renderer?.picture(of: self.studio.session, width: side, height: side, moment: moment)
        }
    }

    required init(coder: NSCoder) { fatalError("Made in code only") }

    /// Tests on a slow computer go without, unless they are after the looks.
    private static let refines = !ProcessInfo.processInfo.arguments.contains("-startFresh")
        || ProcessInfo.processInfo.arguments.contains("-refines")

    private static let tellsTests = ProcessInfo.processInfo.arguments.contains("-tellTests")

    /// What is in hand. Tests that play long pieces read more, to notice a finger that missed.
    override var accessibilityValue: String? {
        get { Self.tellsTests ? studio.session.standing : studio.mode == .shapes && studio.isPicked ? "\(studio.activeName) is picked" : nil }
        set {}
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitViewport()
    }

    private func fitViewport() {
        let size = Vec2(Float(bounds.width), Float(bounds.height))
        guard size.x > 0, size.y > 0 else { return }
        studio.session.viewport = Viewport(size: size, topInset: insets.top, bottomInset: insets.bottom)
        wakeUp()
    }

    func wakeUp() {
        restingFrames = 0
        isPaused = false
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { wakeUp() }

    func draw(in view: MTKView) {
        let start = CACurrentMediaTime()
        let session = studio.session
        let busy = session.tick(time: start)
        // Only the sculpting. Drawing may also wait for the screen, which isn't work.
        noteSpeed(start: start, end: CACurrentMediaTime())
        studio.refresh()
        restingFrames = busy ? 0 : restingFrames + 1
        let improves = renderer?.draw(
            session, bubble: studio.bubble, side: studio.sideWindow, isResting: restingFrames > 5 && Self.refines, in: self) ?? false
        // Stop drawing when nothing moves and the picture is as good as it gets, which saves battery and
        // heat. A few extra frames let every copy of the points catch up first.
        if restingFrames > 6, !improves, !studio.showsSpeed { isPaused = true }
    }

    private func noteSpeed(start: Double, end: Double) {
        guard studio.showsSpeed else {
            if studio.readout != nil { studio.show(nil) }
            return
        }
        frameTimes.append(end - start)
        guard start - lastReadout > 0.5 else { return }
        let heat = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "cool"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "too hot"
        @unknown default: "unknown"
        }
        studio.show(Studio.Readout(
            framesPerSecond: Int((Double(frameTimes.count) / (start - lastReadout)).rounded()),
            milliseconds: (frameTimes.max() ?? 0) * 1000,
            graphicsMilliseconds: (renderer?.lastGPUSeconds ?? 0) * 1000, heat: heat))
        frameTimes.removeAll(keepingCapacity: true)
        lastReadout = start
    }

    // MARK: Fingers

    private func sample(_ touch: UITouch, id: UITouch) -> TouchSample {
        // The precise location is steadier than the ordinary one for drawing.
        let p = touch.preciseLocation(in: self)
        return TouchSample(
            id: ObjectIdentifier(id).hashValue, point: Vec2(Float(p.x), Float(p.y)),
            time: touch.timestamp)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            studio.session.touchBegan(sample(touch, id: touch))
        }
        wakeUp()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // The screen senses fingers more often than it draws. Use every reading.
            for part in event?.coalescedTouches(for: touch) ?? [touch] {
                studio.session.touchMoved(sample(part, id: touch))
            }
        }
        wakeUp()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { studio.session.touchEnded(sample(touch, id: touch)) }
        wakeUp()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        studio.session.touchesCancelled()
        wakeUp()
    }
}
