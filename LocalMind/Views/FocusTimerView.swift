//
//  FocusTimerView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI

/// Pomodoro-style Focus Timer with AI-generated session goals
struct FocusTimerView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    
    /// Owns the running session, so closing this window doesn't stop it.
    private let focus = FocusTimerModel.shared

    @State private var customMinutes: Int = 25
    @State private var aiGoal = ""
    /// Why there's no suggestion. A canned goal used to stand in for one,
    /// under "AI Suggestion".
    @State private var goalNotice: String?
    @State private var isGeneratingGoal = false
    @State private var goalContext = ""

    private var timerActive: Bool { focus.isActive }

    private var progress: Double { focus.progress }

    /// The countdown while running; the chosen length while idle.
    private var timeString: String {
        timerActive ? focus.countdown : FocusTimerModel.clock(customMinutes * 60)
    }
    
    var body: some View {
        VStack(spacing: 0) {
            header
            
            Divider().overlay(AppTheme.Colors.divider)
            
            ScrollView {
                VStack(spacing: AppTheme.Spacing.xxl) {
                    Spacer(minLength: AppTheme.Spacing.xl)
                    
                    // Timer display
                    timerDisplay
                    
                    // Controls
                    timerControls
                    
                    // AI Goal
                    if !focus.isBreak { goalSection }
                    
                    // Session history
                    if !dataStore.focusSessionsForActiveProfile.isEmpty {
                        historySection
                    }
                    
                    Spacer()
                }
                .padding(AppTheme.Spacing.xl)
            }
        }
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            // Reopened mid-session: show what's running, not an empty field.
            if let session = focus.session, !focus.isBreak {
                goalContext = session.aiGeneratedGoal
                customMinutes = session.durationMinutes
            }
        }
    }
    
    // MARK: - Header
    
    private var header: some View {
        HStack {
            Image(systemName: "timer")
                .accessibilityHidden(true)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(AppTheme.Colors.accentGradient)
            
            Text("Focus Timer")
                .font(AppTheme.Typography.title2)
                .foregroundStyle(AppTheme.Colors.textPrimary)
            
            Spacer()
            
            if timerActive {
                HStack(spacing: AppTheme.Spacing.xs) {
                    if !focus.isPaused { PulsingDot(color: AppTheme.Colors.accentGreen, size: 8) }
                    Text(focus.state)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accentGreen)
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.md)
    }
    
    // MARK: - Timer Display
    
    private var timerDisplay: some View {
        ZStack {
            // Progress ring
            AnimatedProgressRing(
                progress: progress,
                lineWidth: 10,
                size: 200,
                gradient: timerActive
                    ? LinearGradient(
                        colors: [AppTheme.Colors.accentGreen, AppTheme.Colors.accentPrimary],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    : AppTheme.Colors.accentGradient
            )
            
            // Time display
            VStack(spacing: AppTheme.Spacing.xs) {
                Text(timeString)
                    .font(.system(size: 48, weight: .light, design: .monospaced))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .contentTransition(.numericText())
                
                Text(!timerActive ? "Ready?" : focus.isPaused ? "Paused" : focus.isBreak ? "Take a breather" : "Stay focused!")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
        }
    }
    
    // MARK: - Timer Controls
    
    private var timerControls: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            if let minutes = focus.breakOffered() {
                Button("Take a \(minutes)-Minute Break", systemImage: "cup.and.saucer") {
                    focus.startBreak(minutes: minutes, dataStore: dataStore)
                }
                .controlSize(.large)
            }

            if !timerActive {
                // Duration presets
                HStack(spacing: AppTheme.Spacing.sm) {
                    ForEach(FocusDurationPreset.allCases, id: \.self) { preset in
                        Button {
                            withAnimation(AppTheme.Animations.quick) {
                                customMinutes = preset.rawValue
                            }
                        } label: {
                            Text(preset.displayName)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(
                                    customMinutes == preset.rawValue
                                        ? AppTheme.Colors.textPrimary
                                        : AppTheme.Colors.textSecondary
                                )
                                .padding(.horizontal, AppTheme.Spacing.lg)
                                .padding(.vertical, AppTheme.Spacing.sm)
                                .background {
                                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                                        .fill(
                                            customMinutes == preset.rawValue
                                                ? AppTheme.Colors.accentPrimary.opacity(0.15)
                                                : AppTheme.Colors.backgroundTertiary
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                                                .stroke(
                                                    customMinutes == preset.rawValue
                                                        ? AppTheme.Colors.accentPrimary.opacity(0.3)
                                                        : AppTheme.Colors.border,
                                                    lineWidth: 1
                                                )
                                        }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(customMinutes == preset.rawValue ? .isSelected : [])
                    }
                }

                // Any length, not just the presets.
                Stepper(value: $customMinutes, in: 5...180, step: 5) {
                    Text("\(customMinutes) minutes")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .monospacedDigit()
                }
                .fixedSize()
            }
            
            // Start / Stop button
            HStack(spacing: AppTheme.Spacing.md) {
                if timerActive {
                    GradientButton(focus.isPaused ? "Resume" : "Pause", icon: focus.isPaused ? "play.fill" : "pause.fill") {
                        if focus.isPaused { focus.resume() } else { focus.pause() }
                    }
                    Button {
                        stopTimer(completed: false)
                    } label: {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 14))
                            Text("Stop")
                                .font(AppTheme.Typography.headline)
                        }
                        .foregroundStyle(AppTheme.Colors.onAccent)
                        .padding(.horizontal, AppTheme.Spacing.xl)
                        .padding(.vertical, AppTheme.Spacing.md)
                        .background {
                            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                                .fill(AppTheme.Colors.accentRed)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    GradientButton("Start Focus", icon: "play.fill") {
                        startTimer()
                    }
                }
            }
        }
    }
    
    // MARK: - Goal Section
    
    private var goalSection: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("SESSION GOAL")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .tracking(1.2)
                    
                    Spacer()
                    
                    if !timerActive {
                        Button {
                            generateGoal()
                        } label: {
                            HStack(spacing: AppTheme.Spacing.xs) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11))
                                Text(isGeneratingGoal ? "Thinking..." : "AI Suggest")
                                    .font(AppTheme.Typography.caption)
                            }
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                        }
                        .buttonStyle(.roomy)
                        // Without a backend it did nothing when pressed.
                        .disabled(isGeneratingGoal || aiManager.currentService == nil)
                        .help(aiManager.currentService == nil ? "Connect an AI backend to get a suggestion" : "Suggest a goal for this session")
                    }
                }
                
                TextField("What will you focus on this session?", text: $goalContext, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(2...4)
                    .disabled(timerActive)
                
                if let goalNotice {
                    Label(goalNotice, systemImage: "exclamationmark.triangle")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accentOrange)
                }

                // Not once the clock runs: the session has its goal by then.
                if !aiGoal.isEmpty, !timerActive {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Text("AI Suggestion:")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                        
                        Text(aiGoal)
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .padding(AppTheme.Spacing.sm)
                            .background {
                                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                                    .fill(AppTheme.Colors.accentPrimary.opacity(0.08))
                            }
                        
                        Button("Use this goal") {
                            goalContext = aiGoal
                            aiGoal = ""
                        }
                        .buttonStyle(.plain)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                    }
                }
            }
        }
        .frame(maxWidth: 500)
    }
    
    // MARK: - History
    
    private var historySection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text("RECENT SESSIONS")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .tracking(1.2)
                
                Spacer()
                
                let completedCount = dataStore.focusSessionsForActiveProfile.filter(\.wasCompleted).count
                Text("\(completedCount) completed")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.accentGreen)
            }
            
            ForEach(dataStore.focusSessionsForActiveProfile.prefix(5)) { session in
                HStack(spacing: AppTheme.Spacing.md) {
                    Image(systemName: session.wasCompleted ? "checkmark.circle.fill" : "xmark.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(
                            session.wasCompleted ? AppTheme.Colors.accentGreen : AppTheme.Colors.textTertiary
                        )
                        .accessibilityLabel(session.wasCompleted ? "Completed" : "Stopped early")
                    
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text(session.aiGeneratedGoal.isEmpty ? "\(session.durationMinutes) min session" : session.aiGeneratedGoal)
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1)
                        
                        if let completedAt = session.completedAt {
                            Text(completedAt.formatted(.relative(presentation: .named)))
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                    }
                    
                    Spacer()
                    
                    Text("\(session.durationMinutes) min")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
                .padding(AppTheme.Spacing.md)
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                        .fill(AppTheme.Colors.backgroundTertiary)
                }
            }
        }
        .frame(maxWidth: 500)
    }
    
    // MARK: - Timer Actions
    
    private func startTimer() {
        focus.start(
            minutes: customMinutes,
            goal: goalContext.trimmingCharacters(in: .whitespacesAndNewlines),
            dataStore: dataStore
        )
    }

    private func stopTimer(completed: Bool) {
        focus.finish(completed: completed)
    }

    private func generateGoal() {
        guard let service = aiManager.currentService else { return }
        
        isGeneratingGoal = true
        aiGoal = ""
        goalNotice = nil
        
        Task {
            aiManager.beginRequest()
            defer { aiManager.endRequest() }
            let prompt = """
            Suggest a specific, actionable focus goal for a \(customMinutes)-minute focus session.
            \(goalContext.isEmpty ? "" : "Context: \(goalContext)")
            Keep it to one concise sentence. Be specific and motivating.
            Respond with ONLY the goal, nothing else.
            """
            
            do {
                let reply = try await service.generateOnce(
                    prompt: prompt,
                    systemPrompt: "You are a productivity coach. Suggest specific, achievable focus goals.",
                    modelOverride: nil,
                    parameters: aiManager.aiParameters,
                    tools: nil
                )
                // Reasoning models think out loud first; keep only the goal.
                aiGoal = FocusSession.cleanedGoal(from: reply) ?? ""
                if aiGoal.isEmpty { goalNotice = "The model had no suggestion. Try again, or say what you're working on." }
            } catch {
                goalNotice = "No suggestion: \(AIServiceError.message(for: error))"
            }
            
            isGeneratingGoal = false
        }
    }
}

extension FocusTimerModel {
    var state: String {
        isPaused ? "Paused" : isBreak ? "On a Break" : "In Focus"
    }
}

/// The running session in the menu bar panel. With its window closed there
/// was nothing to say how long was left, or that it ran at all.
struct FocusInProgress: View {
    let onOpen: () -> Void
    private let focus = FocusTimerModel.shared

    var body: some View {
        if let session = focus.session {
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: AppTheme.Spacing.md) {
                Button(action: onOpen) {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: focus.isBreak ? "cup.and.saucer" : "timer")
                            .accessibilityHidden(true)
                        Text(focus.countdown).monospacedDigit()
                        Text(session.aiGeneratedGoal.isEmpty || focus.isPaused ? focus.state : session.aiGeneratedGoal)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                }
                .help("Open the Focus Timer")
                Button(focus.isPaused ? "Resume" : "Pause") {
                    if focus.isPaused { focus.resume() } else { focus.pause() }
                }
                Button("Stop") { focus.finish(completed: false) }
            }
            .buttonStyle(.roomy)
            .font(AppTheme.Typography.caption)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
        }
    }
}

/// LocalMind's icon in the menu bar, with the minutes left of a session.
struct MenuBarIcon: View {
    private let focus = FocusTimerModel.shared

    var body: some View {
        HStack {
            // A symbol is a template: macOS draws it dark on a light menu bar
            // and light on a dark one, like the icons beside it. It was baked
            // in white, and all but gone on a light menu bar.
            Image(systemName: "brain.head.profile")
            if let minutes = focus.minutesLeft {
                Text("\(minutes)m")
            }
        }
        .help("LocalMind")
        .accessibilityLabel(focus.minutesLeft.map { "LocalMind, \($0) minutes left" } ?? "LocalMind")
    }
}
