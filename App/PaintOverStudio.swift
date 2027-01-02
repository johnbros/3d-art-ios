import ArtCore
import SwiftUI

/// What the painting screen shows and does. The painting itself is in the core.
@Observable
final class PaintOverStudio: Identifiable {
    enum Tool: String, CaseIterable { case brush, smudge, erase, pick }

    let id: UUID
    let title: String
    @ObservationIgnored let painting: PaintOver
    @ObservationIgnored private let view: PaintOverView?
    @ObservationIgnored private let scene: Studio
    @ObservationIgnored private let store: PaintOverStore

    // Copied from the painting.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var layers: [PaintLayer] = []
    private(set) var current = UUID()
    private(set) var hasBrushwork = false
    private(set) var isUntouched = true

    /// The brush the Brush button stands for.
    var brush = PaintOverBrush.paint {
        didSet {
            tool = .brush
            explain(brush)
            remember()
        }
    }
    var tool = Tool.brush {
        didSet {
            if tool == .smudge { explain(.smudge) }
            if tool == .pick { tell("Touch the picture to take a color from it", for: 3) }
        }
    }
    /// What the finger does now.
    var inHand: PaintOverBrush {
        switch tool {
        case .brush, .pick: brush
        case .smudge: .smudge
        case .erase: .erase
        }
    }
    private var settings: [String: PaintOverSettings] = [:]
    /// Of the brush in hand.
    var setting: PaintOverSettings {
        get { settings[inHand.rawValue] ?? .standard(inHand) }
        set {
            settings[inHand.rawValue] = newValue
            remember()
        }
    }
    var staysInside = true {
        didSet {
            tell(staysInside
                ? "Inside on: paint stays on the thing you start on"
                : "Inside off: paint goes wherever your finger goes", for: 3)
        }
    }

    /// Where the finger is and how wide the brush is there, in points.
    private(set) var ring: (center: CGPoint, radius: CGFloat)?
    private(set) var loupe: Renderer.Bubble?
    var isAdjustingBrush = false
    private(set) var notice: String?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private var explained: Set<PaintOverBrush> = []
    var message: String?
    /// How far along something slow is. 0 to 1.
    private(set) var progress: (text: String, share: Double?)?
    var isBusy: Bool { progress != nil }
    var outgoing: Outgoing?
    /// Whether the scene was changed after the picture of it was taken.
    private(set) var isOutdated = false

    /// Set by the canvas: starts drawing again after a rest.
    @ObservationIgnored var wake: () -> Void = {}
    @ObservationIgnored var showWhole: () -> Void = {}

    private static let settingsKey = "paintOverBrushes"
    private static let brushKey = "paintOverBrush"

    init(
        painting: PaintOver, view: PaintOverView?, title: String, in piece: URL, scene: Studio, id: UUID? = nil,
        store: PaintOverStore? = nil
    ) {
        let isNew = id == nil, id = id ?? UUID()
        self.id = id
        self.painting = painting
        self.view = view
        self.title = title
        self.scene = scene
        self.store = store ?? PaintOverStore(folder: PaintOverStore.place(of: id, in: piece))
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey) {
            settings = (try? JSONDecoder().decode([String: PaintOverSettings].self, from: data)) ?? [:]
        }
        if let name = UserDefaults.standard.string(forKey: Self.brushKey), let last = PaintOverBrush(rawValue: name) { brush = last }
        explained = [brush]
        notice = nil
        if !isNew, let taken = PaintOverStore.taken(of: id, in: piece), let changed = scene.changed {
            isOutdated = changed.timeIntervalSince(taken) > 20
        }
        refresh()
        if isNew { savedRevision = -1 }
    }

    private func remember() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey)
        UserDefaults.standard.set(brush.rawValue, forKey: Self.brushKey)
    }

    // MARK: Painting

    func begin(at place: Vec2, scale: Float) {
        guard !isBusy else { return }
        let set = setting
        if !painting.beginStroke(inHand, set, at: place, radius: set.radius / max(scale, 1e-4), staysInside: staysInside) {
            tell("\(painting.current.name) is hidden. Tap Layers to show it or choose another.", for: 4)
        }
    }

    func end(isCancelled: Bool = false) {
        if isCancelled { painting.cancelStroke() } else { painting.finishStroke() }
        refresh()
    }

    /// The color in the picture, from a small spot so that one odd dot doesn't count.
    func pick(at place: Vec2) {
        guard place.x >= 0, place.y >= 0, place.x < Float(painting.width), place.y < Float(painting.height) else { return }
        // Something that is never colored would leave nothing to see.
        if !brush.usesColor {
            brush = .paint
            tool = .pick
        }
        var set = setting
        set.color = painting.color(at: place, radius: 3)
        setting = set
    }

    func show(ring: (center: CGPoint, radius: CGFloat)?, loupe: Renderer.Bubble?) {
        if self.ring?.center != ring?.center || self.ring?.radius != ring?.radius { self.ring = ring }
        if self.loupe != loupe { self.loupe = loupe }
    }

    func change(_ body: (PaintOver) -> Void) {
        guard !isBusy else { return }
        body(painting)
        refresh()
        wake()
    }

    func undo() { change { $0.undo() } }
    func redo() { change { $0.redo() } }

    func refresh() {
        canUndo = painting.canUndo
        canRedo = painting.canRedo
        layers = painting.layers
        current = painting.current.id
        hasBrushwork = painting.hasBrushwork
        isUntouched = painting.layers.allSatisfy(\.isEmpty)
        if painting.revision != savedRevision { scheduleSave() }
    }

    /// Goes over all of the picture with strokes of its own colors.
    func turnIntoStrokes() {
        guard !isBusy else { return }
        painting.finishStroke()
        progress = ("Painting", nil)
        Task {
            let strokes = await Self.build(painting.planBrushwork())
            progress = nil
            change { $0.finishBrushwork(strokes) }
            tell("Now paint on top. It is a layer of its own, so you can hide or fade it.", for: 5)
        }
    }

    @concurrent nonisolated private static func build(_ plan: PaintOver.BrushworkPlan) async -> PaintOver.Brushwork { plan.build() }

    var canTakeAgain: Bool { view != nil }

    /// Puts a new picture of the scene under the paint, taken from the same place.
    func takeAgain() {
        guard !isBusy, let view else { return }
        painting.finishStroke()
        progress = ("Taking the picture again", 0)
        Task {
            let new = await scene.takeAgain(view) { self.progress = ("Taking the picture again", $0) }
            let hadStrokes = painting.hasBrushwork
            progress = nil
            guard let new else { return tell("That didn't work. Try again in a moment.", for: 4) }
            var isSame = false
            change { isSame = $0.replacePicture(with: new.picture, map: new.map) }
            guard isSame else { return }
            isOutdated = false
            if hadStrokes { turnIntoStrokes() } else { tell("The picture is new. Your paint is where it was.", for: 3) }
        }
    }

    func send() {
        guard !isBusy else { return }
        painting.finishStroke()
        do { outgoing = Outgoing(url: try Sending.picture(painting.flattened().image, title: title)) } catch {
            message = "The painting couldn't be made ready to send: \(error.localizedDescription)"
        }
    }

    // MARK: Words

    func tell(_ text: String, for seconds: Double = 2.6) {
        withAnimation(.snappy) { notice = text }
        noticeTimer?.cancel()
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { withAnimation(.easeOut) { notice = nil } }
        }
    }

    private func explain(_ brush: PaintOverBrush) {
        if explained.insert(brush).inserted { tell(brush.explanation, for: 4) }
    }

    // MARK: Saving

    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var saveClock = SaveClock()
    @ObservationIgnored private var saving: Task<Bool, Never>?
    private(set) var isUnsaved = false

    private func scheduleSave() {
        saveTimer?.cancel()
        let wait = saveClock.changed(at: ProcessInfo.processInfo.systemUptime)
        saveTimer = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { _ = await save() }
        }
    }

    /// Saves what isn't saved yet. Returns whether all of it is safe.
    @discardableResult
    func save() async -> Bool {
        let before = saving
        let now = Task {
            _ = await before?.value
            guard painting.revision != savedRevision else { return true }
            let revision = painting.revision
            saveClock.saved()
            do {
                try await store.save(PaintOverStore.snapshot(of: painting, view: view), makesThumbnail: Self.thumbnail)
                savedRevision = revision
                isUnsaved = false
                return true
            } catch {
                if !isUnsaved { message = "Saving didn't work: \(error.localizedDescription)" }
                isUnsaved = true
                return false
            }
        }
        saving = now
        return await now.value
    }

    @Sendable nonisolated private static func thumbnail(_ picture: FlatPicture) -> Data? {
        let size = CGSize(width: 240, height: 240 * picture.height / max(picture.width, 1)), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            UIImage(cgImage: picture.image).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Asks the system for the few seconds a save may need after the app is put away.
    func saveBeforeLeaving() {
        painting.finishStroke()
        refresh()
        let time = Studio.TimeAway()
        Task {
            await save()
            time.end()
        }
    }

    /// Ends with everything on disk. Returns false if that didn't work.
    func finish() async -> Bool {
        painting.finishStroke()
        saveTimer?.cancel()
        return await save()
    }
}

extension PaintOverBrush {
    /// The ones to choose from. Smudge and Erase have buttons of their own.
    static let choices: [PaintOverBrush] = [.paint, .rough, .soft, .brushwork, .shadow, .light, .mist, .leaves, .sparks]

    var title: String {
        switch self {
        case .brushwork: "Strokes"
        default: rawValue.capitalized
        }
    }

    /// Said once, the first time each is picked up.
    var explanation: String {
        switch self {
        case .paint: "Paint: thick paint in your color"
        case .rough: "Rough: grit for stone, dirt and moss. It takes on the light that is there."
        case .soft: "Soft: a spray without an edge"
        case .brushwork: "Strokes: drag along a shape to repaint it in its own colors"
        case .shadow: "Shadow: darkens. Go over corners and under things."
        case .light: "Light: adds a glow in your color. Small for a lamp, wide for the sun."
        case .mist: "Mist: start on something far away, and it stays behind what is nearer"
        case .leaves: "Leaves: drag for ivy, tap for a bunch"
        case .sparks: "Sparks: embers, fireflies or dust in the light"
        case .smudge: "Smudge: pull the paint along with your finger"
        case .erase: "Erase: takes off your paint, never the picture"
        }
    }
}

// MARK: Pictures in and out

extension FlatPicture {
    nonisolated convenience init(_ image: CGImage) {
        let width = image.width, height = image.height
        self.init(width: width, height: height) { dots in
            let context = CGContext(
                data: dots.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            for i in dots.indices { dots[i].w = 255 }
        }
    }

    nonisolated var image: CGImage {
        let data = read { Data(UnsafeRawBufferPointer($0)) }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
