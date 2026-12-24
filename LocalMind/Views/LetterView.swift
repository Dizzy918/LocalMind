import SwiftUI

/// The Write window: what's to be said on the left, the email or letter that
/// says it on the right.
struct LetterView: View {
    static let windowID = "write"

    let aiManager: AIServiceManager
    @State private var desk = LetterDesk.shared
    @State private var justCopied = false
    @FocusState private var field: Field?

    private enum Field { case received, points }

    var body: some View {
        HStack(spacing: 0) {
            brief.frame(width: 340).background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
            Divider().overlay(AppTheme.Colors.divider)
            result
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            field = desk.letter.kind == .reply ? .received : .points
        }
    }

    // MARK: - What to write

    private var brief: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Picker("What to write", selection: $desk.letter.kind) {
                ForEach(Letter.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .controlSize(.large)
            if desk.letter.kind == .reply {
                box("What they wrote", $desk.letter.received, prompt: "Paste the message to answer.", field: .received)
            }
            box("What you want to say", $desk.letter.points, prompt: desk.letter.kind == .reply
                ? "A few words will do: yes to Thursday, but not before 10. Leave it empty for a first draft."
                : "A few words will do: can’t come Friday, sorry, next week instead?", field: .points)
            Picker("Tone", selection: $desk.letter.tone) {
                ForEach(Letter.Tone.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Picker("Length", selection: $desk.letter.length) {
                ForEach(Letter.Length.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack {
                Picker("Language", selection: $desk.letter.language) {
                    Text(desk.letter.kind == .reply ? "In Their Language" : "In Your Notes’ Language").tag("")
                    Divider()
                    ForEach(languages, id: \.self) { Text(Translating.name($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                if desk.isWriting {
                    Button("Stop") { desk.stop() }.keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(desk.drafts.isEmpty ? "Write" : "Write Again") { desk.write(with: aiManager) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!desk.letter.canWrite)
                        .help("Write it (⌘↩)")
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func box(_ title: String, _ text: Binding<String>, prompt: String, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(AppTheme.Typography.callout.weight(.medium))
            editor(text, size: 14, label: title, prompt: prompt)
                .focused($field, equals: field)
                .padding(AppTheme.Spacing.sm)
                .background(AppTheme.Colors.backgroundPrimary, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
                .frame(minHeight: 70, maxHeight: .infinity)
        }
    }

    private var languages: [String] {
        Translating.languages.sorted { Translating.name($0).localizedCompare(Translating.name($1)) == .orderedAscending }
    }

    // MARK: - What was written

    private var result: some View {
        VStack(spacing: 0) {
            if desk.drafts.isEmpty {
                ContentUnavailableView {
                    Label("Written in your name", systemImage: "square.and.pencil")
                } description: {
                    Text("Say in a few words what it has to say. You can change the draft yourself, or say what should be different.")
                }
                .frame(maxHeight: .infinity)
                if let failure = desk.failure { problem(failure) }
            } else {
                if desk.letter.kind.hasSubject || !desk.draft.subject.isEmpty {
                    TextField("Subject", text: $desk.draft.subject)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .semibold))
                        .padding(.horizontal, AppTheme.Spacing.lg + 5)
                        .padding(.vertical, AppTheme.Spacing.md)
                    Divider().overlay(AppTheme.Colors.divider)
                }
                editor(desk.isWriting ? Binding { desk.draft.text } set: { _ in } : $desk.draft.text, size: 15, label: "Draft", prompt: desk.isWriting ? "Writing…" : "")
                    .padding(AppTheme.Spacing.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let failure = desk.failure { problem(failure) }
                changes
                footer
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.statusWarning)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var changes: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            TextField("What to change", text: $desk.wish, prompt: Text("What should be different? For example: mention the invoice"))
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    let wish = desk.wish.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !wish.isEmpty { desk.change(.asked(wish), with: aiManager) }
                }
            Button("Shorter") { desk.change(.shorter, with: aiManager) }
            Button("Friendlier") { desk.change(.friendlier, with: aiManager) }
            Button("More Formal") { desk.change(.moreFormal, with: aiManager) }
        }
        .disabled(desk.isWriting)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            if desk.drafts.count > 1 {
                HoverIconButton(systemName: "chevron.left", size: 12, helpText: "The version before") { desk.shown -= 1 }
                    .disabled(desk.shown == 0 || desk.isWriting)
                Text("\(desk.shown + 1) of \(desk.drafts.count)").monospacedDigit()
                HoverIconButton(systemName: "chevron.right", size: 12, helpText: "The next version") { desk.shown += 1 }
                    .disabled(desk.shown == desk.drafts.count - 1 || desk.isWriting)
            }
            Button("Start Over") {
                desk.clear()
                field = .points
            }
            .buttonStyle(.link).foregroundStyle(AppTheme.Colors.accentPrimary)
            Spacer()
            Group {
                ProofreadTextButton { desk.draft.text }.labelStyle(.titleOnly)
                if [.email, .reply, .letter].contains(desk.letter.kind), let mail = desk.draft.mail {
                    Button("Open in Mail") { NSWorkspace.shared.open(mail) }
                        .help("A new email with this text, in the program you use for mail")
                }
                Button(justCopied ? "Copied" : "Copy", action: copy).buttonStyle(.borderedProminent)
            }
            .disabled(desk.isWriting || desk.draft.text.isEmpty)
        }
        .frame(height: 30)
        .font(AppTheme.Typography.caption)
        .foregroundStyle(AppTheme.Colors.textSecondary)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.md)
    }

    private func editor(_ text: Binding<String>, size: CGFloat, label: String, prompt: String) -> some View {
        TextEditor(text: text)
            .font(.system(size: size))
            .lineSpacing(3)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(label)
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(prompt)
                        .font(.system(size: size))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        // The subject has a field of its own wherever it's pasted.
        NSPasteboard.general.setString(desk.draft.text, forType: .string)
        justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            justCopied = false
        }
    }
}

/// File → Write an Email or Letter…
struct LetterButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Write an Email or Letter…") { openWindow(id: LetterView.windowID) }
            .keyboardShortcut("k", modifiers: [.command, .option])
    }
}
