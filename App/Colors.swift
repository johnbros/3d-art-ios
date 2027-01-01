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

/// Tap one to choose it. It stays open, so several can be tried.
struct SwatchGrid: View {
    let chosen: PointColor
    let choose: (PointColor) -> Void

    var body: some View {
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
        .padding(14)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }
}
