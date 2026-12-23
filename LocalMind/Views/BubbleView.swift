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
    @State private var attachedImages: [Data] = []
    /// Files dropped on the bubble or pasted, read and waiting to be sent.
    @State private var attachments: [ComposerAttachment] = []
    @State private var isTargetedByDrop = false
    /// Why the last screenshot didn't come through, shown under the header.
    @State private var screenshotNotice: String?
    /// Why the message wasn't sent, shown above the field until it can be.
    @State private var sendNotice: String?
    @State private var pickedConversationID: UUID?
    /// The answer just copied, whose button says so for a moment.
    @State private var copiedAnswerID: UUID?

    /// The chat picked, while it's the signed-in profile's. After switching
    /// profiles the bubble used to keep showing, and sending into, the last
    /// profile's chat.
    private var selectedConversationID: UUID? {
        pickedConversationID.flatMap { dataStore.belongsToActiveProfile($0) ? $0 : nil }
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

    private var readings: AttachmentReadings { .bubble }

    /// What there is to send: words, pictures, files.
    private var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachedImages.isEmpty || !attachments.isEmpty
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
                    get: { selectedConversationID },
                    set: { pickedConversationID = $0 }
                )) {
                    Text("New Conversation").tag(UUID?.none)
                    Divider()
                    ForEach(pickerConversations) { conversation in
                        Text(conversation.title).tag(UUID?.some(conversation.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)

                Spacer()

                if let answer = finishedAnswer {
                    HoverIconButton(
                        systemName: copiedAnswerID == answer.id ? "checkmark" : "doc.on.doc",
                        baseColor: copiedAnswerID == answer.id ? AppTheme.Colors.accentGreen : AppTheme.Colors.textSecondary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: copiedAnswerID == answer.id ? "Copied" : "Copy the answer",
                        action: { copy(answer) }
                    )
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
                    baseColor: !attachedImages.isEmpty ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary,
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
                screenshotNoticeView(screenshotNotice)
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

                Divider().overlay(AppTheme.Colors.divider)
            }

            // Beside the field it goes with; over the answer it looked like
            // part of that.
            AttachmentReadingRow(readings: readings, settle: settleReadings)
            if !attachedImages.isEmpty { attachedPictures }
            if !attachments.isEmpty { attachedFiles }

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
                        if !isEmpty { generationService.warmUp(for: activeConversation ?? Conversation(toolType: .chat)) }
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
        .background {
            Button("") { paste() }
                .keyboardShortcut("v", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        // Summoned by the hotkey to type a question — the field has to be
        // ready for it, not wait for a click.
        .onReceive(NotificationCenter.default.publisher(for: .bubbleDidShow)) { _ in
            inputIsFocused = true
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
            attachedImages = []
            attachments = []
            readings.clear()
            screenshotNotice = nil
            sendNotice = nil
            pickedConversationID = nil
        }
        .cornerRadius(AppTheme.Dimensions.cornerRadiusLarge)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                .stroke(isTargetedByDrop ? AppTheme.Colors.accentPrimary : AppTheme.Colors.divider, lineWidth: isTargetedByDrop ? 2 : 1)
        )
        .onDrop(of: [.fileURL, .image, .url], isTargeted: $isTargetedByDrop) { providers in
            AttachmentReadings.take(providers, file: attachFile, page: readings.readWebPage, picture: { image in
                if let image { attach(image) }
            })
        }
        // Its own height, and the window's with it.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { BubbleWindowController.shared.fit(height: $0) }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
    }

    private var attachedPictures: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ForEach(Array(attachedImages.enumerated()), id: \.offset) { index, data in
                // Decoded once, not on every keystroke in the field.
                if let image = DecodedImageCache.shared.image(
                    forKey: "composer-" + DecodedImageCache.fingerprint(of: data), make: { NSImage(data: data) }
                ) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 110, maxHeight: 60)
                        .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
                        .accessibilityLabel(attachedImages.count == 1 ? "Attached image" : "Attached image \(index + 1)")
                        .overlay(alignment: .topTrailing) {
                            removeButton(attachedImages.count == 1 ? "Remove image" : "Remove image \(index + 1)") {
                                attachedImages.removeAll { $0 == data }
                            }
                            .offset(x: 5, y: -5)
                        }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private var attachedFiles: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(attachments) { attachment in
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(AppTheme.Colors.accentPrimary)
                        .accessibilityHidden(true)
                    Text(attachment.name)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(attachment.sizeLabel)
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    removeButton("Remove \(attachment.name)") {
                        attachments.removeAll { $0.id == attachment.id }
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.top, AppTheme.Spacing.md)
    }

    private func removeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .symbolRenderingMode(.palette)
                .foregroundStyle(AppTheme.Colors.backgroundPrimary, AppTheme.Colors.textSecondary)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// ⌘V. A copied picture goes with the question, as a screenshot taken
    /// here does; pasting one did nothing. Anything with text is pasted as text.
    private func paste() {
        let pasteboard = NSPasteboard.general
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            files.forEach(attachFile)
        } else if pasteboard.string(forType: .string) == nil,
           let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage {
            attach(image)
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
    }

    /// A file dropped or copied: pictures are looked at, the rest is read as
    /// in the main window. The bubble took only screenshots.
    private func attachFile(at url: URL) {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .image) == true, let image = ModelImage.picture(at: url) {
            attach(image)
        } else {
            inputIsFocused = true
            readings.readDocument(at: url)
        }
    }

    private func pickFiles() {
        // The bubble comes up over other apps without bringing LocalMind
        // forward; the panel to pick files in would open behind them.
        NSApp.activate(ignoringOtherApps: true)
        AttachmentReadings.pick().forEach { attachFile(at: $0) }
        BubbleWindowController.shared.window?.makeKey()
        inputIsFocused = true
    }

    private func attach(_ image: NSImage) {
        guard let data = ModelImage.jpegData(from: image) else { return }
        attach(data)
    }

    private func attach(_ picture: Data) {
        guard !attachedImages.contains(picture), attachedImages.count < ChatMessage.maximumImages else { return }
        attachedImages.append(picture)
        inputIsFocused = true
    }

    /// Puts what has been read with the message, and sends it if it was
    /// waiting for that.
    private func settleReadings() {
        for attachment in readings.takeArrived() {
            attachments = ComposerAttachment.adding(attachment, to: attachments)
        }
        guard readings.sendsWhenRead, readings.waiting.isEmpty else { return }
        readings.sendsWhenRead = false
        sendMessage()
    }

    private func screenshotNoticeView(_ notice: String) -> some View {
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
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
            Button {
                screenshotNotice = nil
            } label: {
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
                attach(ModelImage.jpegData(from: data) ?? data)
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
        guard readings.waiting.isEmpty else {
            readings.sendsWhenRead = true
            return
        }
        readings.sendsWhenRead = false
        let content = ComposerAttachment.message(text: inputText, attachments: attachments)
        var message = ChatMessage(role: .user, content: content.isEmpty
            ? "Please describe \(attachedImages.count == 1 ? "this image" : "these images")." : content)
        message.images = attachedImages
        // Return while an answer streams sends it once that's done, as in
        // the main window.
        if isStreaming, let id = selectedConversationID {
            generationService.sendNext(message, in: id)
            clearInput()
            return
        }
        guard aiManager.currentService != nil else {
            // Return did nothing at all, with no sign of why.
            sendNotice = "No AI backend is connected. Start Ollama or another local server, then try again."
            return
        }
        sendNotice = nil

        // Find or create the target conversation.
        var targetConversation: Conversation
        if let id = selectedConversationID, let existing = dataStore.conversations.first(where: { $0.id == id }) {
            targetConversation = existing
        } else {
            targetConversation = Conversation(toolType: .chat)
        }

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

    private func stopStreaming() {
        guard let id = selectedConversationID else { return }
        generationService.stop(conversationID: id)
    }

    private func clearInput() {
        inputText = ""
        attachedImages = []
        attachments = []
    }

    /// A message that was waiting, back in the field.
    private func takeBack(_ message: ChatMessage) {
        let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = ComposerAttachment.split(message.content)
        inputText = [parts.text, typed].filter { !$0.isEmpty }.joined(separator: "\n\n")
        attachments = parts.attachments + attachments
        attachedImages = Array((message.images + attachedImages).prefix(ChatMessage.maximumImages))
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
