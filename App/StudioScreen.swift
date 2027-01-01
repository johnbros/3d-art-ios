import ArtCore
import SwiftUI

/// The sculpting screen. What is used all the time sits along the bottom, under the thumbs;
/// what is used now and then is at the top.
struct StudioScreen: View {
    @Bindable var studio: Studio
    @Namespace private var brushChoice

    private static let barHeight: CGFloat = 64
    private static let dockHeight: CGFloat = 174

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
                    RoundLabel(symbol: "plus", title: "New")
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
                            title: "Mirror", tint: studio.mirror ? .orange : .white.opacity(0.7))
                    }
                    .accessibilityLabel("Mirror")
                    .accessibilityValue(studio.mirror ? "On" : "Off")
                    .accessibilityIdentifier("mirror")

                    Button(action: studio.addDetail) {
                        RoundLabel(symbol: "circle.hexagongrid", title: "Finer", isOn: studio.canAddDetail)
                    }
                        .disabled(!studio.canAddDetail)
                        .accessibilityLabel("Finer clay")
                        .accessibilityHint("Gives brushes room for smaller marks")
                        .accessibilityIdentifier("detail")

                    Menu {
                        Toggle("Show what my finger covers", systemImage: "magnifyingglass", isOn: $studio.showsBubble)
                            .disabled(studio.raisesBrush)
                        Toggle("Brush above my finger", systemImage: "arrow.up.to.line", isOn: $studio.raisesBrush)
                        Button("Show me how", systemImage: "questionmark.circle", action: studio.startLessons)
                        Divider()
                        Toggle("Show speed", systemImage: "speedometer", isOn: $studio.showsSpeed)
                    } label: {
                        RoundLabel(symbol: "ellipsis", title: "More")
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
        }
        if let notice = studio.notice {
            Text(notice)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(.blurReplace)
                .allowsHitTesting(false)
                .accessibilityIdentifier("notice")
        } else if let lesson = studio.lesson {
            LessonCard(studio: studio, lesson: lesson)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
    }

    // MARK: Bottom

    private var dock: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                brushes
                HStack(alignment: .top) {
                    Captioned("Turn", isPointedOut: studio.lesson == .turn) { TurnDial(studio: studio) }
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
                    // Level with the dials, not with their names.
                    .frame(height: 66)
                    Spacer()
                    Captioned("Size", isPointedOut: studio.lesson == .size || studio.lesson == .dig) {
                        BrushDial(studio: studio)
                    }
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

/// A dial with its name under it, and a slow glow while a lesson is about it.
private struct Captioned<Dial: View>: View {
    let title: String
    let isPointedOut: Bool
    let dial: Dial

    init(_ title: String, isPointedOut: Bool, @ViewBuilder dial: () -> Dial) {
        self.title = title; self.isPointedOut = isPointedOut; self.dial = dial()
    }

    var body: some View {
        VStack(spacing: 4) {
            dial.overlay {
                if isPointedOut {
                    Circle()
                        .stroke(.orange, lineWidth: 2.5)
                        .phaseAnimator([0.25, 1.0]) { ring, strength in
                            ring.opacity(strength)
                        } animation: { _ in .easeInOut(duration: 0.8) }
                        .allowsHitTesting(false)
                }
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityHidden(true)
        }
    }
}

private struct RoundLabel: View {
    let symbol: String
    var title: String?
    /// Dimmed when off. Passed in, because reading `isEnabled` here once left a disabled
    /// button looking live inside the glass.
    var isOn = true
    var tint = Color.white

    var body: some View {
        VStack(spacing: 1) {
            Image(systemName: symbol)
                .font(.system(size: title == nil ? 18 : 16, weight: .medium))
                .frame(height: 20)
            if let title { Text(title).font(.system(size: 10, weight: .medium)) }
        }
        .frame(width: 52, height: 52)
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
