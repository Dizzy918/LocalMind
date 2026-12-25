import SwiftUI

extension EnvironmentValues {
    /// Opens an answer's text on the page beside the chat.
    @Entry var openAsPage: ((String) -> Void)?
}

/// Which chats have their page open beside them.
@Observable
final class OpenPages {
    static let shared = OpenPages()
    var chats: Set<UUID> = []
}

/// A chat with its page beside it, or over it where there isn't room for two:
/// in a small window the chat was a strip of single letters.
struct BesidePage<Chat: View, Page: View>: View {
    let isOpen: Bool
    @ViewBuilder let chat: Chat
    @ViewBuilder let page: Page
    @State private var width: CGFloat = 0
    /// The window as it was made wider for the page, to put back after.
    @State private var widened: (from: NSRect, to: NSRect)?

    private static var roomy: CGFloat { 900 }
    private static var least: CGFloat { 700 }

    var body: some View {
        let pageWidth = width >= Self.least ? (width / 2).rounded() : width
        chat
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, isOpen && pageWidth < width ? pageWidth : 0)
            .overlay(alignment: .trailing) {
                if isOpen {
                    HStack(spacing: 0) {
                        Divider().overlay(AppTheme.Colors.divider)
                        page
                    }
                    .frame(width: pageWidth)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .onChange(of: isOpen) { _, isOpen in isOpen ? makeRoom() : giveBack() }
    }

    private func makeRoom() {
        guard width < Self.roomy, let window = NSApp.keyWindow, !window.styleMask.contains(.fullScreen),
              let screen = window.screen?.visibleFrame else { return }
        let old = window.frame
        var new = old
        new.size.width = min(old.width + Self.roomy - width, max(screen.width, old.width))
        new.origin.x = max(min(old.minX, screen.maxX - new.width), screen.minX)
        guard new.width > old.width else { return }
        window.setFrame(new, display: true, animate: true)
        widened = (old, window.frame)
    }

    /// Unless it was moved or resized since.
    private func giveBack() {
        defer { widened = nil }
        guard let widened, let window = NSApp.keyWindow, window.frame == widened.to else { return }
        window.setFrame(widened.from, display: true, animate: true)
    }
}

/// A page beside the chat: a letter or an article to work on, by hand and
/// with the model. In the chat alone every change was a whole new answer, and
/// the version being worked on scrolled away.
struct PagePane: View {
    @Binding var conversation: Conversation
    let aiManager: AIServiceManager

    @State private var page = WritingPage(text: "")
    @State private var isLoaded = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        Group {
            if isLoaded {
                PageEditor(page: $page, model: conversation.modelOverride, aiManager: aiManager, startsWithWish: true) {
                    HoverIconButton(systemName: "xmark", size: 14, helpText: "Close the page") {
                        OpenPages.shared.chats.remove(conversation.id)
                    }
                }
            } else {
                AppTheme.Colors.backgroundPrimary
            }
        }
        .onAppear {
            page = conversation.page ?? WritingPage(text: "")
            isLoaded = true
        }
        .onDisappear(perform: save)
        // Another answer opened on it while it's here.
        .onChange(of: conversation.page) { _, stored in
            if let stored, saving == nil, stored != page { page = stored }
        }
        .onChange(of: page) { _, _ in
            guard isLoaded, page != conversation.page else { return }
            // Not at every key: the whole chat is written with it.
            saving?.cancel()
            saving = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { save() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in save() }
    }

    private func save() {
        saving?.cancel()
        saving = nil
        let kept = page.text.isEmpty && !page.canUndo ? nil : page
        guard isLoaded, conversation.page != kept else { return }
        var changed = conversation
        changed.page = kept
        conversation = changed
    }
}

/// A text to edit by hand or by asking for changes, with `more` at the end of
/// its buttons.
struct PageEditor<More: View>: View {
    @Binding var page: WritingPage
    var title: String?
    var model: String?
    let aiManager: AIServiceManager
    /// An empty page begins with asking for a text rather than typing one.
    var startsWithWish = false
    @ViewBuilder let more: More

    @State private var selection: TextSelection?
    @State private var wish = ""
    @State private var showsPreview = false
    /// The change being made and what has come of it so far.
    @State private var working: PageChange?
    @State private var arriving = ""
    @State private var change: Task<Void, Never>?
    @State private var failure: String?
    @FocusState private var isWishFocused: Bool
    @FocusState private var isTextFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(AppTheme.Colors.divider)
            text.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.top, AppTheme.Spacing.sm)
            }
            wishes
        }
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            guard page.text.isEmpty else { return }
            Task { if startsWithWish { isWishFocused = true } else { isTextFocused = true } }
        }
        .onDisappear { change?.cancel() }
    }

    // MARK: - Parts

    private var toolbar: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title ?? page.title)
                    .font(AppTheme.Typography.headline)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                Text("\(page.wordCount) word\(page.wordCount == 1 ? "" : "s")")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .monospacedDigit()
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            Group {
                HoverIconButton(systemName: "arrow.uturn.backward", size: 14, helpText: "Take back the last change") { page.undo() }
                    .disabled(!page.canUndo || working != nil)
                    .opacity(page.canUndo ? 1 : 0.4)
                HoverIconButton(systemName: "arrow.uturn.forward", size: 14, helpText: "Make it again") { page.redo() }
                    .disabled(!page.canRedo || working != nil)
                    .opacity(page.canRedo ? 1 : 0.4)
                HoverIconButton(systemName: showsPreview ? "pencil" : "eye", size: 14, helpText: showsPreview ? "Edit the page" : "See it formatted") {
                    showsPreview.toggle()
                }
                HoverIconButton(systemName: "doc.on.doc", size: 14, helpText: "Copy the page") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(page.text, forType: .string)
                }
                SaveAnswerMenu(message: ChatMessage(role: .assistant, content: page.text))
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .tint(AppTheme.Colors.textTertiary)
                    .disabled(page.text.isEmpty)
                more
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background { WindowDragArea() }
    }

    @ViewBuilder
    private var text: some View {
        if let working, working == .goOn || selected == nil {
            // As it's written, in place of the text it will replace.
            ScrollView {
                MessageMarkdownView(text: arriving.isEmpty ? "…" : arriving)
                    .environment(\.isTextArriving, true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppTheme.Spacing.xl)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else if showsPreview {
            ScrollView {
                MessageMarkdownView(text: page.text)
                    .environment(\.tickTask) { page.tick($0) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppTheme.Spacing.xl)
            }
        } else {
            TextEditor(text: $page.text, selection: $selection)
                .font(.system(size: 14))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .padding(AppTheme.Spacing.lg)
                .disabled(working != nil)
                .focused($isTextFocused)
                .accessibilityLabel("Page")
        }
    }

    private var wishes: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if let working {
                ProgressView().controlSize(.small)
                Text(selected == nil ? working.label : "\(working.label) (selection)")
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineLimit(1)
                Spacer()
                Button("Stop") { change?.cancel() }.controlSize(.small)
            } else {
                Menu {
                    ForEach(PageChange.offered, id: \.label) { change in
                        Button(change.label) { make(change) }
                    }
                } label: {
                    Image(systemName: "wand.and.stars").foregroundStyle(AppTheme.Colors.accentPrimary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .tint(AppTheme.Colors.accentPrimary)
                .disabled(page.text.isEmpty)
                .help("Make it shorter, longer, clearer…")
                .accessibilityLabel("Change the page")
                TextField(placeholder, text: $wish)
                    .textFieldStyle(.plain)
                    .focused($isWishFocused)
                    .onSubmit(ask)
                Button(action: ask) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 20))
                }
                .buttonStyle(.roomy)
                .foregroundStyle(wish.isEmpty ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary)
                .disabled(wish.isEmpty)
                .help("Make this change")
                .accessibilityLabel("Make this change")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(minHeight: 40)
        .background(AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge).stroke(AppTheme.Colors.border, lineWidth: 1)
        }
        .padding(AppTheme.Spacing.lg)
    }

    private var placeholder: String {
        if page.text.isEmpty { return "What should the page say?" }
        return selected == nil ? "Ask for a change…" : "Ask for a change to the selection…"
    }

    // MARK: - Changing it

    /// The selected part, if any of the text is.
    private var selected: Range<String.Index>? {
        guard !showsPreview, case .selection(let range)? = selection?.indices, !range.isEmpty,
              range.upperBound <= page.text.endIndex else { return nil }
        return range
    }

    private func ask() {
        let asked = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return }
        wish = ""
        make(.asked(asked))
    }

    private func make(_ wanted: PageChange) {
        guard working == nil else { return }
        failure = nil
        arriving = ""
        let whole = page.text
        // What comes next comes at the end.
        let part = wanted == .goOn ? nil : selected
        let original = part.map { String(whole[$0]) } ?? whole
        working = wanted
        change = Task {
            defer { working = nil }
            var raw = ""
            do {
                let new = try await aiManager.changed(original, by: wanted, model: model) {
                    raw += $0
                    arriving = wanted.applied(original, with: raw.strippingThinkBlocks)
                }
                page.replace(with: part.map { whole.replacingCharacters(in: $0, with: new) } ?? wanted.applied(whole, with: new))
                selection = nil
            } catch {
                let isStopped = Task.isCancelled
                if !isStopped { failure = error.localizedDescription }
                if whole.isEmpty || wanted == .goOn, let new = TextRewrite.replacement(from: raw, for: whole) {
                    // What's written so far is kept where nothing was to be
                    // replaced: Undo takes it back.
                    page.replace(with: wanted.applied(whole, with: new))
                    selection = nil
                    if !isStopped { failure = "The model stopped before the end. Continue Writing goes on from there." }
                } else if case .asked(let asked) = wanted, wish.isEmpty {
                    // To be asked again, or in other words.
                    wish = asked
                }
            }
        }
    }
}

extension AIServiceManager {
    /// `text` with `change` made, or on an empty page what's asked for.
    func changed(_ text: String, by change: PageChange, model: String?, onText: (String) -> Void) async throws -> String {
        guard let service = currentService else { throw ChatGenerationService.AutomationError.noBackend }
        let window = contextWindow(of: model)
        let text = change.needed(of: text) { TextRewrite.fits(tokens: TokenEstimator.estimate($0), window: window) }
        guard TextRewrite.fits(tokens: TokenEstimator.estimate(text), window: window) else {
            throw TextRewriteError.tooLong
        }
        let answer = try await streamChatWithTools(
            service: service,
            messages: [ChatMessage(role: .user, content: change.prompt(for: text))],
            systemPrompt: change.instructions(isEmpty: text.isEmpty),
            modelOverride: model,
            parameters: parameters(temperature: text.isEmpty ? 0.7 : 0.4),
            tools: nil,
            shouldContinue: { !Task.isCancelled },
            onDelta: onText
        )
        try Task.checkCancellation()
        guard answer.usage?.reachedLengthLimit != true else { throw TextRewriteError.cutShort }
        guard let new = TextRewrite.replacement(from: answer.text, for: text) else { throw ChatGenerationService.AutomationError.empty }
        return new
    }
}

/// In the chat's header while the chat has a page that isn't open.
struct PageButton: View {
    let conversation: Conversation

    var body: some View {
        if conversation.page != nil, !OpenPages.shared.chats.contains(conversation.id) {
            Button {
                OpenPages.shared.chats.insert(conversation.id)
            } label: {
                Image(systemName: "doc.text")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
            }
            .buttonStyle(.roomy)
            .help("Open this chat's page")
            .accessibilityLabel("Open this chat's page")
        }
    }
}
