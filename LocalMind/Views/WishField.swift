//
//  WishField.swift
//  LocalMind
//

import SwiftUI

/// A line over an editor's fields to say in one's own words what's wanted.
/// The model's reply fills the fields in.
struct WishField: View {
    let aiManager: AIServiceManager
    let label: String
    let example: String
    let button: String
    let help: String
    let instructions: String
    let question: (String) -> String
    /// Called with what has come of the reply, as it comes; whether that's
    /// all of it. Returns what went wrong, if anything did.
    let receive: (String, Bool) -> String?
    /// Puts back what was in the fields before; nil when there's nothing to.
    var undo: (() -> Void)?

    @State private var wish = ""
    @State private var task: Task<Void, Never>?
    @State private var failure: String?

    private var canWrite: Bool {
        !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && aiManager.currentService != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Image(systemName: "sparkles")
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .accessibilityHidden(true)
                TextField(label, text: $wish, prompt: Text(example), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .disabled(task != nil)
                    .onSubmit(write)
                if task != nil {
                    ProgressView().controlSize(.small)
                    Button("Stop", action: stop)
                        .controlSize(.small)
                } else {
                    if let undo {
                        Button("Undo", action: undo)
                            .controlSize(.small)
                            .help("Put back what was here before")
                    }
                    Button(button, action: write)
                        .controlSize(.small)
                        .disabled(!canWrite)
                        .help(aiManager.currentService == nil ? aiManager.notConnectedMessage : help)
                }
            }
            .padding(AppTheme.Spacing.sm)
            .background(AppTheme.Colors.hoverSubtle, in: RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall))
            if let failure {
                Text(failure)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func write() {
        guard canWrite, task == nil, let service = aiManager.currentService else { return }
        failure = nil
        let message = ChatMessage(role: .user, content: question(wish))
        let parameters = aiManager.writingParameters(temperature: 0.3)
        task = Task {
            var reply = ""
            do {
                _ = try await aiManager.streamChatWithTools(
                    service: service, messages: [message], systemPrompt: instructions,
                    modelOverride: nil, parameters: parameters, tools: nil,
                    shouldContinue: { !Task.isCancelled },
                    onDelta: { delta in
                        guard !Task.isCancelled else { return }
                        reply += delta
                        _ = receive(reply, false)
                    }
                )
                guard !Task.isCancelled else { return }
                failure = receive(reply, true)
                if failure == nil { wish = "" }
            } catch {
                guard !Task.isCancelled else { return }
                failure = AIServiceError.message(for: error)
            }
            task = nil
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
    }
}

/// "What should it do?" over an agent's or a tool's fields: the model writes
/// them, or changes what's in them.
struct OutlineWriter: View {
    let aiManager: AIServiceManager
    let current: AgentOutline
    let apply: (AgentOutline) -> Void

    /// What was in the fields when the model was asked.
    @State private var asked = AgentOutline()
    @State private var before: AgentOutline?

    private var isChanging: Bool { !current.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        WishField(
            aiManager: aiManager,
            label: isChanging ? "What to change" : "What it should do",
            example: isChanging ? "Say what to change: shorter answers, in German…" : "Say what it should do: help me learn German, correct my mistakes…",
            button: isChanging ? "Change" : "Write It",
            help: "Your model fills in the fields below. Change what you like before you save.",
            instructions: AgentOutline.system,
            question: { wish in
                asked = current
                return AgentOutline.question(wish, changing: isChanging ? current : nil)
            },
            receive: { reply, isAll in
                let read = AgentOutline(reading: reply)
                if read != AgentOutline() {
                    before = asked
                    // What the model leaves out stays as it was.
                    apply(AgentOutline(
                        name: read.name.isEmpty ? asked.name : read.name,
                        emoji: read.emoji.isEmpty ? asked.emoji : read.emoji,
                        tagline: read.tagline.isEmpty ? asked.tagline : read.tagline,
                        instructions: read.instructions.isEmpty ? asked.instructions : read.instructions
                    ))
                }
                return isAll && read.instructions.isEmpty
                    ? "The model didn’t write any instructions. Try again, or say it another way." : nil
            },
            undo: before.map { old in { apply(old); before = nil } }
        )
    }
}
