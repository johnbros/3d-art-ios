import ArtCore
import SwiftUI

/// The sculpting screen. What is used all the time sits along the bottom, under the thumbs;
/// what is used now and then is at the top.
struct StudioScreen: View {
    @Bindable var studio: Studio
    @AppStorage("hasSculpted") private var hasSculpted = false
    @Namespace private var brushChoice

    private static let barHeight: CGFloat = 60
    private static let dockHeight: CGFloat = 158

    var body: some View {
        GeometryReader { screen in
            ZStack {
                Canvas(
                    studio: studio, topInset: screen.safeAreaInsets.top + Self.barHeight,
                    bottomInset: screen.safeAreaInsets.bottom + Self.dockHeight
                )
                .ignoresSafeArea()
                .allowsHitTesting(studio.isOpen && !studio.isWorking)

                overlays.ignoresSafeArea().allowsHitTesting(false)

                VStack(spacing: 0) {
                    topBar
                    notes
                    Spacer()
                    dock
                }
                // Out of the way while the finger is down, but still there for the other thumb.
                .opacity(studio.isStroking ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.2), value: studio.isStroking)
            }
        }
        .preferredColorScheme(.dark)
        .tint(.orange)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .bottom)
        .onChange(of: studio.canUndo) { if studio.canUndo { hasSculpted = true } }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(studio.message ?? "")
        }
    }

    // MARK: Over the picture

    @ViewBuilder private var overlays: some View {
        ZStack {
            Color.clear
            BubbleRim(studio: studio)
            if studio.isAdjustingBrush { BrushPreview(brush: studio.brush) }
            if studio.isWorking || !studio.isOpen { ProgressView().controlSize(.large) }
        }
    }

    // MARK: Top

    private var topBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Menu {
                    Section("Start again from") {
                        ForEach(StartingShape.allCases, id: \.self) { shape in
                            Button(shape.title, systemImage: shape.symbol) { studio.start(from: shape) }
                        }
                    }
                } label: {
                    RoundLabel(symbol: "plus")
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("New shape")
                .accessibilityIdentifier("shapes")

                Spacer()

                HStack(spacing: 2) {
                    Button {
                        studio.mirror.toggle()
                    } label: {
                        RoundLabel(
                            symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            tint: studio.mirror ? .orange : .white.opacity(0.7))
                    }
                    .accessibilityLabel("Mirror")
                    .accessibilityValue(studio.mirror ? "On" : "Off")
                    .accessibilityIdentifier("mirror")

                    Button(action: studio.addDetail) {
                        RoundLabel(symbol: "circle.hexagongrid", isOn: studio.canAddDetail)
                    }
                        .disabled(!studio.canAddDetail)
                        .accessibilityLabel("More detail")
                        .accessibilityIdentifier("detail")

                    Menu {
                        Toggle("Show what my finger covers", systemImage: "magnifyingglass", isOn: $studio.showsBubble)
                            .disabled(studio.raisesBrush)
                        Toggle("Brush above my finger", systemImage: "arrow.up.to.line", isOn: $studio.raisesBrush)
                        Divider()
                        Toggle("Show speed", systemImage: "speedometer", isOn: $studio.showsSpeed)
                    } label: {
                        RoundLabel(symbol: "ellipsis")
                    }
                    .accessibilityLabel("Options")
                    .accessibilityIdentifier("options")
                }
                .padding(.horizontal, 4)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: Self.barHeight)
    }

    @ViewBuilder private var notes: some View {
        if studio.showsSpeed, let r = studio.readout {
            Text("""
                \(r.framesPerSecond) fps · \(r.milliseconds, specifier: "%.1f") ms sculpting · \
                \(r.graphicsMilliseconds, specifier: "%.1f") ms drawing
                \(studio.triangleCount.formatted()) triangles · phone is \(r.heat)
                """)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityIdentifier("speed")
        } else if studio.isOpen, !hasSculpted {
            Text("Drag on the clay to shape it.\nDrag beside it to turn it.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.top, 8)
        }
    }

    // MARK: Bottom

    private var dock: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                brushes
                HStack {
                    TurnDial(studio: studio)
                    Spacer()
                    HStack(spacing: 2) {
                        Button(action: studio.undo) {
                            RoundLabel(symbol: "arrow.uturn.backward", isOn: studio.canUndo)
                        }
                            .disabled(!studio.canUndo)
                            .accessibilityLabel("Undo")
                            .accessibilityIdentifier("undo")
                        Button(action: studio.redo) {
                            RoundLabel(symbol: "arrow.uturn.forward", isOn: studio.canRedo)
                        }
                            .disabled(!studio.canRedo)
                            .accessibilityLabel("Redo")
                            .accessibilityIdentifier("redo")
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    Spacer()
                    BrushDial(studio: studio)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Self.dockHeight, alignment: .bottom)
    }

    private var brushes: some View {
        HStack(spacing: 0) {
            ForEach(BrushKind.allCases, id: \.self) { kind in
                let isChosen = studio.kind == kind
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.kind = kind }
                } label: {
                    VStack(spacing: 3) {
                        BrushGlyph(kind: kind, reversed: isChosen && studio.brush.reversed)
                            .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 24)
                        Text(kind.title).font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(isChosen ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.8)))
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background {
                        if isChosen {
                            Capsule().fill(.white.opacity(0.12))
                                .matchedGeometryEffect(id: "chosen", in: brushChoice)
                                .padding(4)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("brush-\(kind.rawValue)")
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.kind)
    }
}

private struct RoundLabel: View {
    let symbol: String
    /// Dimmed when off. Passed in, because reading `isEnabled` here once left a disabled
    /// button looking live inside the glass.
    var isOn = true
    var tint = Color.white

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .frame(width: 48, height: 48)
            .foregroundStyle(tint.opacity(isOn ? 1 : 0.3))
            .contentShape(.circle)
    }
}

/// The edge of the bubble. The picture inside it is drawn by the renderer. It is a view of
/// its own so that following the finger redraws only this.
private struct BubbleRim: View {
    let studio: Studio

    var body: some View {
        if let bubble = studio.bubble {
            Circle()
                .strokeBorder(.white.opacity(0.8), lineWidth: 2)
                .shadow(color: .black.opacity(0.5), radius: 8)
                .frame(width: bubble.diameter + 2, height: bubble.diameter + 2)
                .position(bubble.center)
        }
    }
}

/// The brush at its real size, shown in the middle of the screen while it is being set.
private struct BrushPreview: View {
    let brush: Brush

    var body: some View {
        ZStack {
            Circle()
                .fill(.orange.opacity(0.08 + 0.4 * Double(brush.strength)))
                .stroke(.white, lineWidth: 2)
                .frame(width: CGFloat(brush.screenRadius) * 2, height: CGFloat(brush.screenRadius) * 2)
            Text("Size \(Int(brush.screenRadius.rounded()))  ·  Strength \(Int((brush.strength * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .offset(y: CGFloat(Brush.radiusRange.upperBound) + 24)
        }
        .transition(.opacity)
    }
}
