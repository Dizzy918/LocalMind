//
//  Components.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import SwiftUI
#if canImport(AppKit)
import AppKit
import CryptoKit
#endif

// MARK: - Glass Card

struct GlassCard<Content: View>: View {
    let content: Content
    var padding: CGFloat = AppTheme.Spacing.lg
    
    init(padding: CGFloat = AppTheme.Spacing.lg, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    
    var body: some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius)
                            .stroke(AppTheme.Colors.border, lineWidth: 1)
                    }
            }
    }
}

// MARK: - Hover Icon Button

struct HoverIconButton: View {
    let systemName: String
    var size: CGFloat = 20
    var baseColor: Color = AppTheme.Colors.textTertiary
    var hoverColor: Color = AppTheme.Colors.textPrimary
    let helpText: String
    let action: () -> Void
    
    @State private var isHovering = false
    
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size))
                .foregroundStyle(isHovering ? hoverColor : baseColor)
                .padding(AppTheme.Spacing.xs)
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                        .fill(isHovering ? AppTheme.Colors.hover : Color.clear)
                }
                .scaleEffect(isHovering ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .help(helpText)
        // VoiceOver otherwise reads the symbol's name ("plus", "mic").
        .accessibilityLabel(helpText)
        .onHover { hovering in
            withAnimation(AppTheme.Animations.quick) {
                isHovering = hovering
            }
        }
    }
}

// MARK: - Gradient Button

struct GradientButton: View {
    let title: String
    let icon: String?
    let action: () -> Void
    var isCompact: Bool = false
    
    init(_ title: String, icon: String? = nil, isCompact: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.isCompact = isCompact
        self.action = action
    }
    
    @State private var isHovered = false
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: AppTheme.Spacing.sm) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: isCompact ? 12 : 14, weight: .semibold))
                }
                Text(title)
                    .font(isCompact ? AppTheme.Typography.caption : AppTheme.Typography.headline)
            }
            .foregroundStyle(AppTheme.Colors.onAccent)
            .padding(.horizontal, isCompact ? AppTheme.Spacing.md : AppTheme.Spacing.lg)
            .padding(.vertical, isCompact ? AppTheme.Spacing.sm : AppTheme.Spacing.md)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(AppTheme.Colors.accentGradient)
                    .shadow(AppTheme.Shadows.glow)
            }
            .scaleEffect(isHovered ? 1.02 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(AppTheme.Animations.quick) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Pulsing Dot (Streaming Indicator)

/// Animated by Core Animation, as the typing dots are. SwiftUI animates on
/// the main thread, going through the window's views for every frame, all
/// the while an answer is written.
struct PulsingDot: View {
    var color: Color = AppTheme.Colors.accentPrimary
    var size: CGFloat = 8
    /// With Reduce Motion on, the dot fades instead of growing and shrinking.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AnimatedDots(count: 1, size: size, gap: 0, color: color) { layer, _ in
            if !reduceMotion { layer.add(AnimatedDots.backAndForth("transform.scale", from: 0.8, to: 1.3, in: 0.8), forKey: "size") }
            layer.add(AnimatedDots.backAndForth("opacity", from: 0.5, to: 1, in: 0.8), forKey: "opacity")
        }
        .id(reduceMotion)
        .frame(width: size, height: size)
    }
}

/// Round dots in a row that Core Animation keeps moving.
private struct AnimatedDots: NSViewRepresentable {
    let count: Int
    let size: CGFloat
    let gap: CGFloat
    let color: Color
    /// Gives a dot, by its place, what moves it.
    let animate: (CALayer, Int) -> Void

    static func backAndForth(_ key: String, from: Double, to: Double, in duration: Double, after delay: Double = 0) -> CAAnimation {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.beginTime = delay == 0 ? 0 : CACurrentMediaTime() + delay
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
        return animation
    }

    final class DotsView: NSView {
        var color = NSColor.labelColor { didSet { paint() } }
        let dots: [CALayer]

        init(count: Int, size: CGFloat, gap: CGFloat) {
            dots = (0..<count).map { place in
                let dot = CALayer()
                dot.frame = CGRect(x: CGFloat(place) * (size + gap), y: 0, width: size, height: size)
                dot.cornerRadius = size / 2
                return dot
            }
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            for dot in dots { layer?.addSublayer(dot) }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for dot in dots { dot.backgroundColor = color.cgColor }
                CATransaction.commit()
            }
        }
    }

    func makeNSView(context: Context) -> DotsView {
        let view = DotsView(count: count, size: size, gap: gap)
        view.color = NSColor(color)
        for (place, dot) in view.dots.enumerated() { animate(dot, place) }
        return view
    }

    func updateNSView(_ view: DotsView, context: Context) { view.color = NSColor(color) }
}

// MARK: - Typing Indicator

struct TypingIndicator: View {
    /// With Reduce Motion on, the dots brighten in turn instead of bouncing.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AnimatedDots(count: 3, size: 6, gap: 4, color: AppTheme.Colors.textTertiary) { layer, place in
            layer.add(
                reduceMotion
                    ? AnimatedDots.backAndForth("opacity", from: 0.4, to: 1, in: 0.4, after: Double(place) * 0.15)
                    : AnimatedDots.backAndForth("transform.translation.y", from: 0, to: 4, in: 0.4, after: Double(place) * 0.15),
                forKey: "waiting"
            )
        }
        .id(reduceMotion)
        .frame(width: 26, height: 6)
    }
}

// MARK: - Animated Progress Ring

struct AnimatedProgressRing: View {
    let progress: Double  // 0.0 to 1.0
    var lineWidth: CGFloat = 8
    var size: CGFloat = 120
    var gradient: LinearGradient = AppTheme.Colors.accentGradient
    
    @State private var animatedProgress: Double = 0
    
    var body: some View {
        ZStack {
            // Background track
            Circle()
                .stroke(AppTheme.Colors.border, lineWidth: lineWidth)
            
            // Progress arc
            Circle()
                .trim(from: 0, to: animatedProgress)
                .stroke(
                    gradient,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(AppTheme.Animations.smooth, value: animatedProgress)
        }
        .frame(width: size, height: size)
        .onAppear {
            animatedProgress = progress
        }
        .onChange(of: progress) { _, newValue in
            animatedProgress = newValue
        }
    }
}

// MARK: - Message Bubble

struct MessageBubble: View {
    let message: ChatMessage
    let isStreaming: Bool
    var onPlay: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onEdit: ((String) -> Void)? = nil
    /// Asks again, for the same or with a wish.
    var onRegenerate: ((AnswerWish?) -> Void)? = nil
    /// The models offered for another try.
    var otherModels: [String] = []
    var onCompare: (() -> Void)? = nil
    var onSelectVariant: ((Int) -> Void)? = nil
    /// Asks the model to pick up an answer cut off at the length limit.
    var onContinue: (() -> Void)? = nil
    /// Asks again for an answer that failed.
    var onRetry: (() -> Void)? = nil
    /// Puts this message, quoted, in the message box.
    var onQuote: (() -> Void)? = nil
    /// Opens a new chat holding the conversation up to this answer.
    var onNewChatFromHere: (() -> Void)? = nil
    /// Opens a new automation that asks this again.
    var onAutomate: (() -> Void)? = nil
    nonisolated let shown: Shown

    init(
        message: ChatMessage,
        isStreaming: Bool = false,
        onPlay: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onEdit: ((String) -> Void)? = nil,
        onRegenerate: ((AnswerWish?) -> Void)? = nil,
        otherModels: [String] = [],
        onCompare: (() -> Void)? = nil,
        onSelectVariant: ((Int) -> Void)? = nil,
        onContinue: (() -> Void)? = nil,
        onRetry: (() -> Void)? = nil,
        onQuote: (() -> Void)? = nil,
        onNewChatFromHere: (() -> Void)? = nil,
        onAutomate: (() -> Void)? = nil
    ) {
        self.message = message
        self.isStreaming = isStreaming
        self.onPlay = onPlay
        self.onDelete = onDelete
        self.onEdit = onEdit
        self.onRegenerate = onRegenerate
        self.otherModels = otherModels
        self.onCompare = onCompare
        self.onSelectVariant = onSelectVariant
        self.onContinue = onContinue
        self.onRetry = onRetry
        self.onQuote = onQuote
        self.onNewChatFromHere = onNewChatFromHere
        self.onAutomate = onAutomate
        shown = Shown(message: message, isStreaming: isStreaming, models: otherModels, offered: [
            onPlay != nil, onDelete != nil, onEdit != nil, onRegenerate != nil, onCompare != nil, onSelectVariant != nil,
            onContinue != nil, onRetry != nil, onQuote != nil, onNewChatFromHere != nil, onAutomate != nil
        ])
    }

    private var isUser: Bool { message.role == .user }

    /// Without a pointer to bring them up, the buttons stay: hidden ones
    /// aren't there for VoiceOver either, so Regenerate, Edit and the rest
    /// were out of its reach.
    private var showsActions: Bool { isHovered || showCopied || usesVoiceOver || usesSwitchControl }

    private var actionBar: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            MessageActionButton(icon: showCopied ? "checkmark" : "doc.on.doc", label: showCopied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ConversationExport.copiedText(of: message), forType: .string)
                showCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    showCopied = false
                }
            }

            if onEdit != nil {
                MessageActionButton(icon: "pencil", label: isUser ? "Edit" : "Edit answer") {
                    beginEditing()
                    withAnimation(AppTheme.Animations.quick) {
                        isEditing = true
                    }
                }
            }

            if !isUser, !message.isFailureNotice, let toggleBookmark {
                let isKept = message.isBookmarked == true
                MessageActionButton(icon: isKept ? "bookmark.slash" : "bookmark", label: isKept ? "Remove Bookmark" : "Bookmark") {
                    toggleBookmark(message.id)
                }
            }

            if !isUser, let onPlay {
                MessageActionButton(icon: "speaker.wave.2", label: "Read aloud", action: onPlay)
            }

            if !isUser, let onRegenerate {
                MessageActionButton(icon: "arrow.clockwise", label: "Regenerate") { onRegenerate(nil) }
            }

            if !isUser, let onCompare {
                MessageActionButton(icon: "rectangle.split.2x1", label: "Compare models", action: onCompare)
            }

            if onDelete != nil {
                MessageActionButton(icon: "trash", label: "Delete") {
                    showDeleteConfirmation = true
                }
            }

            if isUser {
                if let onQuote {
                    MessageActionButton(icon: "text.quote", label: "Quote", action: onQuote)
                }
                MessageMoreMenu(help: "Remember it, or ask it on a schedule") { questionItems }
            } else {
                MessageMoreMenu { moreItems }
            }
        }
    }

    /// What an answer offers beyond the buttons. It was all in the right-click
    /// menu, and a right-click on the text, where everyone tries, brings up
    /// macOS's own menu for text instead.
    @ViewBuilder
    private var moreItems: some View {
        // For Mail, Pages or a web form, where Markdown shows as symbols.
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ConversationExport.plainText(of: message), forType: .string)
        } label: {
            Label("Copy as Plain Text", systemImage: "doc.plaintext")
        }
        if !isStreaming { SaveAnswerMenu(message: message) }

        if let openAsPage, !isStreaming, !message.isFailureNotice {
            Button { openAsPage(ConversationExport.visibleText(of: message)) } label: {
                Label("Edit Beside the Chat", systemImage: "rectangle.righthalf.inset.filled")
            }
        }
        if let makeFlashcards, !isStreaming, !message.isFailureNotice {
            Button {
                let text = ConversationExport.visibleText(of: message)
                makeFlashcards(ConversationExport.title(ofAnswer: text), text)
            } label: {
                Label("Make Flashcards", systemImage: "rectangle.on.rectangle.angled")
            }
        }
        if let showToDos, !isStreaming, !message.isFailureNotice {
            Button { showToDos(ConversationExport.visibleText(of: message)) } label: {
                Label("Add to Reminders…", systemImage: "checklist")
            }
        }
        if let makeSlides, !isStreaming, !message.isFailureNotice {
            Button {
                let text = ConversationExport.visibleText(of: message)
                makeSlides(ConversationExport.title(ofAnswer: text), text)
            } label: {
                Label("Make Slides", systemImage: "rectangle.on.rectangle")
            }
        }

        if !isStreaming, !message.isFailureNotice {
            SaveToNotesButton { ConversationExport.visibleText(of: message) }
            ProofreadTextButton { ConversationExport.visibleText(of: message) }
            TranslateTextButton { ConversationExport.visibleText(of: message) }
            MakePodcastButton {
                let text = ConversationExport.visibleText(of: message)
                return (ConversationExport.title(ofAnswer: text), text)
            }
            MakeMindMapButton {
                let text = ConversationExport.visibleText(of: message)
                return (ConversationExport.title(ofAnswer: text), text)
            }
        }

        if let onRegenerate, !message.isFailureNotice {
            RegenerateAsMenu(models: otherModels.filter { $0 != message.modelUsed }, regenerate: onRegenerate)
        }

        if let onQuote {
            Button(action: onQuote) {
                Label("Quote in Reply", systemImage: "text.quote")
            }
        }

        if let onNewChatFromHere {
            Button(action: onNewChatFromHere) {
                Label("New Chat from Here", systemImage: "arrow.triangle.branch")
            }
        }
    }

    /// The same for a message of one's own.
    @ViewBuilder
    private var questionItems: some View {
        RememberMenuItem(message: message)
        if let onAutomate {
            Button(action: onAutomate) {
                Label("Run on a Schedule…", systemImage: "clock.badge")
            }
        }
    }

    /// The typed text into the editor; the files wait beside it.
    private func beginEditing() {
        // Typing goes straight into it, once it's there.
        Task { isEditorFocused = true }
        // A stopped answer's "[Generation stopped]" isn't the answer's text.
        let parts = ComposerAttachment.split(message.forModel.content)
        editingText = parts.text
        editingAttachments = parts.attachments
    }
    @State private var isHovered = false
    @State private var wasHovered = false
    @State private var showCopied = false
    @State private var isEditing = false
    @State private var editingText = ""
    @FocusState private var isEditorFocused: Bool
    /// The message's files while it's edited: kept out of the text field,
    /// where they were pages of fenced text to scroll past.
    @State private var editingAttachments: [ComposerAttachment] = []
    @State private var showDeleteConfirmation = false
    @Environment(\.toggleBookmark) private var toggleBookmark
    @Environment(\.openAsPage) private var openAsPage
    @Environment(\.makeFlashcards) private var makeFlashcards
    @Environment(\.makeSlides) private var makeSlides
    @Environment(\.showToDos) private var showToDos
    @Environment(\.messageTextSize) private var textSize
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var usesSwitchControl

    var body: some View {
        MessageLine(isUser: isUser) {
            if !isUser {
                Image(systemName: "sparkles")
                    .accessibilityHidden(true)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .frame(width: 28, height: 28)
                    .background {
                        Circle()
                            .fill(AppTheme.Colors.accentPrimary.opacity(0.12))
                    }
            }

            VStack(alignment: isUser ? .trailing : .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if isUser {
                        Text("You")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    } else {
                        // Attribution: the agent persona that answered, when one
                        // did, plus the model — so multi-agent chats stay legible.
                        Text(assistantLabel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Colors.textPrimary)

                        if let model = message.modelUsed {
                            Text(model)
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                                .lineLimit(1)
                                .help("Answered by \(model)")
                        }

                        if let tps = message.tokensPerSecond {
                            Text(String(format: "%.1f tok/s", tps))
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                                .help(throughputTooltip)
                        }
                    }

                    if isStreaming && !isUser {
                        PulsingDot(size: 6)
                    }

                    if message.isBookmarked == true {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .help("In File → Bookmarks")
                            .accessibilityLabel("Bookmarked")
                    }

                    if !isUser, let onSelectVariant, (message.variants?.count ?? 0) > 1 {
                        variantNavigator(onSelect: onSelectVariant)
                    }

                    // When it was sent, shown with the actions on hover so a
                    // long chat isn't lined with times.
                    if !isStreaming {
                        Text(Self.timeLabel(for: message.timestamp))
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .help(message.timestamp.formatted(date: .complete, time: .shortened))
                            .opacity(isHovered ? 1 : 0)
                            .accessibilityHidden(!isHovered)
                    }
                }

                // The model's chain-of-thought, collapsed by default. While the
                // model is still thinking (streaming, no answer yet) the label
                // pulses "Thinking…" so the wait is visibly productive.
                if !isUser, let reasoning = message.reasoning, !reasoning.isEmpty {
                    ReasoningDisclosure(
                        reasoning: reasoning,
                        isThinking: isStreaming && message.content.isEmpty
                    )
                }

                // Message content
                VStack(alignment: isUser ? .trailing : .leading, spacing: AppTheme.Spacing.sm) {
                    if !message.images.isEmpty { pictures }

                    if let fileName = message.attachedFileName {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            Image(systemName: "doc.richtext")
                                .accessibilityHidden(true)
                                .font(.system(size: 14))
                                .foregroundStyle(AppTheme.Colors.accentPrimary)
                                .frame(width: 28, height: 28)
                                .background(AppTheme.Colors.accentPrimary.opacity(0.12))
                                .cornerRadius(6)
                            Text(fileName)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.Colors.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, AppTheme.Spacing.sm)
                        .background(AppTheme.Colors.backgroundSecondary.opacity(0.6))
                        .cornerRadius(AppTheme.Dimensions.cornerRadiusSmall)
                    }

                    if isEditing {
                        VStack(alignment: .trailing, spacing: AppTheme.Spacing.sm) {
                            TextField("Edit message", text: $editingText, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(MessageMarkdownView.bodyFont(textSize))
                                .foregroundStyle(AppTheme.Colors.textPrimary)
                                .lineLimit(1...10)
                                .focused($isEditorFocused)
                                .onChange(of: isEditorFocused) {
                                    // All of it was selected, so correcting a
                                    // word began by losing the message.
                                    if isEditorFocused { Task { await PromptBlanks.moveCursorToEnd() } }
                                }
                                .onKeyPress(.escape) {
                                    cancelEditing()
                                    return .handled
                                }
                                // ⌘Return saves; Return alone is the field's.
                                .onKeyPress(keys: [.return]) { press in
                                    guard press.modifiers.contains(.command) else { return .ignored }
                                    saveEdit()
                                    return .handled
                                }
                                .padding(AppTheme.Spacing.sm)
                                .background {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(AppTheme.Colors.backgroundTertiary)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(AppTheme.Colors.accentPrimary.opacity(0.4), lineWidth: 1)
                                        }
                                }

                            ForEach(editingAttachments) { attachment in
                                HStack(alignment: .top, spacing: AppTheme.Spacing.xs) {
                                    AttachmentBlockView(name: attachment.name, text: attachment.text)
                                    Button {
                                        editingAttachments.removeAll { $0.id == attachment.id }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(AppTheme.Colors.textTertiary)
                                    }
                                    .buttonStyle(.roomy)
                                    .padding(.top, AppTheme.Spacing.sm)
                                    .help("Leave \(attachment.name) out")
                                    .accessibilityLabel("Remove \(attachment.name)")
                                }
                            }

                            HStack(spacing: AppTheme.Spacing.xs) {
                                MessageActionButton(icon: "xmark", label: "Cancel", action: cancelEditing)
                                    .help("Cancel (Esc)")

                                // An edited answer is kept as it's written;
                                // an edited question is asked again.
                                MessageActionButton(icon: "checkmark", label: isUser ? "Save & Regenerate" : "Save", action: saveEdit)
                                    .help("Save (⌘↩)")
                            }
                        }
                    } else {
                        MessageMarkdownView(text: displayContent(for: message))
                            .environment(\.isTextArriving, isStreaming)
                            .environment(\.citedSources, isUser ? [] : message.sources ?? [])
                    }
                }
                .padding(isUser ? AppTheme.Spacing.md : 0)
                .background {
                    if isUser && !isEditing {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                            .fill(AppTheme.Colors.accentPrimary.opacity(0.12))
                    }
                }

                if isUser, !isEditing { RememberRow(message: message) }

                // A truncated answer otherwise reads as a finished one.
                if !isUser, message.stoppedAtLengthLimit == true {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        Label("Cut off at the response length limit — raise it in Settings → Chat → Generation Parameters, or ask the model to continue.", systemImage: "scissors")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let onContinue {
                            Button(action: onContinue) {
                                Label("Continue", systemImage: "arrow.forward")
                            }
                            .controlSize(.small)
                            .help("Ask the model to carry on from where it stopped")
                        }
                    }
                }

                // Stopped by hand: carrying on is a click, as at the limit.
                if !isUser, message.wasStopped, message.stoppedAtLengthLimit != true, let onContinue {
                    Button(action: onContinue) {
                        Label("Continue", systemImage: "arrow.forward")
                    }
                    .controlSize(.small)
                    .help("Ask the model to carry on from where it stopped")
                }

                if !isUser, let onRetry {
                    Button(action: onRetry) {
                        Label("Try Again", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("Ask for this answer again")
                }

                // What the model ran to produce this answer. Sits below the
                // text because it's provenance for the answer above it —
                // and because the app can launch real tools on the user's
                // machine, this record has to outlive the session.
                if !isUser, let toolRuns = message.toolRuns, !toolRuns.isEmpty {
                    ToolRunTranscript(runs: toolRuns)
                }

                if !isUser, !isStreaming, let figures = message.figures, !figures.isEmpty {
                    FiguresRow(figures: figures)
                }

                // RAG citations — which documents grounded this answer.
                if !isUser, let sources = message.sources, !sources.isEmpty {
                    SourcesRow(sources: sources, answer: message.content)
                }

                // Action bar — always laid out when not editing so hovering
                // can't change the row's height. A height change moves content
                // under the cursor, which re-triggers onHover and relayout in a
                // loop (the up/down jitter when the pointer is over the message
                // but not on a button). Visibility is opacity + hit-testing only.
                if !isEditing {
                    ZStack {
                        // As high as the buttons, which are only made once the
                        // pointer has been here: a dozen of them under each
                        // message took longer to lay out than the messages.
                        // Then they stay, for a menu of theirs that's open.
                        MessageActionLabel(icon: "doc.on.doc", label: "Copy", isHovered: false)
                            .hidden()
                            .accessibilityHidden(true)
                        if showsActions || wasHovered {
                            // Symbols alone where the words don't fit: in a narrow
                            // window "Compare models" broke into three lines.
                            ViewThatFits(in: .horizontal) {
                                actionBar
                                actionBar.environment(\.showsActionLabels, false)
                            }
                            .opacity(showsActions ? 1 : 0)
                            .allowsHitTesting(showsActions)
                        }
                    }
                }
            }
        }
        // The full row rect must count as hoverable — without this, hover only
        // tracks rendered pixels, so crossing the transparent gap between the
        // message text and the action bar dropped the hover and faded the bar
        // out from under the cursor before it could be clicked.
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { wasHovered = true }
            withAnimation(AppTheme.Animations.quick) { isHovered = hovering }
        }
        .contextMenu {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ConversationExport.copiedText(of: message), forType: .string)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }

            if !isUser {
                moreItems
            } else {
                if let onQuote {
                    Button(action: onQuote) {
                        Label("Quote in Reply", systemImage: "text.quote")
                    }
                }
                questionItems
            }

            if onEdit != nil {
                Button {
                    beginEditing()
                    isEditing = true
                } label: {
                    Label(isUser ? "Edit" : "Edit Answer", systemImage: "pencil")
                }
            }

            if !isUser, let onRegenerate {
                Button { onRegenerate(nil) } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
            }

            if !isUser, let onCompare {
                Button(action: onCompare) {
                    Label("Compare with another model…", systemImage: "rectangle.split.2x1")
                }
            }

            if !isUser, let onPlay {
                Button(action: onPlay) {
                    Label("Read aloud", systemImage: "speaker.wave.2")
                }
            }

            if onDelete != nil {
                Divider()
                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .alert("Delete this message?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                onDelete?()
            }
        } message: {
            Text("Edit → Undo brings it back.")
        }
    }

    private func cancelEditing() {
        withAnimation(AppTheme.Animations.quick) { isEditing = false }
    }

    private func saveEdit() {
        let edited = ComposerAttachment.message(text: editingText, attachments: editingAttachments)
        guard !edited.isEmpty else { return }
        withAnimation(AppTheme.Animations.quick) { isEditing = false }
        onEdit?(edited)
    }

    /// Spells out where the throughput number came from. When the backend
    /// reported real token counts we say so (and show them); otherwise the
    /// figure rests on TokenEstimator's heuristic and shouldn't be presented
    /// as if it were measured.
    private var throughputTooltip: String {
        var parts: [String] = []
        if let seconds = message.generationSeconds {
            parts.append(String(format: "Generated in %.1fs", seconds))
        }
        if let completion = message.completionTokens {
            if let prompt = message.promptTokens {
                parts.append("\(completion) tokens out, \(prompt) in — counted by the model server")
            } else {
                parts.append("\(completion) tokens, counted by the model server")
            }
        } else {
            parts.append("Token count estimated — this backend doesn't report usage")
        }
        return parts.joined(separator: "\n")
    }

    /// "14:05" today, "3 Mar, 14:05" on another day, with the year when
    /// it isn't this one.
    nonisolated static func timeLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// "LocalMind" by default; "🔎 Researcher" when an agent answered.
    private var assistantLabel: String {
        ConversationExport.speaker(for: message)
    }

    private func displayContent(for message: ChatMessage) -> String {
        let text = ConversationExport.visibleText(of: message)
        if message.role == .assistant, let sources = message.sources {
            return CitationLinks.linking(text, count: sources.count)
        }
        return text.isEmpty && message.attachedFileName != nil ? "Analyze this file" : text
    }

    /// ‹ i/n › navigator to flip between alternative generations of this turn.
    private func variantNavigator(onSelect: @escaping (Int) -> Void) -> some View {
        let count = message.variants?.count ?? 0
        let active = message.activeVariantIndex ?? 0
        return HStack(spacing: 4) {
            Button { onSelect(active - 1) } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.roomy)
            .disabled(active <= 0)
            .accessibilityLabel("Previous version")

            Text("\(active + 1)/\(count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))

            Button { onSelect(active + 1) } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.roomy)
            .disabled(active >= count - 1)
            .accessibilityLabel("Next version")
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(AppTheme.Colors.textTertiary)
        .help("Switch between regenerated versions")
    }

    private var pictures: some View {
        PictureRow(images: message.images, id: message.id, label: "Attached image")
    }
}

/// Pictures in a chat: one large, several smaller and side by side.
struct PictureRow: View {
    let images: [Data]
    /// The message or tool run they're from.
    let id: UUID
    let label: String

    var body: some View {
        let side: CGFloat = images.count == 1 ? 300 : 160
        WrappingRow(spacing: AppTheme.Spacing.sm) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                if let image = DecodedImageCache.shared.image(for: data, messageID: id, index: index) {
                    // Sized here: the row gives each its own size, and a
                    // picture's own is that of the file.
                    let scale = min(side / max(image.size.width, 1), side / max(image.size.height, 1), 1)
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall))
                        .accessibilityLabel(images.count == 1 ? label : "\(label), \(index + 1) of \(images.count)")
                        .contextMenu { PictureActions(data: data, image: image) }
                        .onTapGesture(count: 2) { PictureActions.open(data) }
                        .help("Double-click to open it larger")
                }
            }
        }
    }

    static func fileExtension(of data: Data) -> String {
        let type = ModelImage.mimeType(of: data).dropFirst("image/".count)
        return type == "jpeg" ? "jpg" : String(type)
    }
}

/// What a picture's right-click menu offers.
struct PictureActions: View {
    let data: Data
    let image: NSImage
    var name = "Picture"

    var body: some View {
        Button("Open") { Self.open(data, name: name) }
        Button("Copy Image") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
        Button("Save As…") {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(name).\(PictureRow.fileExtension(of: data))"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try data.write(to: url) } catch { NSAlert(error: error).runModal() }
        }
    }

    /// In Preview, or whatever opens pictures: at 300 points across, a
    /// screenshot's text can't be read.
    static func open(_ data: Data, name: String = "Picture") {
        // The same picture opens the same file again.
        let mark = String(SHA256.hash(data: data).description.suffix(8))
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name) \(mark).\(PictureRow.fileExtension(of: data))")
        guard (try? data.write(to: file)) != nil else { return }
        NSWorkspace.shared.open(file)
    }
}

/// A row that carries on below when it runs out of width. An answer's tool
/// and source chips sat in one line, so with more than a few each was squeezed
/// to a couple of letters.
nonisolated struct WrappingRow: Layout {
    var spacing: CGFloat = 6

    /// Which items go on each line, given their widths.
    static func lines(widths: [CGFloat], available: CGFloat, spacing: CGFloat) -> [[Int]] {
        var lines: [[Int]] = []
        var used: CGFloat = 0
        for (index, width) in widths.enumerated() {
            // Half a point of slack: the row is laid out in the width it asked
            // for, which can come back rounded.
            if !lines.isEmpty, used + spacing + width <= available + 0.5 {
                lines[lines.count - 1].append(index)
                used += spacing + width
            } else {
                lines.append([index])
                used = width
            }
        }
        return lines
    }

    /// Each item's frame, and the size of them all.
    private func arrange(_ subviews: Subviews, in available: CGFloat) -> (frames: [CGRect], size: CGSize) {
        // One wider than the row gets the row's width and shortens its text.
        let sizes = subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard ideal.width > available else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: available, height: nil))
        }
        var frames = [CGRect](repeating: .zero, count: sizes.count)
        var total = CGSize.zero
        for line in Self.lines(widths: sizes.map(\.width), available: available, spacing: spacing) {
            let height = line.map { sizes[$0].height }.max() ?? 0
            let top = total.height == 0 ? 0 : total.height + spacing
            var left: CGFloat = 0
            for index in line {
                let size = sizes[index]
                frames[index] = CGRect(x: left, y: top + (height - size.height) / 2, width: size.width, height: size.height)
                left += size.width + spacing
            }
            total.width = max(total.width, left - spacing)
            total.height = top + height
        }
        return (frames, total)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, in: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, in: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }
}

/// The tools an answer ran, collapsed to a row of chips. Expanding one shows
/// exactly what was sent and what came back — the app runs real executables
/// outside a sandbox, so "what did it just do on my Mac?" has to be
/// answerable from the conversation itself, not only the session-scoped
/// audit log in Settings.
struct ToolRunTranscript: View {
    let runs: [ToolRun]

    @State private var expandedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            WrappingRow(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver")
                    .accessibilityHidden(true)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.Colors.textTertiary)

                ForEach(runs) { run in
                    ToolRunChip(run: run, isExpanded: expandedID == run.id) {
                        withAnimation(AppTheme.Animations.quick) {
                            expandedID = expandedID == run.id ? nil : run.id
                        }
                    }
                }
            }

            // What it was asked to show is shown, without a click.
            ForEach(runs.filter { $0.pictures != nil }) { run in
                PictureRow(images: run.pictures ?? [], id: run.id, label: "Picture from \(MCPService.displayName(ofTool: run.name))")
            }

            if let expandedID, let run = runs.first(where: { $0.id == expandedID }) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ToolRunDetail(label: "Sent", text: run.formattedArguments)
                    ToolRunDetail(label: run.isError ? "Failed" : "Returned", text: run.result)
                }
                .padding(AppTheme.Spacing.sm)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AppTheme.Colors.backgroundSecondary.opacity(0.6))
                }
            }
        }
    }

}

/// Scrolling content that takes the height it needs, up to a limit. With only
/// a `maxHeight` a scroll view takes what it's given: two in a row shared the
/// room equally, whatever was in them, and the menu bar panel kept the height
/// of its quick actions and showed three lines of a long answer.
struct FittingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
        }
        .frame(height: min(contentHeight, maxHeight))
    }
}

/// What went to a tool, or came back.
private struct ToolRunDetail: View {
    let label: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textTertiary)
            FittingScrollView(maxHeight: 150) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }
}

/// One tool's chip. Split out of `ToolRunTranscript` because the inline
/// expression tripped the type-checker's time limit.
private struct ToolRunChip: View {
    let run: ToolRun
    let isExpanded: Bool
    let onTap: () -> Void

    private var tint: Color {
        run.isError ? AppTheme.Colors.statusOffline : AppTheme.Colors.textSecondary
    }

    private var duration: String? {
        guard let seconds = run.seconds else { return nil }
        return seconds < 1
            ? "\(Int((seconds * 1000).rounded()))ms"
            : String(format: "%.1fs", seconds)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                if run.isError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8))
                }
                Text(MCPService.displayName(ofTool: run.name))
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                if let duration {
                    Text(duration)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 7, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(chipBackground))
            .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
        .help(run.isError
              ? "This tool call failed — click for details"
              : "Click to see what was sent and returned")
    }

    private var chipBackground: Color {
        run.isError
            ? AppTheme.Colors.statusOffline.opacity(0.14)
            : AppTheme.Colors.backgroundSecondary
    }
}

/// Collapsed view of a thinking model's reasoning (<think> content).
struct ReasoningDisclosure: View {
    @Environment(\.messageTextSize) private var textSize
    let reasoning: String
    let isThinking: Bool

    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Button {
                withAnimation(AppTheme.Animations.quick) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("💭")
                        .font(.system(size: 10))
                    Text(isThinking ? "Thinking…" : "Reasoning")
                        .font(.system(size: 11, weight: .medium))
                    if isThinking {
                        PulsingDot(size: 5)
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.roomy)
            .help(isExpanded ? "Hide the model's chain of thought" : "Show the model's chain of thought")

            if isExpanded {
                ScrollView {
                    Text(reasoning)
                        .font(.system(size: MessageTextSize.scaled(11, to: textSize)))
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 180)
                .padding(AppTheme.Spacing.sm)
                .background {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AppTheme.Colors.backgroundSecondary.opacity(0.6))
                }
            }
        }
    }
}

private nonisolated struct ShowsActionLabelsKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Whether the buttons under a message carry their names, or only their
    /// symbols.
    nonisolated var showsActionLabels: Bool {
        get { self[ShowsActionLabelsKey.self] }
        set { self[ShowsActionLabelsKey.self] = newValue }
    }
}

struct MessageActionButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    @Environment(\.showsActionLabels) private var showsLabel
    @State private var isHovered = false

    var body: some View {
        if showsLabel { button } else { button.help(label) }
    }

    private var button: some View {
        Button(action: action) {
            MessageActionLabel(icon: icon, label: label, isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .onHover { h in withAnimation(AppTheme.Animations.quick) { isHovered = h } }
    }
}

/// How a button under a message looks.
private struct MessageActionLabel: View {
    let icon: String
    let label: String
    let isHovered: Bool

    @Environment(\.showsActionLabels) private var showsLabel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11))
                // Three dots are lower than any other symbol.
                .frame(minHeight: 13)
            if showsLabel {
                Text(label)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(isHovered ? AppTheme.Colors.textPrimary : AppTheme.Colors.textTertiary)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundTertiary)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppTheme.Colors.border, lineWidth: 0.5)
                }
        }
        .contentShape(Rectangle())
    }
}

/// A picture of who's talking and what they say, or what the user said at
/// the other side, with some room left opposite.
///
/// An `HStack` with a `Spacer` first tries how narrow and how wide the words
/// could be, which laid out every table and code block three times.
private nonisolated struct MessageLine: Layout {
    let isUser: Bool
    private static let gap: CGFloat = 12, picture: CGFloat = 28, room: CGFloat = 80

    private func words(in width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: max(40, width - Self.room - Self.gap - (isUser ? 0 : Self.picture + Self.gap)), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let words = subviews.last else { return .zero }
        let width = proposal.width.map { $0.isFinite ? $0 : 720 } ?? 720
        return CGSize(width: width, height: max(words.sizeThatFits(self.words(in: width)).height, isUser ? 0 : Self.picture))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let words = subviews.last else { return }
        if isUser {
            words.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: self.words(in: bounds.width))
        } else {
            subviews.first?.place(at: bounds.origin, proposal: .unspecified)
            words.place(at: CGPoint(x: bounds.minX + Self.picture + Self.gap, y: bounds.minY), proposal: self.words(in: bounds.width))
        }
    }
}

/// A message is only drawn again when something it shows has changed. Each
/// letter typed and each word of an answer arriving drew all of them.
extension MessageBubble: Equatable {
    nonisolated static func == (old: MessageBubble, new: MessageBubble) -> Bool {
        old.shown.isStreaming == new.shown.isStreaming && old.shown.offered == new.shown.offered
            && old.shown.models == new.shown.models && old.shown.message.looksLike(new.shown.message)
    }

    /// What tells one drawing of a message from the next.
    nonisolated struct Shown: Sendable {
        let message: ChatMessage
        let isStreaming: Bool
        let models: [String]
        /// Which actions there are. What each does goes by the message.
        let offered: [Bool]
    }
}

/// The last button under an answer, with the rest of what can be done.
struct MessageMoreMenu<Items: View>: View {
    var help = "Save, quote, regenerate differently, and more"
    @ViewBuilder let items: Items
    @State private var isHovered = false

    var body: some View {
        Menu {
            items
        } label: {
            MessageActionLabel(icon: "ellipsis", label: "More", isHovered: isHovered)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel("More")
        .onHover { h in withAnimation(AppTheme.Animations.quick) { isHovered = h } }
    }
}

// MARK: - Status Badge

struct StatusBadge: View {
    let backend: AIBackend
    let statusMessage: String
    var modelName: String? = nil
    var isCompact: Bool = false

    // Hover peeks the details bubble; a click pins it open (so it survives
    // moving the cursor away). Dismiss by clicking the dot again or outside.
    @State private var showingDetails = false
    @State private var isPinned = false
    @State private var hoverCloseTask: Task<Void, Never>?

    private var isConnected: Bool {
        switch backend {
        case .appleFoundationModels, .ollama, .openAICompatible:
            return true
        case .none:
            return false
        }
    }

    private var statusColor: Color {
        isConnected ? AppTheme.Colors.statusOnline : AppTheme.Colors.statusOffline
    }

    var body: some View {
        // Just a dot — all the detail lives in the popover on hover/click.
        Circle()
            .fill(statusColor)
            .frame(width: 9, height: 9)
            .overlay {
                // Soft halo so the small dot reads as an affordance and gives
                // a comfortable hover/click target.
                Circle()
                    .stroke(statusColor.opacity(0.25), lineWidth: 5)
            }
            .frame(width: 22, height: 22)        // generous hit area
            .contentShape(Circle())
            .onTapGesture {
                isPinned.toggle()
                showingDetails = isPinned
            }
            .onHover { hovering in
                hoverCloseTask?.cancel()
                if hovering {
                    showingDetails = true
                } else if !isPinned {
                    // Small grace period so flicking past the dot doesn't
                    // instantly dismiss, and so you can move onto the popover.
                    hoverCloseTask = Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        if !Task.isCancelled, !isPinned {
                            showingDetails = false
                        }
                    }
                }
            }
            .popover(isPresented: $showingDetails, arrowEdge: .top) {
                detailsPopover
            }
            .onChange(of: showingDetails) { _, shown in
                // Outside-click / Esc dismissal also clears the pin.
                if !shown { isPinned = false }
            }
            .help(isConnected ? "Connected — click for details" : "Not connected — click for details")
            .accessibilityElement()
            .accessibilityLabel("AI backend")
            .accessibilityValue(isConnected ? "Connected" : "Not connected")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                isPinned.toggle()
                showingDetails = isPinned
            }
    }

    private var detailsPopover: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(isConnected ? "Connected" : "Not connected")
                    .font(.headline)
            }

            if isConnected {
                Divider()
                detailRow(icon: backend.icon, label: "Backend", value: backend.rawValue)
                if let modelName, !modelName.isEmpty {
                    detailRow(icon: "cpu", label: "Model", value: modelName)
                }
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isConnected { OpenModelAppButtons() }
        }
        .padding(AppTheme.Spacing.md)
        .frame(width: 240, alignment: .leading)
    }

    private func detailRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Tool Button (Sidebar)

struct ToolButton: View {
    let icon: String
    let displayName: String
    let isSelected: Bool
    var isCompact: Bool = false
    /// Chats under it with an answer not looked at yet.
    var unread: Int = 0
    let action: () -> Void
    
    @State private var isHovered = false
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: isCompact ? 0 : AppTheme.Spacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(
                        isSelected ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary
                    )
                    .frame(width: 28, height: 28)
                
                if !isCompact {
                    Text(displayName)
                        .font(AppTheme.Typography.headline)
                        .foregroundStyle(
                            isSelected ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary
                        )
                        .lineLimit(1)
                    
                    Spacer()
                    if unread > 0 { UnreadDot() }
                }
            }
            .overlay(alignment: .topTrailing) {
                if isCompact, unread > 0 { UnreadDot() }
            }
            .padding(.horizontal, isCompact ? AppTheme.Spacing.xs : AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(
                        isSelected
                            ? AppTheme.Colors.accentPrimary.opacity(0.12)
                            : (isHovered ? AppTheme.Colors.hoverSubtle : Color.clear)
                    )
            }
            .help(isCompact ? displayName : "")
            // Whole row is the tap target, including the trailing empty space.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Collapsed, the row is only an icon: VoiceOver would read the
        // symbol's name instead of the tool's.
        .accessibilityLabel(displayName)
        .accessibilityValue(UnreadDot.spoken(unread) ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            withAnimation(AppTheme.Animations.quick) {
                isHovered = hovering
            }
        }
    }
}

/// Marks a section of the sidebar with an unread answer in it: one that came
/// in a project went unseen until the project happened to be opened.
struct UnreadDot: View {
    var body: some View {
        Circle()
            .fill(AppTheme.Colors.accentPrimary)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }

    nonisolated static func spoken(_ count: Int) -> String? {
        count == 0 ? nil : count == 1 ? "1 new reply" : "\(count) new replies"
    }
}

// MARK: - Conversation Row

struct ConversationRow: View {
    let conversation: Conversation
    let isSelected: Bool
    var isCompact: Bool = false
    /// A background generation is streaming into this conversation right now.
    var isGeneratingResponse: Bool = false
    /// A generation finished here while the user was in another conversation.
    var hasUnseenReply: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: isCompact ? 0 : AppTheme.Spacing.md) {
                let isGenerating = conversation.title == "New Conversation" && conversation.emoji == nil
                
                // Display emoji icon for the conversation or a spinner if generating
                if isGenerating {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .frame(width: 22, height: 22)
                } else {
                    Text(conversation.displayEmoji)
                        .font(.system(size: 14))
                        .frame(width: 22, height: 22)
                }
                
                if !isCompact {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        HStack(spacing: 4) {
                            if conversation.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                                    .rotationEffect(.degrees(45))
                            }
                            if conversation.isTemporary {
                                Image(systemName: "hourglass")
                                    .font(.system(size: 10))
                                    .foregroundStyle(AppTheme.Colors.textTertiary)
                                    .help("Temporary: gone when you quit LocalMind")
                            }
                            Text(isGenerating ? "Generating..." : conversation.title)
                                .font(AppTheme.Typography.callout)
                                .foregroundStyle(
                                    isSelected ? AppTheme.Colors.textPrimary : (isGenerating ? AppTheme.Colors.textTertiary : AppTheme.Colors.textSecondary)
                                )
                                .lineLimit(1)
                        }

                        Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if isGeneratingResponse {
                        PulsingDot(size: 6)
                            .help("Generating a response…")
                    } else if hasUnseenReply {
                        Circle()
                            .fill(AppTheme.Colors.accentPrimary)
                            .frame(width: 7, height: 7)
                            .help("New reply ready")
                    }
                }
            }
            .padding(.horizontal, isCompact ? AppTheme.Spacing.xs : AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(
                        isSelected
                            ? AppTheme.Colors.accentPrimary.opacity(0.1)
                            : (isHovered ? AppTheme.Colors.hoverSubtle : Color.clear)
                    )
            }
            // The whole title, which a narrow sidebar cuts short, as tabs show it.
            .help(conversation.title)
            // Make the whole row — including the empty space to the right of
            // the title — a single tap target, not just the text/emoji glyphs.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // VoiceOver read the emoji, the title and the date, and nothing of
        // the pin, the answer coming in or the unread dot.
        .accessibilityLabel(conversation.isTemporary ? "\(conversation.title), temporary" : conversation.title)
        .accessibilityValue(Self.accessibilityState(
            isPinned: conversation.isPinned,
            isAnswering: isGeneratingResponse,
            hasUnseenReply: hasUnseenReply,
            lastActive: conversation.updatedAt.formatted(.relative(presentation: .named))
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            withAnimation(AppTheme.Animations.quick) {
                isHovered = hovering
            }
        }
    }

    /// What VoiceOver says after a chat's title: "pinned, new reply, 2 hours ago".
    nonisolated static func accessibilityState(isPinned: Bool, isAnswering: Bool,
                                               hasUnseenReply: Bool, lastActive: String) -> String {
        var parts: [String] = []
        if isPinned { parts.append("pinned") }
        if isAnswering {
            parts.append("answering")
        } else if hasUnseenReply {
            parts.append("new reply")
        }
        parts.append(lastActive)
        return parts.joined(separator: ", ")
    }
}

// MARK: - Suggestion Chip

struct SuggestionChip: View {
    let icon: String
    let text: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .accessibilityHidden(true)

                Text(text)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(isHovered ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 7)
            .background {
                Capsule()
                    .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary)
                    .overlay { Capsule().stroke(AppTheme.Colors.border, lineWidth: 1) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(AppTheme.Animations.quick) { isHovered = h }
        }
    }
}

// MARK: - Audio Level Indicator

struct AudioLevelIndicator: View {
    let level: Float

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                let barHeight = CGFloat(4 + Int(CGFloat(level) * 12) * (i % 3 == 1 ? 1 : (i % 2 == 0 ? 1 : 1)))
                    + CGFloat.random(in: 0...CGFloat(level) * 6)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.red.opacity(0.8))
                    .frame(width: 2, height: max(3, barHeight))
                    .animation(.easeInOut(duration: 0.1), value: level)
            }
        }
        .frame(height: 16)
    }
}

// MARK: - Empty State View

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    
    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(AppTheme.Colors.textTertiary)
            
            VStack(spacing: AppTheme.Spacing.sm) {
                Text(title)
                    .font(AppTheme.Typography.title2)
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                
                Text(subtitle)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
        }
        .padding(AppTheme.Spacing.xxxl)
    }
}
