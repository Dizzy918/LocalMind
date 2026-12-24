//
//  EditorParts.swift
//  LocalMind
//
//  What the sheets that make or change something share.
//

import SwiftUI

/// Saves on Return, and on ⌘Return: in a sheet with a box for longer text,
/// Return only starts a new line there, so it took the mouse to save.
struct SaveButton: View {
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button("Save", action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .help("Save (⌘↩)")
            .background {
                // A button has one shortcut only.
                Button("", action: action)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.plain)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .disabled(isDisabled)
    }
}

extension View {
    /// An example in an empty box for longer text, as a TextField has. The
    /// box used to come with a sentence in it that had to be deleted first.
    func example(_ text: String, isShown: Bool) -> some View {
        overlay(alignment: .topLeading) {
            if isShown {
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .padding(.horizontal, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// What an empty settings page offers to begin with, each opened to be
/// changed before it's saved.
struct StarterList<Starter: Identifiable>: View {
    let starters: [Starter]
    let name: (Starter) -> String
    let detail: (Starter) -> String
    let setUp: (Starter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Or start from one of these, and change what you like:")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(.secondary)
            ForEach(starters) { starter in
                HStack(spacing: AppTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(starter))
                            .font(.system(size: 13, weight: .semibold))
                        Text(detail(starter))
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Set Up…") { setUp(starter) }
                        .controlSize(.small)
                        .accessibilityLabel("Set up \(name(starter))")
                }
                .padding(AppTheme.Spacing.md)
                .background(AppTheme.Colors.hoverSubtle, in: RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadiusSmall))
            }
        }
    }
}

/// Picks a custom tool's icon by its look. It had to be typed, by the name
/// Apple's designers know it by.
struct IconPicker: View {
    @Binding var icon: String
    @State private var isOpen = false

    /// What there is to pick from; the name is for VoiceOver and the pointer.
    nonisolated static let choices: [(symbol: String, name: String)] = [
        ("hammer", "Hammer"), ("wrench.and.screwdriver", "Tools"), ("gearshape", "Gear"), ("wand.and.stars", "Wand"),
        ("sparkles", "Sparkles"), ("lightbulb", "Light bulb"), ("brain", "Brain"), ("bolt", "Bolt"),
        ("pencil", "Pencil"), ("doc.text", "Document"), ("book", "Book"), ("bookmark", "Bookmark"),
        ("text.quote", "Quote"), ("list.bullet", "List"), ("checklist", "Checklist"), ("envelope", "Letter"),
        ("bubble.left", "Speech bubble"), ("globe", "Globe"), ("character.book.closed", "Dictionary"), ("graduationcap", "Graduation cap"),
        ("chevron.left.forwardslash.chevron.right", "Code"), ("terminal", "Terminal"), ("function", "Function"), ("chart.bar", "Chart"),
        ("dollarsign.circle", "Money"), ("cart", "Shopping cart"), ("briefcase", "Briefcase"), ("calendar", "Calendar"),
        ("clock", "Clock"), ("map", "Map"), ("airplane", "Plane"), ("car", "Car"),
        ("house", "House"), ("fork.knife", "Fork and knife"), ("leaf", "Leaf"), ("pawprint", "Paw"),
        ("heart", "Heart"), ("figure.run", "Runner"), ("music.note", "Music"), ("paintbrush", "Paintbrush"),
        ("camera", "Camera"), ("film", "Film"), ("gamecontroller", "Game controller"), ("star", "Star"),
        ("person", "Person"), ("person.2", "People"), ("magnifyingglass", "Magnifying glass"), ("shield", "Shield"),
    ]

    private var name: String {
        Self.choices.first { $0.symbol == icon }?.name ?? icon
    }

    var body: some View {
        Button {
            isOpen = true
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: icon).frame(width: 20)
                Text(name)
            }
        }
        .accessibilityLabel("Icon: \(name)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
                ForEach(Self.choices, id: \.symbol) { choice in
                    Button {
                        icon = choice.symbol
                        isOpen = false
                    } label: {
                        Image(systemName: choice.symbol)
                            .font(.system(size: 15))
                            .frame(width: 30, height: 30)
                            .background {
                                if choice.symbol == icon {
                                    RoundedRectangle(cornerRadius: 6).fill(AppTheme.Colors.hoverSubtle)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(choice.name)
                    .accessibilityLabel(choice.name)
                    .accessibilityAddTraits(choice.symbol == icon ? .isSelected : [])
                }
            }
            .padding(AppTheme.Spacing.md)
        }
    }
}
