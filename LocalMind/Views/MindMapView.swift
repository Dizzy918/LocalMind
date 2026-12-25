import SwiftUI
import UniformTypeIdentifiers

/// The Mind Maps window: a subject drawn as branches, to look over, change
/// and go deeper into.
struct MindMapsView: View {
    static let windowID = "mind-maps"

    let dataStore: DataStore
    let aiManager: AIServiceManager
    let generationService: ChatGenerationService

    @State private var maker = MindMapMaker.shared
    @State private var openID: UUID?
    @State private var topic = ""
    @State private var pendingDeletion: MindMap?
    @FocusState private var isTopicFocused: Bool

    private var maps: [MindMap] { dataStore.mindMapsForActiveProfile }
    private var opened: MindMap? { maps.first { $0.id == openID } }

    var body: some View {
        VStack(spacing: 0) {
            if let making = maker.making {
                MindMapBeingDrawn(title: making, root: maker.draft) { maker.stop() }
            } else if let opened {
                MindMapPage(
                    map: opened, dataStore: dataStore, aiManager: aiManager, ask: ask,
                    back: { openID = nil }, delete: { pendingDeletion = opened }
                )
                .id(opened.id)
            } else {
                all
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear(perform: makeWanted)
        .onChange(of: maker.chosenID, initial: true) {
            guard let chosen = maker.chosenID else { return }
            openID = chosen
            maker.chosenID = nil
        }
        .onChange(of: maker.wanted?.title) { makeWanted() }
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            isTopicFocused = true
        }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { map in
            Button("Delete", role: .destructive) {
                if openID == map.id { openID = nil }
                dataStore.deleteMindMap(map)
            }
        } message: { _ in
            Text("The mind map is gone for good.")
        }
    }

    private var all: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("A mind map of…", text: $topic, prompt: Text("A mind map of… (the French Revolution, planning a wedding)"))
                    .textFieldStyle(.roundedBorder)
                    .focused($isTopicFocused)
                    .onSubmit(make)
                Button("Draw", action: make)
                    .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || maker.isBusy)
            }
            if let failure = maker.failure { NotMadeRow(failure: failure, tryAgain: maker.again) }
            if maps.isEmpty {
                ContentUnavailableView(
                    "See how it hangs together", systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("Name a subject above, or choose Draw a Mind Map in an answer’s More menu or a document’s.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 320), spacing: AppTheme.Spacing.md)], spacing: AppTheme.Spacing.md) {
                        ForEach(maps) { map in
                            MindMapCard(map: map) { openID = map.id }
                                .contextMenu { Button("Delete…", role: .destructive) { pendingDeletion = map } }
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func make() {
        let asked = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !maker.isBusy else { return }
        topic = ""
        start(asked, from: nil)
    }

    private func makeWanted() {
        guard let wanted = maker.wanted else { return }
        maker.wanted = nil
        start(wanted.title, from: wanted.text)
    }

    private func start(_ title: String, from text: String?) {
        maker.make(title, from: text, dataStore: dataStore, aiManager: aiManager) { openID = $0.id }
    }

    private func ask(_ question: String, _ title: String) {
        let chat = dataStore.newChat(asking: question, title: title)
        dataStore.saveConversation(chat)
        FrontWindow.show(chat.id)
        generationService.start(conversationID: chat.id)
    }
}

/// A small picture of a map and its name.
private struct MindMapCard: View {
    let map: MindMap
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                MindMapThumbnail(root: map.root)
                    .frame(height: 120)
                    .frame(maxWidth: .infinity)
                    .background(AppTheme.Colors.backgroundSecondary.opacity(isHovering ? 0.9 : 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(map.title).font(AppTheme.Typography.callout.weight(.medium)).lineLimit(1)
                    Text("\(map.root.count) thought\(map.root.count == 1 ? "" : "s") · \(map.createdAt.formatted(.dateTime.day().month()))")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .padding(AppTheme.Spacing.md)
            }
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                    .stroke(isHovering ? AppTheme.Colors.accentPrimary.opacity(0.5) : AppTheme.Colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(map.title)
    }
}

private struct MindMapThumbnail: View {
    let root: MindMap.Node
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Its shape is what's recognised; the words would be specks.
        let layout = MindMapLayout(root) { text, depth in
            CGSize(width: min(CGFloat(text.count) * 7 + 20, 190), height: depth == 0 ? 46 : text.count > 26 ? 40 : 24)
        }
        Canvas { context, size in
            let scale = min((size.width - 16) / max(layout.size.width, 1), (size.height - 16) / max(layout.size.height, 1), 0.5)
            context.translateBy(x: (size.width - layout.size.width * scale) / 2, y: (size.height - layout.size.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            for line in layout.lines {
                context.stroke(MindMapLine(from: line.from, to: line.to).path(in: .zero), with: .color(SeriesColor.at(line.branch, colorScheme).opacity(0.7)), lineWidth: 4)
            }
            for place in layout.places {
                let shape = Path(roundedRect: place.frame, cornerRadius: 10)
                let color = place.depth == 0 ? AppTheme.Colors.accentPrimary : SeriesColor.at(place.branch, colorScheme).opacity(place.depth == 1 ? 0.85 : 0.4)
                context.fill(shape, with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The map as it's written.
private struct MindMapBeingDrawn: View {
    let title: String
    let root: MindMap.Node?
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.sm) {
                ProgressView().controlSize(.small)
                Text(root == nil ? "Thinking about \u{201C}\(title)\u{201D}…" : "Drawing \u{201C}\(title)\u{201D}…")
                    .font(AppTheme.Typography.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Stop", action: stop).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            Divider().overlay(AppTheme.Colors.divider)
            if let root {
                MindMapCanvas(root: root, zoom: .constant(nil), selected: .constant(nil), growing: nil, actions: nil)
            } else {
                Spacer()
            }
        }
    }
}

/// One map, and what can be done with the thought that's clicked.
private struct MindMapPage: View {
    let map: MindMap
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let ask: (_ question: String, _ title: String) -> Void
    let back: () -> Void
    let delete: () -> Void

    @State private var maker = MindMapMaker.shared
    @State private var selected: Int?
    @State private var words = ""
    /// Nil shows all of it.
    @State private var zoom: Double?
    @State private var failure: String?
    /// Counts up to have the map take the keys again.
    @State private var backToMap = 0
    @FocusState private var isNaming: Bool
    @Environment(\.undoManager) private var undoManager
    @Environment(\.colorScheme) private var colorScheme

    /// Of one just added, until it's given its words.
    private static let unnamed = "New thought"

    private var node: MindMap.Node? { selected.flatMap { map.root.find($0) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            MindMapCanvas(
                root: map.root, zoom: $zoom, selected: $selected,
                growing: maker.growing.flatMap { $0.map == map.id ? $0.node : nil },
                takesKeys: backToMap, actions: actions
            )
            Divider().overlay(AppTheme.Colors.divider)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let failure = maker.failure { NotMadeRow(failure: failure, tryAgain: maker.again) }
                bar
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        }
        .onChange(of: node) { old, new in
            // What was typed belongs to the one before.
            if let old, old.id != new?.id { rename(old.id) }
            if old?.id != new?.id || old?.text != new?.text {
                words = new?.text == Self.unnamed ? "" : new?.text ?? ""
            }
        }
        .onDisappear { rename(selected) }
        .alert("Couldn’t Save It", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HoverIconButton(systemName: "chevron.left", size: 14, helpText: "All mind maps", action: back)
            Text(map.title).font(AppTheme.Typography.headline).lineLimit(1)
            Spacer(minLength: 0)
            HoverIconButton(systemName: "minus.magnifyingglass", size: 14, helpText: "Smaller (⌘−)") { zoom = MindMapCanvas.step(zoom, by: -1) }
                .keyboardShortcut("-", modifiers: .command)
            HoverIconButton(systemName: "plus.magnifyingglass", size: 14, helpText: "Larger (⌘+)") { zoom = MindMapCanvas.step(zoom, by: 1) }
                .keyboardShortcut("=", modifiers: .command)
            HoverIconButton(systemName: "arrow.up.left.and.arrow.down.right", size: 13, helpText: "Show all of it (⌘0)") { zoom = nil }
                .keyboardShortcut("0", modifiers: .command)
            Menu {
                Button("Save as Picture…", action: savePicture)
                Button("Copy Picture") {
                    guard let image = NSImage(data: picture() ?? Data()) else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
                Button("Copy as List") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(map.outline, forType: .string)
                }
                Button("Save for Other Mind Map Apps…", action: saveOutline)
                Divider()
                Button("Make Flashcards") {
                    StudyMaker.shared.make(map.title, from: map.outline, dataStore: dataStore, aiManager: aiManager)
                    FrontWindow.send(.showStudy)
                }
                .disabled(StudyMaker.shared.making != nil)
                Button("Make Slides") {
                    SlideMaker.shared.make(map.title, from: map.outline, dataStore: dataStore, aiManager: aiManager)
                    FrontWindow.send(.showSlides)
                }
                .disabled(SlideMaker.shared.making != nil)
                Divider()
                Button("Unfold Everything") { foldAll(false) }
                Button("Fold to the Branches") { foldAll(true) }
                Divider()
                Button("Delete…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    @ViewBuilder
    private var bar: some View {
        if let node {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Thought", text: $words, prompt: Text(Self.unnamed))
                    .textFieldStyle(.roundedBorder)
                    .focused($isNaming)
                    .onSubmit {
                        rename(node.id)
                        backToMap += 1
                    }
                if maker.growing != nil {
                    Button { maker.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                } else {
                    Button { goDeeper(node.id) } label: { Label("Go Deeper", systemImage: "sparkles") }
                        .disabled(maker.isBusy)
                        .help("Have your model write more under it")
                }
                Button { ask(map.question(about: node.id) ?? node.text, node.text) } label: { Label("Ask", systemImage: "bubble.left") }
                    .help("Ask about it in a new chat")
                Button { add(under: node.id) } label: { Label("Add", systemImage: "plus") }
                    .help("Hang a thought of your own from it (Tab), or press Return for one beside it")
                Button { remove(node.id) } label: { Label("Remove", systemImage: "trash") }
                    .disabled(node.id == map.root.id)
                    .help("Remove it and all that hangs from it (⌫)")
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Click a thought to go deeper, ask about it or change it. Drag it onto another to move it there.")
                .font(AppTheme.Typography.callout)
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        }
    }

    // MARK: Changes

    private var actions: MindMapActions {
        MindMapActions(
            fold: { id in
                // Not something to undo, but it stays as it's left.
                var changed = map
                changed.root.change(id) { $0.isFolded.toggle() }
                dataStore.saveMindMap(changed)
            },
            canMove: { map.canMove($0, under: $1) },
            move: { id, target in
                var changed = map
                if changed.move(id, under: target) { change("Move", changed) }
            },
            shift: { id, way in
                var changed = map
                if changed.move(id, by: way) { change("Move", changed) }
            },
            add: { add(under: $0) },
            addBeside: { add(beside: $0) },
            remove: { if $0 != map.root.id { remove($0) } },
            goDeeper: { if !maker.isBusy { goDeeper($0) } },
            ask: { id in if let node = map.root.find(id) { ask(map.question(about: id) ?? node.text, node.text) } }
        )
    }

    private func change(_ name: String, _ changed: MindMap) {
        guard changed != map else { return }
        Self.save(changed, over: map, in: dataStore, undo: undoManager)
        undoManager?.setActionName(name)
    }

    /// Undoing it saves the one before over it, which can be undone in turn.
    private static func save(_ map: MindMap, over old: MindMap, in store: DataStore, undo: UndoManager?) {
        store.saveMindMap(map)
        undo?.registerUndo(withTarget: store) { store in
            MainActor.assumeIsolated {
                // Not one that's been deleted since.
                guard store.mindMaps.contains(where: { $0.id == old.id }) else { return }
                save(old, over: map, in: store, undo: undo)
            }
        }
    }

    private func rename(_ id: Int?) {
        let new = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id, !new.isEmpty, let old = map.root.find(id), old.text != new,
              dataStore.mindMaps.contains(where: { $0.id == map.id }) else { return }
        var changed = map
        changed.root.change(id) { $0.text = new }
        change("Rename", changed)
    }

    private func goDeeper(_ id: Int) {
        rename(id)
        let current = dataStore.mindMaps.first { $0.id == map.id } ?? map
        maker.grow(id, in: current, aiManager: aiManager) { found in
            guard var now = dataStore.mindMaps.first(where: { $0.id == current.id }), now.root.find(id) != nil else { return }
            let before = now
            now.add(found, under: id)
            Self.save(now, over: before, in: dataStore, undo: undoManager)
            undoManager?.setActionName("Go Deeper")
        }
    }

    private func add(under id: Int) {
        add(from: id) { $0.add([MindMap.Node(id: 0, text: Self.unnamed)], under: id) }
    }

    /// Nothing's beside the subject itself: there it hangs from it.
    private func add(beside id: Int) {
        guard id != map.root.id else { return add(under: id) }
        add(from: id) { $0.add(MindMap.Node(id: 0, text: Self.unnamed), beside: id) }
    }

    private func add(from id: Int, _ adding: (inout MindMap) -> Int?) {
        if selected == id { rename(id) }
        guard var changed = dataStore.mindMaps.first(where: { $0.id == map.id }) else { return }
        let before = changed
        guard let new = adding(&changed) else { return }
        Self.save(changed, over: before, in: dataStore, undo: undoManager)
        undoManager?.setActionName("Add")
        selected = new
        isNaming = true
    }

    private func remove(_ id: Int) {
        var changed = map
        let above = map.root.path(to: id)?.dropLast().last?.id
        changed.root.remove(id)
        change("Remove", changed)
        selected = above
    }

    private func foldAll(_ isFolded: Bool) {
        var changed = map
        func fold(_ node: inout MindMap.Node, _ depth: Int) {
            node.isFolded = isFolded && depth == 1 && !node.children.isEmpty
            for index in node.children.indices { fold(&node.children[index], depth + 1) }
        }
        fold(&changed.root, 0)
        dataStore.saveMindMap(changed)
    }

    // MARK: Pictures

    private func picture() -> Data? {
        let drawing = MindMapDrawing(layout: MindMapCanvas.layout(map.root), scale: 1)
            .background(AppTheme.Colors.backgroundPrimary)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: drawing)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private func savePicture() {
        if let data = picture() { save(data, as: .png, "png") }
    }

    private func saveOutline() {
        save(Data(map.opml.utf8), as: UTType(filenameExtension: "opml") ?? .xml, "opml")
    }

    private func save(_ data: Data, as type: UTType, _ ending: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: map.title)).\(ending)"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// What can be done with a thought right on the map.
private struct MindMapActions {
    let fold: (Int) -> Void
    let canMove: (_ id: Int, _ target: Int) -> Bool
    let move: (_ id: Int, _ target: Int) -> Void
    /// Up or down among those beside it.
    let shift: (_ id: Int, _ way: Int) -> Void
    let add: (Int) -> Void
    let addBeside: (Int) -> Void
    let remove: (Int) -> Void
    let goDeeper: (Int) -> Void
    let ask: (Int) -> Void
}

/// A map to scroll about in. All of it is shown until it's zoomed.
private struct MindMapCanvas: View {
    let root: MindMap.Node
    @Binding var zoom: Double?
    @Binding var selected: Int?
    let growing: Int?
    /// Has the map take the keys when it changes.
    var takesKeys = 0
    /// Nil while it's being drawn, when nothing in it takes a click.
    let actions: MindMapActions?

    @State private var pinchedFrom: Double?
    @FocusState private var isFocused: Bool

    private static let steps = [0.4, 0.55, 0.7, 0.85, 1, 1.25, 1.5, 2]

    static func step(_ zoom: Double?, by way: Int) -> Double {
        let now = zoom ?? fitted
        return (way > 0 ? steps.first { $0 > now + 0.02 } : steps.last { $0 < now - 0.02 }) ?? (way > 0 ? 2 : 0.4)
    }

    /// What the whole map was last shown at, for the first step from there.
    private static var fitted = 1.0

    /// Text is measured once, at full size.
    static func layout(_ root: MindMap.Node) -> MindMapLayout {
        MindMapLayout(root) { text, depth in
            let font = NSFont.systemFont(ofSize: MindMapDrawing.fontSize(depth), weight: depth == 0 ? .semibold : depth == 1 ? .semibold : .regular)
            let bounds = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: font])
                .boundingRect(with: CGSize(width: depth == 0 ? 200 : 190, height: 2_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return CGSize(width: ceil(bounds.width) + (depth == 0 ? 38 : 26), height: ceil(bounds.height) + (depth == 0 ? 24 : 12))
        }
    }

    var body: some View {
        let layout = Self.layout(root)
        GeometryReader { window in
            let fit = min(window.size.width / max(layout.size.width, 1), window.size.height / max(layout.size.height, 1))
            // A small map isn't blown up, and a big one is scrolled rather
            // than shown too small to read.
            let scale = zoom ?? min(max(fit, 0.6), 1.15)
            ScrollView([.horizontal, .vertical]) {
                MindMapDrawing(layout: layout, scale: scale, selected: selected, growing: growing, select: actions == nil ? nil : { id in
                    selected = selected == id ? nil : id
                    isFocused = true
                }, actions: actions)
                    .animation(AppTheme.Animations.spring, value: layout)
                    .frame(minWidth: window.size.width, minHeight: window.size.height)
                    .background {
                        // A click beside everything lets go.
                        Color.clear.contentShape(Rectangle()).onTapGesture { selected = nil }
                    }
            }
            .defaultScrollAnchor(.center)
            .onChange(of: scale, initial: true) { if zoom == nil { Self.fitted = scale } }
            .gesture(MagnifyGesture()
                .onChanged { pinch in
                    let start = pinchedFrom ?? scale
                    pinchedFrom = start
                    zoom = min(max(start * pinch.magnification, 0.4), 2)
                }
                .onEnded { _ in pinchedFrom = nil })
        }
        .focusable(actions != nil)
        .focusEffectDisabled()
        .focused($isFocused)
        .onChange(of: takesKeys) { isFocused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard let selected else { return .ignored }
            if press.modifiers.contains(.option), press.key == .upArrow || press.key == .downArrow {
                actions?.shift(selected, press.key == .upArrow ? -1 : 1)
                return .handled
            }
            let direction: MindMapLayout.Direction = switch press.key {
            case .leftArrow: .left
            case .rightArrow: .right
            case .upArrow: .up
            default: .down
            }
            if let next = layout.next(from: selected, direction) { self.selected = next }
            return .handled
        }
        .onKeyPress(.space) {
            guard let selected, let actions, layout.places.first(where: { $0.id == selected })?.hasChildren == true else { return .ignored }
            actions.fold(selected)
            return .handled
        }
        // As other mind map apps have it.
        // ⌫ comes as a character of its own, which isn't `.delete`.
        .onKeyPress(keys: [.tab, .return, .delete, .deleteForward, KeyEquivalent("\u{7F}")]) { press in
            guard let selected, let actions else { return .ignored }
            switch press.key {
            case .tab: actions.add(selected)
            case .return: actions.addBeside(selected)
            default: actions.remove(selected)
            }
            return .handled
        }
    }
}

/// The branches themselves, in the window or for a picture. Everything is
/// laid out larger rather than drawn larger, so words stay sharp.
private struct MindMapDrawing: View {
    let layout: MindMapLayout
    let scale: Double
    var selected: Int?
    var growing: Int?
    var select: ((Int) -> Void)?
    var actions: MindMapActions?
    @Environment(\.colorScheme) private var colorScheme
    /// The one being dragged, and how far.
    @State private var dragged: (id: Int, by: CGSize)?
    /// The one it would hang from.
    @State private var target: Int?

    static func fontSize(_ depth: Int) -> CGFloat { depth == 0 ? 17 : depth == 1 ? 14 : 12.5 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.lines) { line in
                MindMapLine(from: scaled(line.from), to: scaled(line.to))
                    .stroke(SeriesColor.at(line.branch, colorScheme).opacity(0.75), style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round))
                    .transition(.opacity)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(layout.places) { place in
                MindMapThought(
                    place: place, scale: scale, color: SeriesColor.at(place.branch, colorScheme),
                    isSelected: place.id == selected, isTarget: place.id == target, isGrowing: place.id == growing,
                    select: select, actions: actions
                )
                .frame(width: place.frame.width * scale, height: place.frame.height * scale)
                .opacity(dragged?.id == place.id ? 0.7 : 1)
                .offset(dragged?.id == place.id ? dragged?.by ?? .zero : .zero)
                .simultaneousGesture(drag(place), isEnabled: actions != nil && place.depth > 0)
                .position(scaled(CGPoint(x: place.frame.midX, y: place.frame.midY)))
                .zIndex(dragged?.id == place.id ? 1 : 0)
                .transition(.opacity)
            }
        }
        .frame(width: layout.size.width * scale, height: layout.size.height * scale)
        .coordinateSpace(.named(Self.space))
    }

    private static let space = "mind map"

    /// Dropped on another, it hangs from that one from then on.
    private func drag(_ place: MindMapLayout.Place) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                dragged = (place.id, drag.translation)
                let point = CGPoint(x: drag.location.x / scale, y: drag.location.y / scale)
                let under = layout.places.first { $0.id != place.id && $0.frame.insetBy(dx: -4, dy: -4).contains(point) }
                target = under.flatMap { actions?.canMove(place.id, $0.id) == true ? $0.id : nil }
            }
            .onEnded { _ in
                if let target { actions?.move(place.id, target) }
                withAnimation(AppTheme.Animations.spring) { dragged = nil }
                target = nil
            }
    }

    private func scaled(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale, y: point.y * scale) }
}

/// A curve that leaves and arrives level.
private nonisolated struct MindMapLine: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { AnimatablePair(from.animatableData, to.animatableData) }
        set {
            from.animatableData = newValue.first
            to.animatableData = newValue.second
        }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        let middle = (from.x + to.x) / 2
        path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
        return path
    }
}

private struct MindMapThought: View {
    let place: MindMapLayout.Place
    let scale: Double
    let color: Color
    let isSelected: Bool
    /// What's dragged would hang from it.
    let isTarget: Bool
    let isGrowing: Bool
    let select: ((Int) -> Void)?
    let actions: MindMapActions?
    @State private var isHovering = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: (place.depth == 0 ? 16 : 9) * scale) }

    var body: some View {
        Group {
            if let select {
                Button { select(place.id) } label: { face }
                    .buttonStyle(.plain)
                    .accessibilityLabel(place.text)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .contextMenu { if let actions { menu(actions) } }
            } else {
                face
            }
        }
        .overlay(alignment: place.isLeft ? .leading : .trailing) {
            if let actions, place.hasChildren, place.depth > 0, place.hidden > 0 || isHovering || isSelected {
                Button { actions.fold(place.id) } label: {
                    Text(place.hidden > 0 ? "\(place.hidden)" : "−")
                        .font(.system(size: 10 * scale, weight: .bold))
                        .foregroundStyle(AppTheme.Colors.backgroundPrimary)
                        .padding(.horizontal, 4 * scale)
                        .frame(minWidth: 17 * scale, minHeight: 17 * scale)
                        .background(color, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(place.hidden > 0 ? "Show what’s under it" : "Put away what’s under it")
                .accessibilityLabel((place.hidden > 0 ? "Unfold " : "Fold ") + place.text)
                .offset(x: (place.isLeft ? -10 : 10) * scale)
            }
        }
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private func menu(_ actions: MindMapActions) -> some View {
        Button("Go Deeper") { actions.goDeeper(place.id) }
        Button("Ask About It") { actions.ask(place.id) }
        Divider()
        Button("Add Under It") { actions.add(place.id) }
        if place.depth > 0 {
            Button("Add Beside It") { actions.addBeside(place.id) }
            Divider()
            Button("Move Up") { actions.shift(place.id, -1) }
            Button("Move Down") { actions.shift(place.id, 1) }
            if place.hasChildren { Button(place.hidden > 0 ? "Unfold" : "Fold") { actions.fold(place.id) } }
            Divider()
            Button("Remove", role: .destructive) { actions.remove(place.id) }
        }
    }

    private var face: some View {
        Text(place.text)
            .font(.system(size: MindMapDrawing.fontSize(place.depth) * scale, weight: place.depth < 2 ? .semibold : .regular))
            .foregroundStyle(place.depth == 0 ? AppTheme.Colors.onAccent : AppTheme.Colors.textPrimary)
            .multilineTextAlignment(place.depth == 0 ? .center : .leading)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 5 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(isSelected || isTarget ? AppTheme.Colors.accentPrimary : color.opacity(place.depth == 0 ? 0 : place.depth == 1 ? 0.8 : isHovering ? 0.8 : 0.3), lineWidth: isTarget ? 3.5 : isSelected ? 2.5 : 1)
                    .padding(isSelected && place.depth == 0 ? -4 : 0)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if isGrowing { ProgressView().controlSize(.mini).offset(x: 8, y: -8) }
            }
            .contentShape(shape)
    }

    private var fill: Color {
        switch place.depth {
        case 0: AppTheme.Colors.accentPrimary
        case 1: color.opacity(isHovering ? 0.3 : 0.2)
        default: isHovering || isSelected ? color.opacity(0.14) : AppTheme.Colors.backgroundSecondary
        }
    }
}

/// File → Mind Maps…
struct MindMapsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Mind Maps…") { openWindow(id: MindMapsView.windowID) }
            .keyboardShortcut("i", modifiers: [.command, .option])
    }
}

/// Draws one of an answer or a document, from its menu.
struct MakeMindMapButton: View {
    let about: () -> (title: String, text: String)
    var then: () -> Void = {}
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            MindMapMaker.shared.wanted = about()
            then()
            openWindow(id: MindMapsView.windowID)
        } label: {
            Label("Draw a Mind Map", systemImage: "point.3.connected.trianglepath.dotted")
        }
        .disabled(MindMapMaker.shared.isBusy)
    }
}
