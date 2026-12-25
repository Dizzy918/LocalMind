//
//  DiagramRenderer.swift
//  LocalMind
//
//  Draws the Mermaid diagrams models write. They were shown as code, which
//  says little to someone who asked for a picture.
//
//  Mermaid (Resources/mermaid.min.js) runs in a web view that's never on
//  screen, in a page that may load nothing at all, and what it draws is kept
//  as a picture.
//

import AppKit
import WebKit

/// A diagram, drawn.
struct Diagram {
    /// Its size is the diagram's own; it has twice the dots.
    let image: NSImage
    let png: Data
}

@MainActor
final class DiagramRenderer: NSObject, WKNavigationDelegate {
    static let shared = DiagramRenderer()

    private final class Kept {
        /// Nil for one that can't be drawn, so it isn't tried again.
        let diagram: Diagram?
        init(_ diagram: Diagram?) { self.diagram = diagram }
    }

    private let kept: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 60
        return cache
    }()
    private var webView: WKWebView?
    private var loading: CheckedContinuation<Bool, Never>?
    /// The last one asked for: they're drawn one at a time.
    private var last: Task<Void, Never>?
    private var tidying: Task<Void, Never>?

    /// The most dots across or down; a huge chart would take gigabytes.
    private static let mostDots = 6000.0
    /// Scripts are let in by the app itself, whatever the page says.
    private static let page = """
    <!DOCTYPE html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">
    <style>html, body { margin: 0; overflow: hidden; } #diagram { width: 760px; } svg { display: block; }</style>
    </head><body><div id="diagram"></div></body></html>
    """
    private static let script = """
    mermaid.initialize(options);
    const place = document.getElementById("diagram");
    place.innerHTML = "";
    const drawn = await mermaid.render("drawing", code);
    place.innerHTML = drawn.svg;
    document.body.style.background = background;
    const svg = place.querySelector("svg");
    const box = svg.viewBox.baseVal;
    const width = box && box.width || svg.getBoundingClientRect().width;
    const height = box && box.height || svg.getBoundingClientRect().height;
    const scale = Math.min(2, most / Math.max(width, height));
    svg.style.maxWidth = "none"; // Its colours are in there too.
    svg.setAttribute("width", width * scale);
    svg.setAttribute("height", height * scale);
    return [width, height, scale];
    """

    /// The diagram, when it has been drawn before.
    func drawn(_ code: String, dark: Bool) -> Diagram? {
        kept.object(forKey: Self.key(code, dark: dark))?.diagram
    }

    /// Nil when Mermaid can't make sense of it.
    func diagram(of code: String, dark: Bool) async -> Diagram? {
        let key = Self.key(code, dark: dark)
        let before = last
        let task = Task { () -> Diagram? in
            await before?.value
            if let kept = kept.object(forKey: key) { return kept.diagram }
            var diagram = await draw(code, dark: dark)
            if diagram == nil, let repaired = DiagramText.repaired(code) {
                diagram = await draw(repaired, dark: dark)
            }
            kept.setObject(Kept(diagram), forKey: key)
            return diagram
        }
        last = Task { _ = await task.value }
        let diagram = await task.value
        tidySoon()
        return diagram
    }

    /// The messages with their diagrams as pictures, for a file or paper.
    func withPictures(_ messages: [ChatMessage]) async -> [ChatMessage] {
        var messages = messages
        for index in messages.indices {
            var pictures: [String: Data] = [:]
            for code in DiagramText.diagrams(in: messages[index].content) {
                pictures[code] = await diagram(of: code, dark: false)?.png
            }
            if !pictures.isEmpty {
                messages[index].content = DiagramText.replacing(pictures, in: messages[index].content)
            }
        }
        return messages
    }

    private static func key(_ code: String, dark: Bool) -> NSString {
        "\(dark ? "dark" : "light")\u{0}\(code)" as NSString
    }

    // MARK: Drawing

    private func draw(_ code: String, dark: Bool) async -> Diagram? {
        guard let webView = await readyWebView() else { return nil }
        let arguments: [String: Any] = [
            "code": code, "options": Self.options(dark: dark),
            "background": dark ? "#1c1c1e" : "#ffffff", "most": Self.mostDots,
        ]
        let measures = await withDeadline { done in
            webView.callAsyncJavaScript(Self.script, arguments: arguments, in: nil, in: .page) { result in
                done((try? result.get()) as? [Double])
            }
        }
        guard let measures, measures.count == 3, measures[0] >= 1, measures[1] >= 1 else { return nil }
        let size = NSSize(width: measures[0].rounded(.up), height: measures[1].rounded(.up))
        let dots = NSSize(width: (measures[0] * measures[2]).rounded(.up), height: (measures[1] * measures[2]).rounded(.up))
        webView.setFrameSize(dots)

        let configuration = WKSnapshotConfiguration()
        configuration.rect = NSRect(origin: .zero, size: dots)
        guard var bitmap = await snapshot(of: webView, with: configuration) else { return nil }
        // On a Retina screen each point is two dots again, and the picture
        // was four times the size in dots, and as large to send or save.
        let sharper = CGFloat(bitmap.pixelsWide) / dots.width
        if sharper > 1.1 {
            configuration.snapshotWidth = NSNumber(value: Double(dots.width / sharper))
            guard let smaller = await snapshot(of: webView, with: configuration) else { return nil }
            bitmap = smaller
        }
        // Written in the file too, so it isn't twice the size elsewhere.
        bitmap.size = size
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return Diagram(image: image, png: png)
    }

    private func snapshot(of webView: WKWebView, with configuration: WKSnapshotConfiguration) async -> NSBitmapImageRep? {
        let picture = await withDeadline { done in
            webView.takeSnapshot(with: configuration) { image, _ in done(image) }
        }
        return picture?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
    }

    /// Nil when it takes too long: a diagram that keeps Mermaid busy for good
    /// would hold up every one after it. Its web view is let go of.
    private func withDeadline<Value>(_ start: (@escaping @MainActor @Sendable (Value?) -> Void) -> Void) async -> Value? {
        await withCheckedContinuation { continuation in
            let reply = Reply(continuation)
            let deadline = Task {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                webView = nil
                reply.give(nil)
            }
            start { value in
                deadline.cancel()
                reply.give(value)
            }
        }
    }

    /// Answers once; the web view's own answer can come after the deadline.
    ///
    /// Nonisolated, though only used here: Swift 6.3 crashes optimising the
    /// end of a generic class that belongs to the main actor, and the app
    /// couldn't be built for release.
    private nonisolated final class Reply<Value> {
        private var waiting: CheckedContinuation<Value?, Never>?
        init(_ waiting: CheckedContinuation<Value?, Never>) { self.waiting = waiting }

        func give(_ value: Value?) {
            waiting?.resume(returning: value)
            waiting = nil
        }
    }

    /// Greys, as the rest of the app, with muted colours where they tell
    /// things apart.
    private static func options(dark: Bool) -> [String: Any] {
        var colors: [String: Any] = dark ? [
            "darkMode": true, "background": "#1c1c1e", "primaryColor": "#3a3a3c", "primaryTextColor": "#f2f2f2",
            "primaryBorderColor": "#8e8e93", "lineColor": "#aeaeb2", "secondaryColor": "#48484a",
            "tertiaryColor": "#2c2c2e", "textColor": "#f2f2f2", "noteBkgColor": "#48484a",
            "noteTextColor": "#f2f2f2", "noteBorderColor": "#8e8e93", "pieTitleTextColor": "#f2f2f2",
            "pieLegendTextColor": "#f2f2f2", "pieSectionTextColor": "#f2f2f2",
        ] : ["noteBkgColor": "#f2f2f2", "noteTextColor": "#1c1c1e", "noteBorderColor": "#999999"]
        let several = dark
            ? ["#3d5a80", "#4a6b4f", "#7a5c3e", "#6b4a6e", "#3f6b6b", "#7a4545", "#5c5c7a", "#6b6b3f"]
            : ["#a9c4e4", "#b5d3b0", "#ecc9a0", "#d5b8dc", "#a9d3d3", "#e8b4b0", "#c3c3e0", "#d9d9a3"]
        for index in 0..<12 {
            colors["pie\(index + 1)"] = several[index % several.count]
            colors["cScale\(index)"] = several[index % several.count]
            colors["cScaleLabel\(index)"] = dark ? "#f2f2f2" : "#1c1c1e"
        }
        return [
            "startOnLoad": false, "securityLevel": "strict", "suppressErrorRendering": true,
            "theme": dark ? "base" : "neutral", "fontFamily": "-apple-system, sans-serif", "themeVariables": colors,
        ]
    }

    // MARK: The web view

    private func readyWebView() async -> WKWebView? {
        tidying?.cancel()
        if let webView { return webView }
        guard let file = Bundle.main.url(forResource: "mermaid.min", withExtension: "js"),
              let mermaid = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let new = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        new.navigationDelegate = self
        webView = new
        let isLoaded = await withCheckedContinuation { continuation in
            loading = continuation
            new.loadHTMLString(Self.page, baseURL: nil)
        }
        guard isLoaded, (try? await new.evaluateJavaScript(mermaid + "\n;0")) != nil else {
            webView = nil
            return nil
        }
        return new
    }

    private func loaded(_ worked: Bool) {
        loading?.resume(returning: worked)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded(false) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        self.webView = nil
        loaded(false)
    }

    /// The page and nothing else, whatever a diagram says.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.scheme == "about" ? .allow : .cancel
    }

    /// The web view is a process of its own, with memory to match.
    private func tidySoon() {
        tidying?.cancel()
        tidying = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            webView = nil
        }
    }
}
