import ArtCore
import SwiftUI

/// The few things worth knowing, one at a time. Each goes away by being done, so nobody has
/// to read a page of instructions or remember it.
enum Lesson: String, CaseIterable {
    case sculpt, addShape, moveShape
    case turn, moveView, size, dig, undo
    case turnAndSize, join
    case drawLine, lookAround, puff
    case brushColor, pickColor, soften
    case readyMove, laterPose, play, bones
    case sky, sun, lamp, picture

    /// Where it is taught.
    var modes: [SculptSession.Mode] {
        switch self {
        case .turn: [.shapes, .sculpt]
        case .sculpt, .moveView, .size, .dig, .undo: [.sculpt]
        case .addShape, .moveShape, .turnAndSize, .join: [.shapes]
        case .drawLine, .lookAround, .puff: [.draw]
        case .brushColor, .pickColor, .soften: [.paint]
        case .readyMove, .laterPose, .play, .bones: [.animate]
        case .sky, .sun, .lamp, .picture: [.scene]
        }
    }

    /// Nil for what is only half of something worth learning.
    init?(_ skill: SculptSession.Skill) {
        switch skill {
        case .sculpt: self = .sculpt
        case .turn: self = .turn
        case .moveView: self = .moveView
        case .undo: self = .undo
        case .moveShape: self = .moveShape
        case .draw: self = .drawLine
        case .paint: self = .brushColor
        case .pose: return nil
        case .secondPose: self = .laterPose
        case .play: self = .play
        case .bone: self = .bones
        }
    }

    var text: String {
        switch self {
        case .sculpt: "Drag on the clay to shape it"
        case .turn: "Drag an empty spot, or the View dial, to look from another side"
        case .moveView: "Pinch to get closer. Drag with two fingers to slide."
        case .size: "Drag the Size dial: up or down for size, sideways for strength"
        case .dig: "Tap the Size dial to dig instead of add"
        case .undo: "Tap with two fingers, or tap the arrow, to undo"
        case .addShape: "Tap Add to bring in another shape"
        case .moveShape: "Drag a shape where you want it. It settles on what it touches."
        case .turnAndSize: "Tap Turn or Size. Drag the shape itself, or a handle for one direction."
        case .drawLine: "Draw with one finger, on a shape or on empty space"
        case .lookAround: "Drag the View dial to look from another side, then draw again"
        case .puff: "Tap Puff, then draw an outline. It fills up like a balloon."
        case .brushColor: "Brush color on with one finger. Tap for a dot."
        case .pickColor: "Tap Color for another color, or to make it shiny, metal or glass"
        case .soften: "Tap Soften, then rub where two colors meet to blend them"
        case .readyMove: "Tap Moves to make it spin, hop or sway"
        case .laterPose: "Or make your own: drag the orange bar to a later time, then move the shape"
        case .play: "Tap Play to watch it, over and over"
        case .bones: "Tap Bones to make a body, arms or legs that bend"
        case .sky: "Tap Sky to choose the time of day"
        case .sun: "Drag the Sun dial to move the light and its shadows"
        case .lamp: "Tap Lamp to add a light you can put anywhere"
        case .picture: "Turn the view until you like it, then tap Picture"
        case .join: "Like how it looks? Tap Join to make it one piece of clay."
        }
    }

    var symbol: String {
        switch self {
        case .sculpt: "hand.draw"
        case .turn: "rotate.3d"
        case .moveView: "arrow.up.left.and.arrow.down.right"
        case .size: "arrow.up.and.down"
        case .dig: "plus.forwardslash.minus"
        case .undo: "arrow.uturn.backward"
        case .addShape: "plus"
        case .moveShape: "hand.point.up.left"
        case .turnAndSize: "arrow.triangle.2.circlepath"
        case .join: "link"
        case .drawLine: "scribble.variable"
        case .lookAround: "rotate.3d"
        case .puff: "cloud"
        case .brushColor: "paintbrush.pointed"
        case .pickColor: "paintpalette"
        case .soften: "drop"
        case .readyMove: "wand.and.sparkles"
        case .laterPose: "point.bottomleft.forward.to.point.topright.scurvepath"
        case .play: "play"
        case .bones: "figure.wave"
        case .sky: "cloud.sun"
        case .sun: "sun.max"
        case .lamp: "lightbulb"
        case .picture: "camera"
        }
    }

    // MARK: Remembering

    private static let key = "learned"

    static var remembered: Set<Lesson> {
        Set((UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(Lesson.init(rawValue:)))
    }

    static func remember(_ lessons: Set<Lesson>) {
        UserDefaults.standard.set(lessons.map(\.rawValue).sorted(), forKey: key)
    }

    static func forget() { UserDefaults.standard.removeObject(forKey: key) }
}

/// The current lesson, with how many are left and a way to skip the rest.
struct LessonCard: View {
    let studio: Studio
    let lesson: Lesson

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: lesson.symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.orange)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(lesson == .addShape && studio.isScene ? "Tap Add for a shape, or something from My art" : lesson.text)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lesson")
                HStack(spacing: 5) {
                    // Fills from the left, whatever order they were learned in.
                    let all = studio.lessons, done = all.count { studio.learned.contains($0) }
                    ForEach(all.indices, id: \.self) { i in
                        Circle()
                            .fill(i < done ? .orange : .white.opacity(i == done ? 0.9 : 0.25))
                            .frame(width: 5, height: 5)
                    }
                }
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Button("Skip", action: studio.skipLessons)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
                .buttonStyle(.plain)
                .frame(minWidth: 40, minHeight: 44)
                .contentShape(.rect)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule)
        .id(lesson)
        .transition(.blurReplace)
    }
}
