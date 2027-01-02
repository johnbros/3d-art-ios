import ArtCore
import SwiftUI

/// The arrows, rings and grips around the picked shape. Where they go is worked out in the
/// core; this only draws them.
struct HandlesOverlay: View {
    let studio: Studio

    var body: some View {
        let handles = studio.handles, held = studio.session.heldHandle
        let guides = studio.guides, ground = studio.groundLine, spread = studio.spread
        SwiftUI.Canvas { context, size in
            if let ground {
                // Seen exactly from the side, the floor itself is too thin to see.
                var line = Path()
                line.move(to: CGPoint(x: 0, y: CGFloat(ground)))
                line.addLine(to: CGPoint(x: size.width, y: CGFloat(ground)))
                context.stroke(line, with: .color(.white.opacity(0.22)), lineWidth: 1)
            }
            for guide in guides { drawGuide(guide, in: &context) }
            // Far parts first, so near ones cross over them.
            for handle in handles where held == nil || held?.axis == handle.axis {
                switch handle.kind {
                case .ring: drawRing(handle, in: &context)
                case .arrow, .stretch: drawGrip(handle, in: &context)
                }
            }
            if let spread, held == nil { drawSpread(spread, in: &context) }
        }
        .accessibilityHidden(true)
    }

    static func color(_ axis: Int) -> Color {
        [Color(red: 1, green: 0.36, blue: 0.38), Color(red: 0.45, green: 0.85, blue: 0.35),
            Color(red: 0.35, green: 0.62, blue: 1)][axis]
    }

    /// Where two shapes are in line.
    private func drawGuide(_ corners: [Vec2], in context: inout GraphicsContext) {
        var outline = Path()
        outline.addLines(corners.map(point))
        outline.closeSubpath()
        context.fill(outline, with: .color(.yellow.opacity(0.1)))
        context.stroke(
            outline, with: .color(.yellow.opacity(0.95)),
            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [6, 4]))
    }

    private func drawGrip(_ handle: Handle, in context: inout GraphicsContext) {
        guard let knob = handle.knob, let from = handle.line.first else { return }
        let color = Self.color(handle.axis)
        let way = knob - from, length = way.length
        guard length > 1 else { return }
        var line = Path()
        line.move(to: point(from + way * (min(22, length * 0.4) / length)))
        line.addLine(to: point(knob))
        context.stroke(line, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))

        let angle = Angle(radians: Double(atan2(way.y, way.x)))
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.4), radius: 4, y: 1))
            layer.translateBy(x: CGFloat(knob.x), y: CGFloat(knob.y))
            layer.rotate(by: angle)
            let box = CGRect(x: -16, y: -16, width: 32, height: 32)
            layer.fill(
                handle.kind == .arrow ? Path(ellipseIn: box) : Path(roundedRect: box, cornerRadius: 9),
                with: .color(color))
        }
        context.drawLayer { layer in
            layer.translateBy(x: CGFloat(knob.x), y: CGFloat(knob.y))
            layer.rotate(by: angle)
            var mark = Path()
            if !handle.isTwoSided {
                mark.move(to: CGPoint(x: -7, y: 0)); mark.addLine(to: CGPoint(x: 7, y: 0))
                mark.move(to: CGPoint(x: 1, y: -6)); mark.addLine(to: CGPoint(x: 7, y: 0)); mark.addLine(to: CGPoint(x: 1, y: 6))
            } else {
                mark.move(to: CGPoint(x: -8, y: 0)); mark.addLine(to: CGPoint(x: 8, y: 0))
                mark.move(to: CGPoint(x: 4, y: -4)); mark.addLine(to: CGPoint(x: 8, y: 0)); mark.addLine(to: CGPoint(x: 4, y: 4))
                mark.move(to: CGPoint(x: -4, y: -4)); mark.addLine(to: CGPoint(x: -8, y: 0)); mark.addLine(to: CGPoint(x: -4, y: 4))
            }
            layer.stroke(
                mark, with: .color(.black.opacity(0.75)),
                style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
    }

    /// What a row or a ring is spread out by.
    private func drawSpread(_ spread: Studio.Spread, in context: inout GraphicsContext) {
        let knob = point(spread.knob), from = point(spread.from), way = spread.knob - spread.from
        var line = Path()
        line.move(to: from)
        line.addLine(to: knob)
        context.stroke(
            line, with: .color(.orange.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 7]))
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.45), radius: 4, y: 1))
            layer.fill(Path(ellipseIn: CGRect(x: knob.x - 17, y: knob.y - 17, width: 34, height: 34)), with: .color(.orange))
        }
        context.drawLayer { layer in
            layer.translateBy(x: knob.x, y: knob.y)
            layer.rotate(by: Angle(radians: way.length > 1 ? Double(atan2(way.y, way.x)) : 0))
            var mark = Path()
            for side in [CGFloat(1), -1] {
                mark.move(to: CGPoint(x: 4 * side, y: -5))
                mark.addLine(to: CGPoint(x: 9 * side, y: 0))
                mark.addLine(to: CGPoint(x: 4 * side, y: 5))
            }
            layer.stroke(
                mark, with: .color(.black.opacity(0.8)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
    }

    private func drawRing(_ handle: Handle, in context: inout GraphicsContext) {
        let color = Self.color(handle.axis)
        var near = Path(), far = Path()
        for i in 1..<handle.line.count {
            let a = point(handle.line[i - 1]), b = point(handle.line[i])
            if handle.isNear[i - 1] && handle.isNear[i] {
                if near.currentPoint != a { near.move(to: a) }
                near.addLine(to: b)
            } else {
                if far.currentPoint != a { far.move(to: a) }
                far.addLine(to: b)
            }
        }
        context.stroke(far, with: .color(color.opacity(0.28)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        context.stroke(
            near, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        context.stroke(
            near, with: .color(color), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
    }

    private func point(_ p: Vec2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
}
