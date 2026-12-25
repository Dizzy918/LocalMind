import SwiftUI
import UniformTypeIdentifiers

/// The two documents in the Compare window and what changed between them.
@Observable
final class ComparisonDesk {
    static let shared = ComparisonDesk()

    enum Side: CaseIterable, Sendable { case earlier, later }

    struct Version: Sendable {
        var name: String
        var text: String
    }

    private(set) var earlier: Version?
    private(set) var later: Version?
    private(set) var comparison: DocumentComparison?
    /// What the lines on the screen are made of: changed paragraphs, and how
    /// many between them are as they were.
    private(set) var blocks: [Block] = []
    private(set) var reading: Set<Side> = []
    var failure: String?
    @ObservationIgnored private var comparing: Task<Void, Never>?
    @ObservationIgnored private var readings: [Side: Task<Void, Never>] = [:]

    enum Block: Identifiable, Sendable {
        case paragraph(DocumentComparison.Paragraph)
        case unchanged([DocumentComparison.Paragraph])

        var id: Int {
            switch self {
            case .paragraph(let paragraph): paragraph.id
            case .unchanged(let paragraphs): paragraphs[0].id
            }
        }

        var isChanged: Bool { if case .paragraph(let paragraph) = self { paragraph.isChanged } else { false } }
    }

    func version(_ side: Side) -> Version? { side == .earlier ? earlier : later }

    func set(_ version: Version?, as side: Side) {
        if side == .earlier { earlier = version } else { later = version }
        compare()
    }

    func swap() {
        (earlier, later) = (later, earlier)
        compare()
    }

    /// Two at once: the one changed last is the later version.
    func open(_ urls: [URL], as side: Side) {
        if urls.count > 1 {
            func modified(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            let two = urls.prefix(2).sorted { modified($0) < modified($1) }
            open(two[0], as: .earlier)
            open(two[1], as: .later)
        } else if let url = urls.first {
            open(url, as: side)
        }
    }

    private func open(_ url: URL, as side: Side) {
        failure = nil
        // Another was dropped while a long scan was being read: the scan took
        // its place again once it was done.
        readings[side]?.cancel()
        reading.insert(side)
        readings[side] = Task {
            let text = await DocumentImporter.extractTextInBackground(from: url)
            guard !Task.isCancelled else { return }
            reading.remove(side)
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                let name = "\u{201C}\(url.lastPathComponent)\u{201D}"
                failure = DocumentImporter.isPasswordProtected(url) ? "\(name) needs a password to open. Save a copy without one and choose that."
                    : DocumentImporter.isTooLargeToRead(url) ? "\(name) is over 50 MB, more than LocalMind reads as text."
                    : "There’s no text to read in \(name)."
                return
            }
            set(Version(name: url.lastPathComponent, text: text), as: side)
        }
    }

    private func compare() {
        comparing?.cancel()
        comparison = nil
        blocks = []
        guard let earlier, let later else { return }
        comparing = Task {
            let (comparison, blocks) = await Task.detached(priority: .userInitiated) {
                let comparison = DocumentComparison(earlier: earlier.text, later: later.text)
                return (comparison, Self.blocks(of: comparison))
            }.value
            guard !Task.isCancelled else { return }
            self.comparison = comparison
            self.blocks = blocks
        }
    }

    /// One unchanged paragraph is left between two changes; longer stretches
    /// are folded.
    private nonisolated static func blocks(of comparison: DocumentComparison) -> [Block] {
        var blocks: [Block] = []
        var unchanged: [DocumentComparison.Paragraph] = []
        func fold() {
            if unchanged.count > 1 { blocks.append(.unchanged(unchanged)) } else { blocks += unchanged.map(Block.paragraph) }
            unchanged = []
        }
        for paragraph in comparison.paragraphs {
            if paragraph.isChanged {
                fold()
                blocks.append(.paragraph(paragraph))
            } else {
                unchanged.append(paragraph)
            }
        }
        fold()
        return blocks
    }
}

/// File → Compare Documents…
struct CompareDocumentsView: View {
    static let windowID = "compare-documents"

    let dataStore: DataStore
    let generationService: ChatGenerationService

    @State private var desk = ComparisonDesk.shared
    @State private var unfolded: Set<Int> = []
    /// The changed paragraph gone to last.
    @State private var current: Int?

    private var changedBlocks: [Int] { desk.blocks.filter(\.isChanged).map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.md) {
                VersionWell(side: .earlier, title: "Earlier version", desk: desk)
                HoverIconButton(systemName: "arrow.left.arrow.right", size: 14, helpText: "The other way round") { desk.swap() }
                    .disabled(desk.earlier == nil && desk.later == nil || !desk.reading.isEmpty)
                VersionWell(side: .later, title: "Later version", desk: desk)
            }
            .padding(AppTheme.Spacing.lg)
            Divider().overlay(AppTheme.Colors.divider)
            if let failure = desk.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .padding(AppTheme.Spacing.sm)
            }
            if let comparison = desk.comparison {
                result(comparison)
            } else if desk.earlier != nil && desk.later != nil {
                ProgressView("Comparing…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "See what changed", systemImage: "doc.on.doc",
                    description: Text("Choose two versions of a contract, a paper or any other document. Every sentence that was added, removed or reworded is shown, even when the lines or pages fall differently.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onChange(of: desk.comparison) {
            unfolded = []
            current = nil
        }
    }

    @ViewBuilder
    private func result(_ comparison: DocumentComparison) -> some View {
        let changes = comparison.changes
        if changes.isEmpty {
            ContentUnavailableView(
                "They say the same", systemImage: "checkmark.circle",
                description: Text("Not one word is different. Pictures and formatting aren’t compared.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                HStack(spacing: AppTheme.Spacing.md) {
                    Text(Self.count(of: changes)).foregroundStyle(AppTheme.Colors.textSecondary)
                        .help("Red was removed, green was added. Orange is as it was, but stood elsewhere, where it’s grey")
                    Spacer()
                    HoverIconButton(systemName: "chevron.up", size: 13, helpText: "Previous change") { go(-1, proxy) }
                    HoverIconButton(systemName: "chevron.down", size: 13, helpText: "Next change") { go(1, proxy) }
                    Button("Copy as a List") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(comparison.list, forType: .string)
                    }
                    Button("Explain the Changes") { explain(comparison) }
                        .buttonStyle(.borderedProminent)
                        .help("Ask the model in a new chat what the changes come to")
                }
                .font(AppTheme.Typography.callout)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.sm)
                Divider().overlay(AppTheme.Colors.divider)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        ForEach(desk.blocks) { block in
                            row(block).id(block.id)
                        }
                    }
                    .padding(AppTheme.Spacing.lg)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ block: ComparisonDesk.Block) -> some View {
        switch block {
        case .paragraph(let paragraph):
            ComparedParagraph(paragraph: paragraph, isCurrent: paragraph.id == current)
        case .unchanged(let paragraphs):
            if unfolded.contains(block.id) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    ForEach(paragraphs) { ComparedParagraph(paragraph: $0, isCurrent: false) }
                }
            } else {
                Button { unfolded.insert(block.id) } label: {
                    Label("\(paragraphs.count) paragraphs without changes", systemImage: "ellipsis")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .buttonStyle(.roomy)
                .help("Show them")
            }
        }
    }

    static func count(of changes: [DocumentComparison.Sentence]) -> String {
        func number(_ word: String, _ fits: (DocumentComparison.Sentence) -> Bool) -> String? {
            let count = changes.filter(fits).count
            return count == 0 ? nil : "\(count) \(word)"
        }
        return [
            number("added") { $0.kind == .added && !$0.isMoved },
            number("removed") { $0.kind == .removed && !$0.isMoved },
            number("changed") { $0.kind == .reworded && !$0.isRenumbered },
            number("moved") { $0.kind == .added && $0.isMoved },
            number("renumbered") { $0.isRenumbered }
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private func go(_ step: Int, _ proxy: ScrollViewProxy) {
        let places = changedBlocks
        guard !places.isEmpty else { return }
        let next = current.flatMap { places.firstIndex(of: $0) }.map { ($0 + step + places.count) % places.count }
            ?? (step > 0 ? 0 : places.count - 1)
        current = places[next]
        proxy.scrollTo(places[next], anchor: .center)
    }

    private func explain(_ comparison: DocumentComparison) {
        guard let earlier = desk.earlier?.name, let later = desk.later?.name else { return }
        let list = ComposerAttachment.whole(name: "Changes.txt", text: comparison.list)
        var chat = dataStore.newChat(
            asking: ComposerAttachment.message(text: DocumentComparison.question(earlier: earlier, later: later), attachments: [list]),
            title: "Changes in \(later)"
        )
        // More than the model reads at once is read part by part.
        chat.messages[0].wholeReading = WholeReading()
        dataStore.saveConversation(chat)
        generationService.start(conversationID: chat.id)
        FrontWindow.show(chat.id)
    }
}

/// One of the two documents: chosen from the disk or the library, or dropped.
private struct VersionWell: View {
    let side: ComparisonDesk.Side
    let title: String
    let desk: ComparisonDesk

    @State private var isTargeted = false

    var body: some View {
        let version = desk.version(side)
        HStack(spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AppTheme.Typography.caption).foregroundStyle(AppTheme.Colors.textSecondary)
                Text(version?.name ?? "None yet")
                    .font(AppTheme.Typography.callout.weight(.medium))
                    .foregroundStyle(version == nil ? AppTheme.Colors.textTertiary : AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if desk.reading.contains(side) {
                ProgressView().controlSize(.small)
            } else {
                Menu("Choose") {
                    Button("File…", action: choose)
                    Button("Copied Text") {
                        guard let text = NSPasteboard.general.string(forType: .string),
                              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            desk.failure = "There’s no copied text. Copy it first, then choose this again."
                            return
                        }
                        desk.failure = nil
                        desk.set(.init(name: "Copied text", text: text), as: side)
                    }
                    let documents = KnowledgeBaseStore.shared.documents
                    if !documents.isEmpty {
                        Section("Your Documents") {
                            ForEach(documents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(60)) { document in
                                Button(document.name) {
                                    desk.failure = nil
                                    desk.set(.init(name: document.name, text: KnowledgeBaseStore.shared.text(of: document)), as: side)
                                }
                            }
                        }
                    }
                }
                .fixedSize()
                .accessibilityLabel("Choose the \(title.lowercased())")
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.Colors.backgroundSecondary))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(isTargeted ? AppTheme.Colors.accentPrimary : AppTheme.Colors.border, lineWidth: isTargeted ? 2 : 1)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            desk.open(files, as: side)
            return !files.isEmpty
        } isTargeted: { isTargeted = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DocumentImporter.pickableExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "Choose the \(title.lowercased()), or both versions at once."
        guard panel.runModal() == .OK else { return }
        desk.open(panel.urls, as: side)
    }
}

private struct ComparedParagraph: View {
    let paragraph: DocumentComparison.Paragraph
    let isCurrent: Bool

    var body: some View {
        Text(marked)
            .font(.system(size: 14))
            .lineSpacing(4)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, AppTheme.Spacing.md)
            .overlay(alignment: .leading) {
                if paragraph.isChanged {
                    Capsule()
                        .fill(isCurrent ? AppTheme.Colors.accentPrimary : AppTheme.Colors.border)
                        .frame(width: 3)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(spoken)
    }

    /// Struck through and underlined as well as red and green, which some
    /// can't tell apart.
    private var marked: AttributedString {
        var text = AttributedString()
        for (index, sentence) in paragraph.sentences.enumerated() {
            if index > 0 { text += AttributedString(" ") }
            for (place, piece) in sentence.pieces.enumerated() {
                // "fifthfirst": the space is after both of them.
                if piece.kind == .added, place > 0, sentence.pieces[place - 1].kind == .removed,
                   sentence.pieces[place - 1].text.last?.isWhitespace == false, piece.text.first?.isWhitespace == false {
                    text += AttributedString(" ")
                }
                var part = AttributedString(piece.text)
                switch piece.kind {
                case .same: if !paragraph.isChanged { part.foregroundColor = AppTheme.Colors.textSecondary }
                // What only moved isn't lost: it's in grey, and struck where
                // it was.
                case .removed where sentence.isMoved:
                    part.foregroundColor = AppTheme.Colors.textTertiary
                    part.strikethroughStyle = .single
                case .added where sentence.isMoved:
                    part.foregroundColor = AppTheme.Colors.statusWarning
                    part.underlineStyle = .single
                case .removed:
                    part.foregroundColor = AppTheme.Colors.statusOffline
                    part.strikethroughStyle = .single
                case .added:
                    part.foregroundColor = AppTheme.Colors.statusOnline
                    part.underlineStyle = .single
                    part.backgroundColor = AppTheme.Colors.statusOnline.opacity(0.1)
                }
                text += part
            }
        }
        return text
    }

    private var spoken: String {
        paragraph.sentences.map { sentence in
            switch sentence.kind {
            case .same: sentence.later
            case .added: "\(sentence.isMoved ? "Moved here" : "Added"): \(sentence.later)"
            case .removed: "\(sentence.isMoved ? "Moved from here" : "Removed"): \(sentence.earlier)"
            case .reworded: "Changed from: \(sentence.earlier) To: \(sentence.later)"
            }
        }.joined(separator: " ")
    }
}

struct CompareDocumentsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Compare Documents…") { openWindow(id: CompareDocumentsView.windowID) }
    }
}
