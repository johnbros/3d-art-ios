import ArtCore
import SwiftUI

/// The few things worth knowing, one at a time. Each goes away by being done, so nobody has
/// to read a page of instructions or remember it.
enum Lesson: String, CaseIterable {
    case sculpt, turn, moveView, size, dig, undo
    case addShape, moveShape, turnAndSize, join

    /// Where it is taught.
    var mode: SculptSession.Mode {
        switch self {
        case .sculpt, .turn, .moveView, .size, .dig, .undo: .sculpt
        case .addShape, .moveShape, .turnAndSize, .join: .shapes
        }
    }

    init(_ skill: SculptSession.Skill) {
        switch skill {
        case .sculpt: self = .sculpt
        case .turn: self = .turn
        case .moveView: self = .moveView
        case .undo: self = .undo
        case .moveShape: self = .moveShape
        }
    }

    var text: String {
        switch self {
        case .sculpt: "Drag on the clay to shape it"
        case .turn: "Drag beside the clay to turn it, or use the View dial"
        case .moveView: "Pinch to get closer. Drag with two fingers to slide."
        case .size: "Drag the Size dial: up or down for size, sideways for strength"
        case .dig: "Tap the Size dial to dig instead of add"
        case .undo: "Tap with two fingers, or tap the arrow, to undo"
        case .addShape: "Tap Add to bring in a shape, or something you made"
        case .moveShape: "Drag a shape where you want it. It settles on what it touches."
        case .turnAndSize: "Tap Turn or Size, then drag the shape or its handles"
        case .join: "Tap Join to make shapes that touch one piece of clay"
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
                Text(lesson == .addShape && studio.isScene ? "Tap Add to bring in a room, a shape, or something you made" : lesson.text)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lesson")
                HStack(spacing: 5) {
                    ForEach(studio.lessons, id: \.self) { each in
                        Circle()
                            .fill(studio.learned.contains(each) ? .orange : .white.opacity(each == lesson ? 0.9 : 0.25))
                            .frame(width: 5, height: 5)
                    }
                }
                .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Button("Skip", action: studio.skipLessons)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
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
