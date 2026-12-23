//
//  ThinkingSwitch.swift
//  LocalMind
//
//  The light bulb beside a chat's message box: whether the model thinks
//  before it answers. There only for a model that does and can be told not to.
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

    var body: some View {
        if aiManager.canSkipThinking(model, hasThought: hasThought) {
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
