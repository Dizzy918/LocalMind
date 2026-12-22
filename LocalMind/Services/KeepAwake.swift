//
//  KeepAwake.swift
//  LocalMind
//
//  Keeps the Mac working while LocalMind is. Nothing did: with nobody at the
//  keyboard, a Mac goes to sleep a few minutes into a model download, a long
//  answer or the indexing of a folder, and the job was cut off or stood still
//  till morning. The screen may still turn off, and closing the lid still
//  sleeps.
//

import Foundation

@MainActor
final class KeepAwake {
    static let shared = KeepAwake()

    /// Jobs under way: answers, downloads, indexing.
    private var jobs = 0
    /// Jobs standing still until the person answers a question. A tool
    /// waiting overnight to be allowed is no reason to stay awake.
    private var waiting = 0
    private var activity: (any NSObjectProtocol)?

    private let hold: () -> any NSObjectProtocol
    private let release: (any NSObjectProtocol) -> Void

    init(
        hold: @escaping () -> any NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Answering, downloading or indexing")
        },
        release: @escaping (any NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.hold = hold
        self.release = release
    }

    var isHolding: Bool { activity != nil }

    func jobStarted() { jobs += 1; update() }
    func jobEnded() { jobs = max(0, jobs - 1); update() }
    func startedWaitingForAnswer() { waiting += 1; update() }
    func gotAnswer() { waiting = max(0, waiting - 1); update() }

    private func update() {
        if jobs > waiting {
            if activity == nil { activity = hold() }
        } else if let held = activity {
            release(held)
            activity = nil
        }
    }
}
