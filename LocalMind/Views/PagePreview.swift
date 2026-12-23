//
//  PagePreview.swift
//  LocalMind
//
//  Shows a web page or drawing a model wrote, running, in a window of its
//  own. It had to be saved as a file and opened in a browser.
//
//  A model's page is a stranger's: it runs with nothing stored, can't read
//  files or use the microphone, and loads nothing from the internet until
//  that's allowed in its window.
//

import AppKit
import WebKit

/// What can be told about a page from its text.
nonisolated enum PageText {
    /// Whether a code block is something to look at rather than read.
    static func isPage(_ code: String, language: String) -> Bool {
        let start = code.drop { $0.isWhitespace }.prefix(200).lowercased()
        switch language.trimmingCharacters(in: .whitespaces).lowercased() {
        case "html", "xhtml", "htm": return start.contains("<")
        case "svg": return start.contains("<svg") || start.hasPrefix("<?xml")
        case "", "xml", "markup":
            return start.hasPrefix("<!doctype html") || start.hasPrefix("<html") || start.hasPrefix("<svg")
        default: return false
        }
    }

    /// The page as it's loaded: a drawing is put in the middle of one.
    static func document(for code: String) -> String {
        let start = code.drop { $0.isWhitespace }.prefix(400).lowercased()
        guard start.hasPrefix("<svg") || (start.hasPrefix("<?xml") && !start.contains("<html")) else { return code }
        let drawing = code.replacing(#/<\?xml.*?\?>|<!DOCTYPE[^>]*>/#.dotMatchesNewlines().ignoresCase(), with: "")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>Drawing</title><style>
        html, body { height: 100%; margin: 0; background: white; }
        body { display: flex; align-items: center; justify-content: center; }
        svg { max-width: 96vw; max-height: 96vh; }
        </style></head><body>\(drawing)</body></html>
        """
    }

    static func title(of code: String) -> String {
        guard let match = code.firstMatch(of: #/<title[^>]*>(.*?)</title>/#.dotMatchesNewlines().ignoresCase()) else { return "Preview" }
        let title = String(match.1).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? "Preview" : String(title.prefix(80))
    }

    /// The sites a page loads scripts, styles, pictures or data from. Links to
    /// click aren't loaded, nor is the address in an SVG's `xmlns`.
    static func sites(loadedBy code: String) -> [String] {
        let withoutLinks = code.replacing(#/<a\s[^>]*>/#.ignoresCase(), with: "")
        let loads = #/(?:\b(?:src|srcset|href|poster|data)\s*=\s*["']?|url\(\s*["']?|\bfrom\s*["']|\bimport\s*\(?\s*["']|\bfetch\(\s*["'`]|@import\s*["']|:\s*["'])(?:https?:)?\/\/([A-Za-z0-9.-]+(?::[0-9]+)?)/#.ignoresCase()
        var found: [String] = []
        for match in withoutLinks.matches(of: loads) {
            let site = String(match.1).lowercased()
            if !found.contains(site) { found.append(site) }
        }
        return found
    }
}

@MainActor
final class PagePreviewWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private static var open: [String: PagePreviewWindow] = [:]

    private static let scheme = "localmind-preview"
    /// Everything that isn't the page itself.
    private static let blockingRules = "[" + ["https?", "wss?", "ftp", "file"].map {
        #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"block"}}"#
    }.joined(separator: ",") + "]" // Rules can't say "or" in one filter.

    private let code: String
    private let window: NSWindow
    private let webView: WKWebView
    private let bar = NSStackView()
    private var allowsInternet = false

    /// Shows the page, or its window when it's already open.
    static func show(_ code: String) {
        let preview = open[code] ?? PagePreviewWindow(code)
        open[code] = preview
        preview.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(_ code: String) {
        self.code = code
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(PageHandler(page: PageText.document(for: code)), forURLScheme: Self.scheme)
        // It connects around the rules above.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "delete window.RTCPeerConnection; delete window.webkitRTCPeerConnection;",
            injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        super.init()

        window.title = PageText.title(of: code)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 320, height: 240)
        window.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self

        let sites = PageText.sites(loadedBy: code)
        let content = NSStackView(views: sites.isEmpty ? [webView] : [bar, webView])
        content.orientation = .vertical
        content.distribution = .fill
        content.spacing = 0
        content.alignment = .width
        if !sites.isEmpty { fillBar(sites) }
        window.contentView = content
        window.setContentSize(NSSize(width: 900, height: 680))
        window.center()
        Task { await load() }
    }

    private func fillBar(_ sites: [String]) {
        let shown = sites.prefix(3).joined(separator: ", ") + (sites.count > 3 ? " and \(sites.count - 3) more" : "")
        let note = NSTextField(wrappingLabelWithString: "This page loads parts of itself from \(shown). They’re left out unless you allow it.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: "Load from Internet", target: self, action: #selector(allowInternet))
        button.controlSize = .small
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.addArrangedSubview(note)
        bar.addArrangedSubview(button)
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        bar.spacing = 12
        bar.setHuggingPriority(.required, for: .vertical)
    }

    @objc private func allowInternet() {
        allowsInternet = true
        bar.isHidden = true
        Task { await load() }
    }

    private func load() async {
        let rules = webView.configuration.userContentController
        rules.removeAllContentRuleLists()
        if !allowsInternet {
            // Without the rules the page isn't shown at all.
            guard let list = try? await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "PagePreview", encodedContentRuleList: Self.blockingRules
            ) else {
                webView.loadHTMLString("<p style='font: 14px -apple-system'>The preview couldn’t be opened.</p>", baseURL: nil)
                return
            }
            rules.add(list)
        }
        guard let url = URL(string: "\(Self.scheme)://page/index.html") else { return }
        webView.load(URLRequest(url: url))
    }

    func windowWillClose(_ notification: Notification) {
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil) // and its sound
        // Once it's done closing.
        DispatchQueue.main.async { Self.open[self.code] = nil }
    }

    // MARK: Where it may go

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == Self.scheme || url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" { return .allow }
        // A link that was clicked opens in the browser; the page doesn't send
        // itself anywhere.
        if action.navigationType == .linkActivated { openInBrowser(url) }
        return action.targetFrame?.isMainFrame == false && allowsInternet && action.navigationType != .linkActivated ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url { openInBrowser(url) }
        return nil
    }

    private func openInBrowser(_ url: URL) {
        guard ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: What it may ask

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, buttons: ["OK"])
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, buttons: ["OK", "Cancel"])
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        return await ask(prompt, buttons: ["OK", "Cancel"], field: field) ? field.stringValue : nil
    }

    private func ask(_ message: String, buttons: [String], field: NSTextField? = nil) async -> Bool {
        guard window.isVisible else { return false }
        let alert = NSAlert()
        alert.messageText = "The page says"
        alert.informativeText = String(message.prefix(2000))
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.accessoryView = field
        if let field { alert.window.initialFirstResponder = field }
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}

/// Hands the page over at an address of its own. Loaded from a bare string it
/// has no origin, and one that keeps a score in `localStorage` stops there.
private final class PageHandler: NSObject, WKURLSchemeHandler {
    private let page: Data

    init(page: String) { self.page = Data(page.utf8) }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let isPage = url.path == "/index.html" || url.path == "/" || url.path.isEmpty
        let body = isPage ? page : Data()
        let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Length": "\(body.count)", "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: isPage ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
