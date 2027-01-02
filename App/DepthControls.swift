import ArtCore
import SwiftUI

/// The round window that shows what the finger is doing from the side, which is the only place
/// near and far can be seen.
struct SideWindow: Equatable {
    static let diameter: CGFloat = 128

    var view: SideView
    /// On screen.
    var center: CGPoint
    /// The way to the viewer, as the window shows it. Mostly to the left.
    var toViewer: CGVector

    /// Keeps to the side of the screen the finger isn't on, out of the way of the hand, which
    /// comes from below.
    init(_ view: SideView, finger: Vec2, seenFrom camera: OrbitCamera, before: SideWindow?, in viewport: Viewport) {
        self.view = view
        let r = Self.diameter / 2, width = CGFloat(viewport.size.x)
        let y = CGFloat(viewport.topInset) + r + 4, right = width - 16 - r
        // Room for the eye beside it.
        let left = 42 + r
        func isClear(_ x: CGFloat) -> Bool { hypot(CGFloat(finger.x) - x, CGFloat(finger.y) - y) > r + 34 }
        if let before, isClear(before.center.x) {
            center = CGPoint(x: before.center.x, y: y)
        } else {
            center = CGPoint(x: CGFloat(finger.x) > width / 2 ? left : right, y: y)
        }
        let away = camera.position - view.tip
        let way = CGVector(dx: CGFloat(away.dot(view.camera.right)), dy: -CGFloat(away.dot(view.camera.up)))
        let length = max(hypot(way.dx, way.dy), 0.0001)
        toViewer = CGVector(dx: way.dx / length, dy: way.dy / length)
    }

    /// Where a place shows on screen.
    fileprivate func point(_ p: Vec3) -> CGPoint? {
        view.place(p, inWindow: Float(Self.diameter)).map {
            CGPoint(x: center.x - Self.diameter / 2 + CGFloat($0.x), y: center.y - Self.diameter / 2 + CGFloat($0.y))
        }
    }
}

/// What is drawn over the window: the pane seen from its edge, the way the clay went, and who is
/// looking from where. The picture itself is drawn by the renderer.
struct SideWindowFrame: View {
    let studio: Studio

    var body: some View {
        if let window = studio.sideWindow {
            let r = SideWindow.diameter / 2
            SwiftUI.Canvas { context, _ in
                let circle = Path(ellipseIn: CGRect(
                    x: window.center.x - r, y: window.center.y - r, width: r * 2, height: r * 2))
                context.drawLayer { layer in
                    layer.clip(to: circle)
                    draw(window, in: &layer)
                }
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: .black.opacity(0.5), radius: 8))
                    layer.stroke(circle, with: .color(.white.opacity(0.8)), lineWidth: 2)
                }
            }
            .overlay {
                Image(systemName: "eye.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(.black.opacity(0.75), in: .circle)
                    .overlay { Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5) }
                    .position(x: window.center.x + window.toViewer.dx * (r + 14), y: window.center.y + window.toViewer.dy * (r + 14))
                Text("From the side")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.75), in: .capsule)
                    .position(x: window.center.x, y: window.center.y + r + 15)
            }
            .transition(.opacity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("From the side")
            .accessibilityIdentifier("side-view")
        }
    }

    private func draw(_ window: SideWindow, in context: inout GraphicsContext) {
        let side = window.view
        guard let tip = window.point(side.tip) else { return }
        let reach = side.camera.distance * 0.5
        if let a = window.point(side.tip - side.pane.upward * reach), let b = window.point(side.tip + side.pane.upward * reach) {
            var line = Path()
            line.move(to: a)
            line.addLine(to: b)
            context.stroke(line, with: .color(Color(red: 0.75, green: 0.82, blue: 1).opacity(0.7)), lineWidth: 1.5)
        }
        if let start = side.start.flatMap(window.point) {
            var way = Path()
            way.move(to: start)
            way.addLine(to: tip)
            context.stroke(way, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            context.stroke(way, with: .color(.orange), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6)), with: .color(.white))
        }
        let dot = Path(ellipseIn: CGRect(x: tip.x - 5.5, y: tip.y - 5.5, width: 11, height: 11))
        context.fill(dot, with: .color(.orange))
        context.stroke(dot, with: .color(.white), lineWidth: 1.5)
    }
}

/// A dot on the spot that can still be moved, once the finger has let go of it, and beside it the
/// grip to drag it by. The finger is then on neither.
struct SpotMark: View {
    let studio: Studio
    /// What was just drawn is marked for a moment only, since the next line may well go right there.
    @State private var isFresh = true

    private struct Mark: Equatable {
        var count: Int
        var isNext: Bool
    }

    var body: some View {
        if let spot = studio.steeredSpot {
            let isPlain = isFresh || studio.mode != .draw || studio.sideWindow != nil
            ZStack {
                if let grip = studio.grip { handle(at: CGPoint(x: CGFloat(grip.at.x), y: CGFloat(grip.at.y)), from: spot).opacity(isPlain ? 1 : 0.55) }
                Circle()
                    .fill(.orange)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .frame(width: 13, height: 13)
                    .opacity(isPlain ? 1 : 0)
                    .position(spot)
                    .accessibilityHidden(true)
            }
                .task(id: Mark(count: studio.markCount, isNext: studio.steersNext)) {
                    isFresh = true
                    try? await Task.sleep(for: .seconds(2.5))
                    if !Task.isCancelled { withAnimation(.easeOut) { isFresh = false } }
                }
        }
    }
}

extension SpotMark {
    private func handle(at place: CGPoint, from spot: CGPoint) -> some View {
        ZStack {
            Path { line in
                line.move(to: spot)
                line.addLine(to: place)
            }
            .stroke(.orange, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .shadow(color: .black.opacity(0.5), radius: 2)
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.orange, in: .circle)
                .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
                .shadow(color: .black.opacity(0.5), radius: 4)
                .position(place)
                .accessibilityElement()
                .accessibilityLabel("Move it")
                .accessibilityHint("Drag to move what you just made, slower than your finger")
                .accessibilityIdentifier("grip")
        }
    }
}

/// Pushes what was pulled or drawn nearer or farther. It rolls like a wheel under the thumb: it
/// has no end, and each slide goes on from the last.
struct DepthBar: View {
    let studio: Studio
    @State private var last: CGFloat?
    /// Goes back to false by itself, also when the system takes the finger away.
    @GestureState private var isHeld = false
    @State private var rolled: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            if studio.mode == .draw { target }
            wheel
        }
    }

    /// Whether it moves the last line, or only where the next one goes.
    private var target: some View {
        HStack(spacing: 0) {
            choice("Last", studio.isLastPuff ? "puff" : "line", isOn: studio.hasLastMark, isChosen: !studio.steersNext) { studio.steersNext = false }
            choice("Next", studio.pen == .puff ? "puff" : "line", isOn: true, isChosen: studio.steersNext, studio.aimNext)
        }
        .padding(.horizontal, 4)
        .frame(height: 46)
        .glassEffect(.panel.interactive(), in: .capsule)
    }

    private func choice(_ title: String, _ what: String, isOn: Bool, isChosen: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text("\(title)\n\(what)")
                .font(.system(size: 11.5, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineSpacing(-1)
                .foregroundStyle(isChosen ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(isOn ? 0.8 : 0.3)))
                .frame(width: 46, height: 40)
                .background { if isChosen { Capsule().fill(.white.opacity(0.13)) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
        .accessibilityLabel(title == "Last" ? "Move the last line" : "Move where the next line goes")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("depth-\(title.lowercased())")
    }

    private var wheel: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) { arrow("chevron.compact.left"); Text("Nearer") }
            ticks
            HStack(spacing: 4) { Text("Farther"); arrow("chevron.compact.right") }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 13)
        .frame(height: 46)
        .contentShape(.capsule)
        .glassEffect(.panel.interactive(), in: .capsule)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let step = drag.translation.width - (last ?? 0)
                    last = drag.translation.width
                    guard step != 0 else { return }
                    rolled += step
                    studio.steer(by: step)
                }
                .updating($isHeld) { _, isHeld, _ in isHeld = true }
        )
        .onChange(of: isHeld) {
            guard !isHeld else { return }
            studio.endSteering(isLearned: last != nil)
            last = nil
        }
        .onDisappear { studio.endSteering(isLearned: false) }
        .sensoryFeedback(.selection, trigger: Int((rolled / 12).rounded()))
        .accessibilityElement()
        .accessibilityLabel("Nearer or farther")
        .accessibilityIdentifier("depth")
        .accessibilityAdjustableAction { direction in
            studio.steer(by: direction == .increment ? 12 : -12)
            studio.endSteering()
        }
    }

    private func arrow(_ name: String) -> some View {
        Image(systemName: name).foregroundStyle(.white.opacity(0.6))
    }

    private var ticks: some View {
        SwiftUI.Canvas { context, size in
            let gap: CGFloat = 12, middle = size.width / 2
            var x = (middle + rolled).truncatingRemainder(dividingBy: gap)
            while x < size.width {
                // Like the edge of a wheel: closer together and fainter toward the ends.
                let way = (x - middle) / middle
                let at = middle + sin(way * .pi / 2) * middle
                var tick = Path()
                tick.move(to: CGPoint(x: at, y: size.height * 0.28))
                tick.addLine(to: CGPoint(x: at, y: size.height * 0.72))
                context.stroke(
                    tick, with: .color(.orange.opacity(0.25 + 0.75 * cos(way * .pi / 2))),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
                x += gap
            }
            // Stays put, so the ticks can be seen to roll by.
            context.fill(
                Path(roundedRect: CGRect(x: middle - 2, y: size.height * 0.16, width: 4, height: size.height * 0.68), cornerRadius: 2),
                with: .color(.white))
        }
    }
}
