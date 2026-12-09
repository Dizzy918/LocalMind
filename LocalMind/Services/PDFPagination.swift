//
//  PDFPagination.swift
//  LocalMind
//
//  WKWebView.createPDF draws the whole exported chat on one page as tall as
//  the conversation: fine on screen, useless on paper, where it prints as a
//  thin strip. The exporter instead captures one page-sized stretch of the
//  chat at a time, breaking in the space between lines of text rather than
//  through them, and lays each out on a page of the user's paper size.
//

import CoreGraphics
import Foundation
import PDFKit

nonisolated enum PDFPagination {
    /// Space left blank on every side of the paper, in points.
    static let margin: CGFloat = 36

    /// A stretch of the rendered page a break shouldn't cut through — a line
    /// of text or a picture — in CSS pixels from the top.
    struct Span: Equatable, Sendable {
        var top: Double
        var bottom: Double
    }

    /// The rendered page's size and where its lines are, in CSS pixels.
    struct Layout: Equatable, Sendable {
        var width: Double
        var height: Double
        var spans: [Span]
    }

    /// JavaScript that returns the page's `Layout` as JSON: its size, and a
    /// `[top, bottom]` pair for every line of text and every picture.
    static let layoutScript = """
    (() => {
      const spans = [];
      const add = r => { if (r.width > 0 && r.height > 0) spans.push([r.top + scrollY, r.bottom + scrollY]); };
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      const range = document.createRange();
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (!node.nodeValue.trim()) continue;
        range.selectNodeContents(node);
        for (const rect of range.getClientRects()) add(rect);
      }
      for (const element of document.querySelectorAll('img, svg')) add(element.getBoundingClientRect());
      const root = document.documentElement;
      return JSON.stringify({ width: root.scrollWidth, height: root.scrollHeight, spans: spans });
    })()
    """

    private struct RawLayout: Decodable {
        let width: Double
        let height: Double
        let spans: [[Double]]
    }

    /// The layout `layoutScript` returned; malformed spans are dropped.
    static func layout(fromJSON json: String) -> Layout? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawLayout.self, from: data) else { return nil }
        let spans = raw.spans.compactMap { pair in
            pair.count == 2 && pair[1] > pair[0] ? Span(top: pair[0], bottom: pair[1]) : nil
        }
        return Layout(width: raw.width, height: raw.height, spans: spans)
    }

    /// The stretch of the rendered page each sheet of paper shows, in CSS
    /// pixels from the top left: the page's full width scaled to fit between
    /// the margins, and as much height as then fits. Empty when there's
    /// nothing to lay out.
    static func pageRects(for layout: Layout, paperSize: CGSize, margin: CGFloat = margin) -> [CGRect] {
        let printable = CGSize(width: paperSize.width - 2 * margin, height: paperSize.height - 2 * margin)
        guard layout.width > 0, layout.height > 0, printable.width > 0, printable.height > 0 else { return [] }
        let scale = Double(printable.width) / layout.width
        let cuts = breaks(contentHeight: layout.height, pageHeight: Double(printable.height) / scale, spans: layout.spans)
        return zip(cuts, cuts.dropFirst()).map { top, bottom in
            CGRect(x: 0, y: top, width: layout.width, height: bottom - top)
        }
    }

    /// Where pages start and end, in CSS pixels: `[0, …, end]`, no page
    /// taller than `pageHeight`. A line or picture a break would cut moves to
    /// the next page, unless it's taller than a page itself; then it's cut
    /// where the page ends. Blank space after the last line gets no page.
    static func breaks(contentHeight: Double, pageHeight: Double, spans: [Span]) -> [Double] {
        guard contentHeight > 0, pageHeight > 0 else { return [0, max(contentHeight, 0)] }
        let blocks = merged(spans)
        let end = blocks.last.map { min(contentHeight, $0.bottom + 24) } ?? contentHeight
        var result = [0.0]
        var start = 0.0
        while end - start > pageHeight {
            var cut = start + pageHeight
            if let straddling = blocks.first(where: { $0.top < cut - 1 && $0.bottom > cut + 1 }),
               straddling.top > start + 1,
               straddling.bottom - straddling.top <= pageHeight {
                cut = straddling.top
            }
            result.append(cut)
            start = cut
        }
        result.append(end)
        return result
    }

    /// Overlapping spans joined into one: table cells side by side whose
    /// lines don't line up can't be broken between either's lines.
    static func merged(_ spans: [Span]) -> [Span] {
        var blocks: [Span] = []
        for span in spans.sorted(by: { $0.top < $1.top }) {
            if let last = blocks.last, span.top < last.bottom - 1 {
                blocks[blocks.count - 1].bottom = max(last.bottom, span.bottom)
            } else {
                blocks.append(span)
            }
        }
        return blocks
    }

    /// One PDF of the captured stretches, each page of each on a page of
    /// `paperSize`: scaled to fit the width inside the margins, its top at
    /// the top margin, its links kept. nil when there's nothing to write.
    static func compose(_ captures: [Data], paperSize: CGSize, margin: CGFloat = margin) -> Data? {
        let paper = CGRect(origin: .zero, size: paperSize)
        let printable = paper.insetBy(dx: margin, dy: margin)
        guard !printable.isEmpty else { return nil }

        let output = NSMutableData()
        var mediaBox = paper
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        var pageCount = 0
        for capture in captures {
            guard let provider = CGDataProvider(data: capture as CFData),
                  let document = CGPDFDocument(provider) else { continue }
            let captureLinks = links(in: capture)
            for index in 0..<document.numberOfPages {
                guard let page = document.page(at: index + 1) else { continue }
                let box = page.getBoxRect(.mediaBox)
                guard box.width > 0, box.height > 0 else { continue }
                let scale = printable.width / box.width
                let placement = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                  tx: printable.minX - box.minX * scale,
                                                  ty: printable.maxY - box.maxY * scale)
                let shown = box.applying(placement).intersection(paper)

                context.beginPDFPage(nil)
                context.saveGState()
                context.clip(to: shown)
                context.concatenate(placement)
                context.drawPDFPage(page)
                context.restoreGState()
                for link in captureLinks where link.page == index {
                    let area = link.bounds.applying(placement).intersection(shown)
                    if !area.isNull, area.height >= 1 {
                        context.setURL(link.url as CFURL, for: area)
                    }
                }
                context.endPDFPage()
                pageCount += 1
            }
        }
        context.closePDF()
        return pageCount > 0 ? output as Data : nil
    }

    private struct Link {
        let page: Int
        let bounds: CGRect
        let url: URL
    }

    /// The web links in `pdf`, which drawing its pages elsewhere doesn't
    /// carry over.
    private static func links(in pdf: Data) -> [Link] {
        guard let document = PDFDocument(data: pdf) else { return [] }
        return (0..<document.pageCount).flatMap { index -> [Link] in
            guard let page = document.page(at: index) else { return [] }
            return page.annotations.compactMap { annotation in
                guard let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url else { return nil }
                return Link(page: index, bounds: annotation.bounds, url: url)
            }
        }
    }
}
