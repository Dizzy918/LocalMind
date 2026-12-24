import SwiftUI

/// Where a chat's drawn messages are, to go to one of them.
///
/// `scrollTo` with a message near the end wanted at the top froze the app:
/// the list guesses the heights of what it hasn't drawn, each guess moved
/// the end of the chat, and with it the place asked for, for ever. This goes
/// there in steps of its own, each from where the messages really are.
final class ChatRowPlaces {
    private let rows = NSHashTable<RowView>.weakObjects()
    /// Which going there is the newest: two at once would pull both ways.
    private var latest = 0

    /// Brings a message of `order`, all of the chat's from the first, to the
    /// top of the view or to its middle.
    func show(_ id: UUID, in order: [UUID], centered: Bool = false) async {
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        guard let target = places[id] else { return }
        latest += 1
        let own = latest
        var timesThere = 0
        for step in 0..<70 {
            if step > 0 { try? await Task.sleep(for: .milliseconds(30)) }
            guard !Task.isCancelled, own == latest else { return }
            let drawn = rows.allObjects.filter { $0.window != nil && $0.bounds.height > 0 }
            guard let scroll = drawn.first?.enclosingScrollView, let list = scroll.documentView else { continue }
            let clip = scroll.contentView
            let height = clip.bounds.height

            let wanted: CGFloat
            if let row = drawn.first(where: { $0.id == id }) {
                let frame = row.convert(row.bounds, to: list)
                wanted = centered ? frame.midY - height / 2 : frame.minY - scroll.contentInsets.top - 16
            } else {
                // Not drawn yet: about as far as the messages between take.
                let near = drawn.compactMap { places[$0.id] }.min { abs($0 - target) < abs($1 - target) }
                guard let near else { continue }
                let tall = drawn.map(\.bounds.height).reduce(0, +) / CGFloat(drawn.count)
                let far = min(CGFloat(abs(target - near)) * tall, step < 15 ? .greatestFiniteMagnitude : height * 0.7)
                wanted = clip.bounds.minY + max(far, height * 0.5) * (target < near ? -1 : 1)
            }
            let end = max(list.frame.height + scroll.contentInsets.bottom - height, -scroll.contentInsets.top)
            let y = min(max(wanted, -scroll.contentInsets.top), end)
            if abs(clip.bounds.minY - y) < 1 {
                // Those above may still find their heights.
                timesThere += 1
                if timesThere == 10 { return }
            } else {
                timesThere = 0
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                scroll.reflectScrolledClipView(clip)
            }
        }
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
