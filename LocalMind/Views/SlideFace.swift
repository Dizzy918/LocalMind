import SwiftUI

/// One slide, drawn 960 by 540 as PowerPoint will show it and made to fit
/// the width given.
struct SlideFace: View {
    static let size = CGSize(width: 960, height: 540)

    let slide: Slide
    let layout: Presentation.Layout
    let look: Presentation.Look
    /// Set where the words can be changed on the slide itself.
    var edited: Binding<Slide>?

    var body: some View {
        ZStack(alignment: .topLeading) {
            color(look.background)
            switch layout {
            case .opening: opening
            case .points: points
            case .statement: statement
            }
        }
        .foregroundStyle(color(look.text))
        .tint(color(look.accent))
        .frame(width: Self.size.width, height: Self.size.height)
        .environment(\.colorScheme, look.isDark ? .dark : .light)
    }

    private var opening: some View {
        VStack(alignment: .leading, spacing: 20) {
            bar
            title
            if edited != nil || !slide.points.isEmpty { point(0, size: 24) }
        }
        .padding(.leading, 64).padding(.trailing, 64).padding(.top, 170)
    }

    private var statement: some View {
        VStack(alignment: .leading, spacing: 20) {
            bar
            title
        }
        .padding(.horizontal, 64).padding(.top, 150)
    }

    private var points: some View {
        let size = CGFloat(Presentation.pointSize(for: slide.points))
        return ZStack(alignment: .topLeading) {
            color(look.accent).frame(width: 10)
            title
                .frame(width: 832, height: 84, alignment: .bottomLeading)
                .offset(x: 64, y: 40)
            VStack(alignment: .leading, spacing: size * 0.55) {
                ForEach(Array(slide.points.indices), id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("•").font(font(size)).foregroundStyle(color(look.accent))
                        point(index, size: size)
                    }
                }
            }
            .frame(width: 832, alignment: .leading)
            .offset(x: 64, y: 146)
        }
    }

    private var bar: some View { color(look.accent).frame(width: 72, height: 6) }

    @ViewBuilder
    private var title: some View {
        let font = font(CGFloat(Presentation.titleSize(for: slide.title, in: layout))).bold()
        if let edited {
            TextField("Title", text: edited.title, axis: .vertical).textFieldStyle(.plain).font(font)
        } else {
            Text(slide.title).font(font).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func point(_ index: Int, size: CGFloat) -> some View {
        if let edited {
            TextField(layout == .opening ? "A line under the title" : "Point", text: Binding {
                edited.wrappedValue.points.indices.contains(index) ? edited.wrappedValue.points[index] : ""
            } set: { new in
                var slide = edited.wrappedValue
                if slide.points.indices.contains(index) {
                    slide.points[index] = new
                } else if !new.isEmpty {
                    slide.points.append(new)
                }
                if slide != edited.wrappedValue { edited.wrappedValue = slide }
            }, axis: .vertical)
            .textFieldStyle(.plain)
            .font(font(size))
        } else if slide.points.indices.contains(index) {
            Text(slide.points[index]).font(font(size)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func font(_ size: CGFloat) -> Font { .custom(look.font, fixedSize: size) }
    private func color(_ hex: String) -> Color { Color(slideHex: hex) }
}

extension Color {
    init(slideHex hex: String) { self.init(nsColor: NSColor(hex: UInt32(hex, radix: 16) ?? 0)) }
}

/// A slide as large as there's room for.
struct FittedSlide: View {
    let slide: Slide
    let layout: Presentation.Layout
    let look: Presentation.Look
    var edited: Binding<Slide>?

    var body: some View {
        GeometryReader { room in
            let scale = min(room.size.width / SlideFace.size.width, room.size.height / SlideFace.size.height)
            SlideFace(slide: slide, layout: layout, look: look, edited: edited)
                .scaleEffect(scale)
                .frame(width: SlideFace.size.width * scale, height: SlideFace.size.height * scale)
                .clipped()
                .position(x: room.size.width / 2, y: room.size.height / 2)
        }
    }
}

extension Presentation {
    /// A page for each slide, with text that can be selected.
    @MainActor
    func pdf() -> Data? {
        let data = NSMutableData()
        var page = CGRect(origin: .zero, size: SlideFace.size)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return nil }
        for (index, slide) in slides.enumerated() {
            let renderer = ImageRenderer(content: SlideFace(slide: slide, layout: layout(at: index), look: look))
            renderer.render { _, draw in
                context.beginPDFPage(nil)
                draw(context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }
}
