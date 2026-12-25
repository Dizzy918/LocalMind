//
//  BubbleView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 23.06.26.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import os

struct BubbleView: View {
    let aiManager: AIServiceManager
    let dataStore: DataStore
    let generationService: ChatGenerationService
    let profileStore: ProfileStore
    let onClose: () -> Void

    @State private var inputText = ""
    /// Which of the saved prompts offered for "/" Return takes.
    @State private var promptChoice = 0
    /// Files dropped on the bubble or pasted, read and waiting to be sent.
    @State private var files = RequestFiles(readings: .bubble)
    @State private var isTargetedByDrop = false
    /// Why the last screenshot didn't come through, shown under the header.
    @State private var screenshotNotice: String?
    /// Why the answer wasn't put in the app behind.
    @State private var insertNotice: String?
    /// Why the message wasn't sent, shown above the field until it can be.
    @State private var sendNotice: String?
    @State private var pickedConversationID: UUID?
    /// The list the next new chat goes in: a project's, or a custom tool's.
    @State private var pickedList = SidebarSelection.chat
    /// The answer just copied, whose button says so for a moment.
    @State private var copiedAnswerID: UUID?

    /// The chat picked, while it's the signed-in profile's. After switching
    /// profiles the bubble used to keep showing, and sending into, the last
    /// profile's chat.
    private var selectedConversationID: UUID? {
        pickedConversationID.flatMap { dataStore.belongsToActiveProfile($0) ? $0 : nil }
    }
    /// Chats when what was picked has been deleted since, or is another
    /// profile's.
    private var newChatList: SidebarSelection {
        switch pickedList {
        case .chat: .chat
        case .project(let id): dataStore.projectsForActiveProfile.contains { $0.id == id } ? pickedList : .chat
        case .customTool(let id): dataStore.customTools.contains { $0.id == id } ? pickedList : .chat
        }
    }

    /// What the picker offers.
    private enum Choice: Hashable {
        case new(SidebarSelection)
        case chat(UUID)
    }

    /// The chat the message goes to; new, when none is picked. Asking
    /// something about a project, or a translator, took the main window.
    private var conversationToAsk: Conversation {
        activeConversation ?? newChatList.newConversation()
    }

    @FocusState private var inputIsFocused: Bool

    /// The bubble reflects the shared generation service, so an answer it
    /// started keeps streaming (and finishes) even after the bubble is hidden.
    private var activeConversation: Conversation? {
        guard let id = selectedConversationID else { return nil }
        return dataStore.conversations.first { $0.id == id }
    }

    private var isStreaming: Bool {
        guard let id = selectedConversationID else { return false }
        return generationService.isStreaming(id)
    }

    private var streamingContent: String {
        guard let id = selectedConversationID else { return "" }
        return generationService.streamingText(id)
    }

    private var offeredPrompts: [OfferedPrompt] {
        OfferedPrompt.matching(
            slashCommand: inputText, saved: dataStore.promptSnippets, servers: aiManager.mcpService?.availablePrompts ?? []
        )
    }

    private func take(_ prompt: OfferedPrompt) {
        inputText = ""
        prompt.take(from: aiManager.mcpService) {
            inputText = $0
            inputIsFocused = true
            PromptBlanks.selectFirst(of: $0)
        }
    }

    /// What there is to send: words, pictures, files.
    private var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !files.isEmpty
    }

    /// The answer as shown. Until its first word, and while a reasoning
    /// model thinks, the bubble was simply blank.
    static func shownText(streaming text: String) -> String {
        let answer = text.strippingThinkBlocks
        return answer.isEmpty ? "Thinking…" : answer
    }

    /// The most recent assistant answer for the selected conversation, shown
    /// once streaming finishes so the bubble is useful on its own.
    private var latestAnswer: String? {
        activeConversation?.messages.last(where: { $0.role == .assistant })?.content
    }

    /// The answer on show, once it's all there, for the copy button.
    private var finishedAnswer: ChatMessage? {
        guard !isStreaming, let last = activeConversation?.messages.last(where: { $0.role == .assistant }),
              !last.isFailureNotice else { return nil }
        return last
    }

    /// Conversations offered in the picker: the active profile's 20 most
    /// recently used, plus the selected one if it's older than that —
    /// otherwise the menu couldn't even display the current selection.
    private var pickerConversations: [Conversation] {
        var recent = Array(dataStore.conversationsForActiveProfile().prefix(20))
        if let id = selectedConversationID,
           !recent.contains(where: { $0.id == id }),
           let selected = dataStore.conversations.first(where: { $0.id == id }) {
            recent.append(selected)
        }
        return recent
    }

    var body: some View {
        // As in the menu bar panel: a chat needs someone to belong to.
        if profileStore.isSignedIn {
            bubble
        } else {
            SignInNeeded {
                FrontWindow.showAny()
                onClose()
            }
            .background(AppTheme.Colors.backgroundPrimary)
            .cornerRadius(AppTheme.Dimensions.cornerRadiusLarge)
            .onExitCommand(perform: onClose)
        }
    }

    private var bubble: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Picker("Conversation", selection: Binding(
                    get: { selectedConversationID.map(Choice.chat) ?? .new(newChatList) },
                    set: { choice in
                        switch choice {
                        case .new(let list): (pickedList, pickedConversationID) = (list, nil)
                        case .chat(let id): (pickedList, pickedConversationID) = (.chat, id)
                        }
                    }
                )) {
                    Text("New Conversation").tag(Choice.new(.chat))
                    ForEach(dataStore.customTools) { tool in
                        Text("New with \(tool.name)").tag(Choice.new(.customTool(tool.id)))
                    }
                    ForEach(dataStore.projectsForActiveProfile) { project in
                        Text("New in \(project.emoji) \(project.name)").tag(Choice.new(.project(project.id)))
                    }
                    Divider()
                    ForEach(pickerConversations) { conversation in
                        Text(conversation.title).tag(Choice.chat(conversation.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200, alignment: .leading)

                Spacer()

                if let answer = finishedAnswer {
                    HoverIconButton(
                        systemName: copiedAnswerID == answer.id ? "checkmark" : "doc.on.doc",
                        baseColor: copiedAnswerID == answer.id ? AppTheme.Colors.accentGreen : AppTheme.Colors.textSecondary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: copiedAnswerID == answer.id ? "Copied" : "Copy the answer",
                        action: { copy(answer) }
                    )
                    HoverIconButton(
                        systemName: "text.insert",
                        baseColor: AppTheme.Colors.textSecondary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: "Insert where you were typing (⌘↩)",
                        action: { insert(answer) }
                    )
                    .keyboardShortcut(.return)
                }

                if let conversation = activeConversation {
                    // The next word to translate isn't a follow-up; for a
                    // chat of its own, the tool had to be picked again.
                    HoverIconButton(
                        systemName: "square.and.pencil",
                        baseColor: AppTheme.Colors.textSecondary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: "New chat (⌘N)",
                        action: {
                            pickedList = SidebarSelection(for: conversation)
                            pickedConversationID = nil
                            inputIsFocused = true
                        }
                    )
                    .keyboardShortcut("n")
                }

                if selectedConversationID != nil {
                    HoverIconButton(
                        systemName: "arrow.up.right.square",
                        baseColor: AppTheme.Colors.textSecondary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: "Open in main window",
                        action: openInApp
                    )
                }

                HoverIconButton(
                    systemName: "paperclip",
                    baseColor: AppTheme.Colors.textSecondary,
                    hoverColor: AppTheme.Colors.accentPrimary,
                    helpText: "Attach files or a folder",
                    action: pickFiles
                )

                HoverIconButton(
                    systemName: "camera.viewfinder",
                    baseColor: !files.images.isEmpty ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary,
                    hoverColor: AppTheme.Colors.accentPrimary,
                    helpText: "Take Screenshot",
                    action: takeScreenshot
                )

                HoverIconButton(
                    systemName: "xmark.circle.fill",
                    baseColor: AppTheme.Colors.textTertiary,
                    hoverColor: AppTheme.Colors.textPrimary,
                    helpText: "Close",
                    action: onClose
                )
            }
            .padding(AppTheme.Spacing.md)
            .background(AppTheme.Colors.backgroundSecondary.opacity(0.8))

            Divider().overlay(AppTheme.Colors.divider)

            if let screenshotNotice {
                noticeView(screenshotNotice, pane: "Privacy_ScreenCapture") { self.screenshotNotice = nil }
            }
            if let insertNotice {
                noticeView(insertNotice, pane: "Privacy_Accessibility") { self.insertNotice = nil }
            }

            // Answer / streaming area
            if isStreaming || latestAnswer != nil {
                // As tall as the answer, up to a point. It was a strip of a
                // few lines, whatever the answer's length.
                FittingScrollView(maxHeight: 360) {
                    // Formatted like the chat; plain Text showed the markdown.
                    Group {
                        if isStreaming, streamingContent.isEmpty, let id = selectedConversationID {
                            FirstWordWait(generationService: generationService, conversationID: id)
                        } else {
                            SourcedAnswer(
                                text: isStreaming ? Self.shownText(streaming: streamingContent) : (latestAnswer ?? "").strippingThinkBlocks,
                                sources: finishedAnswer?.sources ?? []
                            )
                                .environment(\.isTextArriving, isStreaming)
                        }
                    }
                    .padding(AppTheme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(AppTheme.Colors.backgroundPrimary.opacity(0.8))

                if let asked = activeConversation?.messages.last(where: { $0.role == .user }),
                   RememberedFact.asked(in: asked.content) != nil {
                    RememberRow(message: asked)
                        .environment(profileStore)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, AppTheme.Spacing.sm)
                        .background(AppTheme.Colors.backgroundPrimary.opacity(0.8))
                }

                Divider().overlay(AppTheme.Colors.divider)
            }

            // Beside the field it goes with; over the answer it looked like
            // part of that.
            RequestFilesRow(files: files, text: inputText, send: sendMessage)

            if let sendNotice {
                Text(sendNotice)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.accentOrange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.sm)
            }

            if let id = selectedConversationID {
                WaitingMessageRow(
                    generationService: generationService, conversationID: id,
                    accepts: { _ in BubbleWindowController.shared.isShowing(id) }, takeBack: takeBack
                )
            }

            if !offeredPrompts.isEmpty {
                SavedPromptList(prompts: offeredPrompts, choice: promptChoice, take: take)
            }

            // Input Area
            HStack {
                TextField("Ask LocalMind...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(AppTheme.Typography.body)
                    .lineLimit(1...5)
                    .focused($inputIsFocused)
                    .onChange(of: inputText.isEmpty) { _, isEmpty in
                        if !isEmpty { generationService.warmUp(for: conversationToAsk) }
                    }
                    .modifier(SavedPromptKeys(input: inputText, prompts: offeredPrompts, choice: $promptChoice))
                    .modifier(PromptBlankKeys(text: inputText, isFocused: inputIsFocused))
                    .onSubmit {
                        let offered = offeredPrompts
                        if !offered.isEmpty {
                            take(offered[min(promptChoice, offered.count - 1)])
                        } else if canSend {
                            sendMessage()
                        }
                    }

                HoverIconButton(
                    systemName: isStreaming ? "stop.circle.fill" : "arrow.up.circle.fill",
                    size: 24,
                    baseColor: !canSend && !isStreaming ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary,
                    hoverColor: AppTheme.Colors.accentPrimary,
                    helpText: isStreaming ? "Stop" : "Send message",
                    action: { isStreaming ? stopStreaming() : sendMessage() }
                )
                .accessibilityLabel(isStreaming ? "Stop" : "Send message")
                .disabled(!canSend && !isStreaming)
            }
            .padding(AppTheme.Spacing.md)
            .background(AppTheme.Colors.backgroundSecondary.opacity(0.8))
        }
        .background(AppTheme.Colors.backgroundPrimary)
        // Summoned by the hotkey to type a question — the field has to be
        // ready for it, not wait for a click.
        .onReceive(NotificationCenter.default.publisher(for: .bubbleDidShow)) { _ in
            inputIsFocused = true
            // A server started since: not up to ten seconds from now.
            if aiManager.currentService == nil, !aiManager.isCheckingAvailability {
                Task { await aiManager.detectAndConnect() }
            }
        }
        // An answer read here isn't new: no unread dot left in the sidebar.
        .onChange(of: isStreaming) { _, streaming in
            guard !streaming, let id = selectedConversationID,
                  BubbleWindowController.shared.isShowing(id) else { return }
            generationService.markSeen(id)
        }
        .onChange(of: selectedConversationID, initial: true) { _, id in
            BubbleWindowController.shared.conversationID = id
        }
        // Esc puts it away, as it does Spotlight.
        .onExitCommand(perform: onClose)
        // What one person was asking isn't left there for the next.
        .onReceive(NotificationCenter.default.publisher(for: .profileSignedOut)) { _ in
            inputText = ""
            files.removeAll()
            files.readings.clear()
            screenshotNotice = nil
            insertNotice = nil
            sendNotice = nil
            pickedConversationID = nil
            pickedList = .chat
        }
        .cornerRadius(AppTheme.Dimensions.cornerRadiusLarge)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                .stroke(isTargetedByDrop ? AppTheme.Colors.accentPrimary : AppTheme.Colors.divider, lineWidth: isTargetedByDrop ? 2 : 1)
        )
        .modifier(TakesFiles(files: files, isTargeted: $isTargetedByDrop) { inputIsFocused = true })
        // Its own height, and the window's with it.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { BubbleWindowController.shared.fit(height: $0) }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
    }

    private func pickFiles() {
        // The bubble comes up over other apps without bringing LocalMind
        // forward; the panel to pick files in would open behind them.
        NSApp.activate(ignoringOtherApps: true)
        AttachmentReadings.pick().forEach { files.attach($0) }
        BubbleWindowController.shared.window?.makeKey()
        inputIsFocused = true
    }

    /// With a button to the pane of Privacy & Security that's in the way.
    private func noticeView(_ notice: String, pane: String, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AppTheme.Colors.statusWarning)
                .accessibilityHidden(true)
            Text(notice)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.backgroundPrimary.opacity(0.8))
    }

    private func takeScreenshot() {
        // Without Screen Recording access the capture shows only the
        // desktop, or fails outright, and the button seemed to do nothing.
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            screenshotNotice = "LocalMind needs Screen Recording access to take screenshots. Allow it in Privacy & Security, then try again."
            return
        }
        screenshotNotice = nil
        // screencapture runs off the main thread, so the bubble doesn't
        // freeze while it works.
        Task {
            // Step out of the picture: the bubble sat in every screenshot,
            // covering what was behind it — usually what the question is about.
            let panel = BubbleWindowController.shared.window
            // The screen it's on: with a second one, the main one was always
            // captured, whichever the question was about. macOS numbers them
            // from 1, the main one first.
            let display = panel?.screen.flatMap { NSScreen.screens.firstIndex(of: $0) }.map { $0 + 1 } ?? 1
            panel?.orderOut(nil)
            try? await Task.sleep(for: .milliseconds(250))
            var data = await Self.captureScreen(display: display)
            if data == nil, display > 1 { data = await Self.captureScreen(display: 1) }
            panel?.orderFrontRegardless()
            panel?.makeKey()
            inputIsFocused = true
            if let data {
                files.attach(ModelImage.jpegData(from: data) ?? data)
            } else {
                screenshotNotice = "The screenshot couldn't be taken. Check LocalMind's Screen Recording access in Privacy & Security."
            }
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.localmind.app", category: "Bubble")

    private nonisolated static func captureScreen(display: Int) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("localmind_screenshot-\(UUID().uuidString).jpg")
            // A capture that fails (no Screen Recording permission, say)
            // writes nothing; nor should a screenshot linger on disk.
            defer { try? FileManager.default.removeItem(at: url) }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-D", String(display), "-t", "jpg", url.path]
            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                Self.logger.error("Screenshot failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            return try? Data(contentsOf: url)
        }.value
    }

    private func sendMessage() {
        guard canSend else { return }
        // It goes with the files, once they're read.
        guard files.readyToSend() else { return }
        var message = ChatMessage(role: .user, content: files.message(with: inputText))
        message.images = files.images
        // Return while an answer streams sends it once that's done, as in
        // the main window.
        if isStreaming, let id = selectedConversationID {
            generationService.sendNext(message, in: id)
            clearInput()
            return
        }
        guard aiManager.currentService != nil else {
            // Return did nothing at all, with no sign of why.
            sendNotice = aiManager.notConnectedMessage
            return
        }
        sendNotice = nil

        // Find or create the target conversation.
        var targetConversation = conversationToAsk
        targetConversation.messages.append(message)
        targetConversation.updateTitleIfNeeded()
        targetConversation.updatedAt = Date()
        dataStore.saveConversation(targetConversation)
        pickedConversationID = targetConversation.id

        clearInput()

        // Route through the shared service — the bubble gets agents, memory,
        // context management, and tools for free, and the answer survives the
        // bubble being hidden (unlike the old inline stream that died on close).
        generationService.start(conversationID: targetConversation.id)
        generationService.nameWhenAnswered(targetConversation.id)
    }

    /// As the menu bar panel does: without the thinking, or a stopped
    /// answer's note.
    private func copy(_ answer: ChatMessage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ConversationExport.copiedText(of: answer).strippingThinkBlocks, forType: .string)
        copiedAnswerID = answer.id
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedAnswerID == answer.id { copiedAnswerID = nil }
        }
    }

    /// Puts the answer in the app the bubble was opened over, as plain text:
    /// a mail showed the Markdown.
    private func insert(_ answer: ChatMessage) {
        let text = ConversationExport.plainText(of: answer)
        let front = AnswerInserter.app
        guard let app = front, AnswerInserter.isAllowed() else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            insertNotice = "Copied: press ⌘V where you want it."
                + (front == nil ? "" : " To have it put in for you, turn LocalMind on in Privacy & Security → Accessibility.")
            return
        }
        insertNotice = nil
        onClose()
        Task { await AnswerInserter.insert(text, in: app) }
    }

    private func stopStreaming() {
        guard let id = selectedConversationID else { return }
        generationService.stop(conversationID: id)
    }

    private func clearInput() {
        inputText = ""
        files.removeAll()
    }

    /// A message that was waiting, back in the field.
    private func takeBack(_ message: ChatMessage) {
        let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = ComposerAttachment.split(message.content)
        inputText = [parts.text, typed].filter { !$0.isEmpty }.joined(separator: "\n\n")
        files.attachments = parts.attachments + files.attachments
        files.images = Array((message.images + files.images).prefix(ChatMessage.maximumImages))
        inputIsFocused = true
    }

    /// Hands the current conversation off to the main window and hides the bubble.
    private func openInApp() {
        guard let id = selectedConversationID else { return }
        NSApp.activate(ignoringOtherApps: true)
        FrontWindow.show(id)
        onClose()
    }
}
