import SwiftUI
import UniformTypeIdentifiers

/// The Podcasts window: made from a subject, listened to and saved.
struct PodcastsView: View {
    static let windowID = "podcasts"

    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var maker = PodcastMaker.shared
    @State private var player = PodcastPlayer.shared
    @State private var openID: UUID?
    @State private var topic = ""
    @State private var pendingDeletion: Podcast?
    @AppStorage("podcastMinutes") private var minutes = 2
    @FocusState private var isTopicFocused: Bool

    private var podcasts: [Podcast] { dataStore.podcastsForActiveProfile }
    private var opened: Podcast? { podcasts.first { $0.id == openID } }

    var body: some View {
        VStack(spacing: 0) {
            if let opened {
                PodcastPage(podcast: opened, player: player, back: { openID = nil }) { pendingDeletion = opened }
                    .id(opened.id)
            } else {
                all
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear {
            if player.isPlaying { openID = player.podcast?.id }
            if let chosen = maker.chosenID { openID = chosen }
            maker.chosenID = nil
            makeWanted()
        }
        .onChange(of: maker.chosenID) {
            guard let chosen = maker.chosenID else { return }
            openID = chosen
            maker.chosenID = nil
        }
        .onChange(of: maker.wanted?.title) { makeWanted() }
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            isTopicFocused = true
        }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { podcast in
            Button("Delete", role: .destructive) {
                if player.podcast?.id == podcast.id { player.close() }
                if openID == podcast.id { openID = nil }
                dataStore.deletePodcast(podcast)
            }
        } message: { _ in
            Text("What’s said in it and its sound are gone for good.")
        }
    }

    private var all: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("A podcast about…", text: $topic, prompt: Text("A podcast about… (why we sleep, how tides work)"))
                    .textFieldStyle(.roundedBorder)
                    .focused($isTopicFocused)
                    .onSubmit(make)
                Picker("Length", selection: $minutes) {
                    ForEach(PodcastWriting.lengths, id: \.minutes) { Text("\($0.minutes) min").tag($0.minutes) }
                }
                .labelsHidden()
                .fixedSize()
                .help("About how long it should be")
                Button("Make", action: make)
                    .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty || maker.making != nil)
            }
            if let making = maker.making {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(maker.lineCount == 0 ? "Writing about \u{201C}\(making)\u{201D}…" : "\(maker.lineCount) line\(maker.lineCount == 1 ? "" : "s") written…")
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Stop") { maker.stop() }.controlSize(.small)
                }
                .font(AppTheme.Typography.callout)
            }
            if let failure = maker.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.statusWarning)
            }
            if podcasts.isEmpty {
                ContentUnavailableView(
                    "Something to listen to", systemImage: "headphones",
                    description: Text("Two voices talk a subject through. Name one above, or choose Make a Podcast in an answer’s More menu or a document’s.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: AppTheme.Spacing.xs) {
                        ForEach(podcasts) { podcast in
                            PodcastRow(podcast: podcast, isPlaying: player.isPlaying && player.podcast?.id == podcast.id) { openID = podcast.id }
                                .contextMenu { Button("Delete…", role: .destructive) { pendingDeletion = podcast } }
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func make() {
        let asked = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, maker.making == nil else { return }
        topic = ""
        start(asked, from: nil)
    }

    private func makeWanted() {
        guard let wanted = maker.wanted else { return }
        maker.wanted = nil
        openID = nil
        start(wanted.title, from: wanted.text)
    }

    private func start(_ title: String, from text: String?) {
        let lines = PodcastWriting.lengths.first { $0.minutes == minutes }?.lines ?? PodcastWriting.lengths[0].lines
        maker.make(title, from: text, lines: lines, dataStore: dataStore, aiManager: aiManager) { podcast in
            // Not over one being listened to.
            if !player.isPlaying { openID = podcast.id }
        }
    }
}

private struct PodcastRow: View {
    let podcast: Podcast
    let isPlaying: Bool
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: isPlaying ? "speaker.wave.2.fill" : "headphones")
                    .font(.system(size: 15))
                    .foregroundStyle(AppTheme.Colors.accentPrimary)
                    .frame(width: 36, height: 36)
                    .background(AppTheme.Colors.accentPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(podcast.title).font(AppTheme.Typography.callout.weight(.medium)).lineLimit(1)
                    Text(podcast.lines.first?.text ?? "")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(podcast.createdAt, format: .dateTime.day().month())
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .padding(AppTheme.Spacing.sm)
            .background(isHovering ? AppTheme.Colors.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(podcast.title)
    }
}

/// One podcast: what's said, with the line being said lit up, over the player.
private struct PodcastPage: View {
    let podcast: Podcast
    let player: PodcastPlayer
    let back: () -> Void
    let delete: () -> Void

    @State private var failure: String?
    @State private var soundsPlain = false

    /// Another one can be playing while this is only looked at.
    private var isLoaded: Bool { player.podcast?.id == podcast.id }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            transcript
            Divider().overlay(AppTheme.Colors.divider)
            Group {
                if !isLoaded {
                    Button("Listen to This One") { player.open(podcast) }
                } else if let recording = player.recording {
                    VStack(spacing: AppTheme.Spacing.sm) {
                        ProgressView(value: Double(recording), total: Double(max(podcast.lines.count, 1)))
                        Text("Recording line \(recording + 1) of \(podcast.lines.count)…")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .monospacedDigit()
                    }
                } else if let problem = player.failure {
                    VStack(spacing: AppTheme.Spacing.sm) {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.statusWarning)
                        Button("Try Again") { player.open(podcast, again: true) }
                    }
                } else {
                    PodcastControls(player: player)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .padding(AppTheme.Spacing.lg)
            .background(AppTheme.Colors.backgroundSecondary.opacity(0.5))
        }
        .onAppear { if !player.isPlaying { player.open(podcast) } }
        .task { soundsPlain = await Self.soundsPlain(podcast) }
        .alert("Couldn’t Save It", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Going through the Mac's voices takes a moment the first time.
    @concurrent private nonisolated static func soundsPlain(_ podcast: Podcast) async -> Bool {
        PodcastSound.soundsPlain(podcast)
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HoverIconButton(systemName: "chevron.left", size: 14, helpText: "All podcasts", action: back)
            Text(podcast.title).font(AppTheme.Typography.headline).lineLimit(1)
            Spacer(minLength: 0)
            Menu {
                Button("Save the Sound…", action: save).disabled(!isLoaded || player.track == nil)
                Button("Copy the Words") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(podcast.transcript, forType: .string)
                }
                Button("Record It Again") { player.open(podcast, again: true) }
                    .disabled(isLoaded && player.recording != nil)
                Divider()
                Button("Delete…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private var transcript: some View {
        let current = isLoaded && (player.isPlaying || player.time > 0) ? player.line : nil
        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: at most some sixty lines, of uneven heights.
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ForEach(Array(podcast.lines.enumerated()), id: \.offset) { index, line in
                        PodcastLineRow(line: line, isSaid: index == current) {
                            guard isLoaded, let starts = player.track?.starts, starts.indices.contains(index) else { return }
                            player.seek(to: starts[index])
                            player.play()
                        }
                        .id(index)
                    }
                    if soundsPlain { voicesTip }
                }
                .padding(AppTheme.Spacing.md)
            }
            .onChange(of: current) { _, now in
                guard let now, player.isPlaying else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(now, anchor: .center) }
            }
        }
    }

    private var voicesTip: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("These are the voices every Mac comes with. Far more natural ones are free: in System Settings → Accessibility → Read & Speak (Spoken Content before macOS 26), get two marked Premium or Enhanced, then choose Record It Again in the menu above.")
            Button("Open Accessibility Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.link)
            .foregroundStyle(AppTheme.Colors.accentPrimary)
        }
        .font(AppTheme.Typography.caption)
        .foregroundStyle(AppTheme.Colors.textTertiary)
        .padding(AppTheme.Spacing.sm)
        .padding(.top, AppTheme.Spacing.md)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: podcast.title)).m4a"
        let sound = PodcastSound.file(for: podcast.id)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(contentsOf: sound).write(to: url, options: .atomic)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct PodcastLineRow: View {
    let line: Podcast.Line
    let isSaid: Bool
    let play: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: play) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                // The one who asks is quieter than the one who knows.
                Circle()
                    .fill(line.speaker == 0 ? AppTheme.Colors.textTertiary : AppTheme.Colors.accentPrimary)
                    .frame(width: 7, height: 7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                Text(line.text)
                    .font(.system(size: 14, weight: line.speaker == 0 ? .medium : .regular))
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(
                isSaid ? AppTheme.Colors.accentPrimary.opacity(0.14) : isHovering ? AppTheme.Colors.hover : .clear,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Play from here")
        .accessibilityLabel(line.text)
        .accessibilityAddTraits(isSaid ? .isSelected : [])
    }
}

private struct PodcastControls: View {
    @Bindable var player: PodcastPlayer

    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(Podcast.clock(player.time))
                Slider(value: Binding { player.time } set: { player.seek(to: $0) }, in: 0...max(player.length, 1))
                    .controlSize(.small)
                    .accessibilityLabel("Position")
                Text(Podcast.clock(player.length))
            }
            .font(AppTheme.Typography.caption.monospacedDigit())
            .foregroundStyle(AppTheme.Colors.textSecondary)
            ZStack {
                HStack(spacing: AppTheme.Spacing.xl) {
                    HoverIconButton(systemName: "gobackward.15", size: 18, helpText: "Back 15 seconds (←)") { player.skip(-15) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button { player.toggle() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.space, modifiers: [])
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                    HoverIconButton(systemName: "goforward.15", size: 18, helpText: "On 15 seconds (→)") { player.skip(15) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
                HStack {
                    Spacer()
                    Picker("Speed", selection: $player.speed) {
                        ForEach(PodcastPlayer.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                }
            }
        }
    }
}

/// File → Podcasts…
struct PodcastsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Podcasts…") { openWindow(id: PodcastsView.windowID) }
            .keyboardShortcut("a", modifiers: [.command, .option])
    }
}

/// Makes one of an answer or a document, from its menu.
struct MakePodcastButton: View {
    let about: () -> (title: String, text: String)
    var then: () -> Void = {}
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            PodcastMaker.shared.wanted = about()
            then()
            openWindow(id: PodcastsView.windowID)
        } label: {
            Label("Make a Podcast", systemImage: "headphones")
        }
        .disabled(PodcastMaker.shared.making != nil)
    }
}
