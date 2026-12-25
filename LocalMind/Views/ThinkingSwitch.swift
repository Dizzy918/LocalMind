//
//  ThinkingSwitch.swift
//  LocalMind
//
//  The light bulb beside a chat's message box: whether the model thinks
//  before it answers, and for how long where it can be told that. There only
//  for a model that does and can be told not to.
//

import SwiftUI

struct ThinkingSwitch: View {
    @Binding var conversation: Conversation
    let aiManager: AIServiceManager
    /// The model this chat is set to; nil for the selected one.
    let model: String?

    private var thinks: Bool {
        conversation.thinksFirstOverride ?? aiManager.aiParameters.thinksFirst ?? true
    }

    /// Whether a model has thought in this chat. The last few answers do.
    private var hasThought: Bool {
        conversation.thinksFirstOverride != nil || conversation.messages.suffix(6).contains {
            $0.role == .assistant && $0.content.contains("<think>")
        }
    }

    private var symbol: String {
        switch amount.wrappedValue {
        case .full: "lightbulb.max"
        case .brief: "lightbulb.min"
        case .none: "lightbulb.slash"
        }
    }

    private enum Amount: String, CaseIterable {
        case full = "Think as Long as It Needs", brief = "Think Briefly", none = "Answer Straight Away"
    }

    private var amount: Binding<Amount> {
        Binding(
            get: { !thinks ? .none : conversation.thinksBrieflyOverride ?? aiManager.aiParameters.thinksBriefly ?? false ? .brief : .full },
            set: {
                conversation.thinksFirstOverride = $0 != .none
                if $0 != .none { conversation.thinksBrieflyOverride = $0 == .brief }
            }
        )
    }

    var body: some View {
        if aiManager.canThinkBriefly(model) {
            Menu {
                Picker("Before answering", selection: amount) {
                    ForEach(Amount.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .padding(AppTheme.Spacing.xs)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("How long the model thinks before it answers in this chat")
            .accessibilityLabel("Think before answering")
            .accessibilityValue(amount.wrappedValue.rawValue)
        } else if aiManager.canSkipThinking(model, hasThought: hasThought) {
            HoverIconButton(
                systemName: thinks ? "lightbulb" : "lightbulb.slash",
                size: 16,
                helpText: thinks
                    ? "Thinks before answering. Click for quicker answers in this chat."
                    : "Answers without thinking first. Click to let it think in this chat.",
                action: { conversation.thinksFirstOverride = !thinks }
            )
            .accessibilityLabel("Think before answering")
            .accessibilityValue(thinks ? "On" : "Off")
        }
    }
}
