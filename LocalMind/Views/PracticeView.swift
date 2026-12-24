import SwiftUI

extension Notification.Name {
    /// File → Practice a Conversation…
    static let practice = Notification.Name("LocalMind.practice")
}

struct PracticeReceiver: ViewModifier {
    @State private var isShown = false
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .practice)) { _ in
                guard controlActiveState == .key else { return }
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                PracticeView(start: start) { isShown = false }
            }
    }

    private func start(_ practice: Practice) {
        let chat = Conversation(
            title: practice.title, messages: [ChatMessage(role: .user, content: Practice.begin)],
            emoji: "🎭", systemPromptOverride: practice.instructions
        )
        isShown = false
        NotificationCenter.default.post(name: .askInNewChat, object: chat)
    }
}

/// What to practise, with whom, and how easy it's to be.
struct PracticeView: View {
    let start: (Practice) -> Void
    let close: () -> Void

    @State private var practice = Practice()
    @AppStorage("practiceScene") private var lastScene = Practice.Scene.interview
    @AppStorage("practiceLanguage") private var lastLanguage = ""
    @AppStorage("practiceLevel") private var lastLevel = Practice.Level.real
    @FocusState private var isAboutFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Practice")
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                Text("Your model plays the other side in a new chat. Ask it for a hint, or how you did, at any time.")
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.sm), count: 3), spacing: AppTheme.Spacing.sm) {
                ForEach(Practice.Scene.allCases) { scene in
                    SceneTile(scene: scene, isChosen: practice.scene == scene) {
                        practice.scene = scene
                        isAboutFocused = true
                    }
                }
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text(practice.scene.question).font(AppTheme.Typography.callout.weight(.medium))
                TextField(practice.scene.question, text: $practice.about, prompt: Text("For example: \(practice.scene.example)"), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...4)
                    .focused($isAboutFocused)
                    .padding(AppTheme.Spacing.md)
                    .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.Colors.backgroundSecondary))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false))
                    .onSubmit(begin)
            }
            HStack(spacing: AppTheme.Spacing.md) {
                if practice.scene == .language {
                    Picker("Language", selection: $practice.language) {
                        ForEach(languages, id: \.self) { Text(Translating.name($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Picker("How easy", selection: $practice.level) {
                    ForEach(Practice.Level.allCases, id: \.self) { Text($0.name(for: practice.scene)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            HStack {
                Label("Click the wave at the top of the chat to say it aloud.", systemImage: "waveform")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Start", action: begin)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!practice.canStart)
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .padding(AppTheme.Spacing.xl)
        .frame(width: 540)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            practice.scene = lastScene
            practice.level = lastLevel
            // Not the one spoken already.
            let home = Translating.home(preferred: Locale.preferredLanguages)
            practice.language = lastLanguage.isEmpty ? (home == "en" ? "es" : "en") : lastLanguage
            isAboutFocused = true
        }
    }

    private var languages: [String] {
        Translating.languages.sorted { Translating.name($0).localizedCompare(Translating.name($1)) == .orderedAscending }
    }

    private func begin() {
        guard practice.canStart else { return }
        (lastScene, lastLevel, lastLanguage) = (practice.scene, practice.level, practice.language)
        start(practice)
    }
}

private struct SceneTile: View {
    let scene: Practice.Scene
    let isChosen: Bool
    let choose: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: scene.symbol)
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .frame(width: 20)
                Text(scene.name).font(AppTheme.Typography.callout.weight(.medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .frame(height: 40)
            .background(isChosen ? AppTheme.Colors.accentPrimary.opacity(0.14) : isHovering ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(isChosen ? AppTheme.Colors.accentPrimary : AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
