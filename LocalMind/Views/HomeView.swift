import SwiftUI

/// The top of a new chat: a greeting by name instead of a lone icon.
struct HomeHeading: View {
    @Environment(ProfileStore.self) private var profiles: ProfileStore?

    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            // Asked again as the hours pass: a window left open overnight
            // still said "Good evening".
            TimelineView(.periodic(from: .now, by: 300)) { time in
                Text(Greeting.text(hour: Calendar.current.component(.hour, from: time.date), name: name))
                    .font(.system(size: 34, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Text("What can I help you with?")
                .font(.system(size: 17))
                .foregroundStyle(AppTheme.Colors.textSecondary)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
    }

    private var name: String? {
        guard let profile = profiles?.currentProfile, profile.signInMethod != .guest else { return nil }
        return profile.displayName
    }
}

/// The chats last written in, to go on with: a new chat offered only things
/// to begin.
struct RecentChatCards: View {
    let dataStore: DataStore
    /// The chat on screen, which needn't be offered.
    let current: UUID

    var body: some View {
        let recent = dataStore.conversationsForActiveProfile()
            .filter { $0.id != current && !$0.isTemporary }
            .prefix(3)
        let goingOn = GoingOn.found(in: dataStore)
        if !recent.isEmpty || !goingOn.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Jump back in")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                if !recent.isEmpty {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                        ForEach(Array(recent)) { RecentChatCard(conversation: $0) }
                    }
                }
                if !goingOn.isEmpty {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        ForEach(goingOn.prefix(3)) { GoingOnButton(item: $0, dataStore: dataStore) }
                    }
                }
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, AppTheme.Spacing.xl)
        }
    }
}

/// A book half read, cards to go over today, a note from yesterday: outside
/// the chats, what was begun was out of sight.
struct GoingOn: Identifiable {
    enum Kind { case event, plan(UUID), book(ReadingBook), cards, note(UUID) }

    let kind: Kind
    let symbol: String
    let title: String
    let detail: String

    var id: String { symbol }

    static func found(in dataStore: DataStore, now: Date = Date()) -> [GoingOn] {
        func isRecent(_ date: Date, days: Double) -> Bool { now.timeIntervalSince(date) < days * 86_400 }
        var found: [GoingOn] = []
        let calendar = MacCalendar.shared.agenda
        if let next = calendar.events(on: now).first(where: { !$0.isAllDay && $0.start > now && $0.start.timeIntervalSince(now) < 4 * 3_600 }) {
            found.append(GoingOn(kind: .event, symbol: "calendar", title: next.title, detail: next.start.formatted(date: .omitted, time: .shortened)))
        }
        // The step that comes first, once it's to be done in the next days.
        let steps = dataStore.plansForActiveProfile.compactMap { plan in plan.next.flatMap { step in step.due.map { (plan, step, $0) } } }
        if let (plan, step, due) = steps.min(by: { $0.2 < $1.2 }), Plan.days(from: now, to: due) <= 3 {
            found.append(GoingOn(kind: .plan(plan.id), symbol: "flag.checkered", title: step.title, detail: step.isLate(now: now) ? "Late" : PlansView.day(due, now: now)))
        }
        if let book = dataStore.readingBooksForActiveProfile.first(where: { $0.reached > 0 && $0.progress < 0.995 && isRecent($0.openedAt, days: 30) }) {
            found.append(GoingOn(kind: .book(book), symbol: "book", title: book.title, detail: "\(Int(book.progress * 100))% read"))
        }
        // Only those gone over before: a new deck isn't something forgotten.
        let due = dataStore.decksForActiveProfile.filter { $0.cards.contains { $0.due != .distantPast } }.reduce(0) { $0 + $1.due(at: now).count }
        if due > 0 {
            found.append(GoingOn(kind: .cards, symbol: "rectangle.on.rectangle.angled", title: "Study", detail: "\(due) card\(due == 1 ? "" : "s") to go over"))
        }
        if let note = dataStore.notesForActiveProfile.max(by: { $0.updatedAt < $1.updatedAt }), isRecent(note.updatedAt, days: 7) {
            found.append(GoingOn(kind: .note(note.id), symbol: "note.text", title: note.title, detail: note.updatedAt.formatted(.relative(presentation: .named))))
        }
        return found
    }
}

private struct GoingOnButton: View {
    let item: GoingOn
    let dataStore: DataStore
    @State private var isHovered = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(action: open) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: item.symbol).foregroundStyle(AppTheme.Colors.accentPrimary)
                Text(item.title).foregroundStyle(AppTheme.Colors.textPrimary).lineLimit(1)
                Text(item.detail).foregroundStyle(AppTheme.Colors.textTertiary).fixedSize()
            }
            .font(AppTheme.Typography.captionSecondary)
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, 7)
            .background(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary, in: Capsule())
            .overlay { Capsule().stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Go on with \(item.title), \(item.detail)")
    }

    private func open() {
        switch item.kind {
        case .book(let book):
            ReadingDesk.shared.open(book, in: dataStore)
            openWindow(id: ReaderView.windowID)
        case .event: openWindow(id: TodayView.windowID)
        case .plan(let id):
            PlanMaker.shared.wanted = id
            openWindow(id: PlansView.windowID)
        case .cards: FrontWindow.send(.showStudy)
        case .note(let id):
            NotesDesk.shared.wanted = id
            openWindow(id: NotesView.windowID)
        }
    }
}

private struct RecentChatCard: View {
    let conversation: Conversation
    @State private var isHovered = false

    var body: some View {
        Button {
            NotificationCenter.default.post(name: .openConversation, object: conversation.id)
        } label: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text(conversation.displayEmoji)
                    Text(conversation.title)
                        .font(AppTheme.Typography.callout.weight(.medium))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                }
                Text(snippet)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                // Said again as time passes, as the greeting above is.
                TimelineView(.periodic(from: .now, by: 300)) { _ in
                    Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppTheme.Spacing.md)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                    .fill(isHovered ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusLarge)
                            .stroke(isHovered ? AppTheme.Colors.accentPrimary.opacity(0.5) : AppTheme.Colors.border, lineWidth: 1)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(AppTheme.Animations.quick) { isHovered = over } }
        .help("Open \u{201C}\(conversation.title)\u{201D}")
        .accessibilityLabel("Continue \(conversation.title)")
    }

    /// How the last answer begins, without its Markdown or thinking.
    private var snippet: String {
        guard let last = conversation.messages.last(where: { !$0.content.isEmpty }) else { return "" }
        let text = ComposerAttachment.split(ConversationExport.plainText(of: last)).text
        return text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
