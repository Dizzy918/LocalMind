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
    
    @State private var showingAddTool = false
    @State private var toolBeingEdited: CustomTool?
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
                Text("No custom tools added yet. Create one to customize your AI's behavior.")
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .padding(.vertical, AppTheme.Spacing.lg)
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
                            .buttonStyle(.plain)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            Button("Delete", role: .destructive) {
                                toolPendingDeletion = tool
                            }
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
        .confirmationDialog(
            "Delete \"\(toolPendingDeletion?.name ?? "tool")\"?",
            isPresented: Binding(
                get: { toolPendingDeletion != nil },
                set: { if !$0 { toolPendingDeletion = nil } }
            ),
            presenting: toolPendingDeletion
        ) { tool in
            Button("Delete", role: .destructive) { dataStore.deleteCustomTool(tool) }
        } message: { _ in
            Text("Its chats move to Chats; none are deleted. This can't be undone.")
        }
        .sheet(isPresented: $showingAddTool) {
            AddCustomToolView(dataStore: dataStore) {
                showingAddTool = false
            }
        }
        .sheet(item: $toolBeingEdited) { tool in
            AddCustomToolView(dataStore: dataStore, existing: tool) {
                toolBeingEdited = nil
            }
        }
    }
}

/// Creates a tool, or edits one when `existing` is given. A tool's name is
/// what its chats point at, so it can't change once the tool exists.
struct AddCustomToolView: View {
    let dataStore: DataStore
    var existing: CustomTool?
    let onDismiss: () -> Void
    
    @State private var name = ""
    @State private var icon = "hammer"
    @State private var systemPrompt = "You are a helpful assistant."

    init(dataStore: DataStore, existing: CustomTool? = nil, onDismiss: @escaping () -> Void) {
        self.dataStore = dataStore
        self.existing = existing
        self.onDismiss = onDismiss
        if let existing {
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
        existing == nil && dataStore.customTools.contains { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }
    }

    private var iconExists: Bool {
        NSImage(systemSymbolName: trimmedIcon, accessibilityDescription: nil) != nil
    }
    
    var body: some View {
        VStack(spacing: AppTheme.Spacing.lg) {
            Text(existing == nil ? "New Custom Tool" : "Edit \(existing?.name ?? "Tool")")
                .font(AppTheme.Typography.title2)
            
            Form {
                TextField("Tool Name", text: $name)
                    .disabled(existing != nil)
                if nameIsTaken {
                    Label("There's already a tool called \(trimmedName).", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(AppTheme.Colors.statusWarning)
                }
                
                HStack {
                    TextField("SF Symbol Icon", text: $icon)
                        .help("Try 'hammer', 'brain', 'doc.text', etc.")
                    Image(systemName: iconExists ? trimmedIcon : "questionmark.square.dashed")
                        .accessibilityHidden(true)
                        .foregroundStyle(iconExists ? AppTheme.Colors.accentPrimary : .secondary)
                        .frame(width: 20)
                        .help(iconExists ? "Preview" : "No SF Symbol has this name")
                }
                
                TextEditor(text: $systemPrompt)
                    .accessibilityLabel("Instructions")
                    .frame(height: 150)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppTheme.Colors.divider, lineWidth: 1)
                    )
                Text("Instructions: what the model should do in this tool, and how.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            
            HStack {
                Button("Cancel", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") {
                    var tool = existing ?? CustomTool(name: trimmedName, icon: trimmedIcon, systemPrompt: systemPrompt)
                    tool.icon = iconExists ? trimmedIcon : "hammer"
                    tool.systemPrompt = systemPrompt
                    dataStore.saveCustomTool(tool)
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || nameIsTaken
                          || systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 400)
    }
}
