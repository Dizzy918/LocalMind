import SwiftUI

extension Notification.Name {
    static let showFeatures = Notification.Name("LocalMind.showFeatures")
}

/// Help → What LocalMind Can Do. Most of it sits in menus under an answer or
/// behind a shortcut, where nobody comes across it by chance.
struct FeaturesReceiver: ViewModifier {
    @State private var isShown = false
    @State private var chosen: Feature?
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    init() {}

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .showFeatures)) { _ in
                guard controlActiveState == .key else { return }
                UserDefaults.standard.set(FeaturesLink.edition, forKey: FeaturesLink.key)
                isShown = true
            }
            .sheet(isPresented: $isShown, onDismiss: tryChosen) {
                FeaturesView(choose: { chosen = $0; isShown = false }, close: { isShown = false })
            }
    }

    /// Once the sheet is gone: what it opens may be one itself, and a window
    /// shows one at a time.
    private func tryChosen() {
        guard let feature = chosen else { return }
        chosen = nil
        feature.begin(openWindow: openWindow, openSettings: openSettings)
    }
}

struct Feature: Identifiable {
    enum Start { case none, post(Notification.Name), settings(SettingsView.SettingsTab), window(String) }

    let symbol: String
    let title: String
    let text: String
    var shortcut: String?
    var start = Start.none
    var id: String { title }

    /// Called as the sheet or popover it was chosen in goes away.
    func begin(openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        switch start {
        case .none: break
        case .post(let name):
            // The window has to be the front one again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                FrontWindow.send(name)
            }
        case .window(let id): openWindow(id: id)
        case .settings(let tab):
            UserDefaults.standard.set(tab.rawValue, forKey: SettingsView.deepLinkTabKey)
            openSettings()
        }
    }

    static var all: [Feature] {
        var all = [
            Feature(symbol: "rectangle.on.rectangle", title: "Slides",
                    text: "A presentation from a topic, an answer or a document. Show it, or save it for PowerPoint.", shortcut: "⌥⌘P", start: .post(.showSlides)),
            Feature(symbol: "doc.richtext", title: "Reports",
                    text: "Several pages on a subject, looked up in your documents part by part, with the sources.", shortcut: "⌥⌘E", start: .post(.writeReport)),
            Feature(symbol: "note.text", title: "Notes",
                    text: "Write your own, have your model go on or change them, and let chats answer from the ones you choose.", shortcut: "⌥⌘J", start: .window(NotesView.windowID)),
            Feature(symbol: "book", title: "Reader",
                    text: "Books, papers and web articles to read here. Find any word in them, have a passage explained or translated, and be reminded of the story so far.", shortcut: "⌥⌘O", start: .window(ReaderView.windowID)),
            Feature(symbol: "tablecells", title: "Tables",
                    text: "Ask a spreadsheet or bank statement in your own words. Totals are worked out exactly and drawn.", shortcut: "⌥⌘B", start: .window(TablesView.windowID)),
            Feature(symbol: "point.3.connected.trianglepath.dotted", title: "Mind Maps",
                    text: "A subject, an answer or a document drawn as branches. Click one to go deeper or ask about it.", shortcut: "⌥⌘I", start: .window(MindMapsView.windowID)),
            Feature(symbol: "headphones", title: "Podcasts",
                    text: "Two voices talk through a subject, an answer or a document. Listen here, or take the sound along.", shortcut: "⌥⌘A", start: .window(PodcastsView.windowID)),
            Feature(symbol: "sun.max", title: "Today",
                    text: "Your calendar, reminders and plans for the day, summed up by your model. Ask about them in any chat too.", shortcut: "⌥⌘Y", start: .window(TodayView.windowID)),
            Feature(symbol: "flag.checkered", title: "Plans",
                    text: "A goal becomes steps with a day for each, to tick off. Fall behind, and the rest moves along.", shortcut: "⌥⌘S", start: .window(PlansView.windowID)),
            Feature(symbol: "square.grid.2x2", title: "Mini Apps",
                    text: "Say what a small app should do, and your model makes it: a timer, a tracker, a game. It’s kept with what you put in it.", shortcut: "⌥⌘U", start: .window(MiniAppsView.windowID)),
            Feature(symbol: "square.and.pencil", title: "Write",
                    text: "An email, a reply, a letter or a speech from a few words of what it has to say, in the tone you choose.", shortcut: "⌥⌘K", start: .window(LetterView.windowID)),
            Feature(symbol: "theatermasks", title: "Practice",
                    text: "A job interview, a difficult talk or a new language, with your model on the other side. Then ask how you did.", start: .post(.practice)),
            Feature(symbol: "text.badge.checkmark", title: "Proofread",
                    text: "Mistakes in a text underlined, each to take or leave, and why. Or have it clearer, shorter or friendlier.", shortcut: "⌥⌘G", start: .window(ProofreadView.windowID)),
            Feature(symbol: "translate", title: "Translate",
                    text: "Any text or file into 40 languages, beside the original. Long ones are done part by part.", shortcut: "⌥⌘L", start: .window(TranslateView.windowID)),
            Feature(symbol: "doc.on.doc", title: "Compare Documents",
                    text: "Two versions of a contract or paper: each sentence added, removed or changed, and what it means.", start: .window(CompareDocumentsView.windowID)),
            Feature(symbol: "rectangle.on.rectangle.angled", title: "Study",
                    text: "Flashcards and quizzes from anything you want to learn, asked again before you forget.", shortcut: "⇧⌘Y", start: .post(.showStudy)),
            Feature(symbol: "books.vertical", title: "Your Documents",
                    text: "Add files, folders and web pages once. Answers draw on them and say where they looked.", shortcut: "⇧⌘D", start: .post(.showDocuments)),
            Feature(symbol: "command", title: "Go to Anything",
                    text: "Any chat, project, document, setting or command, by a few letters of its name.", shortcut: "⌘K", start: .post(.showPalette)),
            Feature(symbol: "clock.arrow.circlepath", title: "Automations",
                    text: "A question asked by itself every morning, week or month, with the answer waiting for you.", start: .settings(.automations)),
            Feature(symbol: "person.3", title: "Agents",
                    text: "Helpers with instructions, a model and files of their own. Ask one, or several at once.", start: .settings(.agents)),
            Feature(symbol: "rectangle.righthalf.inset.filled", title: "A Page Beside the Chat",
                    text: "Choose Edit Beside the Chat in an answer’s More menu to rewrite it together."),
            Feature(symbol: "checklist", title: "To-Dos to Reminders",
                    text: "Choose Add to Reminders in an answer’s More menu: it finds what has to be done, and by when."),
            Feature(symbol: "chart.bar.xaxis", title: "Charts",
                    text: "Click Show as Chart under a table in an answer to see its numbers drawn."),
            Feature(symbol: "text.book.closed", title: "Long Files, Read Whole",
                    text: "Attach a file of any length and choose Read All of It. It’s read part by part to the end."),
            Feature(symbol: "waveform", title: "Voice Mode",
                    text: "Talk, pause, and hear the answer. Click the wave at the top of a chat to begin."),
            Feature(symbol: "macwindow", title: "Ask About a Window",
                    text: "The window button in the message box sends a picture of any app to a model that sees.")
        ]
        if MeetingRecorder.isOffered {
            all.insert(Feature(symbol: "record.circle", title: "Meeting Notes",
                               text: "Record a meeting or a thought. It’s written down on this Mac and written up in a chat.", shortcut: "⌥⌘R", start: .post(.recordMeeting)), at: 1)
        }
        return all
    }
}

struct FeaturesView: View {
    let choose: (Feature) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("What LocalMind Can Do")
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(AppTheme.Spacing.lg)
            Divider().overlay(AppTheme.Colors.divider)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.md, alignment: .top), count: 3), spacing: AppTheme.Spacing.md) {
                    ForEach(Feature.all) { feature in
                        FeatureCard(feature: feature) { choose(feature) }
                    }
                }
                .padding(AppTheme.Spacing.lg)
            }
        }
        .frame(width: 780, height: 580)
        .background(AppTheme.Colors.backgroundPrimary)
    }
}

private struct FeatureCard: View {
    let feature: Feature
    let start: () -> Void

    private var canStart: Bool { if case .none = feature.start { false } else { true } }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Image(systemName: feature.symbol)
                .font(.system(size: 18))
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .frame(height: 24)
                .accessibilityHidden(true)
            Text(feature.title)
                .font(AppTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
            Text(feature.text)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if canStart {
                HStack {
                    Button("Try It", action: start)
                        .controlSize(.small)
                        .accessibilityLabel("Try \(feature.title)")
                    Spacer()
                    if let shortcut = feature.shortcut {
                        Text(shortcut)
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, minHeight: 158, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                .fill(AppTheme.Colors.backgroundSecondary)
        }
    }
}

/// On a new chat until it has been followed once, and again when there's
/// more to show.
struct FeaturesLink: View {
    static let key = "seenFeaturesEdition"
    static let edition = 7
    @AppStorage(FeaturesLink.key) private var seen = 0

    init() {}

    var body: some View {
        if seen < Self.edition {
            Button {
                NotificationCenter.default.post(name: .showFeatures, object: nil)
            } label: {
                Label("See what LocalMind can do", systemImage: "sparkles")
            }
            .buttonStyle(.roomy)
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.accentPrimary)
        }
    }
}
