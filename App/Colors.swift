import ArtCore
import SwiftUI

/// A small set of colors that go together, in the order of a rainbow with the plain ones first.
enum Palette {
    struct Swatch: Identifiable {
        let name: String
        let color: PointColor
        var id: String { name }

        init(_ name: String, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
            self.name = name
            color = PointColor(r, g, b, 255)
        }
    }

    static let swatches: [Swatch] = [
        Swatch("Clay", 196, 176, 160), Swatch("White", 236, 233, 226), Swatch("Gray", 142, 145, 150),
        Swatch("Dark gray", 74, 77, 84), Swatch("Black", 32, 33, 37),
        Swatch("Cream", 240, 219, 180), Swatch("Sand", 212, 172, 120), Swatch("Brown", 142, 94, 62),
        Swatch("Dark brown", 84, 54, 40), Swatch("Rose", 226, 158, 148),
        Swatch("Red", 198, 54, 46), Swatch("Orange", 232, 124, 44), Swatch("Gold", 236, 182, 56),
        Swatch("Yellow", 244, 220, 96), Swatch("Lime", 158, 196, 76),
        Swatch("Green", 72, 146, 82), Swatch("Dark green", 38, 84, 62), Swatch("Teal", 52, 150, 150),
        Swatch("Sky", 124, 188, 226), Swatch("Blue", 54, 104, 190),
        Swatch("Navy", 38, 52, 100), Swatch("Purple", 116, 76, 168), Swatch("Lilac", 182, 158, 216),
        Swatch("Pink", 232, 130, 172), Swatch("Plum", 122, 42, 84),
    ]
}

extension Color {
    init(_ c: PointColor) {
        self.init(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255)
    }
}

extension PointColor {
    init(_ color: Color) {
        let c = color.resolve(in: EnvironmentValues())
        func byte(_ v: Float) -> UInt8 { UInt8(Swift.min(Swift.max(v, 0), 1) * 255 + 0.5) }
        self.init(byte(c.red), byte(c.green), byte(c.blue), 255)
    }
}

/// Tap one to choose it. It stays open, so several can be tried.
struct SwatchGrid: View {
    let chosen: PointColor
    let finish: Finish?
    let chooseFinish: (Finish) -> Void
    let choose: (PointColor) -> Void
    /// Called many times while the system's own picker is being dragged in.
    let tryOut: (PointColor) -> Void

    init(
        chosen: PointColor, finish: Finish? = nil, choose: @escaping (PointColor) -> Void,
        tryOut: ((PointColor) -> Void)? = nil, chooseFinish: @escaping (Finish) -> Void = { _ in }
    ) {
        self.chosen = chosen
        self.finish = finish
        self.choose = choose
        self.tryOut = tryOut ?? choose
        self.chooseFinish = chooseFinish
    }

    init(paint: Paint, choose: @escaping (Paint) -> Void) {
        self.init(
            chosen: paint.color, finish: paint.finish, choose: { choose(Paint(color: $0, finish: paint.finish)) },
            chooseFinish: { choose(Paint(color: paint.color, finish: $0)) })
    }

    var body: some View {
        VStack(spacing: 12) {
            grid
            HStack {
                ColorPicker("Any other color", selection: Binding(
                    get: { Color(chosen) }, set: { tryOut(PointColor($0)) }), supportsOpacity: false)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityIdentifier("any color")
            }
            .padding(.horizontal, 4)
            if let finish { finishes(finish) }
        }
        .padding(14)
        .frame(width: 5 * 52 + 20)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }

    /// The same color with each finish, on a little ball.
    private func finishes(_ finish: Finish) -> some View {
        HStack(spacing: 8) {
            ForEach(Finish.allCases, id: \.self) { each in
                let isChosen = each == finish
                Button { chooseFinish(each) } label: {
                    VStack(spacing: 4) {
                        FinishBall(finish: each, color: Color(chosen))
                            .padding(isChosen ? 4 : 1)
                            .overlay { if isChosen { Circle().strokeBorder(.white, lineWidth: 2.5) } }
                            .frame(width: 44, height: 44)
                        Text(each.rawValue.capitalized)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(isChosen ? 1 : 0.7))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("finish-\(each.rawValue)")
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 8), count: 5), spacing: 8) {
            ForEach(Palette.swatches) { swatch in
                let isChosen = chosen == swatch.color
                Button { choose(swatch.color) } label: {
                    Circle()
                        .fill(Color(swatch.color))
                        .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                        .padding(isChosen ? 5 : 1)
                        .overlay { if isChosen { Circle().strokeBorder(.white, lineWidth: 2.5) } }
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("color-\(swatch.name)")
            }
        }
    }
}

/// How a finish looks, drawn small.
private struct FinishBall: View {
    let finish: Finish
    let color: Color

    var body: some View {
        let (size, strength): (CGFloat, Double) = switch finish {
        case .clay: (30, 0.16)
        case .satin: (20, 0.45)
        case .shiny: (9, 0.95)
        case .metal: (14, 0.9)
        case .glass: (9, 0.95)
        }
        ZStack {
            Circle().fill(color.opacity(finish == .glass ? 0.3 : 1))
            if finish == .metal {
                Circle().fill(LinearGradient(
                    colors: [.white.opacity(0.55), .clear, .black.opacity(0.65), .white.opacity(0.2)],
                    startPoint: .top, endPoint: .bottom))
            } else {
                Circle().fill(RadialGradient(
                    colors: [.clear, .black.opacity(finish == .glass ? 0.2 : 0.45)], center: UnitPoint(x: 0.35, y: 0.3),
                    startRadius: 8, endRadius: 34))
            }
            Circle().fill(.white.opacity(strength)).frame(width: size, height: size)
                .blur(radius: finish == .clay ? 6 : finish == .satin ? 4 : 1).offset(x: -7, y: -9)
            if finish == .glass { Circle().strokeBorder(color, lineWidth: 2) }
        }
        .clipShape(.circle)
    }
}

extension ShapeStyle where Self == LinearGradient {
    /// Light from above on a dot of color, so that black reads as paint and not as an empty ring.
    static var sheen: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(0.38), .white.opacity(0.06), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
