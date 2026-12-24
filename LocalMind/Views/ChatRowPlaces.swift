import SwiftUI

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
