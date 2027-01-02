import ArtCore
import QuickLook
import SwiftUI

/// The one screen art is made on. What is used all the time sits along the bottom, under the thumbs;
/// what is used now and then is at the top.
struct StudioScreen: View {
    @Bindable var studio: Studio
    @Namespace private var choice
    @State private var isColoring = false
    @State private var isAdding = false
    @State private var isOfferingScene = false

    private static let barHeight: CGFloat = 64
    private static let dockHeight: CGFloat = 216
    /// Room under the top bar for lessons and notices. Always kept, so the picture doesn't
    /// jump when one comes or goes.
    private static let noteHeight: CGFloat = 62

    /// While My art is up, and until it has slid all the way out of sight. An alert that comes
    /// meanwhile would get lost.
    @State private var isCovered = false

    var body: some View {
        GeometryReader { screen in
            ZStack {
                Canvas(
                    studio: studio, topInset: screen.safeAreaInsets.top + Self.barHeight + Self.noteHeight,
                    bottomInset: screen.safeAreaInsets.bottom + Self.dockHeight
                )
                .ignoresSafeArea()
                .allowsHitTesting(studio.isOpen && !studio.isWorking && !studio.isChanging)

                // Names stay readable over light clay that fills the screen.
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 230)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                overlays.ignoresSafeArea().allowsHitTesting(false)

                VStack(spacing: 0) {
                    topBar
                    notes
                    Spacer()
                    dock
                }
                // Nothing done to a piece that is being put away would be kept.
                .allowsHitTesting(!studio.isChanging)
                // Out of the way while the finger is down, but still there for the other thumb.
                .opacity(studio.isStroking || studio.isMoving ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.2), value: studio.isStroking || studio.isMoving)

                // Stays bright while the finger is down, since it is for the other thumb then.
                Group {
                    if studio.canSteer { DepthBar(studio: studio).transition(.opacity) }
                }
                .animation(.easeInOut(duration: 0.2), value: studio.canSteer)
                .padding(.horizontal, 16)
                .padding(.bottom, Self.dockHeight - 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(!studio.isChanging)
            }
        }
        .preferredColorScheme(.dark)
        .tint(.orange)
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .bottom)
        .sensoryFeedback(.impact(weight: .light), trigger: studio.snapCount)
        .fullScreenCover(isPresented: $studio.showsGallery, onDismiss: { isCovered = false }) { Gallery(studio: studio) }
        .sheet(isPresented: $studio.isChoosingPiece, onDismiss: { isCovered = false }) { Gallery(studio: studio, choose: studio.place) }
        .sheet(item: $studio.outgoing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
        .onChange(of: studio.showsGallery || studio.isChoosingPiece) { _, isUp in if isUp { isCovered = true } }
        .quickLookPreview($studio.preview)
        .fullScreenCover(item: $studio.finished) { FinishedPicture(finished: $0) }
        .sheet(isPresented: $studio.showsBlender) { BlenderSheet(studio: studio) }
        // Only an answer takes it away.
        .sheet(item: Binding(get: { studio.arrival }, set: { _ in })) { arrival in
            PlacePicker(
                library: studio.library, title: "Keep \(arrival.title)", note: "Choose where it goes. You can move it later.",
                action: "Put it here", cancel: "Not now", start: arrival.folder
            ) { studio.settle(arrival, in: $0) }
                .onAppear { studio.arrivalIsShown() }
        }
        .onChange(of: studio.isBringingIn) { if studio.isBringingIn { (isColoring, isAdding, isOfferingScene) = (false, false, false) } }
        .sheet(item: $studio.merging) { MergeSheet(studio: studio, merging: $0).interactiveDismissDisabled() }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { studio.message != nil && !studio.showsBlender && !isCovered }, set: { if !$0 { studio.message = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(studio.message ?? "")
        }
    }

    // MARK: Over the picture

    @ViewBuilder private var overlays: some View {
        ZStack {
            Color.clear
            if studio.mode == .scene { PictureFrame(studio: studio) }
            if studio.mode == .shapes || studio.mode == .animate || studio.mode == .scene { HandlesOverlay(studio: studio) }
            if studio.mode == .animate { BonesOverlay(studio: studio) }
            BubbleRim(studio: studio)
            SpotMark(studio: studio)
            SideWindowFrame(studio: studio)
            if studio.isAdjustingBrush {
                if studio.mode == .draw { PenPreview(studio: studio) } else { BrushPreview(brush: studio.brush) }
            }
            if let share = studio.pictureProgress {
                VStack(spacing: 14) {
                    ProgressView(value: share).frame(width: 180)
                    Text("Making your picture").font(.callout.weight(.medium))
                }
                .padding(24)
                .glassEffect(.panel, in: .rect(cornerRadius: 26))
            } else if studio.isWorking || !studio.isOpen {
                ProgressView().controlSize(.large)
            }
        }
    }

    // MARK: Top

    private var topBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button(action: studio.showGallery) {
                    RoundLabel(symbol: "square.grid.2x2", title: "My art")
                }
                .glassEffect(.panel.interactive(), in: .circle)
                .accessibilityLabel("My art")
                .accessibilityIdentifier("pieces")

                Spacer()

                HStack(spacing: 2) {
                    if studio.mode != .scene, studio.mode != .animate {
                        Button(action: studio.toggleMirror) {
                            RoundLabel(
                                symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                                title: "Mirror", tint: studio.mirror ? .orange : .white.opacity(0.7))
                        }
                        .accessibilityLabel("Mirror")
                        .accessibilityValue(studio.mirror ? "On" : "Off")
                        .accessibilityIdentifier("mirror")
                    }

                    switch studio.mode {
                    case .sculpt: finer
                    case .shapes: stick
                    case .draw:
                        lineStick
                        sheet
                    case .paint: finer
                    case .animate: EmptyView()
                    case .scene: shape
                    }

                    Menu {
                        Button(action: studio.sendModel) {
                            Text("3D model")
                            Text("Turn it around on iPhone, iPad or Mac")
                            Image(systemName: "rotate.3d")
                        }
                        Button(action: studio.sendVideo) {
                            Text("Video")
                            Text("It turns once. Plays on any phone")
                            Image(systemName: "video")
                        }
                        Button("Picture", systemImage: "photo", action: studio.sendPicture)
                        Button("Edit in Blender", systemImage: "desktopcomputer") { studio.showsBlender = true }
                        Divider()
                        Button("See it in real life", systemImage: "arkit", action: studio.showInRoom)
                    } label: {
                        RoundLabel(symbol: "square.and.arrow.up", title: "Send", isOn: studio.hasArt)
                    }
                    .disabled(!studio.hasArt)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("send")

                    Menu {
                        ControlGroup("Look from") {
                            Button("Front", systemImage: "person.fill") { studio.look(from: .front) }
                            Button("Side", systemImage: "person.fill.turn.right") { studio.look(from: .side) }
                            Button("Top", systemImage: "arrow.down.to.line") { studio.look(from: .top) }
                            Button("3D", systemImage: "rotate.3d") { studio.look(from: .usual) }
                        }
                        if studio.mode == .shapes {
                            Toggle("Keep this shape still", systemImage: "pin", isOn: Binding(
                                get: { studio.isKeptStill }, set: { studio.keepStill($0) }))
                                .disabled(!studio.isPicked)
                        }
                        if studio.mode == .shapes {
                            Button("Hide this shape", systemImage: "eye.slash", action: studio.hideActive)
                                .disabled(!studio.isPicked)
                        }
                        if studio.hiddenCount > 0 {
                            Button("Show what's hidden", systemImage: "eye", action: studio.showHidden)
                        }
                        Toggle("Show what my finger covers", systemImage: "magnifyingglass", isOn: $studio.showsBubble)
                            .disabled(studio.raisesBrush)
                        Toggle("Brush above my finger", systemImage: "arrow.up.to.line", isOn: $studio.raisesBrush)
                        Button("Show me how", systemImage: "questionmark.circle", action: studio.startLessons)
                        Divider()
                        Toggle("Show speed", systemImage: "speedometer", isOn: $studio.showsSpeed)
                    } label: {
                        RoundLabel(symbol: "ellipsis", title: "More")
                    }
                    .accessibilityLabel("Options")
                    .accessibilityIdentifier("options")
                }
                .padding(.horizontal, 4)
                .glassEffect(.panel.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: Self.barHeight)
    }

    private var finer: some View {
        Menu {
            Toggle(isOn: $studio.addsDetail) {
                Text("Finer where I work")
                Text("Zoom in, and small marks come out sharp")
            }
            Button(action: studio.evenOut) {
                Text("Even out the clay")
                Text("For spots that got stretched or bunched up")
            }
            Button(action: studio.addDetail) {
                Text("Make all of it finer")
                Text("Slower. Mostly for older pieces.")
            }
            .disabled(!studio.canAddDetail)
        } label: {
            RoundLabel(symbol: "circle.hexagongrid", title: "Detail", isOn: studio.hasArt)
        }
        .menuOrder(.fixed)
        .disabled(!studio.hasArt)
        .accessibilityLabel("Detail")
        .accessibilityIdentifier("detail")
    }

    private var stick: some View {
        Button {
            studio.sticks.toggle()
        } label: {
            RoundLabel(symbol: "dot.squareshape.split.2x2", title: "Stick", tint: studio.sticks ? .orange : .white.opacity(0.7))
        }
        .accessibilityLabel("Stick to what it touches")
        .accessibilityValue(studio.sticks ? "On" : "Off")
        .accessibilityIdentifier("stick")
    }

    /// The same as for shapes, so it has the same name and picture.
    private var lineStick: some View {
        Button {
            studio.linesStick.toggle()
        } label: {
            RoundLabel(
                symbol: "dot.squareshape.split.2x2", title: "Stick", tint: studio.linesStick ? .orange : .white.opacity(0.7),
                isNarrow: true)
        }
        .accessibilityLabel("Lines follow what they touch")
        .accessibilityValue(studio.linesStick ? "On" : "Off")
        .accessibilityIdentifier("line-stick")
    }

    private var sheet: some View {
        Button(action: studio.toggleSheet) {
            RoundLabel(symbol: "square.on.square.dashed", title: "Paper", tint: studio.hasSheet ? .orange : .white.opacity(0.7))
        }
        .accessibilityLabel("Flat paper to draw on")
        .accessibilityValue(studio.hasSheet ? "On" : "Off")
        .accessibilityIdentifier("sheet")
    }

    @ViewBuilder private var notes: some View {
        if studio.showsSpeed, let r = studio.readout {
            Text("""
                \(r.framesPerSecond) fps · \(r.milliseconds, specifier: "%.1f") ms sculpting · \
                \(r.graphicsMilliseconds, specifier: "%.1f") ms drawing
                \(studio.triangleCount.formatted()) triangles · phone is \(r.heat)
                """)
                .font(.caption.monospacedDigit())
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityIdentifier("speed")
        }
        if let text = measureText ?? studio.notice {
            Text(text)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.panel, in: .capsule)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(.blurReplace)
                .allowsHitTesting(false)
                .accessibilityIdentifier("notice")
        } else if studio.isUnsaved {
            card("Not saved yet. The phone may be full, so make some room.", button: "Try now", studio.save)
        } else if studio.isKeptStill {
            card("\(studio.activeName) stays put, so it won't move by accident", button: "Let it move") {
                studio.keepStill(false)
            }
        } else if let wall = studio.gap {
            card("The arch leaves a gap over \(wall). Fill it with more wall?", button: "Fill it", studio.fillGaps)
        } else if let piece = studio.newerOriginal {
            card("You changed \(piece.title). Use the new version here?", button: "Update", studio.updateFromOriginal)
        } else if studio.isScene, !studio.hasArt, studio.isOpen, !studio.isWorking {
            card("An empty floor. Start with a room, or tap Add for anything else.", button: "Add a room", studio.addRoom)
        } else if studio.mode == .animate, studio.animateTool == .bones {
            hint(studio.hasBones
                ? "Start at the end of any bone for the next one: an arm, a leg, a head. Then tap Done."
                : "Drag along the middle of the body to put in its first bone", "point.topleft.down.to.point.bottomright.curvepath")
        } else if let lesson = studio.lesson {
            LessonCard(studio: studio, lesson: lesson)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
    }

    /// What to do with the tool in hand, for as long as it is in hand.
    private func hint(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.orange).frame(width: 28)
            Text(text)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("hint")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .glassEffect(.panel, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .transition(.blurReplace)
        .allowsHitTesting(false)
    }

    /// Something worth knowing about the picked shape, and the one thing to do about it.
    private func card(_ text: String, button: String, _ act: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: act) {
                Text(button)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(.orange, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(button.lowercased())
        }
        .padding(.leading, 18)
        .padding(.trailing, 9)
        .padding(.vertical, 8)
        .glassEffect(.panel, in: .capsule)
        .modifier(StepsAside(studio: studio))
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .transition(.blurReplace)
    }

    /// What a drag has come to so far.
    private var measureText: String? {
        switch studio.measure {
        case .angle(let a): "\(Int((a * 180 / .pi).rounded()))°"
        case .size(let s): "\(Int((s * 100).rounded()))%"
        case .middle: "In the middle"
        case .spread: "Drag to spread them out"
        case .sideBySide: "Side by side"
        case .stuck: studio.isScene ? "Resting here" : "Attached"
        case .nearer(let d): d == 0 ? "Drag for nearer or farther" : d > 0 ? "Nearer to you" : "Farther away"
        case .higher(let d): d == 0 ? "Drag for higher or lower" : d > 0 ? "Higher" : "Lower"
        case .arch(let ready): ready?.title ?? "Arched"
        case .lined(let lineup):
            switch lineup.kind {
            case .onTop: "On top of \(lineup.name)"
            case .under: "Right under \(lineup.name)"
            case .touching: "Up against \(lineup.name)"
            case .level: "In line with \(lineup.name)"
            case .middle: "In the middle of \(lineup.name)"
            case .floor: "On the ground"
            }
        case nil: footingText
        }
    }

    /// What a line under the finger goes by.
    private var footingText: String? {
        if studio.showsNext {
            if studio.isNextHidden { return "The next line goes behind this. Slide to Nearer to bring it out." }
            return studio.linesStick
                ? "In empty space, the next line goes on this sheet"
                : "The next line goes on this sheet. Tap Stick to draw on things again."
        }
        return switch studio.lineFooting {
        case .air: "In the air"
        case .line: "In line with what you drew"
        case .ground: "Standing on the floor"
        case .floor: "Lying on the floor"
        case .surface: nil
        case nil: nil
        }
    }

    // MARK: Bottom

    private var dock: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 12) {
                Group {
                    if studio.joinCount != nil {
                        joinBar
                    } else {
                        switch studio.mode {
                        case .sculpt:
                            brushes.overlay(alignment: .top) {
                                // Taken away rather than faded: glass went on showing one that was only faded.
                                Group {
                                    if studio.kind == .protect, studio.hasProtection { protectBar.offset(y: -52) }
                                }
                                .animation(.easeInOut(duration: 0.2), value: studio.hasProtection)
                            }
                        // Not while there is something to choose from in front of them.
                        case .shapes:
                            shapeTools
                                .overlay(alignment: .topLeading) { if studio.isScene { views.offset(y: -46) } }
                                .overlay(alignment: .topLeading) {
                                    if studio.tool == .bend, studio.canBend {
                                        arches.offset(y: studio.isScene ? -92 : -46)
                                    } else if let repeats = studio.repeats {
                                        repeatBar(repeats).offset(y: studio.isScene ? -92 : -46)
                                    }
                                }
                                .allowsHitTesting(!isAdding)
                        case .draw: pens
                        case .paint: paintTools
                        case .animate:
                            animateTools.overlay(alignment: .top) {
                                Group {
                                    if studio.animateTool == .bones { BoneBar(studio: studio) } else { Timeline(studio: studio) }
                                }
                                .offset(y: -52)
                            }
                        case .scene:
                            sceneTools.overlay(alignment: .top) { LightBar(studio: studio).offset(y: -52) }
                        }
                    }
                }
                .frame(height: 58)
                HStack(alignment: .top) {
                    Captioned("View", isPointedOut: studio.lesson == .turn) { TurnDial(studio: studio) }
                    Spacer()
                    HStack(spacing: 2) {
                        Button(action: studio.undo) {
                            RoundLabel(symbol: "arrow.uturn.backward", isOn: studio.canUndo)
                        }
                            .disabled(!studio.canUndo)
                            .accessibilityLabel("Undo")
                            .accessibilityIdentifier("undo")
                        Button(action: studio.redo) {
                            RoundLabel(symbol: "arrow.uturn.forward", isOn: studio.canRedo)
                        }
                            .disabled(!studio.canRedo)
                            .accessibilityLabel("Redo")
                            .accessibilityIdentifier("redo")
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .glassEffect(.panel.interactive(), in: .capsule)
                    // Level with the dials, not with their names.
                    .frame(height: 66)
                    Spacer()
                    switch studio.mode {
                    case .sculpt:
                        Captioned("Size", isPointedOut: studio.lesson == .size || studio.lesson == .dig) {
                            BrushDial(studio: studio)
                        }
                    case .draw:
                        Captioned("Size", isPointedOut: false) { PenDial(studio: studio) }
                    case .paint:
                        Captioned("Size", isPointedOut: false) { BrushDial(studio: studio) }
                    case .animate:
                        Captioned(studio.isPlaying ? "Pause" : "Play", isPointedOut: studio.lesson == .play && studio.hasMotion) {
                            PlayButton(studio: studio)
                        }
                    case .scene:
                        Captioned(studio.look.sky == .night ? "Moon" : "Sun", isPointedOut: studio.lesson == .sun) { SunDial(studio: studio) }
                    case .shapes:
                        Captioned("Add", isPointedOut: studio.lesson == .addShape) { addButton }
                    }
                }
                modes
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Self.dockHeight, alignment: .bottom)
    }

    /// What kind of work the fingers do, along the bottom like a camera's.
    private var modes: some View {
        HStack(spacing: 2) {
            ForEach(SculptSession.Mode.allCases, id: \.self) { mode in
                let isChosen = studio.mode == mode
                Button {
                    withAnimation(.snappy(duration: 0.3)) { studio.mode = mode }
                } label: {
                    Text(mode.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(isChosen ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.75)))
                        .padding(.horizontal, 8)
                        .frame(height: 32)
                        .background {
                            if isChosen {
                                Capsule().fill(.white.opacity(0.13)).matchedGeometryEffect(id: "mode", in: choice)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("mode-\(mode.rawValue)")
            }
        }
        .frame(maxWidth: .infinity)
        .sensoryFeedback(.selection, trigger: studio.mode)
    }

    /// What can be done with a part once it is covered.
    private var protectBar: some View {
        HStack(spacing: 0) {
            pill(studio.hidesProtected ? "Show blue" : "Hide blue", studio.hideProtected)
            pill("Protect the rest", studio.swapProtection)
            pill("Clear blue", studio.clearProtection)
        }
        .padding(.horizontal, 4)
        .glassEffect(.panel.interactive(), in: .capsule)
        .transition(.opacity)
    }

    private func pill(_ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 14)
                .frame(height: 42)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(title.lowercased())
    }

    /// Arches ready to use, and which way they run.
    private var arches: some View {
        HStack(spacing: 0) {
            ForEach(ReadyArch.allCases, id: \.self) { arch in
                let isChosen = studio.readyArch == arch
                Button { studio.bend(to: arch) } label: { Self.word(arch.title, isChosen: isChosen) }
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                    .accessibilityIdentifier("arch-\(arch.rawValue)")
            }
            if studio.canTurnArch {
                Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 20).padding(.horizontal, 3)
                Button(action: studio.turnArch) { Self.word("Other way", isChosen: false) }
                    .accessibilityHint("Makes the arch run from front to back instead of from side to side, or back again.")
                    .accessibilityIdentifier("arch-turn")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.readyArch)
    }

    private static func word(_ title: String, isChosen: Bool) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isChosen ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.8)))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 11)
            .frame(height: 38)
            .contentShape(.rect)
    }

    /// Straight views, for putting things exactly where they belong.
    private var views: some View {
        HStack(spacing: 0) {
            ForEach(Studio.Angle.allCases, id: \.self) { angle in
                let isChosen = studio.facing == angle.facing
                Button { studio.look(from: angle) } label: { Self.word(angle.title, isChosen: isChosen) }
                .accessibilityLabel("Look from: \(angle.title)")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("look-\(angle.title.lowercased())")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.facing)
    }

    private var addButton: some View {
        Button { isAdding = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 66, height: 66)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.panel.interactive(), in: .circle)
        .accessibilityLabel("Add a shape")
        .accessibilityIdentifier("add")
        .popover(isPresented: $isAdding, arrowEdge: .bottom) {
            AddPanel(studio: studio, isShown: $isAdding, isOfferingScene: $isOfferingScene)
        }
        .alert("Rooms go in a scene", isPresented: $isOfferingScene) {
            Button("Start a scene", action: studio.startSceneWithRoom)
            Button("Not now", role: .cancel) {}
        } message: {
            Text("A scene has a floor to set things out on. This piece stays in My art, and you can add it to the scene.")
        }
    }

    /// Ways to change the picked shape, then things to do with it.
    private var shapeTools: some View {
        HStack(spacing: 0) {
            ForEach(MoveTool.allCases, id: \.self) { tool in
                // Nothing to move, or nothing that may be moved.
                let isOn = studio.isPicked && !studio.isKeptStill && (tool != .bend || studio.canBend)
                let isChosen = isOn && studio.tool == tool
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.tool = tool }
                } label: {
                    ToolLabel(title: tool.title, isChosen: isChosen, isOn: isOn, choice: choice) {
                        if tool == .bend {
                            ArchGlyph().stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)).frame(width: 24, height: 13)
                        } else {
                            Image(systemName: tool.symbol).font(.system(size: 18, weight: .medium))
                        }
                    }
                }
                .disabled(!isOn)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("tool-\(tool.rawValue)")
            }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 30).padding(.horizontal, 3)
            action("Color", "paintpalette", isOn: studio.isPicked) { isColoring = true }
                .popover(isPresented: $isColoring, arrowEdge: .bottom) { 
                    SwatchGrid(
                        chosen: studio.color, finish: studio.finish, surface: studio.surface, choose: { studio.paint(color: $0) },
                        tryOut: { studio.paint(color: $0, isTrial: true) }, chooseFinish: { studio.paint(finish: $0) })
                }
            copyMenu
            joinMenu
            action("Delete", "trash", isOn: studio.isPicked, studio.deleteActive)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.tool)
    }

    private func action(_ title: String, _ symbol: String, isOn: Bool, _ body: @escaping () -> Void) -> some View {
        Button(action: body) {
            ToolLabel(title: title, isChosen: false, isOn: isOn, choice: choice) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            }
        }
        .disabled(!isOn)
        .accessibilityIdentifier(title.lowercased())
    }

    /// Another one, or many at once.
    private var copyMenu: some View {
        Menu {
            Button("One more", systemImage: "plus.square.on.square", action: studio.copyActive)
            Section("Many at once") {
                Button("In a row", systemImage: "ellipsis", action: studio.repeatInRow).disabled(!studio.canRepeat)
                Button("In a circle", systemImage: "circle.dotted", action: studio.repeatInRing).disabled(!studio.canRepeat)
            }
        } label: {
            ToolLabel(title: "Copy", isChosen: false, isOn: studio.isPicked, choice: choice) {
                Image(systemName: "plus.square.on.square").font(.system(size: 18, weight: .medium))
            }
        }
        .menuOrder(.fixed)
        .disabled(!studio.isPicked)
        .accessibilityIdentifier("copy")
    }

    private var joinMenu: some View {
        let isOn = studio.canJoin || studio.canTakeApart
        return Menu {
            Button { studio.beginJoining(keepingTogether: true) } label: {
                Text("Keep together")
                Text("Moves as one thing. Every part stays as it is.")
                Image(systemName: "link")
            }
            .disabled(!studio.canJoin)
            Button { studio.beginJoining() } label: {
                Text("Melt into one")
                Text("One lump of clay, to sculpt across")
                Image(systemName: "drop")
            }
            .disabled(!studio.canJoin)
            if studio.canTakeApart {
                Button("Take apart", systemImage: "square.split.2x2", action: studio.takeApart)
            }
        } label: {
            ToolLabel(title: "Join", isChosen: false, isOn: isOn, choice: choice) {
                Image(systemName: "link").font(.system(size: 18, weight: .medium))
            }
        }
        .menuOrder(.fixed)
        .disabled(!isOn)
        .accessibilityIdentifier("join")
    }

    /// How many there are in a row or a circle, and how alike.
    private func repeatBar(_ repeats: Repeats) -> some View {
        HStack(spacing: 0) {
            stepper("minus", "Fewer", isOn: repeats.count > 2) { studio.setRepeatCount(repeats.count - 1) }
            Text("\(repeats.count)")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .frame(minWidth: 24)
                .contentTransition(.numericText())
                .accessibilityIdentifier("repeat-count")
            stepper("plus", "More", isOn: repeats.count < Repeats.limit) { studio.setRepeatCount(repeats.count + 1) }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 20).padding(.horizontal, 3)
            Button { studio.setUneven(!repeats.isUneven) } label: { Self.word("Uneven", isChosen: repeats.isUneven) }
                .accessibilityAddTraits(repeats.isUneven ? .isSelected : [])
                .accessibilityHint("Makes each a little different in size and turn.")
                .accessibilityIdentifier("uneven")
            if repeats.isUneven {
                Button(action: studio.shuffle) { Self.word("Shuffle", isChosen: false) }.accessibilityIdentifier("shuffle")
            }
            Button(action: studio.splitUp) { Self.word("Split up", isChosen: false) }
                .accessibilityHint("Makes each a shape of its own, so one alone can be changed.")
                .accessibilityIdentifier("split-up")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: repeats.count)
    }

    private func stepper(_ symbol: String, _ title: String, isOn: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.orange.opacity(isOn ? 1 : 0.35))
                .frame(width: 40, height: 38)
                .contentShape(.rect)
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!isOn)
        .accessibilityLabel(title)
        .accessibilityIdentifier(title.lowercased())
    }

    private var shape: some View {
        Menu {
            Picker("Shape of the picture", selection: $studio.pictureShape) {
                ForEach(PictureShape.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
        } label: {
            RoundLabel(symbol: studio.pictureShape.symbol, title: "Frame")
        }
        .accessibilityLabel("Shape of the picture")
        .accessibilityIdentifier("shape")
    }

    /// Ways to pose the shape in hand, then movement that is ready to use.
    private var animateTools: some View {
        HStack(spacing: 0) {
            ForEach(AnimateTool.allCases, id: \.self) { tool in
                let isOn = tool == .bones || studio.isPicked && (tool != .pose || studio.hasBones)
                let isChosen = isOn && studio.animateTool == tool
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.choose(tool) }
                } label: {
                    ToolLabel(title: tool.title, isChosen: isChosen, isOn: isOn, choice: choice) {
                        Image(systemName: tool.symbol).font(.system(size: 18, weight: .medium))
                    }
                }
                // Bend can be tapped without bones, to hear what it needs.
                .disabled(!isOn && !(tool == .pose && studio.isPicked))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("animate-\(tool.rawValue)")
            }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 30).padding(.horizontal, 3)
            Menu {
                ForEach(ReadyMove.allCases, id: \.self) { move in
                    Button(move.title, systemImage: move.symbol) { studio.add(move) }
                }
            } label: {
                ToolLabel(title: "Ready-made", isChosen: false, isOn: studio.isPicked, choice: choice) {
                    Image(systemName: "wand.and.sparkles").font(.system(size: 18, weight: .medium))
                }
            }
            .menuOrder(.fixed)
            .disabled(!studio.isPicked)
            .accessibilityIdentifier("moves")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.animateTool)
        .alert(
            "Put all \(studio.gathering ?? 2) shapes together?",
            isPresented: Binding(get: { studio.gathering != nil }, set: { if !$0 { studio.gathering = nil } })
        ) {
            Button("Put together", action: studio.gatherForBones)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Bones bend one body at a time. Your shapes keep their look and color, but can't be moved apart again."
                + (studio.gatheringLosesMotion ? " Bones and moves they have now are lost." : "") + " Undo takes it back.")
        }
    }

    private var sceneTools: some View {
        HStack(spacing: 0) {
            Menu {
                Picker("Sky", selection: Binding(get: { studio.look.sky }, set: studio.choose)) {
                    ForEach(Sky.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
            } label: {
                ToolLabel(title: "Sky", isChosen: false, isOn: true, choice: choice) {
                    Image(systemName: studio.look.sky.symbol).font(.system(size: 18, weight: .medium))
                }
            }
            .accessibilityIdentifier("sky")
            action("Lamp", "lightbulb", isOn: true, studio.addLamp)
            Menu {
                Button("Keep this view", systemImage: "plus", action: studio.keepShot)
                if !studio.shots.isEmpty {
                    Section("Go to") {
                        ForEach(studio.shots) { shot in Button(shot.name) { studio.show(shot) } }
                    }
                    Menu("Delete a view", systemImage: "trash") {
                        ForEach(studio.shots) { shot in Button(shot.name, role: .destructive) { studio.delete(shot) } }
                    }
                }
            } label: {
                ToolLabel(title: "Keep view", isChosen: false, isOn: true, choice: choice) {
                    Image(systemName: "bookmark").font(.system(size: 18, weight: .medium))
                }
            }
            .menuOrder(.fixed)
            .accessibilityIdentifier("views")
            action("Picture", "camera", isOn: studio.hasArt, studio.makePicture)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
    }

    private var paintTools: some View {
        HStack(spacing: 0) {
            ForEach(PaintTool.allCases, id: \.self) { tool in
                let isChosen = studio.paintTool == tool
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.paintTool = tool }
                } label: {
                    ToolLabel(title: tool.title, isChosen: isChosen, isOn: true, choice: choice) {
                        Image(systemName: tool.symbol).font(.system(size: 18, weight: .medium))
                    }
                }
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("paint-\(tool.rawValue)")
            }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 30).padding(.horizontal, 3)
            colorButton(studio.paint.color)
                .popover(isPresented: $isColoring, arrowEdge: .bottom) {
                    SwatchGrid(paint: studio.paint) {
                        studio.paint = $0
                        studio.learn(.pickColor)
                    }
                }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.paintTool)
    }

    /// Shows the color in hand.
    private func colorButton(_ color: PointColor, isOn: Bool = true) -> some View {
        Button { isColoring = true } label: {
            ToolLabel(title: "Color", isChosen: false, isOn: isOn, choice: choice) {
                Circle()
                    .fill(Color(color))
                    .overlay { Circle().fill(.sheen) }
                    .overlay { Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1.5) }
                    .frame(width: 21, height: 21)
            }
        }
        .accessibilityIdentifier("color")
    }

    /// What to draw with, then its color and what to do with the result.
    private var pens: some View {
        HStack(spacing: 0) {
            ForEach(Pen.allCases, id: \.self) { pen in
                let isChosen = studio.pen == pen
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.pen = pen }
                } label: {
                    ToolLabel(title: pen.title, isChosen: isChosen, isOn: true, choice: choice) {
                        Image(systemName: pen.symbol).font(.system(size: 18, weight: .medium))
                    }
                }
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("pen-\(pen.rawValue)")
            }
            Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 30).padding(.horizontal, 3)
            colorButton(studio.penColor, isOn: studio.pen != .erase)
                .popover(isPresented: $isColoring, arrowEdge: .bottom) {
                    SwatchGrid(chosen: studio.penColor) { studio.penColor = $0 }
                }
            action("Make clay", "cube", isOn: studio.hasSketch, studio.makeClay)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.pen)
    }

    private var joinBar: some View {
        HStack(spacing: 10) {
            Button("Cancel", action: studio.cancelJoining)
                .foregroundStyle(.white.opacity(0.8))
                .frame(height: 58)
                .padding(.horizontal, 16)
            Text(studio.joinCount == 0
                ? "Tap what belongs with \(studio.activeName)"
                : studio.isKeepingTogether ? "These become one thing. Tap one to leave it out." : "Tap a shape to leave it out. You can undo this.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Button(action: studio.join) {
                Text(studio.isKeepingTogether ? "Keep" : "Melt")
                    .fontWeight(.semibold)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 42)
                    .background(.orange.opacity(studio.joinCount == 0 ? 0.35 : 1), in: .capsule)
            }
            .disabled(studio.joinCount == 0)
            .padding(.trailing, 8)
            .accessibilityIdentifier("join-now")
        }
        .font(.subheadline)
        .buttonStyle(.plain)
        .glassEffect(.panel, in: .capsule)
    }

    private var brushes: some View {
        HStack(spacing: 0) {
            ForEach(BrushKind.sculpting, id: \.self) { kind in
                let isChosen = studio.kind == kind
                Button {
                    withAnimation(.snappy(duration: 0.25)) { studio.kind = kind }
                } label: {
                    ToolLabel(title: kind.title, isChosen: isChosen, isOn: true, choice: choice) {
                        BrushGlyph(kind: kind, reversed: isChosen && studio.brush.reversed)
                            .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("brush-\(kind.rawValue)")
            }
        }
        .padding(.horizontal, 6)
        .glassEffect(.panel.interactive(), in: .capsule)
        .sensoryFeedback(.selection, trigger: studio.kind)
    }
}

/// One of a row of tools: a picture over its name.
private struct ToolLabel<Art: View>: View {
    let title: String
    let isChosen: Bool
    let isOn: Bool
    let choice: Namespace.ID
    @ViewBuilder let art: () -> Art

    var body: some View {
        VStack(spacing: 3) {
            art().frame(width: 24, height: 24)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(isChosen ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.8)))
        .opacity(isOn ? 1 : 0.35)
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .background {
            if isChosen {
                Capsule().fill(.white.opacity(0.12))
                    .matchedGeometryEffect(id: "chosen", in: choice)
                    .padding(4)
            }
        }
        .contentShape(.rect)
    }
}

extension Glass {
    /// Dark enough for white and orange names, whatever is behind it.
    static var panel: Glass { .regular.tint(.black.opacity(0.4)) }
}

extension SculptSession.Mode {
    var title: String {
        switch self {
        case .shapes: "Shapes"
        case .sculpt: "Sculpt"
        case .draw: "Draw"
        case .paint: "Paint"
        case .animate: "Animate"
        case .scene: "Scene"
        }
    }
}

extension PaintTool {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .brush: "paintbrush.pointed"
        case .soften: "drop"
        case .fill: "paintbrush.fill"
        case .pick: "eyedropper"
        }
    }

    /// Said once, the first time each is picked up.
    var explanation: String {
        switch self {
        case .brush: "Brush: paint on the shape"
        case .soften: "Soften: rub where two colors meet to blend them"
        case .fill: "Fill: tap a shape, or one part of it, to color all of that"
        case .pick: "Pick: touch a shape to take its color"
        }
    }
}

extension Pen {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .line: "scribble.variable"
        case .puff: "cloud"
        case .erase: "eraser"
        }
    }

    /// Said once, the first time each is picked up.
    var explanation: String {
        switch self {
        case .line: "Line: draw in the air, or on a shape. Rest at the end to make it straight."
        case .puff: "Puff: draw an outline, and it fills up like a balloon"
        case .erase: "Erase: rub over part of a line to take it away. Size sets how wide."
        }
    }
}

extension MoveTool {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .turn: "arrow.triangle.2.circlepath"
        case .size: "arrow.up.left.and.arrow.down.right"
        case .bend: "rainbow"
        }
    }
}

/// A dial with its name under it, and a slow glow while a lesson is about it.
/// Everything there is to add, with a picture of each. This was a menu once, and its row for Ring
/// lay over the tools, where the glass took the taps meant for it.
private struct AddPanel: View {
    let studio: Studio
    @Binding var isShown: Bool
    @Binding var isOfferingScene: Bool
    @State private var wantsArt = false
    @State private var wantsScene = false

    var body: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(68), spacing: 6), count: 4), spacing: 6) {
                ForEach(StartingShape.allCases, id: \.self) { shape in
                    Button {
                        isShown = false
                        studio.add(shape)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: shape.symbol).font(.system(size: 26)).foregroundStyle(.orange).frame(height: 32)
                            Text(shape.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        }
                        .frame(width: 68, height: 68)
                        .background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                        .contentShape(.rect)
                    }
                    .accessibilityLabel(shape.title)
                }
            }
            HStack(spacing: 6) {
                wide("Room", "house") {
                    if studio.isScene { studio.addRoom() } else { wantsScene = true }
                }
                wide("Ceiling", "rectangle.topthird.inset.filled") {
                    if studio.isScene { studio.addCeiling() } else { wantsScene = true }
                }
            }
            wide("From My art", "square.grid.2x2") { wantsArt = true }
        }
        // One thing can come up only once the other is gone.
        .onDisappear {
            if wantsArt { studio.isChoosingPiece = true }
            if wantsScene { isOfferingScene = true }
        }
        .buttonStyle(.plain)
        .padding(14)
        .frame(width: 4 * 68 + 3 * 6 + 28)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }

    private func wide(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button {
            isShown = false
            act()
        } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                .contentShape(.rect)
        }
        .accessibilityLabel(title)
    }
}

private struct Captioned<Dial: View>: View {
    let title: String
    let isPointedOut: Bool
    let dial: Dial

    init(_ title: String, isPointedOut: Bool, @ViewBuilder dial: () -> Dial) {
        self.title = title; self.isPointedOut = isPointedOut; self.dial = dial()
    }

    var body: some View {
        VStack(spacing: 4) {
            dial.overlay {
                if isPointedOut { Pulse() }
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityHidden(true)
        }
    }
}

/// A ring that lights up a few times and then stays. Going on forever would keep the screen busy
/// for as long as nobody takes the hint.
private struct Pulse: View {
    @State private var isShown = false

    var body: some View {
        Circle()
            .stroke(.orange, lineWidth: 2.5)
            .phaseAnimator([1, 0.25, 1, 0.25, 1, 0.25, 1, 0.25], trigger: isShown) { ring, strength in
                ring.opacity(strength)
            } animation: { _ in .easeInOut(duration: 0.8) }
            .onAppear { isShown = true }
            .allowsHitTesting(false)
    }
}

private struct RoundLabel: View {
    let symbol: String
    var title: String?
    /// Dimmed when off. Passed in, because reading `isEnabled` here once left a disabled
    /// button looking live inside the glass.
    var isOn = true
    var tint = Color.white
    /// For a row with one more than fits.
    var isNarrow = false

    var body: some View {
        VStack(spacing: 1) {
            Image(systemName: symbol)
                .font(.system(size: title == nil ? 18 : 16, weight: .medium))
                .frame(height: 20)
            if let title { Text(title).font(.system(size: 10, weight: .medium)) }
        }
        .frame(width: isNarrow ? 46 : 52, height: 52)
        .foregroundStyle(tint.opacity(isOn ? 1 : 0.3))
        .contentShape(.circle)
    }
}

/// The edge of the bubble. The picture inside it is drawn by the renderer. It is a view of
/// its own so that following the finger redraws only this.
private struct BubbleRim: View {
    let studio: Studio

    var body: some View {
        if let bubble = studio.bubble {
            Circle()
                .strokeBorder(.white.opacity(0.8), lineWidth: 2)
                .shadow(color: .black.opacity(0.5), radius: 8)
                .frame(width: bubble.diameter + 2, height: bubble.diameter + 2)
                .position(bubble.center)
        }
    }
}

/// The line at its real thickness, shown while it is being set.
private struct PenPreview: View {
    let studio: Studio

    var body: some View {
        VStack(spacing: 18) {
            Capsule()
                .fill(Color(studio.penColor))
                .frame(width: 150, height: CGFloat(studio.penRadius) * 2)
            Text("Thickness \(Int((studio.penRadius * 2).rounded()))").font(.callout.monospacedDigit())
        }
        .transition(.opacity)
    }
}

/// The brush at its real size, shown in the middle of the screen while it is being set.
private struct BrushPreview: View {
    let brush: Brush

    var body: some View {
        ZStack {
            Circle()
                .fill(.orange.opacity(0.08 + 0.4 * Double(brush.strength)))
                .stroke(.white, lineWidth: 2)
                .frame(width: CGFloat(brush.screenRadius) * 2, height: CGFloat(brush.screenRadius) * 2)
            Text("Size \(Int(brush.screenRadius.rounded()))  ·  Strength \(Int((brush.strength * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .offset(y: CGFloat(Brush.radiusRange.upperBound) + 24)
        }
        .transition(.opacity)
    }
}
