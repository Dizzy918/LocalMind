//
//  SidebarView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 20.06.26.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers
import AppKit

nonisolated enum SidebarSelection: Hashable, Sendable {
    case chat
    case customTool(String)
    case project(UUID)

    /// The list a conversation is shown in.
    init(for conversation: Conversation) {
        if let projectID = conversation.projectID {
            self = .project(projectID)
        } else if let toolID = conversation.customToolID {
            self = .customTool(toolID)
        } else {
            self = .chat
        }
    }

    /// A chat that belongs in this list. Born into a project, it takes the
    /// project's agent, collections and context when it's answered; with a
    /// custom tool, the tool's instructions.
    func newConversation() -> Conversation {
        switch self {
        case .chat: Conversation(toolType: .chat)
        case .customTool(let id): Conversation(toolType: .chat, customToolID: id)
        case .project(let id): Conversation(toolType: .chat, projectID: id)
        }
    }
}

/// Lets chats be dropped on a tool's row, outlined while one is held over it
/// as a project's row is.
private struct TakesChats: ViewModifier {
    let drop: ([String]) -> Bool
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                        .strokeBorder(AppTheme.Colors.accentPrimary, lineWidth: 1.5)
                }
            }
            .dropDestination(for: String.self) { payloads, _ in drop(payloads) } isTargeted: { isTargeted = $0 }
    }
}

/// A request to select the chat `step` places down the sidebar's list (up,
/// when negative). Each is new, so the same step twice moves twice.
nonisolated struct AdjacentChatRequest: Equatable {
    let id = UUID()
    let step: Int
}

/// Main sidebar with tool navigation and conversation history
struct SidebarView: View {
    @Binding var selectedSelection: SidebarSelection
    @Binding var selectedConversationID: UUID?
    @Binding var isCompact: Bool
    
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let profileStore: ProfileStore
    let generationService: ChatGenerationService
    let onNewConversation: () -> Void
    /// Bumped by ⌥⌘F to open the search field.
    var searchRequest: Int = 0
    /// Set by ⌃Tab and ⇧⌃Tab to select the next or previous chat listed.
    var adjacentChatRequest: AdjacentChatRequest? = nil

    @Environment(\.openSettings) private var openSettingsAction
    @Environment(\.openWindow) private var openWindow
    /// The window's: Edit → Undo Delete Chat (⌘Z) brings a deleted chat back.
    @Environment(\.undoManager) private var undoManager

    @AppStorage(AppAppearance.darkModeKey) private var isDarkMode: Bool = true
    @AppStorage(AppAppearance.matchSystemKey) private var matchSystemAppearance: Bool = false
    /// What's on screen, which under "Match System" can differ from `isDarkMode`.
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("enableGlobalShortcut") private var globalShortcutEnabled: Bool = false
    @AppStorage(AppLayout.storageKey) private var layoutRaw: String = AppLayout.classic.rawValue
    private var layout: AppLayout { AppLayout(rawValue: layoutRaw) ?? .classic }
    @State private var searchQuery = ""
    @State private var isSearching = false
    @FocusState private var isSearchFocused: Bool
    /// The search result ↑ and ↓ have come to; the first until they're used.
    @State private var foundChatID: UUID?
    @State private var mergeSource: Conversation?
    /// A chat waiting on "Delete?"; Undo under the list brings it back for a while.
    @State private var conversationPendingDeletion: Conversation?
    /// Whether the archived chats under the list are showing.
    @State private var showsArchived = false
    /// When the list was last drawn again for a new day.
    @State private var dayBegan = Date.distantPast
    /// The archived chats Delete All Archived… is asking about.
    @State private var archivedPendingDeletion: [Conversation] = []
    @State private var showingProfileMenu = false
    @State private var showingHelp = false
    @State private var editingProject: Project?
    /// A project waiting on "Delete?" — its instructions and defaults go.
    @State private var projectPendingDeletion: Project?
    /// A tag waiting on "Delete everywhere?".
    @State private var tagPendingDeletion: String?
    /// When the chat was deleted whose Undo bar has had its time. ⌘Z still
    /// brings it back until another chat is deleted. Not which chat: one
    /// brought back and deleted again was offered no Undo.
    @State private var undoBarDismissedFor: Date?
    @State private var isCreatingProject = false
    @State private var isStudioShown = false
    /// Tools could only be made and changed in Settings, two steps from the
    /// list they show up in.
    @State private var isCreatingTool = false
    @State private var toolBeingEdited: CustomTool?
    @State private var toolPendingDeletion: CustomTool?
    /// Tag currently filtering the list; nil shows everything.
    @State private var activeTag: String?
    /// Conversation awaiting a new tag name, and the name being typed.
    @State private var taggingConversations: [Conversation] = []
    /// Chosen with ⌘ and ⇧, to delete or move together.
    @State private var chosenChats = ChosenChats()
    @State private var chosenPendingDeletion: [Conversation] = []
    @State private var renamingConversation: Conversation?
    @State private var newTitle = ""
    @State private var newTagName = ""
    /// Project row a conversation is being dragged over, for its highlight.
    @State private var dropTargetProjectID: UUID?

    /// The chats the list shows, in its order: the selected section's, or
    /// the search's results.
    private var listedConversations: [Conversation] {
        hasSearchWords
            ? dataStore.searchConversations(query: searchQuery)
            : dataStore.conversationsForSelection(selectedSelection, tag: isCompact ? nil : activeTag)
    }

    /// Whether there's something to search for. A space on its own used to
    /// empty the list, with "No results found". Collapsed, the sidebar has
    /// no search field and no tags: chats went missing from it for a search
    /// or a tag that nothing showed.
    private var hasSearchWords: Bool {
        !isCompact && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var emptyListMessage: String {
        if hasSearchWords { return "No results found" }
        if let activeTag { return "No conversations tagged “\(activeTag)” here" }
        return "No conversations yet"
    }

    var body: some View {
        VStack(spacing: 0) {
            // App Header
            appHeader
            
            Divider()
                .overlay(AppTheme.Colors.divider)
            
            // Tool Selector
            toolSelector

            Divider()
                .overlay(AppTheme.Colors.divider)

            // Projects (workspaces with defaults)
            projectsSection

            // Conversation History
            scopedConversationList

            Spacer()

            // Generation control: a chat streaming in the background is easy
            // to lose track of — surface the count with a kill switch. Shown
            // from one generation up so an off-screen stream is stoppable too.
            if !isCompact, generationService.activeGenerationCount >= 1 {
                HStack(spacing: AppTheme.Spacing.sm) {
                    PulsingDot(size: 6)
                    Text(generationService.activeGenerationCount == 1
                         ? "1 chat generating"
                         : "\(generationService.activeGenerationCount) chats generating")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                    Spacer()
                    Button(generationService.activeGenerationCount == 1 ? "Stop" : "Stop all") {
                        generationService.stopAll()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.xs)
            }

            chosenBar

            if let deleted = dataStore.recentlyDeletedToOffer, deleted.deletedAt != undoBarDismissedFor {
                undoDeleteBar(deleted)
            }

            Divider()
                .overlay(AppTheme.Colors.divider)

            // Status Footer
            statusFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.Colors.sidebarBackground)
        .onChange(of: searchRequest) { _, _ in openSearch() }
        // A tool deleted in Settings while its chats were showing: a new
        // chat would have been filed under it.
        .onChange(of: dataStore.customTools) { before, tools in
            if case .customTool(let id) = selectedSelection, !tools.contains(where: { $0.id == id }) {
                selectedSelection = DataStore.newName(of: id, from: before, to: tools).map(SidebarSelection.customTool) ?? .chat
            }
        }
        .sheet(isPresented: $isCreatingProject) {
            ProjectEditorView(
                project: nil,
                dataStore: dataStore,
                onSave: { project in
                    dataStore.saveProject(project)
                    isCreatingProject = false
                    withAnimation(AppTheme.Animations.quick) {
                        leaveSearchForList()
                        selectedSelection = .project(project.id)
                        selectedConversationID = nil
                    }
                },
                onCancel: { isCreatingProject = false }
            )
        }
        .sheet(item: $editingProject) { project in
            ProjectEditorView(
                project: project,
                dataStore: dataStore,
                onSave: { updated in
                    dataStore.saveProject(updated)
                    updated.renameFiles(from: project, in: dataStore)
                    editingProject = nil
                },
                onCancel: { editingProject = nil }
            )
        }
        .sheet(item: $mergeSource) { source in
            MergeTargetPicker(
                source: source,
                // Only this profile's: merging into another's moved the chat
                // out of sight, into a profile it didn't belong to.
                allConversations: dataStore.conversationsForActiveProfile(includeArchived: true),
                onPick: { target in
                    if let undo = dataStore.mergeConversation(source, into: target) {
                        registerUndo(ofMerge: undo)
                    }
                    if selectedConversationID == source.id {
                        selectedConversationID = target.id
                    }
                    mergeSource = nil
                },
                onCancel: { mergeSource = nil }
            )
        }
        .confirmationDialog(
            "Delete \"\(conversationPendingDeletion?.title ?? "this chat")\"?",
            isPresented: Binding(
                get: { conversationPendingDeletion != nil },
                set: { if !$0 { conversationPendingDeletion = nil } }
            ),
            presenting: conversationPendingDeletion
        ) { conversation in
            Button("Delete", role: .destructive) {
                dataStore.deleteConversation(conversation, undoable: true)
                registerUndo(ofDeleting: conversation.id)
                leaveDeleted([conversation])
            }
        } message: { _ in
            Text("The chat and everything LocalMind remembers from it are removed. Edit → Undo brings it back.")
        }
        .alert("New Tag", isPresented: Binding(
            get: { !taggingConversations.isEmpty },
            set: { if !$0 { taggingConversations = [] } }
        )) {
            TextField("Tag name", text: $newTagName)
            Button("Add") {
                for conversation in taggingConversations {
                    dataStore.addTag(newTagName, to: conversation)
                }
                taggingConversations = []
                newTagName = ""
            }
            Button("Cancel", role: .cancel) {
                taggingConversations = []
                newTagName = ""
            }
        } message: {
            Text("Tags group loose chats without moving them into a project.")
        }
        .alert("Rename Chat", isPresented: Binding(
            get: { renamingConversation != nil },
            set: { if !$0 { renamingConversation = nil } }
        )) {
            TextField("Name", text: $newTitle)
            Button("Rename") {
                if let conversation = renamingConversation {
                    dataStore.renameConversation(conversation, to: newTitle)
                }
                renamingConversation = nil
            }
            Button("Cancel", role: .cancel) { renamingConversation = nil }
        }
    }

    // MARK: - Tags

    /// Horizontal chips filtering the list to one tag. Only shown when tags
    /// exist, so it costs nothing for people who don't use them.
    private var tagFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(dataStore.allTags, id: \.self) { tag in
                    let isActive = activeTag == tag
                    Button {
                        withAnimation(AppTheme.Animations.quick) {
                            activeTag = isActive ? nil : tag
                        }
                    } label: {
                        Text(tag)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(isActive
                                    ? AppTheme.Colors.accentPrimary.opacity(0.22)
                                    : AppTheme.Colors.backgroundSecondary)
                            )
                            .foregroundStyle(isActive
                                ? AppTheme.Colors.accentPrimary
                                : AppTheme.Colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            tagPendingDeletion = tag
                        } label: {
                            Label("Delete Tag Everywhere…", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
        }
        .frame(height: 24)
        .confirmationDialog(
            "Delete the tag “\(tagPendingDeletion ?? "")” everywhere?",
            isPresented: Binding(
                get: { tagPendingDeletion != nil },
                set: { if !$0 { tagPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: tagPendingDeletion
        ) { tag in
            Button("Delete Tag", role: .destructive) {
                if activeTag == tag { activeTag = nil }
                dataStore.deleteTagEverywhere(tag)
            }
            Button("Cancel", role: .cancel) {}
        } message: { tag in
            let count = dataStore.conversationCount(taggedWith: tag)
            Text("It comes off \(count == 1 ? "the chat" : "all \(count) chats") it's on. The chats are kept.")
        }
    }

    /// The fold-out header over archived chats; its context menu deletes
    /// them all.
    private func archivedHeader(_ archived: [Conversation]) -> some View {
        Button {
            withAnimation(AppTheme.Animations.quick) { showsArchived.toggle() }
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(showsArchived ? 90 : 0))
                Text("ARCHIVED (\(archived.count))")
                    .tracking(1.2)
                Spacer()
            }
            .font(AppTheme.Typography.captionSecondary)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.top, AppTheme.Spacing.md)
        .accessibilityLabel(showsArchived ? "Hide archived chats" : "Show \(archived.count) archived chats")
        .contextMenu {
            Button("Delete All Archived\u{2026}", role: .destructive) {
                archivedPendingDeletion = archived
            }
        }
        .confirmationDialog(
            "Delete \(archivedPendingDeletion.count) archived chat\(archivedPendingDeletion.count == 1 ? "" : "s")?",
            isPresented: Binding(
                get: { !archivedPendingDeletion.isEmpty },
                set: { if !$0 { archivedPendingDeletion = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive, action: deleteArchivedPendingDeletion)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They\u{2019}re deleted for good, with what memory recalls of them. This can\u{2019}t be undone.")
        }
    }

    private func deleteArchivedPendingDeletion() {
        let doomed = archivedPendingDeletion
        archivedPendingDeletion = []
        dataStore.deleteConversations(doomed)
        leaveDeleted(doomed)
    }

    /// A new chat takes the place of the open one when it's deleted. With
    /// tabs, the next tab does as its own goes: from here, a new empty one
    /// was opened instead.
    private func leaveDeleted(_ deleted: [Conversation]) {
        guard layout != .tabbed, let open = selectedConversationID,
              deleted.contains(where: { $0.id == open }) else { return }
        selectedConversationID = nil
    }

    // MARK: - App Header
    
    private var appHeader: some View {
        HStack(spacing: isCompact ? 0 : AppTheme.Spacing.md) {
            if isCompact { Spacer(minLength: 0) }
            
            Image(systemName: "brain.head.profile")
                .accessibilityHidden(true)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(AppTheme.Colors.accentGradient)
            
            if !isCompact {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text("LocalMind")
                        .font(.system(size: 17, weight: .semibold, design: .serif))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                    
                    Text("Your private AI assistant")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
            
            // Custom Sidebar Toggle Button
            //
            // Tab layout owns this control in the tab strip, where it stays put
            // whether the drawer is open or shut. Keeping a second copy in the
            // sidebar header would mean two buttons for one piece of state —
            // and the header's copy disappears with the sidebar it toggles.
            if layout != .tabbed {
                HoverIconButton(
                    systemName: "sidebar.left",
                    size: isCompact ? 18 : 16,
                    baseColor: isCompact ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textSecondary,
                    hoverColor: isCompact ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textPrimary,
                    helpText: isCompact ? "Expand Sidebar" : "Collapse Sidebar"
                ) {
                    isCompact.toggle()
                }
            }

            if isCompact { Spacer(minLength: 0) }
        }
        .padding(.horizontal, isCompact ? AppTheme.Spacing.xs : AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.lg)
    }
    
    // MARK: - Tool Selector
    
    private var toolSelector: some View {
        VStack(spacing: AppTheme.Spacing.xs) {
            if !isCompact {
                HStack {
                    Text("TOOLS")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .tracking(1.2)
                    Spacer()
                    HoverIconButton(
                        systemName: "plus",
                        size: 11,
                        baseColor: AppTheme.Colors.textTertiary,
                        hoverColor: AppTheme.Colors.accentPrimary,
                        helpText: "New tool"
                    ) {
                        isCreatingTool = true
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.top, AppTheme.Spacing.md)
            } else {
                Spacer().frame(height: AppTheme.Spacing.md)
            }
            
            ToolButton(
                icon: ToolType.chat.icon,
                displayName: "Chat",
                isSelected: selectedSelection == .chat,
                isCompact: isCompact,
                unread: unread(in: .chat)
            ) {
                withAnimation(AppTheme.Animations.spring) {
                    leaveSearchForList()
                    selectedSelection = .chat
                    selectedConversationID = nil
                }
            }
            // Dropping a conversation here takes it out of its project or tool.
            .modifier(TakesChats { moveDroppedConversations($0, to: .chat) })
            .padding(.horizontal, AppTheme.Spacing.sm)

            ToolButton(icon: "wand.and.stars", displayName: "Studio", isSelected: false, isCompact: isCompact) {
                isStudioShown = true
            }
            .help("Notes, mind maps, podcasts, slides and more")
            .modifier(StudioPopover(isShown: $isStudioShown, edge: .trailing))
            .padding(.horizontal, AppTheme.Spacing.sm)

            ForEach(dataStore.customTools) { customTool in
                ToolButton(
                    icon: customTool.icon,
                    displayName: customTool.name,
                    isSelected: selectedSelection == .customTool(customTool.id),
                    isCompact: isCompact,
                    unread: unread(in: .customTool(customTool.id))
                ) {
                    withAnimation(AppTheme.Animations.spring) {
                        leaveSearchForList()
                        selectedSelection = .customTool(customTool.id)
                        selectedConversationID = nil
                    }
                }
                .modifier(TakesChats { moveDroppedConversations($0, to: .customTool(customTool.id)) })
                .padding(.horizontal, AppTheme.Spacing.sm)
                .contextMenu {
                    Button("Edit Tool…") { toolBeingEdited = customTool }
                    Button("Delete Tool…", role: .destructive) { toolPendingDeletion = customTool }
                }
            }
        }
        .padding(.bottom, AppTheme.Spacing.md)
        .sheet(isPresented: $isCreatingTool) {
            AddCustomToolView(dataStore: dataStore, aiManager: aiManager, onSaved: { tool in
                selectedSelection = .customTool(tool.id)
                selectedConversationID = nil
            }) { isCreatingTool = false }
        }
        .sheet(item: $toolBeingEdited) { tool in
            AddCustomToolView(dataStore: dataStore, aiManager: aiManager, existing: tool) { toolBeingEdited = nil }
        }
        .confirmsDeletion(of: $toolPendingDeletion, in: dataStore)
    }
    
    /// Chats with a new answer in a section that isn't showing: those of the
    /// one that is have their own dots in the list.
    private func unread(in selection: SidebarSelection) -> Int {
        let unseen = generationService.unseenFinished
        guard !unseen.isEmpty, selection != selectedSelection else { return 0 }
        return dataStore.conversations.count(where: {
            unseen.contains($0.id) && !$0.isArchived && SidebarSelection(for: $0) == selection
                && dataStore.belongsToActiveProfile($0.id)
        })
    }

    // MARK: - Projects

    @ViewBuilder
    private var projectsSection: some View {
        if !dataStore.projectsForActiveProfile.isEmpty || !isCompact {
            VStack(spacing: AppTheme.Spacing.xs) {
                if !isCompact {
                    HStack {
                        Text("PROJECTS")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .tracking(1.2)
                        Spacer()
                        HoverIconButton(
                            systemName: "plus",
                            size: 11,
                            baseColor: AppTheme.Colors.textTertiary,
                            hoverColor: AppTheme.Colors.accentPrimary,
                            helpText: "New project"
                        ) {
                            isCreatingProject = true
                        }
                    }
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.top, AppTheme.Spacing.md)
                }

                ForEach(dataStore.projectsForActiveProfile) { project in
                    projectRow(project)
                        .padding(.horizontal, AppTheme.Spacing.sm)
                }
            }
            .padding(.bottom, dataStore.projectsForActiveProfile.isEmpty ? 0 : AppTheme.Spacing.sm)
            .confirmationDialog(
                "Delete the project “\(projectPendingDeletion?.name ?? "")”?",
                isPresented: Binding(
                    get: { projectPendingDeletion != nil },
                    set: { if !$0 { projectPendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: projectPendingDeletion
            ) { project in
                Button("Delete Project", role: .destructive) { delete(project) }
                if let files = project.ownCollection(in: dataStore) {
                    Button("Delete Project and Its Files", role: .destructive) {
                        delete(project)
                        KnowledgeBaseStore.shared.dissolveCollection(files, deletingDocuments: true, stoppingFolders: true)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { project in
                let count = dataStore.conversations.filter { $0.projectID == project.id }.count
                let files = project.knowledgeCollections?.isEmpty == false ? " Its files stay in Your Documents unless you delete them too; the originals on disk aren't touched." : ""
                Text(count == 0
                     ? "Its instructions and defaults are removed.\(files)"
                     : "Its instructions and defaults are removed. Its \(count == 1 ? "chat moves" : "\(count) chats move") to Chats; none are deleted.\(files)")
            }

            if !dataStore.projectsForActiveProfile.isEmpty {
                Divider().overlay(AppTheme.Colors.divider)
                    .saysWhichFilesFailed { dataStore.project(withID: $0) != nil }
            }
        }
    }

    private func delete(_ project: Project) {
        if selectedSelection == .project(project.id) {
            selectedSelection = .chat
            selectedConversationID = nil
        }
        if KnowledgeBaseStore.shared.imports.ownerID == project.id { KnowledgeBaseStore.shared.imports.stop() }
        dataStore.deleteProject(project)
    }

    private func chatCountLabel(_ count: Int) -> String {
        count == 1 ? "1 chat" : "\(count) chats"
    }

    private func projectRow(_ project: Project) -> some View {
        let isSelected = selectedSelection == .project(project.id)
        let newReplies = unread(in: .project(project.id))
        return Button {
            withAnimation(AppTheme.Animations.spring) {
                leaveSearchForList()
                selectedSelection = .project(project.id)
                selectedConversationID = nil
            }
        } label: {
            HStack(spacing: isCompact ? 0 : AppTheme.Spacing.md) {
                Text(project.emoji)
                    .font(.system(size: 14))
                    .frame(width: 28, height: 24)
                if !isCompact {
                    Text(project.name)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(isSelected ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if newReplies > 0 { UnreadDot() }
                    let count = dataStore.conversationCount(inProject: project.id)
                    if let adding = KnowledgeBaseStore.shared.imports.label(forOwner: project.id) {
                        ProgressView().controlSize(.mini)
                        Text(adding)
                            .font(AppTheme.Typography.captionSecondary)
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    } else if count > 0 {
                        Text("\(count)")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if isCompact, newReplies > 0 { UnreadDot() }
            }
            .padding(.horizontal, isCompact ? AppTheme.Spacing.xs : AppTheme.Spacing.md)
            .padding(.vertical, 5)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(isSelected ? AppTheme.Colors.accentPrimary.opacity(0.12) : Color.clear)
            }
            .overlay {
                if dropTargetProjectID == project.id {
                    RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                        .strokeBorder(AppTheme.Colors.accentPrimary, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .help(isCompact ? project.name : "")
        }
        .buttonStyle(.plain)
        // Collapsed, the row is only its emoji.
        .accessibilityLabel(project.name)
        .accessibilityValue(
            [chatCountLabel(dataStore.conversationCount(inProject: project.id)), UnreadDot.spoken(newReplies)]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .dropDestination(for: ProjectDrop.self) { items, _ in
            var files: [URL] = []
            var chats: [String] = []
            for item in items {
                switch item {
                case .file(let url): if url.isFileURL { files.append(url) }
                case .chats(let payload): chats.append(payload)
                }
            }
            if !files.isEmpty, KnowledgeBaseStore.shared.isAvailable {
                project.add(files, in: dataStore)
                return true
            }
            return moveDroppedConversations(chats, to: .project(project.id))
        } isTargeted: { targeted in
            if targeted {
                dropTargetProjectID = project.id
            } else if dropTargetProjectID == project.id {
                dropTargetProjectID = nil
            }
        }
        .contextMenu {
            Button {
                editingProject = project
            } label: {
                Label("Edit Project…", systemImage: "pencil")
            }
            Button {
                project.addPickedFiles(in: dataStore)
            } label: {
                Label("Add Files…", systemImage: "doc.badge.plus")
            }
            .disabled(!KnowledgeBaseStore.shared.isAvailable)
            if KnowledgeBaseStore.shared.imports.ownerID == project.id {
                Button("Stop Adding Files") { KnowledgeBaseStore.shared.imports.stop() }
            }
            Divider()
            Button(role: .destructive) {
                projectPendingDeletion = project
            } label: {
                Label("Delete Project…", systemImage: "trash")
            }
        }
    }

    // MARK: - Conversation List

    /// The list, with its tag filter and search let go of when they no
    /// longer apply.
    private var scopedConversationList: some View {
        conversationList
            // A filter that survives into a section with no matches looks like
            // an empty app, so it clears when the section changes.
            .onChange(of: selectedSelection) { _, _ in
                activeTag = nil
                chosenChats.clear()
            }
            // A project deleted in another window while it was showing: a new
            // chat would have been made in it.
            .onChange(of: dataStore.projectsForActiveProfile.map(\.id)) { _, projects in
                if case .project(let id) = selectedSelection, !projects.contains(id) { selectedSelection = .chat }
            }
            // Opened some other way, a chat has to show as the open one.
            .onChange(of: selectedConversationID) { _, _ in chosenChats.clear() }
            // In a window left open overnight, yesterday's chats were still
            // under Today. It isn't always said on the main thread.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                dayBegan = Date()
            }
            // Tags and search words are the last profile's own.
            .onChange(of: profileStore.currentProfileID) { _, _ in
                activeTag = nil
                chosenChats.clear()
                exitSearch()
            }
    }

    private var conversationList: some View {
        VStack(spacing: AppTheme.Spacing.xs) {
            if !isCompact {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if isSearching {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Image(systemName: "magnifyingglass")
                                .accessibilityHidden(true)
                                .font(.system(size: 11))
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                            TextField("Search...", text: $searchQuery)
                                .textFieldStyle(.plain)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.Colors.textPrimary)
                                .focused($isSearchFocused)
                                // Escape exits the search field. `.onKeyPress`
                                // (macOS 14+) consumes the event so the system
                                // beep doesn't fire.
                                .onKeyPress(.escape) {
                                    exitSearch()
                                    return .handled
                                }
                                // Return opens a result, as in every other
                                // search: it did nothing, and a chat found
                                // by typing needed the mouse to open.
                                .onSubmit(openFoundChat)
                                .onChange(of: searchQuery) { foundChatID = nil }
                                .modifier(SearchResultKeys(isOn: isSearchFocused && hasSearchWords, move: moveFoundChat))
                        }

                        Button {
                            exitSearch()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(AppTheme.Colors.textTertiary)
                        }
                        .buttonStyle(.roomy)
                        .help("Close search (Esc)")
                        .accessibilityLabel("Close search")
                    } else {
                        Text("RECENT")
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .tracking(1.2)

                        Spacer()

                        HoverIconButton(
                            systemName: "magnifyingglass",
                            size: 12,
                            baseColor: AppTheme.Colors.textTertiary,
                            hoverColor: AppTheme.Colors.textPrimary,
                            helpText: "Search chats (⌥⌘F)",
                            action: openSearch
                        )

                        HoverIconButton(
                            systemName: "plus.circle.fill",
                            size: 16,
                            baseColor: AppTheme.Colors.textTertiary,
                            hoverColor: AppTheme.Colors.accentPrimary,
                            helpText: "New conversation",
                            action: onNewConversation
                        )
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.top, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.xs)
            } else {
                HoverIconButton(
                    systemName: "plus.circle.fill",
                    size: 16,
                    baseColor: AppTheme.Colors.textTertiary,
                    hoverColor: AppTheme.Colors.accentPrimary,
                    helpText: "New conversation",
                    action: onNewConversation
                )
                .padding(.top, AppTheme.Spacing.md)
            }

            if !isCompact, !hasSearchWords, !dataStore.allTags.isEmpty {
                tagFilterBar
            }

            ScrollViewReader { listProxy in
                ScrollView {
                    LazyVStack(spacing: AppTheme.Spacing.xxs) {
                        let conversations = listedConversations
                        let returnOpens = isSearchFocused && hasSearchWords ? foundChat(in: conversations)?.id : nil

                        if conversations.isEmpty {
                            if !isCompact {
                                VStack(spacing: AppTheme.Spacing.xs) {
                                    Text(emptyListMessage)
                                        .font(AppTheme.Typography.captionSecondary)
                                        .foregroundStyle(AppTheme.Colors.textTertiary)
                                        .multilineTextAlignment(.center)
                                    // A tag filter that hides everything used to
                                    // read "No conversations yet".
                                    if !hasSearchWords, activeTag != nil {
                                        Button("Show all") { activeTag = nil }
                                            .buttonStyle(.link)
                                            .font(AppTheme.Typography.captionSecondary)
                                    } else if !hasSearchWords, dataStore.conversationsForActiveProfile(includeArchived: true).isEmpty {
                                        Button("Import chats from other apps…") {
                                            UserDefaults.standard.set(SettingsView.SettingsTab.data.rawValue,
                                                                      forKey: SettingsView.deepLinkTabKey)
                                            openSettings()
                                        }
                                        .buttonStyle(.link)
                                        .font(AppTheme.Typography.captionSecondary)
                                    }
                                }
                                .padding(.top, AppTheme.Spacing.xl)
                            }
                        } else {
                            // Headed by when each was last active; search results
                            // aren't pinned first, so they're grouped by date alone.
                            let grouper = Conversation.ListGrouper(now: max(Date(), dayBegan))
                            let groups = conversations.map {
                                grouper.group(lastActive: $0.updatedAt, isPinned: !hasSearchWords && $0.isPinned)
                            }
                            ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                                // One view for each chat, header and all, known by the
                                // chat's id as ForEach has it. With the header beside the
                                // row, or an `.id` on it, SwiftUI made every row of a long
                                // history to count them, each time a chat was opened.
                                VStack(spacing: AppTheme.Spacing.xxs) {
                                    if !isCompact, index == 0 || groups[index] != groups[index - 1] {
                                        Text(groups[index].uppercased())
                                            .font(AppTheme.Typography.captionSecondary)
                                            .foregroundStyle(AppTheme.Colors.textTertiary)
                                            .tracking(1.2)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, AppTheme.Spacing.lg)
                                            .padding(.top, index == 0 ? AppTheme.Spacing.xs : AppTheme.Spacing.md)
                                            .padding(.bottom, AppTheme.Spacing.xxs)
                                            .accessibilityAddTraits(.isHeader)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        ConversationRow(
                                            conversation: conversation,
                                            isSelected: chosenChats.isEmpty
                                                ? selectedConversationID == conversation.id
                                                : chosenChats.contains(conversation.id),
                                            isCompact: isCompact,
                                            isGeneratingResponse: generationService.isStreaming(conversation.id),
                                            hasUnseenReply: generationService.hasUnseenReply(conversation.id)
                                        ) {
                                            clicked(conversation)
                                        }
                                        if !isCompact, hasSearchWords,
                                           let snippet = dataStore.searchSnippet(for: conversation, query: searchQuery) {
                                            SearchSnippetView(snippet: snippet, term: searchQuery)
                                                .padding(.leading, AppTheme.Spacing.lg)
                                                .padding(.trailing, AppTheme.Spacing.sm)
                                        }
                                    }
                                    .modifier(ReturnOpensOutline(isOn: conversation.id == returnOpens))
                                    .padding(.horizontal, AppTheme.Spacing.sm)
                                    // Drag onto a project to move it there.
                                    .draggable(dragPayload(for: conversation))
                                    .contextMenu { rowMenu(for: conversation, in: conversations) }
                                }
                            }
                        }

                        // Archived chats stay out of the list but within reach;
                        // archiving used to leave search as the only way back.
                        let archived = !hasSearchWords && !isCompact && activeTag == nil
                            ? dataStore.archivedConversations(for: selectedSelection) : []
                        if !archived.isEmpty {
                            archivedHeader(archived)

                            if showsArchived {
                                ForEach(archived) { conversation in
                                    ConversationRow(
                                        conversation: conversation,
                                        isSelected: selectedConversationID == conversation.id
                                    ) {
                                        selectedConversationID = conversation.id
                                    }
                                    .padding(.horizontal, AppTheme.Spacing.sm)
                                    .contextMenu {
                                        Button {
                                            dataStore.toggleArchive(conversation)
                                        } label: {
                                            Label("Unarchive", systemImage: "tray.and.arrow.up")
                                        }
                                        Divider()
                                        Button(role: .destructive) {
                                            conversationPendingDeletion = conversation
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, AppTheme.Spacing.md)
                }
                // ⌃Tab and ⇧⌃Tab step through the chats as listed, as they
                // step through tabs in the tabbed layout.
                .onChange(of: adjacentChatRequest) { _, request in
                    guard let request,
                          let id = ChatTabBar.tab(after: selectedConversationID, in: listedConversations.map(\.id), step: request.step)
                    else { return }
                    selectedConversationID = id
                }
                // A chat chosen anywhere else — ⌃Tab, ⌘T, a link, a
                // notification, Undo — is brought into view in the list.
                // Without an anchor a row already showing doesn't move.
                .onChange(of: selectedConversationID) { _, id in
                    guard let id, listedConversations.contains(where: { $0.id == id }) else { return }
                    // Not animated: see `scrollToBottom` in ChatView.
                    listProxy.scrollTo(id)
                }
                .onChange(of: foundChatID) { _, id in
                    if let id { listProxy.scrollTo(id) }
                }
            }
        }
    }
    
    /// The chats chosen with ⌘ and ⇧, those the list shows: one a search or a
    /// tag has since hidden must not be deleted unseen.
    private var chosenConversations: [Conversation] {
        chosenChats.isEmpty ? [] : listedConversations.filter { chosenChats.contains($0.id) }
    }

    /// A click on a chat in the list: with ⌘ or ⇧ it's chosen along with
    /// others, otherwise it opens.
    private func clicked(_ conversation: Conversation) {
        let keys = NSApp.currentEvent?.modifierFlags ?? []
        if !isCompact, keys.contains(.command) || keys.contains(.shift) {
            let listed = listedConversations.map(\.id)
            if keys.contains(.shift) {
                chosenChats.extend(to: conversation.id, open: selectedConversationID, in: listed)
            } else {
                chosenChats.toggle(conversation.id, open: selectedConversationID, in: listed)
            }
            return
        }
        chosenChats.clear()
        open(conversation)
    }

    /// The search result Return opens.
    private func foundChat(in results: [Conversation]) -> Conversation? {
        results.first { $0.id == foundChatID } ?? results.first
    }

    private func moveFoundChat(_ step: Int) {
        let results = listedConversations
        foundChatID = SearchResultKeys.result(from: foundChatID, in: results.map(\.id), step: step)
        // The keyboard stays in the field, so VoiceOver has to be told.
        if let found = foundChat(in: results) {
            AccessibilityNotification.Announcement(found.title).post()
        }
    }

    private func openFoundChat() {
        guard hasSearchWords, let found = foundChat(in: listedConversations) else { return }
        chosenChats.clear()
        open(found)
    }

    private func open(_ conversation: Conversation) {
        // Opened from a search: the chat finds the words in it.
        if hasSearchWords {
            PendingChatFind.queries[conversation.id] = searchQuery
            NotificationCenter.default.post(name: .findInConversation, object: conversation.id)
        }
        withAnimation(AppTheme.Animations.quick) {
            if hasSearchWords { showList(of: conversation.id) }
            selectedConversationID = conversation.id
        }
    }

    /// Dragging one of several chosen chats takes them all.
    private func dragPayload(for conversation: Conversation) -> String {
        guard chosenChats.contains(conversation.id) else { return ConversationDrag.payload(for: conversation.id) }
        return chosenConversations.map { ConversationDrag.payload(for: $0.id) }.joined(separator: "\n")
    }

    private func chosenMenu(_ chosen: [Conversation]) -> ChosenChatsMenu {
        ChosenChatsMenu(
            chosen: chosen, dataStore: dataStore,
            newTag: {
                taggingConversations = chosen
                newTagName = ""
            },
            delete: { chosenPendingDeletion = chosen },
            done: { chosenChats.clear() }
        )
    }

    private func deleteChosenPendingDeletion() {
        let doomed = chosenPendingDeletion
        chosenPendingDeletion = []
        chosenChats.clear()
        guard let first = doomed.first else { return }
        dataStore.deleteConversations(doomed, undoable: true)
        registerUndo(ofDeleting: first.id, count: doomed.count)
        leaveDeleted(doomed)
    }

    @ViewBuilder
    private var chosenBar: some View {
        let chosen = chosenConversations
        if !isCompact, !chosen.isEmpty {
            ChosenChatsBar(chosen: chosen, menu: chosenMenu(chosen)) { chosenChats.clear() }
                .confirmationDialog(
                    "Delete \(chosenPendingDeletion.count) chat\(chosenPendingDeletion.count == 1 ? "" : "s")?",
                    isPresented: Binding(
                        get: { !chosenPendingDeletion.isEmpty },
                        set: { if !$0 { chosenPendingDeletion = [] } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive, action: deleteChosenPendingDeletion)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The chats and everything LocalMind remembers from them are removed. Edit → Undo brings them back.")
                }
        }
    }

    /// A right-click on a chat; on one of several chosen, it's for them all.
    @ViewBuilder
    private func rowMenu(for conversation: Conversation, in listed: [Conversation]) -> some View {
        if chosenChats.ids.count > 1, chosenChats.contains(conversation.id) {
            chosenMenu(listed.filter { chosenChats.contains($0.id) })
        } else {
            singleMenu(for: conversation)
        }
    }

    @ViewBuilder
    private func singleMenu(for conversation: Conversation) -> some View {
        Button {
            newTitle = conversation.title
            renamingConversation = conversation
        } label: {
            Label("Rename…", systemImage: "pencil")
        }

        Button {
            dataStore.togglePin(conversation)
        } label: {
            Label(conversation.isPinned ? "Unpin" : "Pin to top",
                  systemImage: conversation.isPinned ? "pin.slash" : "pin")
        }

        Button {
            dataStore.toggleArchive(conversation)
        } label: {
            Label(conversation.isArchived ? "Unarchive" : "Archive",
                  systemImage: conversation.isArchived ? "tray.and.arrow.up" : "archivebox")
        }

        Divider()

        Menu {
            // Existing tags first, so the vocabulary
            // converges instead of every chat inventing
            // its own spelling.
            ForEach(dataStore.allTags, id: \.self) { tag in
                Button {
                    if conversation.tags.contains(tag) {
                        dataStore.removeTag(tag, from: conversation)
                    } else {
                        dataStore.addTag(tag, to: conversation)
                    }
                } label: {
                    Label(tag, systemImage: conversation.tags.contains(tag) ? "checkmark" : "tag")
                }
            }
            if !dataStore.allTags.isEmpty { Divider() }
            Button {
                taggingConversations = [conversation]
                newTagName = ""
            } label: {
                Label("New Tag…", systemImage: "plus")
            }
        } label: {
            Label("Tags", systemImage: "tag")
        }

        Button {
            selectedConversationID = dataStore.duplicateConversation(conversation).id
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }

        Button {
            FrontWindow.pendingConversationID = conversation.id
            openWindow(id: "main")
        } label: {
            Label("Open in New Window", systemImage: "macwindow.badge.plus")
        }

        Button {
            let link = ConversationLink.url(for: conversation.id)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.absoluteString, forType: .string)
        } label: {
            Label("Copy Link", systemImage: "link")
        }

        Button {
            mergeSource = conversation
        } label: {
            Label("Merge into…", systemImage: "arrow.triangle.merge")
        }

        MoveMenu(chats: [conversation], dataStore: dataStore)

        Divider()

        Button(role: .destructive) {
            conversationPendingDeletion = conversation
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func openSearch() {
        withAnimation(AppTheme.Animations.quick) {
            isSearching = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            isSearchFocused = true
        }
    }

    // MARK: - Status Footer
    
    /// "Deleted …  Undo" under the list for a few seconds after a delete.
    private func undoDeleteBar(_ deleted: DataStore.DeletedConversation) -> some View {
        Group {
            if isCompact {
                HoverIconButton(
                    systemName: "arrow.uturn.backward",
                    size: 14,
                    baseColor: AppTheme.Colors.textSecondary,
                    hoverColor: AppTheme.Colors.textPrimary,
                    helpText: "Undo Delete of \(deleted.name)"
                ) {
                    undoDelete()
                }
                .padding(.vertical, AppTheme.Spacing.xs)
            } else {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Image(systemName: "trash")
                        .accessibilityHidden(true)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                    Text("Deleted \(deleted.name)")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Undo") { undoDelete() }
                        .controlSize(.small)
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.xs)
            }
        }
        .transition(.opacity)
        // Offered for a while; after that, Edit → Undo is the way back.
        .task(id: deleted.deletedAt) {
            try? await Task.sleep(for: .seconds(DataStore.undoOfferPeriod))
            guard !Task.isCancelled else { return }
            withAnimation(AppTheme.Animations.quick) { undoBarDismissedFor = deleted.deletedAt }
        }
    }

    private func undoDelete() {
        // The Edit menu's Undo would now restore nothing.
        undoManager?.removeAllActions(withTarget: dataStore)
        guard let id = dataStore.undoDelete() else { return }
        withAnimation(AppTheme.Animations.quick) {
            showList(of: id)
            selectedConversationID = id
        }
    }

    /// The list a chat is in, as wherever else one is opened: found by a
    /// search in another project, it wasn't among those listed once the search
    /// was closed, and the next new chat wasn't made in its project.
    private func showList(of id: UUID) {
        guard let conversation = dataStore.conversations.first(where: { $0.id == id }) else { return }
        let list = SidebarSelection(for: conversation)
        if selectedSelection != list { selectedSelection = list }
    }

    /// Puts "Undo Merge" in the Edit menu: both chats come back as they were.
    private func registerUndo(ofMerge undo: DataStore.MergeUndo) {
        undoManager?.registerUndo(withTarget: dataStore) { store in
            MainActor.assumeIsolated {
                if store.undoMerge(undo) {
                    NotificationCenter.default.post(name: .openConversation, object: undo.source.id)
                } else {
                    NSSound.beep()
                }
            }
        }
        undoManager?.setActionName("Merge Chats")
    }

    /// Puts "Undo Delete Chat" in the Edit menu. It opens the chat it brings
    /// back in the front window, as the Undo button does.
    private func registerUndo(ofDeleting id: UUID, count: Int = 1) {
        Self.registerUndo(ofDeleting: id, count: count, in: dataStore, with: undoManager)
    }

    /// Edit → Undo Delete Chat, for the chat just deleted with `undoable`.
    static func registerUndo(
        ofDeleting id: UUID, count: Int = 1, in dataStore: DataStore, with undoManager: UndoManager?
    ) {
        guard let undoManager else { return }
        // Only the latest delete can be undone.
        undoManager.removeAllActions(withTarget: dataStore)
        undoManager.registerUndo(withTarget: dataStore) { store in
            MainActor.assumeIsolated {
                guard store.recentlyDeleted?.id == id, let restored = store.undoDelete() else { return }
                NotificationCenter.default.post(name: .openConversation, object: restored)
            }
        }
        undoManager.setActionName(count == 1 ? "Delete Chat" : "Delete \(count) Chats")
    }

    private var statusFooter: some View {
        Group {
            if isCompact {
                VStack(spacing: AppTheme.Spacing.lg) {
                    // Profile + settings grouped at the top of the vertical
                    // footer (the "bottom-left" cluster in compact form).
                    profileButton(size: 22)

                    settingsButton(size: 14)

                    helpButton(size: 14)

                    HoverIconButton(
                        systemName: colorScheme == .dark ? "moon.fill" : "sun.max.fill",
                        size: 14,
                        baseColor: AppTheme.Colors.textTertiary,
                        hoverColor: AppTheme.Colors.textPrimary,
                        helpText: colorScheme == .dark ? "Switch to Light Mode" : "Switch to Dark Mode"
                    ) {
                        switchAppearance()
                    }

                    StatusBadge(
                        backend: aiManager.currentBackend,
                        statusMessage: aiManager.statusMessage,
                        modelName: activeModelName,
                        isCompact: true
                    )
                }
                .padding(.vertical, AppTheme.Spacing.md)
            } else {
                HStack(spacing: AppTheme.Spacing.sm) {
                    // Left cluster: profile + settings + theme toggle.
                    profileButton(size: 20)

                    settingsButton(size: 12)

                    helpButton(size: 12)

                    HoverIconButton(
                        systemName: colorScheme == .dark ? "moon.fill" : "sun.max.fill",
                        size: 12,
                        baseColor: AppTheme.Colors.textTertiary,
                        hoverColor: AppTheme.Colors.textPrimary,
                        helpText: colorScheme == .dark ? "Switch to Light Mode" : "Switch to Dark Mode"
                    ) {
                        switchAppearance()
                    }

                    Spacer()

                    // Right cluster: model selector + connection status.
                    modelSelector

                    StatusBadge(
                        backend: aiManager.currentBackend,
                        statusMessage: aiManager.statusMessage,
                        modelName: activeModelName,
                        isCompact: false
                    )
                }
                .padding(AppTheme.Spacing.md)
            }
        }
    }
    
    /// The model name the active backend is currently using, if any — surfaced
    /// in the connection-status popover.
    private var activeModelName: String? {
        switch aiManager.currentBackend {
        case .ollama: return aiManager.selectedOllamaModel
        case .openAICompatible: return aiManager.selectedOpenAIModel
        case .appleFoundationModels, .none: return nil
        }
    }

    /// Inline model picker for the active backend. Hidden when the backend
    /// exposes no selectable models (e.g. Apple Foundation Models, or before
    /// a connection is established).
    @ViewBuilder
    private var modelSelector: some View {
        if aiManager.currentBackend == .ollama && !aiManager.chatOllamaModels.isEmpty {
            Picker("Model", selection: Binding(
                get: { aiManager.selectedOllamaModel },
                set: { newValue in
                    Task { await aiManager.selectModel(newValue, for: .ollama) }
                }
            )) {
                ForEach(aiManager.chatOllamaModels, id: \.name) { model in
                    Text(model.runsInCloud ? "\(model.name) (in the cloud)" : model.name).tag(model.name)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 120)
        } else if aiManager.currentBackend == .openAICompatible && !aiManager.chatOpenAIModels.isEmpty {
            Picker("Model", selection: Binding(
                get: { aiManager.selectedOpenAIModel },
                set: { newValue in
                    Task { await aiManager.selectModel(newValue, for: .openAICompatible) }
                }
            )) {
                ForEach(aiManager.chatOpenAIModels) { model in
                    Text(model.id).tag(model.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 120)
        }
    }

    /// Moves the conversations named by dropped drag payloads. Returns whether
    /// anything was moved, which tells the drop whether it was accepted.
    private func moveDroppedConversations(_ payloads: [String], to list: SidebarSelection) -> Bool {
        var moved = false
        for id in payloads.flatMap(ConversationDrag.conversationIDs(in:)) {
            guard let conversation = dataStore.conversations.first(where: { $0.id == id }) else { continue }
            dataStore.moveConversation(conversation, to: list)
            moved = true
        }
        if moved { chosenChats.clear() }
        return moved
    }

    /// A list that's clicked during a search is what's wanted next: it was
    /// chosen, and the search's results stayed in front of its chats.
    private func leaveSearchForList() {
        if hasSearchWords { exitSearch() }
    }

    /// Collapses the search bar back to the "RECENT" header. Used by both
    /// the X button and the Escape key while the search field is focused.
    private func exitSearch() {
        withAnimation(AppTheme.Animations.quick) {
            searchQuery = ""
            isSearching = false
        }
        isSearchFocused = false
        NotificationCenter.default.post(name: .keyboardIsFree, object: nil)
    }

    /// Opens the macOS Settings window
    private func openSettings() {
        if #available(macOS 13.0, *) {
            openSettingsAction()
        } else {
            #if os(macOS)
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            #endif
        }
        #if os(macOS)
        NSApp.activate()
        #endif
    }
    
    /// Flips to the appearance not on screen and holds it, leaving "Match
    /// System" if it was on.
    private func switchAppearance() {
        let target = AppAppearance.opposite(of: colorScheme)
        let stored = target.storedValues(currentDarkMode: isDarkMode)
        matchSystemAppearance = stored.matchSystem
        isDarkMode = stored.isDarkMode
    }

    /// Small avatar pip in the status footer. Tapping it opens a popover with
    /// the active profile's identity, a shortcut into Profile settings, and
    /// Sign Out. Falls back to a generic icon when no profile is signed in
    /// (shouldn't happen here since we gate the whole app on sign-in, but
    /// keeps the view defensible).
    private func profileButton(size: CGFloat) -> some View {
        Button {
            showingProfileMenu.toggle()
        } label: {
            Group {
                if let profile = profileStore.currentProfile {
                    AvatarCircle(initials: profile.initials, size: size, imageData: profile.avatarImageData)
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: size * 0.9))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
            .help(profileStore.currentProfile?.displayName ?? "Profile")
        }
        .buttonStyle(.roomy)
        .accessibilityLabel("Profile: \(profileStore.currentProfile?.displayName ?? "not signed in")")
        .popover(isPresented: $showingProfileMenu, arrowEdge: .top) {
            profileMenu
        }
    }

    @ViewBuilder
    private var profileMenu: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let profile = profileStore.currentProfile {
                HStack(spacing: AppTheme.Spacing.md) {
                    AvatarCircle(initials: profile.initials, size: 40, imageData: profile.avatarImageData)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName)
                            .font(.headline)
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                        if !profile.email.isEmpty {
                            Text(profile.email)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(signInMethodLabel(profile.signInMethod))
                            .font(.caption2)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                    }
                }

                Divider()

                Button {
                    showingProfileMenu = false
                    // Deep-link to Profile tab: SettingsView reads this
                    // once on appear and clears it. See SettingsView.deepLinkTabKey.
                    UserDefaults.standard.set(SettingsView.SettingsTab.profile.rawValue,
                                              forKey: SettingsView.deepLinkTabKey)
                    openSettings()
                } label: {
                    Label("Manage Profile…", systemImage: "person.crop.circle.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.roomy)

                Button(role: .destructive) {
                    showingProfileMenu = false
                    profileStore.signOut()
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(AppTheme.Colors.statusOffline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.roomy)
            } else {
                Text("Not signed in")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 260)
    }

    private func signInMethodLabel(_ method: SignInMethod) -> String {
        switch method {
        case .apple:  return "Signed in with Apple"
        case .google: return "Signed in with Google (local)"
        case .email:  return "Local profile"
        case .guest:  return "Guest profile"
        }
    }

    // MARK: - Help

    private func helpButton(size: CGFloat) -> some View {
        Button {
            showingHelp.toggle()
        } label: {
            HoverIconLabel(systemName: "questionmark.circle", size: size, helpText: "Keyboard shortcuts & tips")
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingHelp, arrowEdge: .top) {
            helpPopover
        }
    }

    /// In two columns: as one list it was taller than the window, and lost its
    /// title and its last tips past the popover's edges.
    private var helpPopover: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Shortcuts & Tips")
                .font(.headline)

            HStack(alignment: .top, spacing: AppTheme.Spacing.xl) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    helpHeading("Chats")
                    shortcutRow("⌘N", layout == .tabbed ? "New tab" : "New conversation")
                    shortcutRow("⇧⌘N", "New window")
                    shortcutRow("⌥⌘N", "New temporary chat")
                    // Only advertise the tab bindings where they exist — in the
                    // sidebar layout ⌘W still closes the window.
                    shortcutRow("⌘K", "Go to anything: chats, commands, documents")
                    shortcutRow("⌘T", "Open conversation…")
                    shortcutRow("⇧⌘B", "Bookmarked answers")
                    shortcutRow("⇧⌘Y", "Study: flashcards and quizzes")
                    shortcutRow("⌥⌘P", "Slides: make and show a presentation")
                    shortcutRow("⌥⌘E", "Write a report from your documents")
                    shortcutRow("⌥⌘L", "Translate a text or a file")
                    shortcutRow("⌥⌘A", "Podcasts: hear two voices talk about a subject")
                    shortcutRow("⌥⌘J", "Notes: write your own, with your model at hand")
                    shortcutRow("⌥⌘O", "Reader: books and articles, with explanations at hand")
                    shortcutRow("⌥⌘B", "Tables: ask a spreadsheet or statement, with exact totals")
                    shortcutRow("⌥⌘I", "Mind Maps: see a subject drawn as branches")
                    shortcutRow("⌥⌘R", "Record a meeting")
                    if layout == .tabbed {
                        shortcutRow("⌘W", "Close tab")
                        shortcutRow("⇧⌘T", "Reopen closed tab")
                        shortcutRow("⌘1…⌘9", "Tab at that place; ⌘9 the last")
                    }
                    shortcutRow("⌃⇥ / ⇧⌃⇥", layout == .tabbed ? "Next / previous tab" : "Next / previous chat")
                    shortcutRow("⌘ or ⇧ click", "Select several chats in the sidebar")
                    shortcutRow("⌥⌘F", "Search all chats (↑ ↓ choose, ↩ opens)")
                    shortcutRow("⌘F", "Search this conversation")
                    shortcutRow("⌘G / ⇧⌘G", "Next / previous match")
                    shortcutRow("Esc", "Exit search")
                    shortcutRow("⇧⌘D", "Your Documents")
                    shortcutRow("⌘P", "Print this conversation")
                    shortcutRow("⌃⌘S", "Toggle the sidebar")
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    helpHeading("Messages")
                    shortcutRow("↩ or ⌘↩", "Send message, or line it up during an answer")
                    shortcutRow("⌥↩", "New line in the message")
                    shortcutRow("Esc or ⌘.", "Stop the answer coming in")
                    shortcutRow("⌘R", "Regenerate the last answer")
                    shortcutRow("⇧⌘C", "Copy the last answer")
                    shortcutRow("⇧⌘R", "Quote the selected text in your reply")
                    shortcutRow("↑ ↓", "Cycle previous prompts")
                    shortcutRow("/", "Saved prompts, by name")
                    shortcutRow("⌘L", "Go to the message box")
                    shortcutRow("⌘V", "Paste an image or text")
                    shortcutRow("⌘+ / ⌘− / ⌘0", "Bigger / smaller / standard text")
                    shortcutRow("⇧⌘F", "Focus Timer")
                    // Only advertise the global hotkey when it's actually armed —
                    // otherwise the row would lie. Shows the user's real binding.
                    if globalShortcutEnabled {
                        shortcutRow(HotkeyManager.shared.currentShortcutDescription(), "Toggle floating bubble")
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                tipRow("doc.badge.plus", "Drop files, a folder, an image or a web link into the chat")
                tipRow("arrow.triangle.branch", "Right-click an answer → New Chat from Here to try another direction")
                tipRow("text.badge.checkmark", "In any app, right-click selected text → Services to correct, rewrite or summarize it")
                tipRow("slider.horizontal.3", "Set custom instructions per conversation from the chat header")
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 640, alignment: .leading)
    }

    private func helpHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .accessibilityAddTraits(.isHeader)
    }

    private func shortcutRow(_ keys: String, _ label: String) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Text(keys)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .frame(width: 96, alignment: .leading)
            Text(label)
                .font(.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func tipRow(_ icon: String, _ label: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Colors.accentPrimary)
                .frame(width: 18)
            Text(label)
                .font(.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    @ViewBuilder
    private func settingsButton(size: CGFloat) -> some View {
        if #available(macOS 14.0, *) {
            SettingsLink {
                HoverIconLabel(systemName: "gearshape", size: size, helpText: "Settings")
            }
            .buttonStyle(.plain)
        } else {
            HoverIconButton(
                systemName: "gearshape",
                size: size,
                baseColor: AppTheme.Colors.textTertiary,
                hoverColor: AppTheme.Colors.textPrimary,
                helpText: "Settings"
            ) {
                openSettings()
            }
        }
    }
}

/// A conversation dragged in the sidebar travels as plain text with a prefix.
/// Text needs no custom type declared in Info.plist, and the prefix keeps an
/// unrelated text drop from being mistaken for a conversation.
nonisolated enum ConversationDrag {
    static let prefix = "localmind-conversation:"

    static func payload(for id: UUID) -> String {
        prefix + id.uuidString
    }

    /// The chats of a drag of several, a line each.
    static func conversationIDs(in payload: String) -> [UUID] {
        payload.split(separator: "\n").compactMap { conversationID(from: String($0)) }
    }

    static func conversationID(from payload: String) -> UUID? {
        guard payload.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(payload.dropFirst(prefix.count)))
    }
}

struct HoverIconLabel: View {
    let systemName: String
    let size: CGFloat
    let helpText: String
    
    @State private var isHovering = false
    
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size))
            .foregroundStyle(isHovering ? AppTheme.Colors.textPrimary : AppTheme.Colors.textTertiary)
            .padding(AppTheme.Spacing.xs)
            .background {
                RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall)
                    .fill(isHovering ? AppTheme.Colors.hover : Color.clear)
            }
            .scaleEffect(isHovering ? 1.05 : 1.0)
            .help(helpText)
            // Without it VoiceOver read the symbol's name, "gearshape".
            .accessibilityLabel(helpText)
            .onHover { hovering in
                withAnimation(AppTheme.Animations.quick) {
                    isHovering = hovering
                }
            }
    }
}

struct MergeTargetPicker: View {
    let source: Conversation
    let allConversations: [Conversation]
    let onPick: (Conversation) -> Void
    let onCancel: () -> Void
    @State private var search = ""

    private var found: [Conversation] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return candidates.filter { chat in words.allSatisfy { chat.title.localizedStandardContains($0) } }
    }

    private var candidates: [Conversation] {
        allConversations
            .filter { $0.id != source.id && !$0.messages.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Merge Conversation")
                        .font(AppTheme.Typography.headline)
                    Text("Append messages from \"\(source.title)\" into another conversation. The source will be deleted.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            if candidates.isEmpty {
                Text("No other conversations to merge into.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
            } else {
                TextField("Search conversations…", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search conversations")
                if found.isEmpty {
                    Text("No matches for \"\(search)\"")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding()
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(found) { target in
                            Button {
                                onPick(target)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(target.title)
                                            .font(AppTheme.Typography.body)
                                            .foregroundStyle(AppTheme.Colors.textPrimary)
                                        Text("\(target.messages.count) messages • \(target.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(AppTheme.Typography.captionSecondary)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.right")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(AppTheme.Spacing.sm)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(AppTheme.Colors.backgroundSecondary.opacity(0.5))
                            )
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: 480, height: 420)
    }
}

/// Renders a search snippet with the matched term highlighted.
struct SearchSnippetView: View {
    let snippet: String
    let term: String

    private var attributed: AttributedString {
        var attributed = AttributedString(snippet)
        attributed.foregroundColor = .secondary
        guard let match = Self.highlight(in: snippet, term: term) else { return attributed }
        let characters = attributed.characters
        let attrStart = characters.index(characters.startIndex, offsetBy: match.lowerBound)
        let attrEnd = characters.index(attrStart, offsetBy: match.count)
        attributed[attrStart..<attrEnd].foregroundColor = AppTheme.Colors.textPrimary
        attributed[attrStart..<attrEnd].font = AppTheme.Typography.captionSecondary.weight(.semibold)
        attributed[attrStart..<attrEnd].backgroundColor = AppTheme.Colors.accentPrimary.opacity(0.25)
        return attributed
    }

    /// Where the first of the query's terms to appear in the snippet is, in
    /// characters, found the way DataStore.searchSnippet found it. Measured in the snippet
    /// itself: positions from a lowercased copy were applied to it before,
    /// and lowercasing can make a string longer ("İ" in Turkish), which put
    /// the highlight on the wrong letters or past the end of the snippet.
    nonisolated static func highlight(in snippet: String, term: String) -> Range<Int>? {
        let spellings = term.split(whereSeparator: \.isWhitespace).flatMap { DataStore.spellings(of: String($0)) }
        let ranges = spellings.lazy.compactMap { PlainSearch.range(of: $0, in: snippet) }
        guard let range = ranges.first else { return nil }
        let start = snippet.distance(from: snippet.startIndex, to: range.lowerBound)
        let length = snippet.distance(from: range.lowerBound, to: range.upperBound)
        guard length > 0 else { return nil }
        return start..<(start + length)
    }

    var body: some View {
        Text(attributed)
            .font(AppTheme.Typography.captionSecondary)
            .lineLimit(2)
            .padding(.bottom, 4)
    }
}
