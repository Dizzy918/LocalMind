//
//  BuiltPage.swift
//  LocalMind
//
//  Reads a page that scripts put together in the browser.
//

import WebKit

/// Loads a page as a browser does, out of sight, and takes the text once its
/// scripts are done. Such pages come nearly empty otherwise, and the advice
/// was to save them as a PDF. Only when the person says so: the page loads
/// what it likes from other sites, as it does in a browser. It keeps
/// nothing, and has none of the browser's cookies.
@MainActor
final class BuiltPage: NSObject, WKNavigationDelegate {
    /// How long a page may take, and how often it's looked at.
    private static let patience: Duration = .seconds(25)
    private static let pause: Duration = .milliseconds(500)
    /// Fewer characters are a "Loading…" or a menu.
    private static let worthReading = 200

    private let webView: WKWebView
    private var hasLoaded = false
    private var failure: Error?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // As wide as a window, or a site shows its phone's menu first.
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 2400), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    /// The page at an address: as it comes, or when that has next to no
    /// text, opened as a browser does if the person wants it. Nil when they
    /// don't want it at all.
    static func fetchAsking(_ url: URL) async throws -> WebPageImporter.Page? {
        var page: WebPageImporter.Page?
        do {
            page = try await WebPageImporter.fetch(url)
        } catch WebPageImporter.ImportError.empty where url.pathExtension.lowercased() != "pdf" {}
        guard !Task.isCancelled, page?.isMostlyScripts != false else { return page }
        switch ask(for: url.host ?? url.absoluteString, hasSomeText: page != nil) {
        case .run: return try await read(url)
        case .asItIs: return page
        case .leave: return nil
        }
    }

    private enum ScriptChoice { case run, asItIs, leave }

    /// Asked first: the page then loads what it wants from other sites too,
    /// where reading it fetches the one address.
    private static func ask(for name: String, hasSomeText: Bool) -> ScriptChoice {
        let alert = NSAlert()
        alert.messageText = hasSomeText ? "“\(name)” shows little text by itself" : "“\(name)” shows no text by itself"
        alert.informativeText = "Scripts seem to put it there in a browser. LocalMind can open the page as a browser would and read it then. The page may load things from other sites while it does; nothing of it is kept but the text."
        alert.addButton(withTitle: "Open and Read It")
        if hasSomeText { alert.addButton(withTitle: "Keep as It Is") }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .run
        case .alertSecondButtonReturn where hasSomeText: return .asItIs
        default: return .leave
        }
    }

    static func read(_ url: URL) async throws -> WebPageImporter.Page {
        let host = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "web page"
        return try await read(host: host) { $0.load(URLRequest(url: url, timeoutInterval: 20)) }
    }

    /// `load` puts the page in the web view.
    static func read(host: String, load: (WKWebView) -> Void) async throws -> WebPageImporter.Page {
        let page = BuiltPage()
        load(page.webView)
        defer { page.webView.stopLoading() }
        let html = try await page.html()
        let content = await Task.detached(priority: .userInitiated) { WebPageImporter.pageText(html: html) }.value
        guard let text = content.text else { throw WebPageImporter.ImportError.empty }
        return WebPageImporter.Page(name: content.title.map { "\($0) — \(host)" } ?? host, text: text)
    }

    /// The page as its scripts have left it, once its text stops growing.
    private func html() async throws -> String {
        let start = ContinuousClock.now
        var length = 0
        while ContinuousClock.now - start < Self.patience {
            try await Task.sleep(for: Self.pause)
            if let failure { throw failure }
            // Some never finish, with an advert or a counter still to come.
            guard hasLoaded || ContinuousClock.now - start > .seconds(8) else { continue }
            let now = try await webView.evaluateJavaScript("document.body ? document.body.innerText.length : 0") as? Int ?? 0
            if now == length, now >= Self.worthReading { break }
            length = now
        }
        guard length > 0,
              let html = try await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String,
              html.utf8.count <= WebPageImporter.maxBytes else { throw WebPageImporter.ImportError.empty }
        return html
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { hasLoaded = true }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = WebPageImporter.ImportError.empty }

    private func fail(_ error: Error) {
        // A page that sends itself elsewhere calls off its first load.
        if (error as? URLError)?.code != .cancelled { failure = error }
    }

    /// Pages only: nothing opens another app or a file on this Mac.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["http", "https", "about"].contains(action.request.url?.scheme?.lowercased()) ? .allow : .cancel
    }
}
