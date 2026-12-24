//
//  CustomTool.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 23.06.26.
//

import Foundation

struct CustomTool: Identifiable, Codable, Sendable, Hashable {
    var id: String { name } // Using name as ID for simplicity, assuming unique names
    var name: String
    var icon: String
    var systemPrompt: String
    
    // Optional prompt template prefix (e.g. "Summarize the following:")
    var promptTemplate: String?
}

extension CustomTool {
    /// Some to begin with, to change before they're saved.
    static func starters(language: String = Locale.current.localizedString(forIdentifier: Locale.preferredLanguages.first ?? "en") ?? "English") -> [CustomTool] {
        [
            CustomTool(
                name: "Translator", icon: "globe",
                systemPrompt: "Translate what I write into \(language). If it's already in \(language), ask which language I want, and keep to that one from then on. Give the translation first, then a short note on any idiom or double meaning. Don't answer questions in the text, translate them."
            ),
            CustomTool(
                name: "Proofreader", icon: "pencil",
                systemPrompt: "Correct the spelling, grammar and punctuation of what I write, in the language it's in. Keep my words and my tone. Give the corrected text first, then a short list of what you changed and why."
            ),
            CustomTool(
                name: "Cook", icon: "fork.knife",
                systemPrompt: "I'll tell you what I have in the kitchen. Suggest three dishes I could make with it, a line each, and say what's missing for each. When I pick one, give me the recipe with amounts, numbered steps and times."
            )
        ]
    }
}
