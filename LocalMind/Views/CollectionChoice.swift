//
//  CollectionChoice.swift
//  LocalMind
//

import SwiftUI

/// The collections an agent or a project keeps to.
struct CollectionChoice: View {
    let collections: [String]
    @Binding var selected: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // A long list scrolls: with every collection written out, the
            // sheet grew past the screen and took Save with it.
            if collections.count > 6 {
                ScrollView {
                    toggles.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 130)
            } else {
                toggles
            }

            if selected.isDisjoint(with: collections) {
                Text("Choose at least one. With none, all your documents are searched.")
                    .font(AppTheme.Typography.captionSecondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, AppTheme.Spacing.xl)
    }

    private var toggles: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(collections, id: \.self) { collection in
                Toggle(collection, isOn: Binding(
                    get: { selected.contains(collection) },
                    set: { included in
                        if included {
                            selected.insert(collection)
                        } else {
                            selected.remove(collection)
                        }
                    }
                ))
                .font(AppTheme.Typography.caption)
            }
        }
    }
}
