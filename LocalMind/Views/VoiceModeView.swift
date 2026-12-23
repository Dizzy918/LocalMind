//
//  VoiceModeView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import SwiftUI

/// Hands-free conversation: listen → detect the end of speech → generate →
/// speak the answer → listen again, until the user ends the session.
/// Everything (recognition, generation, synthesis) runs on-device/local.
struct VoiceModeView: View {
    let aiManager: AIServiceManager
    let generationService: ChatGenerationService
    let voiceManager: VoiceManager
    @Binding var conversation: Conversation
    let dataStore: DataStore
    let onClose: () -> Void

    private enum Phase {
        case idle          // waiting to start / permissions
        case listening
        case thinking      // generation in flight
        case speaking
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .idle
    @State private var silenceTask: Task<Void, Never>?
    @State private var statusText = "Starting…"

    /// How long a pause ends the utterance and sends it. User-adjustable —
    /// 1.8s is too quick for slow speakers and too slow for rapid back-and-forth.
    @AppStorage("voiceSilenceWindow") private var silenceWindowSeconds = 1.8

    var body: some View {
        VStack(spacing: AppTheme.Spacing.xl) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Voice Mode")
                        .font(AppTheme.Typography.headline)
                    Text("Speak, pause, get an answer out loud — hands-free.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("End", action: endSession)
                    .keyboardShortcut(.cancelAction)
            }

            Spacer()

            orb
                .onTapGesture(perform: advancePhaseManually)
                .help(orbHelp)
                .accessibilityElement()
                .accessibilityLabel(phaseLabel)
                .accessibilityHint(orbHelp)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { advancePhaseManually() }

            Text(phaseLabel)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AppTheme.Colors.textPrimary)

            Group {
                if phase == .listening, !voiceManager.transcribedText.isEmpty {
                    Text(voiceManager.transcribedText)
                } else if phase == .speaking {
                    Text(voiceManager.readingText.prefix(220))
                } else if let error = voiceManager.errorMessage {
                    Text(error).foregroundStyle(AppTheme.Colors.accentOrange)
                } else {
                    Text(statusText)
                }
            }
            .font(AppTheme.Typography.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(minHeight: 48, alignment: .top)
            .padding(.horizontal, AppTheme.Spacing.xl)

            Spacer()

            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Pause to send")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                Slider(value: $silenceWindowSeconds, in: 1.0...4.0, step: 0.2)
                    .accessibilityLabel("Pause to send, in seconds")
                    .frame(width: 140)
                Text(String(format: "%.1fs", silenceWindowSeconds))
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 34, alignment: .leading)
            }

            Text("Tap the orb to \(orbHelp.lowercased()) · Esc to end")
                .font(AppTheme.Typography.captionSecondary)
                .foregroundStyle(AppTheme.Colors.textTertiary)
        }
        .padding(AppTheme.Spacing.xl)
        // At 460 its own title and the hint at the bottom were cut off.
        .frame(width: 420, height: 580)
        .onAppear(perform: beginListening)
        .onDisappear(perform: teardown)
        .onChange(of: voiceManager.transcribedText) { _, newText in
            scheduleSilenceSend(for: newText)
        }
        .background {
            // Read from its first sentence on. Every answer used to be waited
            // for to its last word, in silence.
            ReadsAlong(generationService: generationService, conversationID: conversation.id,
                       voiceManager: voiceManager, isOn: phase == .thinking || phase == .speaking)
        }
        .onChange(of: conversation.messages.count) { oldCount, newCount in
            // The generation service delivered the answer: what is left of
            // it is read.
            guard phase == .thinking || phase == .speaking && voiceManager.isFollowing, newCount > oldCount,
                  let last = conversation.messages.last, last.role == .assistant else { return }
            phase = .speaking
            voiceManager.follow(last.content, isWhole: true)
            // Nothing to say (an answer with no readable text) means no
            // "finished speaking" event either — listen again straight away
            // instead of waiting in the speaking phase forever.
            if !voiceManager.isSpeaking { beginListening() }
        }
        .onChange(of: generationService.isStreaming(conversation.id)) { wasAnswering, isAnswering in
            // Ended without an answer to read (stopped before it wrote
            // anything): listen again. Voice Mode used to stay on
            // "Thinking…". The pause lets an answer that did land reach the
            // view first.
            guard wasAnswering, !isAnswering, phase == .thinking || phase == .speaking else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !generationService.isStreaming(conversation.id) else { return }
                if phase == .thinking { beginListening() }
                if phase == .speaking, voiceManager.isFollowing { voiceManager.stopFollowing() }
            }
        }
        .onChange(of: voiceManager.isSpeaking) { wasSpeaking, isSpeaking in
            // The first sentence of an answer still being written.
            if phase == .thinking, isSpeaking { phase = .speaking }
            // Finished reading the answer → open the mic again.
            guard phase == .speaking, wasSpeaking, !isSpeaking else { return }
            beginListening()
        }
    }

    // MARK: - Orb

    private var orb: some View {
        ZStack {
            Circle()
                .fill(orbColor.opacity(0.15))
                .frame(width: 160, height: 160)
                .scaleEffect(orbPulse)
                .animation(.easeInOut(duration: 0.25), value: orbPulse)
            Circle()
                .fill(orbColor.opacity(0.3))
                .frame(width: 110, height: 110)
                .scaleEffect(orbPulse)
                .animation(.easeInOut(duration: 0.2), value: orbPulse)
            Circle()
                .fill(orbColor)
                .frame(width: 72, height: 72)
            Image(systemName: orbIcon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
        }
        .contentShape(Circle())
    }

    /// What the orb shows. A microphone that couldn't start, or stopped on
    /// its own with nothing heard, still said "Listening…" over the error.
    private var shownPhase: Phase {
        let micIsOff = phase == .listening && !voiceManager.isRecording && !voiceManager.isStarting
            && voiceManager.transcribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return micIsOff ? .idle : phase
    }

    private var orbColor: Color {
        switch shownPhase {
        case .idle: return AppTheme.Colors.textTertiary
        case .listening: return .blue
        case .thinking: return .purple
        case .speaking: return .green
        }
    }

    private var orbIcon: String {
        switch shownPhase {
        case .idle: return "mic.slash"
        case .listening: return "mic.fill"
        case .thinking: return "brain"
        case .speaking: return "speaker.wave.2.fill"
        }
    }

    /// Listening: swells with your voice. Other phases: gentle steady size.
    /// With Reduce Motion on it keeps its size; its colour and the words
    /// below say the same.
    private var orbPulse: CGFloat {
        phase == .listening && !reduceMotion ? 1 + CGFloat(voiceManager.audioLevel) * 0.5 : 1
    }

    private var phaseLabel: String {
        switch shownPhase {
        case .idle: return "Paused"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking"
        }
    }

    private var orbHelp: String {
        switch shownPhase {
        case .idle: return "Start listening"
        case .listening: return "Send now"
        case .thinking: return "Stop the answer"
        case .speaking: return "Skip to listening"
        }
    }

    // MARK: - Session flow

    private func beginListening() {
        guard !generationService.isStreaming(conversation.id) else {
            phase = .thinking
            statusText = "Answering…"
            return
        }
        phase = .listening
        statusText = "Say something — a pause sends it."
        if !voiceManager.isRecording, !voiceManager.isStarting {
            voiceManager.toggleRecording()
        }
    }

    /// A pause in speech ends the utterance: reset the countdown on every
    /// transcript change, send when it expires.
    private func scheduleSilenceSend(for text: String) {
        silenceTask?.cancel()
        guard phase == .listening,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        silenceTask = Task {
            try? await Task.sleep(for: .seconds(silenceWindowSeconds))
            guard !Task.isCancelled else { return }
            sendUtterance()
        }
    }

    private func sendUtterance() {
        let text = voiceManager.transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !text.isEmpty else { return }
        silenceTask?.cancel()
        voiceManager.stopRecording()

        conversation.messages.append(ChatMessage(role: .user, content: text))
        conversation.updateTitleIfNeeded()
        conversation.updatedAt = Date()
        dataStore.saveConversation(conversation)

        phase = .thinking
        statusText = "Answering…"
        voiceManager.startFollowing()
        generationService.start(conversationID: conversation.id, aloud: true)
    }

    private func advancePhaseManually() {
        switch phase {
        case .idle:
            beginListening()
        case .listening:
            // The mic stopped on its own (the input device changed): start
            // it again rather than leave a tap that does nothing.
            if !voiceManager.isRecording,
               voiceManager.transcribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                beginListening()
            } else {
                sendUtterance()
            }
        case .thinking:
            // A long answer to a misheard question had to be sat through.
            // Listening again first, so what it had written isn't read out.
            generationService.stop(conversationID: conversation.id)
            beginListening()
        case .speaking:
            // Listening first, so what an unfinished answer had written isn't
            // read out when it's stopped.
            phase = .listening
            voiceManager.stopSpeaking()
            if generationService.isStreaming(conversation.id) {
                generationService.stop(conversationID: conversation.id)
            }
            beginListening()
        }
    }

    private func endSession() {
        teardown()
        onClose()
    }

    private func teardown() {
        silenceTask?.cancel()
        voiceManager.stopRecording()
        voiceManager.stopSpeaking()
        phase = .idle
    }
}

/// Hands an answer to the voice as it's written. A view of its own, with
/// nothing to show, so that each new word redraws this alone.
struct ReadsAlong: View {
    let generationService: ChatGenerationService
    let conversationID: UUID
    let voiceManager: VoiceManager
    let isOn: Bool

    var body: some View {
        // Always something: an empty view's own modifiers don't run.
        ZStack {
            Color.clear
            if isOn, generationService.isStreaming(conversationID) {
                Color.clear
                    .onChange(of: generationService.streamingText(conversationID), initial: true) { _, text in
                        voiceManager.follow(text, isWhole: false)
                    }
            }
        }
    }
}

/// Reads the chat's answers as they come in, with Auto-read on. Its own
/// view, as the chat's has all the modifiers the type checker takes.
struct AutoReader: View {
    let generationService: ChatGenerationService
    let conversationID: UUID
    let voiceManager: VoiceManager
    let isOn: Bool

    var body: some View {
        ReadsAlong(generationService: generationService, conversationID: conversationID,
                   voiceManager: voiceManager, isOn: isOn)
            .onChange(of: generationService.isStreaming(conversationID)) { _, isStreaming in
                guard !isStreaming else {
                    voiceManager.startFollowing()
                    return
                }
                // An answer that failed or was stopped has nothing more to
                // read. A finished one is handed over first.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !generationService.isStreaming(conversationID), voiceManager.isFollowing {
                        voiceManager.stopFollowing()
                    }
                }
            }
    }
}
