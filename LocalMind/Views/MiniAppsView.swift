import SwiftUI
import UniformTypeIdentifiers

/// The Mini Apps window: say what an app should do, and open the ones that
/// were made before. Each runs in a window of its own.
struct MiniAppsView: View {
    static let windowID = "mini-apps"

    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var maker = MiniAppMaker.shared
    @State private var wish = ""
    @State private var pendingDeletion: MiniApp?
    @State private var isOpeningFile = false
    @State private var fileFailure: String?
    @FocusState private var isWishFocused: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var apps: [MiniApp] { dataStore.miniAppsForActiveProfile }
    private var asked: String { wish.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Those that weren't taken yet.
    private var readyMade: [MiniApp] {
        let taken = Set(apps.compactMap(\.versions.first?.code))
        return MiniApp.readyMade.filter { !taken.contains($0.code) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("What should your app do?")
                        .font(.system(size: 24, weight: .semibold, design: .serif))
                        .foregroundStyle(AppTheme.Colors.accentGradient)
                    Text("Your model makes it: a small one manages simple apps, a larger one does better. It works without internet, and keeps what you put in it on this Mac.")
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let making = maker.making {
                    MiniAppProgress(title: "Making \u{201C}\(making)\u{201D}", lines: maker.linesWritten) { maker.stop() }
                } else {
                    asking
                }
                if maker.failedApp == nil, let failure = maker.failure { MiniAppFailure(text: failure) }
                if let fileFailure { MiniAppFailure(text: fileFailure) }
                if !apps.isEmpty { mine }
                if !readyMade.isEmpty { ready }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(AppTheme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .toolbar {
            Button("Open a Web Page File…", systemImage: "folder") { isOpeningFile = true }
                .help("Make an app of a web page that’s saved on this Mac")
        }
        .fileImporter(isPresented: $isOpeningFile, allowedContentTypes: [.html], onCompletion: open)
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            isWishFocused = true
            openWanted()
        }
        .onChange(of: maker.wanted) { openWanted() }
        .onChange(of: maker.wantedCode) { openWanted() }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { app in
            Button("Delete", role: .destructive) {
                dismissWindow(id: MiniAppView.windowID, value: app.id)
                dataStore.deleteMiniApp(app)
            }
        } message: { _ in
            Text("The app and everything you put in it are gone for good.")
        }
    }

    private var asking: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(alignment: .bottom, spacing: AppTheme.Spacing.sm) {
                TextField("What the app should do", text: $wish, prompt: Text("For example: a timer for boiling eggs, soft to hard"), axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .focused($isWishFocused)
                    .onSubmit(make)
                    .accessibilityLabel("What the app should do")
                Button("Make It", action: make)
                    .buttonStyle(.borderedProminent)
                    .disabled(asked.isEmpty || maker.isBusy)
            }
            .padding(AppTheme.Spacing.md)
            .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.Colors.backgroundSecondary))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false))
            if apps.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: AppTheme.Spacing.sm)], spacing: AppTheme.Spacing.sm) {
                    ForEach(MiniApp.ideas, id: \.self) { idea in
                        MiniAppIdea(text: idea) {
                            wish = idea
                            isWishFocused = true
                        }
                    }
                }
            }
        }
    }

    private var mine: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Your Apps").font(AppTheme.Typography.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: AppTheme.Spacing.md, alignment: .top)], spacing: AppTheme.Spacing.md) {
                ForEach(apps) { app in
                    MiniAppTile(app: app, isChanging: maker.changing == app.id) { openWindow(id: MiniAppView.windowID, value: app.id) }
                        .contextMenu {
                            Button("Open") { openWindow(id: MiniAppView.windowID, value: app.id) }
                            Button("Duplicate") { dataStore.saveMiniApp(app.copy()) }
                            Divider()
                            Button("Delete…", role: .destructive) { pendingDeletion = app }
                        }
                }
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to Use").font(AppTheme.Typography.headline)
                Text("Open one to make it yours, and have it changed as you like.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: AppTheme.Spacing.md, alignment: .top)], spacing: AppTheme.Spacing.md) {
                ForEach(readyMade) { app in
                    MiniAppTile(app: app, isChanging: false) { take(app) }
                }
            }
        }
    }

    private func take(_ ready: MiniApp) {
        var app = ready
        app.id = UUID()
        app.createdAt = Date()
        dataStore.saveMiniApp(app)
        openWindow(id: MiniAppView.windowID, value: app.id)
    }

    private func make() {
        guard !asked.isEmpty, !maker.isBusy else { return }
        fileFailure = nil
        maker.make(asked, dataStore: dataStore, aiManager: aiManager)
    }

    private func openWanted() {
        if let code = maker.wantedCode {
            maker.wantedCode = nil
            maker.keep(code, wish: "Kept from a chat", in: dataStore)
        }
        guard let wanted = maker.wanted else { return }
        maker.wanted = nil
        wish = ""
        openWindow(id: MiniAppView.windowID, value: wanted)
    }

    private func open(_ picked: Result<URL, any Error>) {
        fileFailure = nil
        do {
            let url = try picked.get()
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            var encoding = String.Encoding.utf8
            let code = try String(contentsOf: url, usedEncoding: &encoding)
            maker.keep(code, wish: url.deletingPathExtension().lastPathComponent, in: dataStore)
        } catch {
            fileFailure = error.localizedDescription
        }
    }
}

private struct MiniAppFailure: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.statusWarning)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// How far along the writing is: without it, a minute of nothing.
private struct MiniAppProgress: View {
    let title: String
    let lines: Int
    let stop: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ProgressView().controlSize(.small)
            Text(title).font(AppTheme.Typography.callout).lineLimit(1)
            Text(lines == 0 ? "starting…" : lines == 1 ? "1 line written" : "\(lines) lines written")
                .font(AppTheme.Typography.caption)
                .monospacedDigit()
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize()
            Spacer(minLength: 0)
            Button("Stop", action: stop)
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct MiniAppIdea: View {
    let text: String
    let choose: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "sparkle").foregroundStyle(AppTheme.Colors.accentPrimary)
                Text(text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(AppTheme.Typography.caption)
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.vertical, AppTheme.Spacing.sm)
            .background(isHovering ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct MiniAppTile: View {
    let app: MiniApp
    let isChanging: Bool
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    /// Its own for good, whatever is made or deleted around it.
    private var color: Color { SeriesColor.at(app.name.unicodeScalars.reduce(0) { $0 + Int($1.value) }, colorScheme) }

    var body: some View {
        Button(action: open) {
            VStack(spacing: AppTheme.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(color.opacity(isHovering ? 0.28 : 0.16))
                    if isChanging {
                        ProgressView().controlSize(.small)
                    } else if let emoji = app.emoji {
                        Text(emoji).font(.system(size: 30))
                    } else {
                        Image(systemName: "app.badge.checkmark").font(.system(size: 24, weight: .medium)).foregroundStyle(color)
                    }
                }
                .frame(width: 64, height: 64)
                Text(app.name)
                    .font(AppTheme.Typography.caption.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(app.name)
    }
}

// MARK: - One of them

/// An app in its window, with what it takes to have it changed.
struct MiniAppView: View {
    static let windowID = "mini-app"

    let id: UUID?
    let dataStore: DataStore
    let aiManager: AIServiceManager

    @State private var maker = MiniAppMaker.shared
    @State private var isChanging = false
    @State private var wish = ""
    /// What went wrong in the page as it runs now.
    @State private var error: String?
    /// Counts up to have the page begin again.
    @State private var turn = 0
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isClearing = false
    @FocusState private var isWishFocused: Bool

    private var app: MiniApp? { dataStore.miniAppsForActiveProfile.first { $0.id == id } }
    private var asked: String { wish.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if let app {
            VStack(spacing: 0) {
                MiniAppPage(
                    code: app.code, data: app.data,
                    keep: { data in dataStore.updateMiniApp(app.id) { $0.data = data } },
                    failed: { error = $0 },
                    ask: { try await MiniAppMaker.answer($0, aiManager: aiManager) }
                )
                .id("\(app.versions.count).\(app.shown).\(turn)")
                .accessibilityLabel(app.name)
                if maker.changing == app.id {
                    bar { MiniAppProgress(title: "Changing it", lines: maker.linesWritten) { maker.stop() } }
                } else if let error {
                    bar { trouble(error, in: app) }
                } else if isChanging {
                    bar { changing(app) }
                }
            }
            .background(AppTheme.Colors.backgroundPrimary)
            .foregroundStyle(AppTheme.Colors.textPrimary)
            .navigationTitle(app.name)
            .toolbar { buttons(for: app) }
            .onAppear {
                guard maker.justMade == app.id else { return }
                maker.justMade = nil
                isChanging = true
            }
            .onChange(of: app.shown) { error = nil }
            .onChange(of: app.versions.last) {
                error = nil
                wish = ""
            }
            .alert("Rename App", isPresented: $isRenaming) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { dataStore.updateMiniApp(app.id) { $0.name = name } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Clear what \u{201C}\(app.name)\u{201D} has kept?", isPresented: $isClearing) {
                Button("Clear", role: .destructive) {
                    dataStore.updateMiniApp(app.id) { $0.data = [:] }
                    turn += 1
                }
            } message: {
                Text("It starts again as if it were new. This can’t be undone.")
            }
        } else {
            ContentUnavailableView("This app isn’t here any more", systemImage: "app.dashed", description: Text("It was deleted, or belongs to another profile."))
        }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            content().padding(AppTheme.Spacing.md)
        }
        .background(AppTheme.Colors.backgroundPrimary)
    }

    private func changing(_ app: MiniApp) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("What to change", text: $wish, prompt: Text("What should be different? For example: bigger buttons, and a history"), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .focused($isWishFocused)
                    .onSubmit { change(app, asked) }
                    .accessibilityLabel("What to change")
                Button("Change It") { change(app, asked) }
                    .buttonStyle(.borderedProminent)
                    .disabled(asked.isEmpty || maker.isBusy)
            }
            if maker.failedApp == app.id, let failure = maker.failure { MiniAppFailure(text: failure) }
        }
    }

    private func trouble(_ error: String, in app: MiniApp) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Something in this app doesn’t work", systemImage: "exclamationmark.triangle").foregroundStyle(AppTheme.Colors.statusWarning)
                Text(error).font(AppTheme.Typography.caption).foregroundStyle(AppTheme.Colors.textSecondary).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button("Ignore") { self.error = nil }
            Button("Have It Fixed") {
                let wish = MiniApp.wish(toFix: error)
                self.error = nil
                change(app, wish)
            }
            .buttonStyle(.borderedProminent)
            .disabled(maker.isBusy)
        }
    }

    @ToolbarContentBuilder
    private func buttons(for app: MiniApp) -> some ToolbarContent {
        ToolbarItemGroup {
            Button("Undo the Change", systemImage: "arrow.uturn.backward") { show(app.shown - 1, of: app) }
                .disabled(!app.canUndo || maker.changing == app.id)
                .help("Go back to how it was before the last change")
            Button("Redo the Change", systemImage: "arrow.uturn.forward") { show(app.shown + 1, of: app) }
                .disabled(!app.canRedo || maker.changing == app.id)
                .help("Go on to the change after it")
            Button("Change…", systemImage: "wand.and.stars") {
                isChanging.toggle()
                isWishFocused = isChanging
            }
            .help("Say what should be different")
            Menu {
                Button("Start It Again") {
                    error = nil
                    turn += 1
                }
                Button("Rename…") {
                    newName = app.name
                    isRenaming = true
                }
                Divider()
                Button("Save as a Web Page…") { save(app) }
                Button("Copy the Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(app.code, forType: .string)
                }
                Divider()
                Button("Clear What It Has Kept…") { isClearing = true }.disabled(app.data.isEmpty)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    private func show(_ version: Int, of app: MiniApp) {
        dataStore.updateMiniApp(app.id) { if $0.versions.indices.contains(version) { $0.shown = version } }
    }

    private func change(_ app: MiniApp, _ wish: String) {
        guard !wish.isEmpty, !maker.isBusy else { return }
        isChanging = true
        // As it is by now, with what it kept meanwhile.
        guard let now = self.app else { return }
        maker.change(now, wish, dataStore: dataStore, aiManager: aiManager)
    }

    private func save(_ app: MiniApp) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: app.name)).html"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(app.code.utf8).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// File → Mini Apps…
struct MiniAppsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Mini Apps…") { openWindow(id: MiniAppsView.windowID) }
            .keyboardShortcut("u", modifiers: [.command, .option])
    }
}
