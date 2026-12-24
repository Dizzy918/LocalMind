import SwiftUI

/// Messages under each other, each as wide as the chat.
///
/// A `VStack` first asks every one how small and how large it could be, and
/// each stack, table and code block inside asks its own parts the same: a
/// few long answers took seconds.
nonisolated struct ChatColumn: Layout {
    var spacing: CGFloat

    func makeCache(subviews: Subviews) -> [CGFloat: [CGFloat]] { [:] }

    func updateCache(_ cache: inout [CGFloat: [CGFloat]], subviews: Subviews) { cache = [:] }

    private func heights(_ width: CGFloat, _ subviews: Subviews, _ cache: inout [CGFloat: [CGFloat]]) -> [CGFloat] {
        if let known = cache[width] { return known }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        cache[width] = heights
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: [CGFloat]]) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 720, height: 0)).width
        // Asked how narrow or wide it could be, it doesn't lay everything out.
        guard width > 0, width.isFinite else { return CGSize(width: width > 0 ? 720 : 0, height: 0) }
        let heights = heights(width, subviews, &cache)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: [CGFloat]]) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(bounds.width, subviews, &cache)) {
            subview.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: ProposedViewSize(width: bounds.width, height: nil))
            y += height + spacing
        }
    }
}

/// Where a chat's messages are, to go to one of them and to stay with those
/// being read as earlier ones come in above.
final class ChatRowPlaces {
    private let rows = NSHashTable<RowView>.weakObjects()
    /// Which going there is the newest: two at once would pull both ways.
    private var latest = 0
    private var growth: NSObjectProtocol?

    private var scroll: NSScrollView? {
        rows.allObjects.lazy.compactMap { $0.window == nil ? nil : $0.enclosingScrollView }.first
    }

    /// Brings a message to the top of the view or to its middle, and keeps
    /// it there while pictures and tables around it find their size.
    func show(_ id: UUID, centered: Bool = false) async {
        latest += 1
        let own = latest
        var timesThere = 0
        for step in 0..<40 {
            if step > 0 { try? await Task.sleep(for: .milliseconds(30)) }
            guard !Task.isCancelled, own == latest else { return }
            guard let row = rows.allObjects.first(where: { $0.id == id && $0.window != nil && $0.bounds.height > 0 }),
                  let scroll = row.enclosingScrollView, let list = scroll.documentView else { continue }
            let frame = row.convert(row.bounds, to: list)
            let height = scroll.contentView.bounds.height
            if go(to: centered ? frame.midY - height / 2 : frame.minY - scroll.contentInsets.top - 16, in: scroll) {
                timesThere = 0
            } else {
                timesThere += 1
                if timesThere == 8 { return }
            }
        }
    }

    /// False if it was there already.
    @discardableResult
    private func go(to y: CGFloat, in scroll: NSScrollView) -> Bool {
        let clip = scroll.contentView
        let end = max((scroll.documentView?.frame.height ?? 0) + scroll.contentInsets.bottom - clip.bounds.height, -scroll.contentInsets.top)
        let y = min(max(y, -scroll.contentInsets.top), end)
        guard abs(clip.bounds.minY - y) >= 1 else { return false }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// Call before messages are added above: what's being read stays where
    /// it is on the screen.
    func stayAsMessagesComeAbove() {
        guard let scroll, let list = scroll.documentView else { return }
        endStaying()
        let height = list.frame.height
        growth = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: list, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, list.frame.height > height + 1 else { return }
                self.endStaying()
                let wanted = scroll.contentView.bounds.minY + list.frame.height - height
                self.go(to: wanted, in: scroll)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.endStaying() }
    }

    private func endStaying() {
        if let growth { NotificationCenter.default.removeObserver(growth) }
        growth = nil
    }

    final class RowView: NSView {
        var id = UUID()
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Behind each message, as large as it is.
    struct Marker: NSViewRepresentable {
        let id: UUID
        let places: ChatRowPlaces

        func makeNSView(context: Context) -> RowView {
            let view = RowView()
            view.id = id
            places.rows.add(view)
            return view
        }

        func updateNSView(_ view: RowView, context: Context) { view.id = id }
    }
}
