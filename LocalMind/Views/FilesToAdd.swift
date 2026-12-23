//
//  FilesToAdd.swift
//  LocalMind
//

import SwiftUI

/// A project or an agent, with the files its answers draw on.
nonisolated protocol FilesOwner: Sendable {
    var id: UUID { get }
    var name: String { get }
    var knowledgeCollections: [String]? { get }
}

extension Project: FilesOwner {}
extension Agent: FilesOwner {}

/// The files of a project or an agent, in its editor: what it has, and what's
/// picked to go in once it's saved.
struct FilesToAdd: View {
    let title: String
    /// Said while it has none.
    let none: String
    let owner: (any FilesOwner)?
    @Binding var files: [URL]

    private var store: KnowledgeBaseStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Files…") { files.addNew(KnowledgeBaseView.pickedFiles(title: "Add files")) }
                    .controlSize(.small)
                    .disabled(!store.isAvailable)
                    .help("Pick files or a folder, or drop them here")
            }
            if files.isEmpty {
                Text(summary)
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(files.prefix(4), id: \.self) { url in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Image(systemName: url.hasDirectoryPath ? "folder" : "doc.text")
                            .accessibilityHidden(true)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button {
                            files.removeAll { $0 == url }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.roomy)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Leave out \(url.lastPathComponent)")
                    }
                    .font(AppTheme.Typography.caption)
                }
                Text(files.count > 4 ? "and \(files.count - 4) more. Added when you save." : "Added when you save.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        let own = Set(owner?.knowledgeCollections ?? []).intersection(store.collections)
        guard !own.isEmpty else { return none }
        let count = own.reduce(0) { $0 + store.documentCount(inCollection: $1) }
        return "\(KnowledgeBaseView.count(count, "document")) in \(own.sorted().formatted(.list(type: .and)))"
    }
}

extension [URL] {
    mutating func addNew(_ urls: [URL]) {
        self += urls.filter { !contains($0) }
    }
}

extension View {
    /// Files dropped anywhere on an editor go with the ones picked.
    func takesDroppedFiles(_ files: Binding<[URL]>, then: @escaping () -> Void = {}) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            let dropped = urls.filter(\.isFileURL)
            guard KnowledgeBaseStore.shared.isAvailable, !dropped.isEmpty else { return false }
            files.wrappedValue.addNew(dropped)
            then()
            return true
        }
    }

    /// Says which of an owner's files couldn't be added, over the window
    /// that shows it.
    func saysWhichFilesFailed(forOwner isShownHere: @escaping (UUID) -> Bool) -> some View {
        let imports = KnowledgeBaseStore.shared.imports
        let failure = imports.ownerProblem.flatMap { isShownHere($0.id) ? $0 : nil }
        return alert(
            "Some files weren't added to “\(failure?.name ?? "")”",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { imports.ownerProblem = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.text)
        }
    }
}
