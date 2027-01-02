import ArtCore
import SwiftUI

/// A round control that turns the model wherever the thumb drags, so the view can change
/// even when the model fills the screen. Tap it to get the usual view back.
struct TurnDial: View {
    let studio: Studio
    @State private var last: CGSize?
    /// Whether the thumb set off sideways. It goes on that way, because a thumb never goes quite
    /// straight, and a view that also tips while it turns is hard to find back from.
    @State private var isSideways: Bool?
    @State private var turn: CGFloat = 0
    @State private var tilt: CGFloat = 0

    var body: some View {
        ZStack {
            // Two hoops of a globe, which move with the drag.
            Ellipse()
                .stroke(.white.opacity(0.85), lineWidth: 1.6)
                .frame(width: 30 * abs(cos(turn)) + 1, height: 30)
            Ellipse()
                .stroke(.white.opacity(0.45), lineWidth: 1.6)
                .frame(width: 30, height: 30 * abs(sin(tilt + 0.35)) + 1)
            Circle().stroke(.white, lineWidth: 1.8).frame(width: 30, height: 30)
        }
        .frame(width: 66, height: 66)
        // Says that it is dragged and not only tapped.
        .overlay(alignment: .leading) { Image(systemName: "chevron.compact.left").padding(.leading, 5) }
        .overlay(alignment: .trailing) { Image(systemName: "chevron.compact.right").padding(.trailing, 5) }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(0.8))
        .contentShape(.circle)
        .glassEffect(.panel.interactive(), in: .circle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let move = drag.translation
                    guard let last else {
                        self.last = move
                        return
                    }
                    if isSideways == nil {
                        guard hypot(move.width, move.height) > 6 else { return }
                        isSideways = abs(move.width) >= abs(move.height)
                        // What it took to tell isn't part of the turn.
                        self.last = move
                        return
                    }
                    let step = isSideways == true ? CGSize(width: move.width - last.width, height: 0)
                        : CGSize(width: 0, height: move.height - last.height)
                    self.last = move
                    turn += step.width * 0.02
                    tilt += step.height * 0.02
                    // A thumb on a small dial needs to go further than one on the picture.
                    studio.turn(by: CGSize(width: step.width * 1.6, height: step.height * 1.6))
                }
                .onEnded { _ in
                    if isSideways == nil { studio.resetView() }
                    last = nil
                    isSideways = nil
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Turn the model")
        .accessibilityValue(studio.facing)
        .accessibilityHint("Drag to turn. Double tap to get the usual view back.")
        .accessibilityIdentifier("turn")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { studio.resetView() }
        .accessibilityAdjustableAction { direction in
            studio.turn(by: CGSize(width: direction == .increment ? 60 : -60, height: 0))
        }
    }
}

/// A round control for the brush: drag up and down for size, sideways for strength, tap to
/// switch between adding and digging.
struct BrushDial: View {
    @Bindable var studio: Studio
    @State private var start: Brush?
    @State private var isSideways: Bool?

    var body: some View {
        let brush = studio.brush
        ZStack {
            Circle()
                .trim(from: 0, to: CGFloat(brush.strength))
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(7)
            Circle()
                .fill(studio.mode == .paint && studio.paintTool != .soften
                    ? AnyShapeStyle(Color(studio.paint.color)) : AnyShapeStyle(.white.opacity(0.28)))
                .overlay { if studio.mode == .paint { Circle().fill(.sheen) } }
                .frame(width: dotSize, height: dotSize)
            // Small arrows, so it looks like something to push up and down.
            VStack {
                Image(systemName: "chevron.compact.up")
                Spacer()
                Image(systemName: "chevron.compact.down")
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.vertical, 11)
            if brush.kind.canReverse {
                Image(systemName: brush.reversed ? "minus" : "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: 66, height: 66)
        .contentShape(.circle)
        .glassEffect(.panel.interactive(), in: .circle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in adjust(drag.translation) }
                .onEnded { drag in
                    if isSideways == nil { flip() }
                    if isSideways == false { studio.learn(.size) }
                    start = nil
                    isSideways = nil
                    withAnimation(.easeOut(duration: 0.25)) { studio.isAdjustingBrush = false }
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: brush.reversed)
        .accessibilityElement()
        .accessibilityLabel("Brush size and strength")
        .accessibilityValue(
            "Size \(Int(brush.screenRadius)), strength \(Int(brush.strength * 100)) percent"
                + (brush.kind.canReverse ? ", \(brush.reversed ? brush.kind.directions.1 : brush.kind.directions.0)" : ""))
        .accessibilityHint("Drag up or down for size, sideways for strength.")
        .accessibilityIdentifier("brush")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { flip() }
        .accessibilityAdjustableAction { direction in
            setSize(brush.screenRadius * (direction == .increment ? 1.25 : 0.8))
        }
    }

    private var dotSize: CGFloat {
        let range = Brush.radiusRange
        let share = (studio.brush.screenRadius - range.lowerBound) / (range.upperBound - range.lowerBound)
        return 10 + 26 * CGFloat(share.squareRoot())
    }

    private func adjust(_ move: CGSize) {
        let from = start ?? studio.brush
        start = from
        if isSideways == nil {
            guard hypot(move.width, move.height) > 8 else { return }
            // Whichever way the thumb sets off is the one that changes, so setting the size
            // never nudges the strength.
            isSideways = abs(move.width) > abs(move.height)
            studio.isAdjustingBrush = true
        }
        if isSideways == true {
            studio.brush.strength = clamp(from.strength + Float(move.width) / 220, 0.05, 1)
        } else {
            setSize(from.screenRadius * exp(-Float(move.height) / 110))
        }
    }

    private func setSize(_ radius: Float) {
        studio.brush.screenRadius = clamp(
            radius, Brush.radiusRange.lowerBound, Brush.radiusRange.upperBound)
    }

    private func flip() {
        let kind = studio.brush.kind
        guard kind.canReverse else {
            studio.tell("\(kind.title) works one way. Drag this dial for size.")
            return
        }
        withAnimation { studio.brush.reversed.toggle() }
        studio.learn(.dig)
        studio.tell("\(kind.title): \(studio.brush.reversed ? kind.directions.1 : kind.directions.0)", for: 1.4)
    }
}

/// Drag up and down for how thick lines are.
struct PenDial: View {
    @Bindable var studio: Studio
    @State private var start: Float?

    static let range: ClosedRange<Float> = 1.5...36

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(studio.penColor))
                .overlay { Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1) }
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
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    let from = start ?? studio.penRadius
                    start = from
                    studio.isAdjustingBrush = true
                    set(from * exp(-Float(drag.translation.height) / 90))
                }
                .onEnded { _ in
                    start = nil
                    withAnimation(.easeOut(duration: 0.25)) { studio.isAdjustingBrush = false }
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Line thickness")
        .accessibilityValue("\(Int(studio.penRadius * 2))")
        .accessibilityIdentifier("pen-size")
        .accessibilityAdjustableAction { direction in set(studio.penRadius * (direction == .increment ? 1.25 : 0.8)) }
    }

    private var dotSize: CGFloat { clamp(CGFloat(studio.penRadius) * 2, 4, 34) }

    private func set(_ radius: Float) { studio.penRadius = clamp(radius, Self.range.lowerBound, Self.range.upperBound) }
}
