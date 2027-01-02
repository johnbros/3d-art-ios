import ArtCore
import SwiftUI

/// A small drawing of what a brush does to a surface, seen from the side.
nonisolated struct BrushGlyph: Shape {
    let kind: BrushKind
    var reversed = false

    func path(in rect: CGRect) -> Path {
        // Drawn in a box 24 wide and 24 tall, with the surface near y = 15.
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 24 * rect.height)
        }
        var path = Path()
        switch kind {
        case .build:
            path.move(to: p(2, 15))
            path.addLine(to: p(5, 15))
            path.addCurve(to: p(12, reversed ? 22 : 6), control1: p(9, 15), control2: p(8, reversed ? 22 : 6))
            path.addCurve(to: p(19, 15), control1: p(16, reversed ? 22 : 6), control2: p(15, 15))
            path.addLine(to: p(22, 15))
        case .smooth:
            path.move(to: p(2, 9))
            path.addQuadCurve(to: p(7, 9), control: p(4.5, 3))
            path.addQuadCurve(to: p(12, 9), control: p(9.5, 15))
            path.addQuadCurve(to: p(17, 9), control: p(14.5, 3))
            path.addQuadCurve(to: p(22, 9), control: p(19.5, 15))
            path.move(to: p(2, 18))
            path.addQuadCurve(to: p(22, 18), control: p(12, 15.5))
        case .grab:
            path.move(to: p(2, 19))
            path.addCurve(to: p(15, 5), control1: p(11, 19), control2: p(8, 7))
            path.addCurve(to: p(17, 19), control1: p(21, 4), control2: p(13, 15))
            path.addLine(to: p(22, 19))
        case .crease:
            let tip: CGFloat = reversed ? 5 : 21
            path.move(to: p(2, 13))
            path.addCurve(to: p(12, tip), control1: p(10, 13), control2: p(11, 14))
            path.addCurve(to: p(22, 13), control1: p(13, 14), control2: p(14, 13))
        case .flatten:
            path.move(to: p(2, 17))
            path.addQuadCurve(to: p(7, 11), control: p(5, 17))
            path.addLine(to: p(17, 11))
            path.addQuadCurve(to: p(22, 17), control: p(19, 17))
            path.move(to: p(7, 6))
            path.addLine(to: p(17, 6))
        case .inflate:
            let r: CGFloat = reversed ? 4 : 6.5
            path.addEllipse(in: CGRect(origin: p(12 - r, 12 - r), size: CGSize(
                width: r * 2 / 24 * rect.width, height: r * 2 / 24 * rect.height)))
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                path.move(to: p(12 + cos(a) * 8.8, 12 + sin(a) * 8.8))
                path.addLine(to: p(12 + cos(a) * 11, 12 + sin(a) * 11))
            }
        // Not in the row of brushes, so never drawn.
        case .paint, .soften: break
        case .protect:
            path.move(to: p(12, 2.5))
            path.addCurve(to: p(20, 6), control1: p(14.5, 5), control2: p(17, 6))
            path.addCurve(to: p(12, 21.5), control1: p(20, 14), control2: p(17.5, 19))
            path.addCurve(to: p(4, 6), control1: p(6.5, 19), control2: p(4, 14))
            path.addCurve(to: p(12, 2.5), control1: p(7, 6), control2: p(9.5, 5))
            if reversed {
                path.move(to: p(2.5, 21))
                path.addLine(to: p(21.5, 3))
            }
        }
        return path
    }
}

extension BrushKind {
    var title: String {
        switch self {
        case .build: "Build"
        case .smooth: "Smooth"
        case .grab: "Grab"
        case .crease: "Crease"
        case .flatten: "Flatten"
        case .inflate: "Inflate"
        case .protect: "Protect"
        case .paint: "Brush"
        case .soften: "Soften"
        }
    }

    /// One line for someone who has never sculpted.
    var explanation: String {
        switch self {
        case .build: "Build adds clay. Tap the Size dial to dig."
        case .smooth: "Smooth evens out bumps"
        case .grab: "Grab pulls the clay along with your finger, at the same distance from you"
        case .crease: "Crease cuts a thin line"
        case .flatten: "Flatten presses clay into a flat spot"
        case .inflate: "Inflate puffs the clay up"
        case .protect: "Protect: rub over what should stay as it is. Brushes leave blue parts alone."
        case .paint: "Brush lays color on"
        case .soften: "Soften blends colors that meet"
        }
    }

    /// What the brush does when pushed the usual way and the other way.
    var directions: (String, String) {
        switch self {
        case .build: ("Add", "Dig")
        case .crease: ("Cut", "Ridge")
        case .inflate: ("Swell", "Shrink")
        case .protect: ("Cover", "Uncover")
        case .smooth, .grab, .flatten, .paint, .soften: ("", "")
        }
    }
}

extension StartingShape {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .ball: "circle"
        case .egg: "oval.portrait"
        case .block: "cube"
        case .tube: "cylinder"
        case .cone: "cone"
        case .ring: "circle.circle"
        case .slab: "rectangle.bottomthird.inset.filled"
        case .wall: "rectangle.portrait"
        }
    }
}
