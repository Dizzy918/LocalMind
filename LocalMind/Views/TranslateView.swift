import SwiftUI
import UniformTypeIdentifiers

/// The Translate window: a text on the left, its translation on the right.
struct TranslateView: View {
    static let windowID = "translate"

    let aiManager: AIServiceManager
    @State private var desk = TranslationDesk.shared
    @State private var pause: Task<Void, Never>?
    @State private var justCopied = false
    @FocusState private var isSourceFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: 0) {
                sourcePane
                Divider().overlay(AppTheme.Colors.divider)
                resultPane
            }
            if let failure = desk.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppTheme.Spacing.sm)
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            translateSoon()
        }
        .task {
            // Before the window is there, this did nothing, and what was
            // typed next went nowhere.
            try? await Task.sleep(for: .milliseconds(250))
            isSourceFocused = true
        }
        .onChange(of: desk.source) { translateSoon() }
        .onChange(of: desk.target) { again() }
        .onChange(of: desk.tone) { again() }
    }

    // MARK: - Parts

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Text(desk.detected.map { Translating.name($0) } ?? "Any Language")
                .foregroundStyle(desk.detected == nil ? AppTheme.Colors.textTertiary : AppTheme.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HoverIconButton(systemName: "arrow.left.arrow.right", size: 14, helpText: "Translate the translation back") { desk.swap() }
                .disabled(desk.detected == nil || desk.result.isEmpty || desk.isTranslating)
            HStack(spacing: AppTheme.Spacing.sm) {
                Picker("Translate into", selection: Binding { desk.target } set: { desk.choose($0) }) {
                    if desk.recent.count > 1 {
                        Section("Recent") { ForEach(desk.recent, id: \.self) { Text(Translating.name($0)).tag($0) } }
                    }
                    Section {
                        ForEach(others, id: \.self) { Text(Translating.name($0)).tag($0) }
                    }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Tone", selection: $desk.tone) {
                    ForEach(Translating.Tone.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help("How the reader is spoken to, where the language makes a difference")
                Spacer(minLength: 0)
                if desk.isTranslating {
                    Button("Stop") { desk.stop() }.keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(desk.canGoOn ? "Continue" : "Translate") { desk.translate(with: aiManager, goingOn: desk.canGoOn) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(desk.isEmpty)
                        .help(desk.canGoOn ? "Go on from where it stopped (⌘↩)" : "Translate the text (⌘↩)")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    /// Those not among the recent ones, by name.
    private var others: [String] {
        let recent = desk.recent.count > 1 ? desk.recent : []
        return Translating.languages.filter { !recent.contains($0) }
            .sorted { Translating.name($0).localizedCompare(Translating.name($1)) == .orderedAscending }
    }

    private var sourcePane: some View {
        VStack(spacing: 0) {
            editor($desk.source, label: "Text to translate", prompt: "Type or paste a text, or open a file.")
                .focused($isSourceFocused)
            HStack(spacing: AppTheme.Spacing.md) {
                if let reading = desk.reading {
                    ProgressView(value: reading.progress).progressViewStyle(.circular).controlSize(.small)
                    Text("Reading \(reading.name)…").lineLimit(1)
                    Button("Stop") { desk.stopReading() }.buttonStyle(.link)
                } else {
                    Button("Open a File…", systemImage: "doc", action: openFile).buttonStyle(.roomy)
                }
                Spacer()
                if !desk.isEmpty {
                    HoverIconButton(systemName: "xmark", size: 14, helpText: "Clear the text") {
                        desk.source = ""
                        isSourceFocused = true
                    }
                }
            }
            .frame(height: 28)
            .modifier(Footer())
        }
    }

    private var resultPane: some View {
        VStack(spacing: 0) {
            // Can be scrolled while it comes in, and corrected after that.
            editor(desk.isTranslating ? Binding { desk.result } set: { _ in } : $desk.result, label: "Translation", prompt: desk.isTranslating ? "Translating…" : "The translation comes here.")
                .opacity(desk.isStale && !desk.isTranslating ? 0.45 : 1)
            HStack(spacing: AppTheme.Spacing.md) {
                if desk.isTranslating {
                    if let place = desk.place {
                        ProgressView(value: Double(place.part - 1), total: Double(place.count)).frame(width: 90)
                        Text("Part \(place.part) of \(place.count)").monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } else if desk.canGoOn, let rest = desk.rest {
                    Text("Stopped after part \(rest.next) of \(rest.parts.count)").monospacedDigit()
                    Button("Start Over") { desk.translate(with: aiManager) }.buttonStyle(.link)
                }
                Spacer()
                Group {
                    HoverIconButton(systemName: justCopied ? "checkmark" : "doc.on.doc", size: 14, helpText: "Copy the translation", action: copy)
                    SaveAnswerMenu(message: ChatMessage(role: .assistant, content: desk.result))
                        .labelStyle(.iconOnly)
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .tint(AppTheme.Colors.textTertiary)
                }
                .disabled(desk.result.isEmpty || desk.isTranslating)
            }
            .frame(height: 28)
            .modifier(Footer())
        }
        .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
    }

    private struct Footer: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
        }
    }

    private func editor(_ text: Binding<String>, label: String, prompt: String) -> some View {
        TextEditor(text: text)
            .font(.system(size: 16))
            .lineSpacing(4)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(label)
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(prompt)
                        .font(.system(size: 16))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Doing it

    /// A short text is translated once its writer pauses, a longer one when
    /// asked for: each key would have had the model start over.
    private func translateSoon() {
        pause?.cancel()
        guard desk.isStale, !desk.isTranslating, desk.source.count <= TranslationDesk.shortText else { return }
        pause = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, desk.isStale, !desk.isTranslating else { return }
            desk.translate(with: aiManager)
        }
    }

    /// In another language or tone, what's there is translated anew.
    private func again() {
        guard !desk.result.isEmpty || desk.isTranslating, desk.isStale else { return translateSoon() }
        desk.translate(with: aiManager)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(desk.result, forType: .string)
        justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            justCopied = false
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DocumentImporter.pickableExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a document, a scan or a recording to translate."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        desk.open(url) { desk.translate(with: aiManager) }
    }
}

/// File → Translate…
struct TranslateButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Translate…") { openWindow(id: TranslateView.windowID) }
            .keyboardShortcut("l", modifiers: [.command, .option])
    }
}

/// Puts a text in the Translate window, from an answer's or a document's menu.
struct TranslateTextButton: View {
    let text: () -> String
    var then: () -> Void = {}
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            TranslationDesk.shared.source = text()
            then()
            openWindow(id: TranslateView.windowID)
        } label: {
            Label("Translate", systemImage: "translate")
        }
    }
}
