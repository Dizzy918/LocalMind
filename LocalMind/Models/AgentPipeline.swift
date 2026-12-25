//
//  AgentPipeline.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 14.07.26.
//

import Foundation

/// One stage of a pipeline: which agent runs it and what it should do with
/// the previous stage's output.
nonisolated struct PipelineStep: Codable, Sendable, Identifiable, Hashable {
    let id: UUID
    /// Agent that runs this step; nil = the default assistant.
    var agentID: UUID?
    /// What this step does — e.g. "Critique the draft for factual errors".
    var instruction: String

    init(id: UUID = UUID(), agentID: UUID? = nil, instruction: String = "") {
        self.id = id
        self.agentID = agentID
        self.instruction = instruction
    }
}

/// A reusable chain of agents: each step receives the previous step's output
/// and transforms it — draft → critique → revise, research → summarize, etc.
nonisolated struct AgentPipeline: Identifiable, Codable, Sendable, Hashable {
    let id: UUID
    var name: String
    var emoji: String
    var steps: [PipelineStep]
    let createdAt: Date

    init(id: UUID = UUID(), name: String, emoji: String = "🔗", steps: [PipelineStep] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.steps = steps
        self.createdAt = createdAt
    }
}

extension AgentPipeline {
    /// Pipelines to begin with, made of the starter agents that are there; a
    /// step whose agent isn't runs with the default assistant. The chat's
    /// "Run pipeline" shows only once there's one, so few people ever saw it.
    nonisolated static func starters(agents: [Agent]) -> [AgentPipeline] {
        func step(_ name: String, _ instruction: String) -> PipelineStep {
            PipelineStep(agentID: agents.first { $0.name == name }?.id, instruction: instruction)
        }
        return [
            AgentPipeline(name: "Draft and Review", emoji: "📝", steps: [
                step("Writer", "Write a first draft."),
                step("Critic", "List what’s wrong, unclear or missing in the draft, most important first. Don’t rewrite it."),
                step("Writer", "Write the final version from the request and the review. Give only the finished text."),
            ]),
            AgentPipeline(name: "Summarize for Someone Busy", emoji: "📋", steps: [
                step("Researcher", "List the facts, figures, dates and decisions that matter, each with where it’s from."),
                step("Writer", "Turn the notes into a summary of at most 150 words: the point first, then what to do and by when."),
            ]),
            AgentPipeline(name: "Write and Check Code", emoji: "🧪", steps: [
                step("Coder", "Write the code."),
                step("Critic", "Look for bugs, missed cases and unsafe input in the code. Say how each would show up."),
                step("Coder", "Fix what the review found that’s right, and give the finished code with a short note on how to run it."),
            ]),
        ]
    }

    /// The system prompt a step runs with when its agent has none.
    nonisolated static let defaultStepSystemPrompt = "You are a capable assistant executing one stage of a multi-step workflow."

    /// What step `index` is sent: the request, then what the steps before it
    /// wrote, then its instruction. With only the last of them, "fix what the
    /// review found" had the review and not the text it's about, and the
    /// model wrote another. A blank instruction falls back to drafting first
    /// and improving after.
    nonisolated static func stepPrompt(index: Int, request: String, earlierOutputs: [String], instruction: String) -> String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = trimmed.isEmpty
            ? (index == 0 ? "Complete the request." : "Improve on the previous step's output.")
            : trimmed
        guard index > 0 else { return "\(request)\n\nYour task: \(task)" }
        let outputs = earlierOutputs.enumerated().map { number, output in
            number == earlierOutputs.count - 1
                ? "Output from the previous step:\n\(output)" : "Output from step \(number + 1):\n\(output)"
        }
        return (["Original request:\n\(request)"] + outputs + ["Your task: \(task)"]).joined(separator: "\n\n")
    }

    /// Whether a step looks in the user's documents: its agent does, or
    /// "Use my documents" is on. With the switch, only the first step looks, as
    /// the ones after it work on what the first wrote.
    nonisolated static func looksInDocuments(step index: Int, agent: Agent?, documentsOn: Bool) -> Bool {
        agent?.useKnowledgeBase == true || (documentsOn && index == 0)
    }

    /// What a step's agent searches its documents with: the step's own
    /// instruction ("Check it against our style guide"), then the request.
    nonisolated static func stepSearch(request: String, instruction: String) -> String {
        let query = ChatGenerationService.retrievalQuery(from: request)
        let task = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return task.isEmpty ? query : String("\(task)\n\n\(query)".prefix(2_000))
    }

    /// What the steps before `start` produced, with the ones from there on
    /// blank: where a run that stopped part-way carries on.
    nonisolated static func keeping<Value>(_ start: Int, of values: [Value], count: Int, empty: Value) -> [Value] {
        (0..<count).map { $0 < start && $0 < values.count ? values[$0] : empty }
    }

    /// "0.8 s", "12 s", "2 m 05 s": how long a step took.
    nonisolated static func durationLabel(_ seconds: TimeInterval) -> String {
        if seconds < 10 { return String(format: "%.1f s", max(0, seconds)) }
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        return String(format: "%d m %02d s", whole / 60, whole % 60)
    }
}
