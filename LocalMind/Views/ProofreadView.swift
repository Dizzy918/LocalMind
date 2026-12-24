import SwiftUI
import UniformTypeIdentifiers

/// The Proofread window: a text, and beside it every change a model would
/// make, to take or leave.
struct ProofreadView: View {
    static let windowID = "proofread"

    let aiManager: AIServiceManager
    @State private var desk = ProofreadDesk.shared
    @State private var justCopied = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ProofreadPane(text: $desk.text, edits: desk.edits, selected: $desk.selected, isEditable: !desk.isChecking, takesFocus: true)
                        .overlay(alignment: .topLeading) { if desk.text.isEmpty { prompt } }
                    footer
                }
                Divider().overlay(AppTheme.Colors.divider)
                changes
                    .frame(width: 300)
                    .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            desk.open(url) { desk.check(with: aiManager) }
            return true
        }
    }

    // MARK: - Around the text

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Picker("Look for", selection: $desk.mode) {
                ForEach(TextRewrite.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(desk.isChecking)
            Spacer()
            if desk.isChecking {
                if let place = desk.place {
                    ProgressView(value: Double(place.part - 1), total: Double(place.count)).frame(width: 90)
                    Text("Part \(place.part) of \(place.count)").monospacedDigit().font(AppTheme.Typography.caption)
                } else {
                    ProgressView().controlSize(.small)
                }
                Button("Stop") { desk.stop() }.keyboardShortcut(".", modifiers: .command)
            } else {
                Button("Check") { desk.check(with: aiManager) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(desk.isEmpty)
                    .help("Look the text through (⌘↩)")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Write or paste a text, or drop a file.")
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .allowsHitTesting(false)
            Button("Try an Example") {
                desk.begin(with: Proofreading.example)
                desk.mode = .correct
                desk.check(with: aiManager)
            }
            .buttonStyle(.link).foregroundStyle(AppTheme.Colors.accentPrimary)
        }
        .font(.system(size: 16))
        .padding(.leading, 23)
        .padding(.top, 18)
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            if let reading = desk.reading {
                ProgressView().controlSize(.small)
                Text("Reading \(reading)…").lineLimit(1)
                Button("Stop") { desk.stopReading() }.buttonStyle(.link).foregroundStyle(AppTheme.Colors.accentPrimary)
            } else {
                Button("Open a File…", systemImage: "doc", action: openFile).buttonStyle(.roomy)
                // Not over a whole book again with every key.
                if !desk.isEmpty, desk.text.utf8.count < 300_000 {
                    let words = WritingPage(text: desk.text).wordCount
                    Text("\(words) \(words == 1 ? "word" : "words")").monospacedDigit()
                }
            }
            Spacer()
            if !desk.text.isEmpty {
                HoverIconButton(systemName: justCopied ? "checkmark" : "doc.on.doc", size: 14, helpText: "Copy the text", action: copy)
                SaveAnswerMenu(message: ChatMessage(role: .assistant, content: desk.text))
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .tint(AppTheme.Colors.textTertiary)
                HoverIconButton(systemName: "xmark", size: 14, helpText: "Clear the text") { desk.begin(with: "") }
            }
        }
        .frame(height: 28)
        .font(AppTheme.Typography.caption)
        .foregroundStyle(AppTheme.Colors.textSecondary)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    // MARK: - The changes

    private var changes: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(AppTheme.Typography.callout.weight(.semibold))
                Spacer()
                if desk.edits.count > 1 {
                    Button("Apply All") { desk.applyAll() }.disabled(desk.isChecking)
                }
            }
            .frame(height: 28)
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            if let failure = desk.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.bottom, AppTheme.Spacing.sm)
            }
            if desk.edits.isEmpty {
                if let note {
                    Text(note)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppTheme.Spacing.md)
                }
                Spacer(minLength: 0)
            } else {
                cards
            }
        }
    }

    private var cards: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(desk.edits) { edit in
                        ProofreadCard(
                            edit: edit, isSelected: edit.id == desk.selected, canApply: !desk.isChecking, reason: desk.reasons[edit.id],
                            select: { desk.selected = edit.id }, apply: { desk.apply(edit) }, dismiss: { desk.dismiss(edit) },
                            explain: { desk.explain(edit, with: aiManager) }
                        )
                        .id(edit.id)
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.md)
            }
            .onChange(of: desk.selected) {
                if let selected = desk.selected { scroll.scrollTo(selected) }
            }
        }
    }

    private var title: String {
        let count = desk.edits.count
        if count > 0 { return "\(count) \(count == 1 ? "suggestion" : "suggestions")" }
        if desk.isChecking { return "Reading…" }
        guard let checked = desk.checked else { return "Suggestions" }
        return checked.found == 0 ? "Nothing to change" : "All done"
    }

    private var note: String? {
        if desk.isChecking { return nil }
        guard let checked = desk.checked else {
            return desk.failure == nil ? "Each change shows up here, to take or leave. Nothing is changed by itself, and the text stays on this Mac with a local model." : nil
        }
        return checked.found == 0 ? (checked.mode == .correct ? "The model found no mistakes." : "The model would leave it as it is.") : "Every suggestion is dealt with."
    }

    /// How a kind of change is named and drawn, beside the text and in it.
    static func look(of kind: Proofreading.Kind) -> (name: String, color: Color) {
        switch kind {
        case .spelling: ("Spelling", AppTheme.Colors.statusOffline)
        case .capitals: ("Capital letters", AppTheme.Colors.statusOffline)
        case .grammar: ("Grammar", AppTheme.Colors.accentPrimary)
        case .punctuation: ("Punctuation", AppTheme.Colors.statusWarning)
        case .spacing: ("Spacing", AppTheme.Colors.statusWarning)
        case .wording: ("Wording", AppTheme.Colors.accentPrimary)
        case .needless: ("Not needed", AppTheme.Colors.statusWarning)
        }
    }

    // MARK: - Doing it

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(desk.text, forType: .string)
        justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            justCopied = false
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DocumentImporter.pickableExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a document to proofread. The file itself isn’t changed."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        desk.open(url) { desk.check(with: aiManager) }
    }
}

private struct ProofreadCard: View {
    let edit: Proofreading.Edit
    let isSelected: Bool
    let canApply: Bool
    let reason: String?
    let select: () -> Void
    let apply: () -> Void
    let dismiss: () -> Void
    let explain: () -> Void

    var body: some View {
        let look = ProofreadView.look(of: ProofreadDesk.kind(of: edit))
        VStack(alignment: .leading, spacing: 8) {
            Button(action: select) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(look.name)
                        .font(AppTheme.Typography.captionSecondary.weight(.semibold))
                        .foregroundStyle(look.color)
                    if !edit.new.isEmpty {
                        Text(edit.new).font(.system(size: 14, weight: .medium))
                    }
                    Text(edit.old).font(.system(size: 13)).strikethrough().foregroundStyle(AppTheme.Colors.textTertiary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(look.name): \(edit.new.isEmpty ? "take out \(edit.old)" : "\(edit.new) instead of \(edit.old)")")
            if let reason {
                Text(reason.isEmpty ? "Thinking…" : reason)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .textSelection(.enabled)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Button("Apply", action: apply).disabled(!canApply)
                Button("Dismiss", action: dismiss)
                Spacer()
                if reason == nil { Button("Why?", action: explain).buttonStyle(.link).foregroundStyle(AppTheme.Colors.accentPrimary) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(AppTheme.Colors.backgroundPrimary, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? look.color : AppTheme.Colors.border, lineWidth: isSelected ? 1.5 : 1)
                .allowsHitTesting(false)
        }
    }
}

/// File → Proofread…
struct ProofreadButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Proofread…") { openWindow(id: ProofreadView.windowID) }
            .keyboardShortcut("g", modifiers: [.command, .option])
    }
}

/// Puts a text in the Proofread window.
struct ProofreadTextButton: View {
    let text: () -> String
    var then: () -> Void = {}
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            ProofreadDesk.shared.begin(with: text())
            then()
            openWindow(id: ProofreadView.windowID)
        } label: {
            Label("Proofread", systemImage: "text.badge.checkmark")
        }
    }
}
