import ArtCore
import SwiftUI

// The controls for making things move.

/// Time from left to right, with a dot for each pose of the shape in hand.
struct Timeline: View {
    let studio: Studio

    var body: some View {
        HStack(spacing: 4) {
            GeometryReader { space in
                let inset: CGFloat = 12, width = max(1, space.size.width - inset * 2)
                let place = { (t: Double) in inset + width * CGFloat(t / max(studio.duration, 0.01)) }
                let middle = space.size.height / 2
                ZStack {
                    Capsule().fill(.white.opacity(0.2)).frame(width: width, height: 4).position(x: space.size.width / 2, y: middle)
                    ForEach(Array(studio.keyTimes.enumerated()), id: \.offset) { _, t in
                        Circle()
                            .fill(.white)
                            .overlay { Circle().strokeBorder(.black.opacity(0.4), lineWidth: 1) }
                            .frame(width: 11, height: 11)
                            .position(x: place(t), y: middle)
                    }
                    Capsule()
                        .fill(.orange)
                        .frame(width: 5, height: 30)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .position(x: place(studio.time), y: middle)
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    studio.setTime(Double((drag.location.x - inset) / width) * studio.duration)
                })
            }
            .accessibilityElement()
            .accessibilityLabel("Time")
            .accessibilityValue(text(studio.time))
            .accessibilityHint("\(studio.keyTimes.count) poses. Drag to another moment, then move the shape.")
            .accessibilityAdjustableAction { studio.setTime(studio.time + ($0 == .increment ? 0.25 : -0.25)) }
            .accessibilityIdentifier("timeline")

            Text(text(studio.time))
                .font(.footnote.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 42, alignment: .trailing)
                .accessibilityHidden(true)
            menu
        }
        .padding(.leading, 6)
        .frame(height: 42)
        .glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.hasPoseHere) { _, isOn in isOn && !studio.isPlaying }
    }

    private func text(_ t: Double) -> String { "\(t.formatted(.number.precision(.fractionLength(1)))) s" }

    private var menu: some View {
        Menu {
            Picker(selection: Binding(get: { studio.duration }, set: studio.setDuration)) {
                ForEach(lengths, id: \.self) { s in
                    Text(s == 1 ? "1 second" : "\(s.formatted(.number.precision(.fractionLength(0...1)))) seconds").tag(s)
                }
            } label: {
                Label("How long", systemImage: "timer")
            }
            .pickerStyle(.menu)
            Button("Hold still here", systemImage: "pause", action: studio.addPose)
            Button("End as it began", systemImage: "repeat", action: studio.endAsItBegan)
                .disabled(!studio.jumpsAtTheEnd)
            Divider()
            Button("Delete this pose", systemImage: "trash", role: .destructive, action: studio.removePose)
                .disabled(!studio.hasPoseHere)
            Button("Stop moving", systemImage: "stop", role: .destructive, action: studio.clearMotion)
                .disabled(studio.keyTimes.isEmpty)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 42, height: 42)
                .contentShape(.rect)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Poses and time")
        .accessibilityIdentifier("time options")
    }

    private var lengths: [Double] {
        let usual: [Double] = [1, 1.5, 2, 3, 4, 6, 8, 10]
        return usual.contains(studio.duration) ? usual : (usual + [studio.duration]).sorted()
    }
}

/// What to do while bones are being put in, and the way out.
struct BoneBar: View {
    let studio: Studio

    var body: some View {
        HStack(spacing: 6) {
            Text(studio.hasBones ? "Start at a dot to add the next bone" : "Start low in the body and drag upward")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: studio.removeBone) {
                Image(systemName: "trash").font(.system(size: 16)).frame(width: 38, height: 42).contentShape(.rect)
            }
            .foregroundStyle(.white.opacity(studio.isBonePicked ? 0.85 : 0.3))
            .disabled(!studio.isBonePicked)
            .accessibilityLabel("Delete this bone")
            .accessibilityIdentifier("delete bone")
            Button { studio.animateTool = .pose } label: {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(.orange.opacity(studio.hasBones ? 1 : 0.35), in: .capsule)
            }
            .disabled(!studio.hasBones)
            .accessibilityIdentifier("bones done")
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 42)
        .glassEffect(.regular, in: .capsule)
    }
}

/// The bones of the shape in hand, drawn over it since they are inside.
struct BonesOverlay: View {
    let studio: Studio

    var body: some View {
        let bones = studio.boneLines
        SwiftUI.Canvas { context, _ in
            for bone in bones { draw(bone, in: &context) }
            // Joints last, so that they can be seen where many bones meet.
            for bone in bones {
                if bone.isNew { continue }
                dot(bone.head, 5, .white, in: &context)
                dot(bone.tail, bone.isPicked ? 10 : 8, bone.isPicked ? .orange : .white, in: &context)
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ bone: BoneLine, in context: inout GraphicsContext) {
        let way = bone.tail - bone.head, length = way.length
        guard length > 1 else { return }
        // Thick near its start, so that it shows which end turns.
        let side = Vec2(-way.y, way.x) * (min(9, length * 0.16) / length), wide = bone.head + way * 0.2
        var path = Path()
        path.move(to: point(bone.head))
        path.addLine(to: point(wide + side))
        path.addLine(to: point(bone.tail))
        path.addLine(to: point(wide - side))
        path.closeSubpath()
        let color: Color = bone.isPicked || bone.isNew ? .orange : Color(red: 0.72, green: 0.86, blue: 1)
        context.fill(path, with: .color(color.opacity(bone.isNew ? 0.75 : 0.5)))
        context.stroke(path, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
    }

    private func dot(_ p: Vec2, _ radius: CGFloat, _ color: Color, in context: inout GraphicsContext) {
        let box = CGRect(x: CGFloat(p.x) - radius, y: CGFloat(p.y) - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: box.insetBy(dx: -1.5, dy: -1.5)), with: .color(.black.opacity(0.5)))
        context.fill(Path(ellipseIn: box), with: .color(color))
    }

    private func point(_ p: Vec2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
}

/// A large button that plays what was made, over and over.
struct PlayButton: View {
    let studio: Studio

    var body: some View {
        Button(action: studio.togglePlay) {
            Image(systemName: studio.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.orange.opacity(studio.hasMotion ? 1 : 0.35))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 66, height: 66)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(!studio.hasMotion)
        .accessibilityLabel(studio.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier("play")
    }
}

extension AnimateTool {
    var title: String {
        switch self {
        case .pose: "Bend"
        case .move: "Move"
        case .turn: "Turn"
        case .size: "Size"
        case .bones: "Bones"
        }
    }

    var symbol: String {
        switch self {
        case .pose: "figure.wave"
        case .move: MoveTool.move.symbol
        case .turn: MoveTool.turn.symbol
        case .size: MoveTool.size.symbol
        case .bones: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    /// Said once, the first time each is picked up.
    var explanation: String? {
        switch self {
        case .pose: "Bend: drag the dot at the end of a bone"
        case .bones: "Bones: drag along the middle of a body, then out along each arm and leg"
        case .move, .turn, .size: nil
        }
    }
}

extension ReadyMove {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .spin: "arrow.trianglehead.2.clockwise.rotate.90"
        case .float: "arrow.up.and.down"
        case .sway: "metronome"
        case .hop: "hare"
        }
    }
}
