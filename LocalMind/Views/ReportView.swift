import SwiftUI

extension Notification.Name {
    /// File → Write a Report…
    static let writeReport = Notification.Name("LocalMind.writeReport")
}

struct ReportCommandReceiver: ViewModifier {
    let dataStore: DataStore
    @State private var isShown = false
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .writeReport)) { _ in
                guard controlActiveState == .key else { return }
                isShown = true
            }
            .sheet(isPresented: $isShown) {
                ReportView(write: write) { isShown = false }
            }
    }

    private func write(_ report: ReportRequest, on topic: String) {
        var chat = dataStore.newChat(asking: ReportWriting.question(about: topic), title: Conversation.provisionalTitle(from: topic.prefix(1).uppercased() + topic.dropFirst()))
        chat.messages[0].report = report
        isShown = false
        NotificationCenter.default.post(name: .askInNewChat, object: chat)
    }
}

/// What a report is to be about, what from, and how long.
struct ReportView: View {
    let write: (ReportRequest, String) -> Void
    let close: () -> Void

    /// What to write from.
    private enum Source: Hashable { case model, documents, collection(String) }

    @State private var topic = ""
    @State private var source: Source
    @AppStorage("reportSections") private var sections = 5
    @FocusState private var isTopicFocused: Bool

    private var library: KnowledgeBaseStore { .shared }
    private var asked: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(write: @escaping (ReportRequest, String) -> Void, close: @escaping () -> Void) {
        self.write = write
        self.close = close
        _source = State(initialValue: KnowledgeBaseStore.shared.documents.isEmpty ? .model : .documents)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Write a Report")
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                Text("It’s planned first, then written a part at a time in a new chat.")
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            TextField("Subject", text: $topic, prompt: Text("What is it about? For example: how our costs changed this year, and why"), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...6)
                .focused($isTopicFocused)
                .padding(AppTheme.Spacing.md)
                .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.Colors.backgroundSecondary))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false))
                .onSubmit(start)
            Grid(alignment: .leading, horizontalSpacing: AppTheme.Spacing.md, verticalSpacing: AppTheme.Spacing.md) {
                GridRow {
                    Text("Written from")
                    Picker("Written from", selection: $source) {
                        if !library.documents.isEmpty {
                            Text("Your Documents").tag(Source.documents)
                            ForEach(library.collections, id: \.self) { Text("Only \u{201C}\($0)\u{201D}").tag(Source.collection($0)) }
                            Divider()
                        }
                        Text("What the Model Knows").tag(Source.model)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Text("Length")
                    Picker("Length", selection: $sections) {
                        ForEach(ReportRequest.lengths, id: \.sections) { Text("\($0.name), \($0.sections) parts").tag($0.sections) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if source == .model {
                Label(
                    library.documents.isEmpty
                        ? "With files in Your Documents (⇧⌘D), a report is written from them and says where each fact is from."
                        : "A model can be wrong about facts, and gives no sources for them. Check what matters.",
                    systemImage: "info.circle"
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Write Report", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(asked.isEmpty)
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .padding(AppTheme.Spacing.xl)
        .frame(width: 520)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear { isTopicFocused = true }
    }

    private func start() {
        guard !asked.isEmpty else { return }
        var report = ReportRequest(sections: sections)
        switch source {
        case .model: report.usesDocuments = false
        case .documents: break
        case .collection(let name): report.collection = name
        }
        write(report, asked)
    }
}
