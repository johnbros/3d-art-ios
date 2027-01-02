import ArtCore
import SwiftUI

/// Painting on top of a picture of a scene. Laid out like the rest of the app: brushes under the
/// thumbs, and what is used now and then at the top.
struct PaintOverScreen: View {
    @Bindable var studio: PaintOverStudio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Namespace private var choice
    @State private var isColoring = false
    @State private var isChoosingBrush = false
    @State private var showsLayers = false
    @State private var isLeaving = false

    private static let barHeight: CGFloat = 64
    private static let dockHeight: CGFloat = 164

    var body: some View {
        GeometryReader { screen in
            ZStack {
                PaintOverCanvas(
                    studio: studio, topInset: screen.safeAreaInsets.top + Self.barHeight,
                    bottomInset: screen.safeAreaInsets.bottom + Self.dockHeight
                )
                .ignoresSafeArea()
                .allowsHitTesting(!studio.isBusy && !isLeaving)

                overlays.ignoresSafeArea().allowsHitTesting(false)

                VStack(spacing: 0) {
                    topBar
                    notes
                    Spacer()
                    dock
                }
                .allowsHitTesting(!studio.isBusy && !isLeaving)
                // Out of the way while the finger is down.
                .opacity(studio.ring == nil ? 1 : 0.3)
                .animation(.easeInOut(duration: 0.2), value: studio.ring == nil)
            }
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .tint(.orange)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .bottom)
        .sheet(item: $studio.outgoing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
        .alert(
            "Something went wrong", isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(studio.message ?? "")
        }
        .onChange(of: phase) { if phase != .active { studio.saveBeforeLeaving() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            studio.change { $0.forgetUndo() }
        }
    }

    // MARK: Over the picture

    private var overlays: some View {
        ZStack {
            Color.clear
            PaintOverRing(studio: studio)
            if studio.isAdjustingBrush { PaintOverBrushPreview(studio: studio) }
            if let (text, share) = studio.progress {
                VStack(spacing: 14) {
                    if let share { ProgressView(value: share).frame(width: 180) } else { ProgressView().controlSize(.large) }
                    Text(text).font(.callout.weight(.medium))
                }
                .padding(24)
                .glassEffect(.panel, in: .rect(cornerRadius: 26))
            }
        }
    }

    // MARK: Top

    private var topBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    isLeaving = true
                    Task {
                        if await studio.finish() { dismiss() }
                        isLeaving = false
                    }
                } label: {
                    RoundLabel(symbol: "checkmark", title: "Done")
                }
                .glassEffect(.panel.interactive(), in: .circle)
                .accessibilityLabel("Done")
                .accessibilityIdentifier("done painting")

                Spacer()

                HStack(spacing: 2) {
                    Button { studio.staysInside.toggle() } label: {
                        RoundLabel(
                            symbol: "circle.dashed.inset.filled", title: "Inside",
                            tint: studio.staysInside ? .orange : .white.opacity(0.7))
                    }
                    .accessibilityLabel("Stay inside what I start on")
                    .accessibilityValue(studio.staysInside ? "On" : "Off")
                    .accessibilityIdentifier("inside")

                    Button { showsLayers = true } label: { RoundLabel(symbol: "square.3.layers.3d", title: "Layers") }
                        .popover(isPresented: $showsLayers, arrowEdge: .top) { LayerPanel(studio: studio) }
                        .accessibilityLabel("Layers")
                        .accessibilityIdentifier("layers")

                    Button(action: studio.send) { RoundLabel(symbol: "square.and.arrow.up", title: "Send") }
                        .accessibilityLabel("Send")
                        .accessibilityIdentifier("send painting")

                    Menu {
                        Button(action: studio.turnIntoStrokes) {
                            Text("Brush strokes all over")
                            Text("Repaints the picture under your paint")
                            Image(systemName: "wand.and.sparkles")
                        }
                        Button(action: studio.takeAgain) {
                            Text("Take the picture again")
                            Text("Same view, with the scene as it is now. Your paint stays.")
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                        }
                        .disabled(!studio.canTakeAgain)
                        Button("See all of it", systemImage: "arrow.down.right.and.arrow.up.left") { studio.showWhole() }
                    } label: {
                        RoundLabel(symbol: "ellipsis", title: "More")
                    }
                    .menuOrder(.fixed)
                    .accessibilityLabel("Options")
                    .accessibilityIdentifier("painting options")
                }
                .padding(.horizontal, 4)
                .glassEffect(.panel.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: Self.barHeight)
    }

    @ViewBuilder private var notes: some View {
        if let text = studio.notice {
            Text(text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.panel, in: .rect(cornerRadius: 22))
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(.blurReplace)
                .allowsHitTesting(false)
                .accessibilityIdentifier("notice")
        } else if studio.isUnsaved {
            card("Not saved yet. The phone may be full, so make some room.", "Try now") { Task { await studio.save() } }
        } else if studio.isOutdated {
            card("The scene has changed since. Use the new look? Your paint stays.", "Update", studio.takeAgain)
        } else if studio.isUntouched, !studio.isBusy {
            card("A good start: brush strokes all over. Then paint on top.", "Do it", studio.turnIntoStrokes)
        }
    }

    private func card(_ text: String, _ button: String, _ act: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: act) {
                Text(button)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(.orange, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(button.lowercased())
        }
        .padding(.leading, 18)
        .padding(.trailing, 9)
        .padding(.vertical, 8)
        .glassEffect(.panel, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .transition(.blurReplace)
    }

    // MARK: Bottom

    private var dock: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 12) {
                tools.frame(height: 58)
                HStack(alignment: .top) {
                    // As wide as the dial, so undo stays in the middle.
                    Color.clear.frame(width: 66, height: 66)
                    Spacer()
                    HStack(spacing: 2) {
                        Button(action: studio.undo) { RoundLabel(symbol: "arrow.uturn.backward", isOn: studio.canUndo) }
                            .disabled(!studio.canUndo)
                            .accessibilityLabel("Undo")
                            .accessibilityIdentifier("undo painting")
                        Button(action: studio.redo) { RoundLabel(symbol: "arrow.uturn.forward", isOn: studio.canRedo) }
                            .disabled(!studio.canRedo)
                            .accessibilityLabel("Redo")
                            .accessibilityIdentifier("redo painting")
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .glassEffect(.panel.interactive(), in: .capsule)
                    .frame(height: 66)
                    Spacer()
                    Captioned("Size", isPointedOut: false) { PaintOverDial(studio: studio) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            tool(.brush, studio.brush.title) {
                // The brush that is in hand already opens the box with the others.
                if studio.tool == .brush { isChoosingBrush = true } else { studio.tool = .brush }
            } art: {
                Image(systemName: studio.brush.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold)).offset(x: 9, y: -3)
                    }
            }
            .popover(isPresented: $isChoosingBrush, arrowEdge: .bottom) {
                BrushBox(chosen: studio.brush) {
                    isChoosingBrush = false
                    studio.brush = $0
                }
            }
            tool(.smudge, "Smudge") { studio.tool = .smudge } art: { Image(systemName: "hand.point.up.left").font(.system(size: 18, weight: .medium)) }
            tool(.erase, "Erase") { studio.tool = .erase } art: { Image(systemName: "eraser").font(.system(size: 18, weight: .medium)) }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 30).padding(.horizontal, 3)
            tool(.pick, "Pick") { studio.tool = .pick } art: { Image(systemName: "eyedropper").font(.system(size: 18, weight: .medium)) }
            Button { isColoring = true } label: {
                ToolLabel(title: "Color", isChosen: false, isOn: studio.inHand.usesColor, choice: choice) {
                    Circle()
                        .fill(Color(studio.setting.color))
                        .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5) }
                        .frame(width: 21, height: 21)
                }
            }
            .disabled(!studio.inHand.usesColor)
            .popover(isPresented: $isColoring, arrowEdge: .bottom) {
                SwatchGrid(chosen: studio.setting.color) { studio.setting.color = $0 }
            }
            .accessibilityIdentifier("painting color")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.tool)
    }

    private func tool<Art: View>(
        _ tool: PaintOverStudio.Tool, _ title: String, _ act: @escaping () -> Void, @ViewBuilder art: @escaping () -> Art
    ) -> some View {
        Button { withAnimation(.snappy(duration: 0.25)) { act() } } label: {
            ToolLabel(title: title, isChosen: studio.tool == tool, isOn: true, choice: choice, art: art)
        }
        .accessibilityAddTraits(studio.tool == tool ? .isSelected : [])
        .accessibilityIdentifier("painting-\(tool.rawValue)")
    }
}

extension PaintOverBrush {
    var symbol: String {
        switch self {
        case .paint: "paintbrush.pointed"
        case .rough: "circle.dotted"
        case .soft: "aqi.medium"
        case .brushwork: "paintbrush"
        case .shadow: "shadow"
        case .light: "sun.max"
        case .mist: "cloud.fog"
        case .leaves: "leaf"
        case .sparks: "sparkles"
        case .smudge: "hand.point.up.left"
        case .erase: "eraser"
        }
    }
}

/// Every brush with a stroke it really made.
private struct BrushBox: View {
    let chosen: PaintOverBrush
    let choose: (PaintOverBrush) -> Void
    @State private var samples: [PaintOverBrush: UIImage] = Self.made
    private static var made: [PaintOverBrush: UIImage] = [:]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(104), spacing: 8), count: 3), spacing: 8) {
            ForEach(PaintOverBrush.choices, id: \.self) { brush in
                let isChosen = brush == chosen
                Button { choose(brush) } label: {
                    VStack(spacing: 5) {
                        Group {
                            if let sample = samples[brush] { Image(uiImage: sample).resizable() } else { Color.white.opacity(0.08) }
                        }
                        .frame(width: 104, height: 62)
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(isChosen ? .orange : .white.opacity(0.15), lineWidth: isChosen ? 2.5 : 1)
                        }
                        Text(brush.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isChosen ? .orange : .white.opacity(0.85))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(brush.title)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("paint-brush-\(brush.rawValue)")
            }
        }
        .padding(14)
        .frame(width: 104 * 3 + 16 + 28)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
        .task {
            for brush in PaintOverBrush.choices where samples[brush] == nil {
                samples[brush] = UIImage(cgImage: await Self.sample(brush).image)
            }
            Self.made = samples
        }
    }

    @concurrent nonisolated private static func sample(_ brush: PaintOverBrush) async -> FlatPicture { PaintOver.sample(of: brush) }
}

/// What lies on top of what.
private struct LayerPanel: View {
    let studio: PaintOverStudio

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Button { studio.change { $0.addLayer() } } label: {
                    Label("Add", systemImage: "plus").font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(height: 36)
                        .background(.white.opacity(0.12), in: .capsule)
                }
                .disabled(studio.layers.count >= PaintOver.layerLimit)
                .accessibilityIdentifier("add layer")
            }
            .padding(.bottom, 4)
            ForEach(studio.layers.reversed()) { row($0) }
            HStack(spacing: 10) {
                Image(systemName: "camera").frame(width: 32)
                Text("Picture of your scene").font(.subheadline)
                Spacer()
            }
            .foregroundStyle(.white.opacity(0.6))
            .frame(height: 42)
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .padding(16)
        .frame(width: 312)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }

    private func row(_ layer: PaintLayer) -> some View {
        let isChosen = layer.id == studio.current
        return VStack(spacing: 2) {
            HStack(spacing: 10) {
                Button { studio.change { $0.showLayer(layer.id, !layer.isVisible) } } label: {
                    Image(systemName: layer.isVisible ? "eye" : "eye.slash").frame(width: 32, height: 42).contentShape(.rect)
                }
                .accessibilityLabel(layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)")
                Button { studio.change { $0.choose(layer.id) } } label: {
                    HStack {
                        Text(layer.name).font(.subheadline.weight(isChosen ? .semibold : .regular))
                        Spacer()
                    }
                    .frame(height: 42)
                    .contentShape(.rect)
                }
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                if isChosen {
                    Button { studio.change { $0.moveLayer(layer.id, up: true) } } label: { icon("chevron.up") }
                        .disabled(studio.layers.last?.id == layer.id)
                        .accessibilityLabel("Move up")
                    Button { studio.change { $0.moveLayer(layer.id, up: false) } } label: { icon("chevron.down") }
                        .disabled(studio.layers.first?.id == layer.id)
                        .accessibilityLabel("Move down")
                    Button { studio.change { $0.deleteLayer(layer.id) } } label: { icon("trash") }
                        .accessibilityLabel("Delete \(layer.name)")
                }
            }
            if isChosen {
                Slider(value: Binding(get: { layer.opacity }, set: { v in studio.change { $0.setOpacity(v, of: layer.id) } }), in: 0...1) {
                    Text("How strong \(layer.name) is")
                } minimumValueLabel: {
                    Image(systemName: "circle.dotted").font(.footnote)
                } maximumValueLabel: {
                    Image(systemName: "circle.fill").font(.footnote)
                } onEditingChanged: { isEditing in
                    if !isEditing { studio.change { $0.finishAdjusting() } }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 6)
        .background(.white.opacity(isChosen ? 0.1 : 0), in: .rect(cornerRadius: 12))
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).frame(width: 32, height: 42).contentShape(.rect)
    }
}

/// Where the brush is, and the edge of the circle that shows it closer.
private struct PaintOverRing: View {
    let studio: PaintOverStudio

    var body: some View {
        if let ring = studio.ring {
            Circle()
                .strokeBorder(.white.opacity(0.7), lineWidth: 1.2)
                .shadow(color: .black.opacity(0.6), radius: 1)
                .frame(width: ring.radius * 2, height: ring.radius * 2)
                .position(ring.center)
        }
        if let loupe = studio.loupe {
            Circle()
                .strokeBorder(studio.tool == .pick ? Color(studio.setting.color) : .white.opacity(0.8), lineWidth: studio.tool == .pick ? 10 : 2)
                .shadow(color: .black.opacity(0.5), radius: 8)
                .frame(width: loupe.diameter + 2, height: loupe.diameter + 2)
                .position(loupe.center)
        }
    }
}

private struct PaintOverBrushPreview: View {
    let studio: PaintOverStudio

    var body: some View {
        let set = studio.setting
        ZStack {
            Circle()
                .fill((studio.inHand.usesColor ? Color(set.color) : .orange).opacity(0.1 + 0.6 * Double(set.strength)))
                .stroke(.white, lineWidth: 2)
                .frame(width: CGFloat(set.radius) * 2, height: CGFloat(set.radius) * 2)
            Text("Size \(Int(set.radius.rounded()))  ·  Strength \(Int((set.strength * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .shadow(color: .black, radius: 4)
                .offset(y: CGFloat(PaintOverSettings.radiusRange.upperBound) + 24)
        }
        .transition(.opacity)
    }
}

/// The same dial as for sculpting: up and down for size, sideways for strength.
private struct PaintOverDial: View {
    @Bindable var studio: PaintOverStudio
    @State private var start: PaintOverSettings?
    @State private var isSideways: Bool?

    var body: some View {
        let set = studio.setting
        ZStack {
            Circle()
                .trim(from: 0, to: CGFloat(set.strength))
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(7)
            Circle()
                .fill(studio.inHand.usesColor ? AnyShapeStyle(Color(set.color)) : AnyShapeStyle(.white.opacity(0.28)))
                .overlay { Circle().fill(.sheen) }
                .frame(width: dotSize, height: dotSize)
            VStack {
                Image(systemName: "chevron.compact.up")
                Spacer()
                Image(systemName: "chevron.compact.down")
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.vertical, 11)
        }
        .frame(width: 66, height: 66)
        .contentShape(.circle)
        .glassEffect(.panel.interactive(), in: .circle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in adjust(drag.translation) }
                .onEnded { _ in
                    if isSideways == nil { studio.tell("Drag up or down for size, sideways for strength") }
                    start = nil
                    isSideways = nil
                    withAnimation(.easeOut(duration: 0.25)) { studio.isAdjustingBrush = false }
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Brush size and strength")
        .accessibilityValue("Size \(Int(set.radius)), strength \(Int(set.strength * 100)) percent")
        .accessibilityHint("Drag up or down for size, sideways for strength.")
        .accessibilityIdentifier("painting size")
        .accessibilityAdjustableAction { direction in setSize(set.radius * (direction == .increment ? 1.25 : 0.8)) }
    }

    private var dotSize: CGFloat {
        let range = PaintOverSettings.radiusRange
        return 8 + 28 * CGFloat(((studio.setting.radius - range.lowerBound) / (range.upperBound - range.lowerBound)).squareRoot())
    }

    private func adjust(_ move: CGSize) {
        let from = start ?? studio.setting
        start = from
        if isSideways == nil {
            guard hypot(move.width, move.height) > 8 else { return }
            isSideways = abs(move.width) > abs(move.height)
            studio.isAdjustingBrush = true
        }
        if isSideways == true {
            studio.setting.strength = clamp(from.strength + Float(move.width) / 220, 0.05, 1)
        } else {
            setSize(from.radius * exp(-Float(move.height) / 110))
        }
    }

    private func setSize(_ radius: Float) {
        studio.setting.radius = clamp(radius, PaintOverSettings.radiusRange.lowerBound, PaintOverSettings.radiusRange.upperBound)
    }
}
