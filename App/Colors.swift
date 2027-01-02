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
    /// What it is made of. Nil where that can't be chosen.
    var surface: SurfaceChoice?
    let choose: (PointColor) -> Void
    /// Called many times while the system's own picker is being dragged in.
    let tryOut: (PointColor) -> Void

    init(
        chosen: PointColor, finish: Finish? = nil, surface: SurfaceChoice? = nil, choose: @escaping (PointColor) -> Void,
        tryOut: ((PointColor) -> Void)? = nil, chooseFinish: @escaping (Finish) -> Void = { _ in }
    ) {
        self.chosen = chosen
        self.finish = finish
        self.surface = surface
        self.choose = choose
        self.tryOut = tryOut ?? choose
        self.chooseFinish = chooseFinish
    }

    init(paint: Paint, choose: @escaping (Paint) -> Void) {
        func changing(_ body: (inout Paint) -> Void) {
            var new = paint
            body(&new)
            choose(new)
        }
        self.init(
            chosen: paint.color, finish: paint.finish, choose: { c in changing { $0.color = c } },
            chooseFinish: { f in changing { $0.finish = f } })
        surface = SurfaceChoice(
            pattern: paint.pattern, grain: paint.grain, choose: { p in changing { $0.take(p) } }, size: { g, _ in changing { $0.grain = g } })
    }

    /// Kept while the app is open, since whoever is choosing surfaces usually wants the next one too.
    private static var lastShowedSurfaces = false
    @State private var showsSurfaces = Self.lastShowedSurfaces

    var body: some View {
        VStack(spacing: 12) {
            if let surface {
                Picker("What to choose", selection: $showsSurfaces) {
                    Text("Color").tag(false)
                    Text("Surface").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("color-or-surface")
                if showsSurfaces { SurfaceGrid(surface: surface) } else { colors }
            } else {
                colors
            }
            if let finish { finishes(finish) }
        }
        .onChange(of: showsSurfaces) { Self.lastShowedSurfaces = showsSurfaces }
        .padding(14)
        .frame(width: 5 * 52 + 20)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }

    private var colors: some View {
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
        }
    }

    /// The same color with each finish, on a little ball.
    private func finishes(_ finish: Finish) -> some View {
        HStack(spacing: 0) {
            ForEach(Finish.allCases, id: \.self) { each in
                let isChosen = each == finish
                Button { chooseFinish(each) } label: {
                    VStack(spacing: 4) {
                        FinishBall(finish: each, color: Color(chosen))
                            .padding(isChosen ? 4 : 1)
                            .overlay { if isChosen { Circle().strokeBorder(.white, lineWidth: 2.5) } }
                            .frame(width: 38, height: 44)
                        Text(each.rawValue.capitalized)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(isChosen ? 1 : 0.7))
                    }
                    .frame(maxWidth: .infinity)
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

/// What a shape is made of, and ways to change that.
struct SurfaceChoice {
    var pattern: Pattern
    var grain: UInt8
    var choose: (Pattern) -> Void
    /// Told whether the slider is still being dragged.
    var size: (UInt8, Bool) -> Void
}

/// Stone, brick, wood and so on, each with a picture of it.
private struct SurfaceGrid: View {
    let surface: SurfaceChoice

    var body: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(57), spacing: 8), count: 4), spacing: 8) {
                ForEach(Pattern.allCases, id: \.self) { each in
                    let isChosen = each == surface.pattern
                    Button { surface.choose(each) } label: {
                        VStack(spacing: 3) {
                            Image("surface-\(each)")
                                .resizable()
                                .frame(width: 54, height: 46)
                                .clipShape(.rect(cornerRadius: 11))
                                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(isChosen ? 1 : 0.15), lineWidth: isChosen ? 2.5 : 1) }
                            Text(each.title)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(isChosen ? 1 : 0.75))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(each.title)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                    .accessibilityIdentifier("surface-\(each)")
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "square.grid.4x3.fill").font(.system(size: 12))
                Slider(
                    value: Binding(get: { Double(surface.grain) }, set: { surface.size(UInt8($0), true) }),
                    in: Double(Pattern.usualGrain) - 36...Double(Pattern.usualGrain) + 36
                ) { Text("How big the pieces are") } onEditingChanged: { if !$0 { surface.size(surface.grain, false) } }
                    .accessibilityIdentifier("surface-size")
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 17))
            }
            .foregroundStyle(.white.opacity(0.7))
            .opacity(surface.pattern == .plain ? 0.3 : 1)
            .disabled(surface.pattern == .plain)
        }
    }
}

extension Pattern {
    var title: String {
        switch self {
        case .plain: "Plain"
        case .stone: "Rock"
        case .blocks: "Stones"
        case .mossy: "Mossy"
        case .bricks: "Bricks"
        case .marble: "Marble"
        case .wood: "Wood"
        case .planks: "Planks"
        case .tiles: "Tiles"
        case .checks: "Checks"
        case .shingles: "Shingles"
        case .cloth: "Cloth"
        case .brocade: "Brocade"
        case .hammered: "Hammered"
        case .ground: "Ground"
        case .cracked: "Cracked"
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
        case .glow: (20, 0.9)
        }
        ZStack {
            Circle().fill(color.opacity(finish == .glass ? 0.3 : 1))
            if finish == .glow {
                // Nothing of it is in the shade.
                Circle().fill(.white.opacity(0.18))
            } else if finish == .metal {
                Circle().fill(LinearGradient(
                    colors: [.white.opacity(0.55), .clear, .black.opacity(0.65), .white.opacity(0.2)],
                    startPoint: .top, endPoint: .bottom))
            } else {
                Circle().fill(RadialGradient(
                    colors: [.clear, .black.opacity(finish == .glass ? 0.2 : 0.45)], center: UnitPoint(x: 0.35, y: 0.3),
                    startRadius: 8, endRadius: 34))
            }
            Circle().fill(.white.opacity(strength)).frame(width: size, height: size)
                .blur(radius: finish == .clay || finish == .glow ? 6 : finish == .satin ? 4 : 1)
                .offset(x: finish == .glow ? 0 : -7, y: finish == .glow ? 0 : -9)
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
