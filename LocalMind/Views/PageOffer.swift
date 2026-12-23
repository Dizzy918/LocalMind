//
//  PageOffer.swift
//  LocalMind
//

import SwiftUI

/// Over the message box, when what's typed there names a web page: reads it
/// for the message with one click. It isn't read unasked, as nothing here
/// goes to the internet by itself.
struct PageOffer: View {
    let text: String
    let readings: AttachmentReadings
    /// Where the files and pages already with the message came from.
    let attached: [URL]

    @State private var pages: [URL] = []
    /// Being read, or not wanted.
    @State private var settled: Set<URL> = []

    private var offered: [URL] {
        pages.filter { !settled.contains($0) && !attached.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ForEach(offered, id: \.self) { page in row(page) }
        }
        .padding(.horizontal, offered.isEmpty ? 0 : AppTheme.Spacing.md)
        .padding(.top, offered.isEmpty ? 0 : AppTheme.Spacing.md)
        // Not at every letter of an address being typed.
        .task(id: text) {
            if !text.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            pages = PageAddresses.find(in: text)
            if pages.isEmpty { settled = [] }
        }
    }

    private func row(_ page: URL) -> some View {
        let name = PageAddresses.name(of: page)
        return HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "globe")
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .accessibilityHidden(true)
            Text(name)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Read This Page") {
                settled.insert(page)
                readings.readWebPage(page)
            }
            .controlSize(.small)
            .fixedSize()
            .help("Downloads the page and puts its text with your message. The model sees only the address otherwise.")
            .accessibilityLabel("Read \(name) for this message")
            Button { settled.insert(page) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            .buttonStyle(.roomy)
            .help("Send only the address")
            .accessibilityLabel("Send only the address of \(name)")
            Spacer(minLength: 0)
        }
    }
}
