import ArtCore
import SwiftUI

// The controls for lighting a scene and making a picture of it.

/// A round control that moves the sun around the scene.
struct SunDial: View {
    let studio: Studio
    @State private var last: CGSize?
    @GestureState private var isHeld = false

    var body: some View {
        let look = studio.look
        let high = CGFloat(look.sunPitch) / (.pi / 2)
        // Where the sun is, seen from above and as the viewer faces: near the rim when low.
        let turn = CGFloat(look.sunYaw - studio.viewYaw)
        ZStack {
            Circle().stroke(.white.opacity(0.35), lineWidth: 1.5).frame(width: 46, height: 46)
            Circle().fill(.white.opacity(0.5)).frame(width: 4, height: 4)
            Image(systemName: look.sky == .night ? "moon.fill" : "sun.max.fill")
                .font(.system(size: 17))
                .foregroundStyle(look.sky == .night ? .white : .yellow)
                .offset(x: sin(turn) * 23 * (1 - high * 0.8), y: cos(turn) * 23 * (1 - high * 0.8))
        }
        .opacity(look.sky == .dark ? 0.35 : 1)
        .frame(width: 66, height: 66)
        .contentShape(.circle)
        .glassEffect(.panel.interactive(), in: .circle)
        .allowsHitTesting(look.sky != .dark)
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($isHeld) { _, isHeld, _ in isHeld = true }
                .onChanged { drag in
                    let move = drag.translation
                    if let last {
                        studio.turnSun(by: CGSize(width: move.width - last.width, height: move.height - last.height))
                    }
                    last = move
                }
                .onEnded { _ in
                    last = nil
                    studio.finishAdjusting()
                }
        )
        // Also when the system takes the touch away, which doesn't count as an end.
        .onChange(of: isHeld) { if !isHeld { last = nil } }
        .accessibilityElement()
        .accessibilityLabel("Move the sun")
        .accessibilityHint("Drag sideways to go around, up and down for how high it is.")
        .accessibilityIdentifier("sun")
        .accessibilityAdjustableAction { direction in
            studio.turnSun(by: CGSize(width: direction == .increment ? 40 : -40, height: 0))
            studio.finishAdjusting()
        }
    }
}

/// How bright the day is, or the lamp in hand.
struct LightBar: View {
    let studio: Studio

    /// There is no sun to set in the dark.
    private var isDark: Bool { studio.look.sky == .dark && studio.lamp == nil }

    var body: some View {
        HStack(spacing: 10) {
            Text(studio.lamp != nil ? "This lamp" : studio.look.sky == .night ? "Moonlight" : isDark ? "Tap Lamp. Nothing else gives light here." : "Sunlight")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize()
                .accessibilityHidden(!isDark)
            if let lamp = studio.lamp {
                ColorPicker("Lamp color", selection: Binding(
                    get: { Color(.sRGBLinear, red: Double(lamp.color.x), green: Double(lamp.color.y), blue: Double(lamp.color.z)) },
                    set: { color in
                        let c = color.resolve(in: EnvironmentValues())
                        // Colors only newer screens can show go below zero, which would take light away.
                        studio.setLamp { $0.color = pointwiseMax(Vec3(c.linearRed, c.linearGreen, c.linearBlue), .zero) }
                    }), supportsOpacity: false)
                    .labelsHidden()
                    // The picker never says when it is done.
                    .task(id: lamp.color) {
                        try? await Task.sleep(for: .seconds(0.6))
                        if !Task.isCancelled { studio.finishAdjusting() }
                    }
                    .accessibilityIdentifier("lamp color")
                slider(Double(log2(max(lamp.reach, 0.01))), in: Double(log2(studio.size * 0.1))...Double(log2(studio.size * 3))) { v in
                    studio.setLamp { $0.reach = exp2(Float(v)) }
                }
                Button(action: studio.deleteActive) {
                    Image(systemName: "trash").font(.system(size: 17)).frame(width: 40, height: 42).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityLabel("Delete this lamp")
                .accessibilityIdentifier("delete lamp")
            } else if !isDark {
                slider(Double(log2(studio.look.brightness)), in: -3...1.5) { studio.setBrightness(exp2(Float($0))) }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, studio.lamp == nil ? 16 : 6)
        .frame(height: 42)
        .glassEffect(.panel, in: .capsule)
    }

    private func slider(_ value: Double, in range: ClosedRange<Double>, _ set: @escaping @MainActor (Double) -> Void) -> some View {
        Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: set), in: range) {
            Text(studio.lamp == nil ? "Brightness of the day" : "Brightness of the lamp")
        } minimumValueLabel: {
            Image(systemName: "sun.min").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
        } maximumValueLabel: {
            Image(systemName: "sun.max").font(.system(size: 17)).foregroundStyle(.white.opacity(0.85))
        } onEditingChanged: { isEditing in
            if !isEditing { studio.finishAdjusting() }
        }
        .accessibilityIdentifier("brightness")
    }
}

/// A finished picture, over everything else, to look at and send.
struct FinishedPicture: View {
    let studio: Studio
    let finished: Studio.Finished
    @Environment(\.dismiss) private var dismiss
    @State private var outgoing: Outgoing?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Image(decorative: finished.image, scale: 1)
                .resizable()
                .scaledToFit()
                .scaleEffect(max(1, zoom * pinch))
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, pinch, _ in pinch = value.magnification }
                        .onEnded { zoom = min(6, max(1, zoom * $0.magnification)) }
                )
                .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = zoom > 1 ? 1 : 2.5 } }
                .accessibilityLabel("Your picture")
                .accessibilityAddTraits(.isImage)
            VStack {
                Spacer()
                Text("Paint over it to add mood and detail, or send it. Save Image puts it in Photos.")
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.bottom, 10)
                HStack {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 48)
                        .glassEffect(.panel.interactive(), in: .capsule)
                    Spacer()
                    Button {
                        studio.wantsToPaint = finished
                        dismiss()
                    } label: {
                        Label("Paint", systemImage: "paintbrush.pointed")
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 48)
                            .glassEffect(.panel.interactive(), in: .capsule)
                    }
                    .accessibilityIdentifier("paint over")
                    Spacer()
                    Button { outgoing = Outgoing(url: finished.url) } label: {
                        Label("Send", systemImage: "square.and.arrow.up")
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .frame(height: 48)
                            .background(.orange, in: .capsule)
                    }
                    .accessibilityIdentifier("send picture")
                }
                .font(.body.weight(.semibold))
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $outgoing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
    }
}

/// Shows what a picture will take in.
struct PictureFrame: View {
    let studio: Studio

    var body: some View {
        GeometryReader { space in
            let frame = studio.session.viewport.frame(studio.pictureShape)
            let box = CGRect(
                x: CGFloat(frame.center.x - frame.size.x / 2), y: CGFloat(frame.center.y - frame.size.y / 2),
                width: CGFloat(frame.size.x), height: CGFloat(frame.size.y))
            Path { path in
                path.addRect(CGRect(origin: .zero, size: space.size))
                path.addRoundedRect(in: box, cornerSize: CGSize(width: 10, height: 10))
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(0.6), lineWidth: 1.2)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
        }
        .animation(.snappy(duration: 0.25), value: studio.pictureShape)
        .allowsHitTesting(false)
    }
}

extension Sky {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .studio: "circle.lefthalf.filled"
        case .morning: "sunrise"
        case .midday: "sun.max"
        case .sunset: "sunset"
        case .night: "moon.stars"
        case .dark: "circle.fill"
        }
    }
}

extension PictureShape {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .tall: "rectangle.portrait"
        case .square: "square"
        case .wide: "rectangle"
        }
    }
}
