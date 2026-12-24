//
//  FocusSession.swift
//  LocalAIHelper
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Foundation

struct FocusSession: Identifiable, Codable, Sendable {
    let id: UUID
    var durationMinutes: Int
    var aiGeneratedGoal: String
    var userNotes: String
    var startedAt: Date?
    var completedAt: Date?
    var wasCompleted: Bool
    /// The profile that ran it. nil for sessions from before profiles kept
    /// them apart; those are shown to everyone, as before.
    var profileID: UUID?
    /// Names its alert once it has been paused and gone on; its own id does
    /// until then.
    var alertID: UUID?

    init(
        id: UUID = UUID(),
        durationMinutes: Int = 25,
        aiGeneratedGoal: String = "",
        userNotes: String = "",
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        wasCompleted: Bool = false,
        profileID: UUID? = nil
    ) {
        self.id = id
        self.durationMinutes = durationMinutes
        self.aiGeneratedGoal = aiGeneratedGoal
        self.userNotes = userNotes
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.wasCompleted = wasCompleted
        self.profileID = profileID
    }

    var durationSeconds: Int { durationMinutes * 60 }

    /// The goal in a model's suggestion, or nil if there isn't one: its
    /// first line, without a reasoning model's thinking, a "Goal:" label or
    /// the quotes and emphasis models like to wrap it in.
    nonisolated static func cleanedGoal(from reply: String) -> String? {
        var goal = reply.strippingThinkBlocks
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let wrapping = CharacterSet(charactersIn: "\"'“”‘’*_`").union(.whitespaces)
        goal = goal.trimmingCharacters(in: wrapping)
        for label in ["Goal:", "Focus goal:", "Session goal:"] {
            if goal.lowercased().hasPrefix(label.lowercased()) {
                goal = String(goal.dropFirst(label.count)).trimmingCharacters(in: wrapping)
            }
        }
        return goal.isEmpty ? nil : goal
    }
}

enum FocusDurationPreset: Int, CaseIterable, Sendable {
    case short = 25
    case medium = 45
    case long = 60
    case extraLong = 90

    var displayName: String {
        switch self {
        case .short: return "25 min"
        case .medium: return "45 min"
        case .long: return "60 min"
        case .extraLong: return "90 min"
        }
    }
}
