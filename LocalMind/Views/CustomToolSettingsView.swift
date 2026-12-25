//
//  CustomToolSettingsView.swift
//  LocalMind
//
//  Created by Radoslav Slavov on 23.06.26.
//

import SwiftUI
import AppKit

struct CustomToolSettingsView: View {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    
    @State private var showingAddTool = false
    @State private var toolBeingEdited: CustomTool?
    /// One to start from, open to be changed.
    @State private var starter: CustomTool?
    @State private var toolPendingDeletion: CustomTool?
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text("Custom Tools")
                    .font(AppTheme.Typography.title2)
                Spacer()
                Button(action: { showingAddTool = true }) {
                    Label("Add Tool", systemImage: "plus")
                }
            }
            
            if dataStore.customTools.isEmpty {
                Text("A tool is a button in the sidebar for chats that follow instructions of their own, like a translator or a recipe helper. You have none yet.")
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .padding(.vertical, AppTheme.Spacing.lg)
                StarterList(starters: CustomTool.starters(), name: \.name) { tool in
                    String(tool.systemPrompt.prefix { $0 != "." }) + "."
                } setUp: {
                    starter = $0
                }
            } else {
                List {
                    ForEach(dataStore.customTools) { tool in
                        HStack {
                            Image(systemName: tool.icon)
                                .accessibilityHidden(true)
                                .frame(width: 24)
                            Text(tool.name)
                            Spacer()
                            Button("Edit") {
                                toolBeingEdited = tool
                            }
                            .accessibilityLabel("Edit \(tool.name)")
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            Button("Delete", role: .destructive) {
                                toolPendingDeletion = tool
                            }
                            .accessibilityLabel("Delete \(tool.name)")
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.Colors.accentRed)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.bordered)
            }
        }
        .padding(AppTheme.Spacing.xl)
        // Anchor to the top. Without this the VStack sizes to its content and
        // the Settings TabView centres it vertically — which reads as a bug in
        // the empty state, where the heading floats in the middle of the pane.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmsDeletion(of: $toolPendingDeletion, in: dataStore)
        .sheet(isPresented: $showingAddTool) {
            AddCustomToolView(dataStore: dataStore, aiManager: aiManager) {
                showingAddTool = false
            }
        }
        .sheet(item: $starter) { tool in
            AddCustomToolView(dataStore: dataStore, aiManager: aiManager, starter: tool) { starter = nil }
        }
        .sheet(item: $toolBeingEdited) { tool in
            AddCustomToolView(dataStore: dataStore, aiManager: aiManager, existing: tool) {
                toolBeingEdited = nil
            }
        }
    }
}

extension View {
    /// Asks before a custom tool is deleted.
    func confirmsDeletion(of tool: Binding<CustomTool?>, in dataStore: DataStore) -> some View {
        confirmationDialog(
            "Delete \"\(tool.wrappedValue?.name ?? "tool")\"?",
            isPresented: Binding(
                get: { tool.wrappedValue != nil },
                set: { if !$0 { tool.wrappedValue = nil } }
            ),
            presenting: tool.wrappedValue
        ) { tool in
            Button("Delete", role: .destructive) { dataStore.deleteCustomTool(tool) }
        } message: { _ in
            Text("Its chats move to Chats; none are deleted. This can't be undone.")
        }
    }
}

/// What a new chat with a custom tool begins with: which tool it is, and what
/// it's told to do.
struct ToolWelcome: View {
    let tool: CustomTool

    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Image(systemName: tool.icon)
                .accessibilityHidden(true)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(AppTheme.Colors.accentGradient)
            Text(tool.name)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(tool.systemPrompt)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
    }
}

/// Creates a tool, or edits one when `existing` is given.
struct AddCustomToolView: View {
    let dataStore: DataStore
    let aiManager: AIServiceManager
    var existing: CustomTool?
    let onSaved: (CustomTool) -> Void
    let onDismiss: () -> Void
    
    @State private var name = ""
    @State private var icon = "hammer"
    @State private var systemPrompt = ""

    init(dataStore: DataStore, aiManager: AIServiceManager, existing: CustomTool? = nil, starter: CustomTool? = nil, onSaved: @escaping (CustomTool) -> Void = { _ in }, onDismiss: @escaping () -> Void) {
        self.dataStore = dataStore
        self.aiManager = aiManager
        self.existing = existing
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        if let existing = existing ?? starter {
            _name = State(initialValue: existing.name)
            _icon = State(initialValue: existing.icon)
            _systemPrompt = State(initialValue: existing.systemPrompt)
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedIcon: String { icon.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Saving a new tool under a name that's taken replaced the old one
    /// without a word, along with whatever its chats were set up to do.
    private var nameIsTaken: Bool {
        dataStore.customTools.contains { $0.id != existing?.id && $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }
    }

    private var iconExists: Bool {
        NSImage(systemSymbolName: trimmedIcon, accessibilityDescription: nil) != nil
    }
    
    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Text(existing == nil ? "New Custom Tool" : "Edit \(existing?.name ?? "Tool")")
                .font(AppTheme.Typography.title2)
            
            if existing == nil, name.isEmpty, systemPrompt.isEmpty {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text("Start from:")
                        .foregroundStyle(.secondary)
                    ForEach(CustomTool.starters()) { starter in
                        Button(starter.name, systemImage: starter.icon) {
                            name = starter.name
                            icon = starter.icon
                            systemPrompt = starter.systemPrompt
                        }
                    }
                }
                .font(AppTheme.Typography.caption)
                .controlSize(.small)
            }

            OutlineWriter(aiManager: aiManager, current: AgentOutline(name: name, instructions: systemPrompt)) { written in
                name = written.name
                systemPrompt = written.instructions
            }

            Form {
                TextField("Tool Name", text: $name)
                    .accessibilityIdentifier("Tool Name")
                if nameIsTaken {
                    Label("There's already a tool called \(trimmedName).", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.Colors.statusWarning)
                }
                
                LabeledContent("Icon") { IconPicker(icon: $icon) }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Instructions")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $systemPrompt)
                        .accessibilityLabel("Instructions")
                        .font(.system(size: 12))
                        .frame(height: 150)
                        .example("Translate what I write into Spanish, and explain any idioms.", isShown: systemPrompt.isEmpty)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(AppTheme.Colors.divider, lineWidth: 1)
                        )
                }
            }
            .padding()
            
            HStack {
                Button("Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                SaveButton(isDisabled: trimmedName.isEmpty || nameIsTaken
                           || systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    var tool = existing ?? CustomTool(name: trimmedName, icon: trimmedIcon, systemPrompt: systemPrompt)
                    tool.name = trimmedName
                    tool.icon = iconExists ? trimmedIcon : "hammer"
                    tool.systemPrompt = systemPrompt
                    dataStore.renameCustomTool(existing ?? tool, to: tool)
                    onSaved(tool)
                    onDismiss()
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 460)
    }
}
