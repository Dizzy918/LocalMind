import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The page of a small app, running. It's a stranger's code, as any page a
/// model writes: it loads nothing from anywhere, can't leave its page, and
/// gets at files only through macOS's own panels.
struct MiniAppPage: NSViewRepresentable {
    let code: String
    let data: [String: String]
    let keep: ([String: String]) -> Void
    let failed: (String) -> Void
    let ask: (String) async throws -> String

    func makeNSView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(coordinator, forURLScheme: Coordinator.scheme)
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(source: MiniApp.bridge(data: data), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(coordinator, name: "app")
        content.addScriptMessageHandler(coordinator, contentWorld: .page, name: "model")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        if let url = URL(string: "\(Coordinator.scheme)://app/index.html") { webView.load(URLRequest(url: url)) }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.page = self
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.saveNow()
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.loadHTMLString("", baseURL: nil) // and its sound
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: self) }

    /// The app's own colour as a page writes it, dark enough for white words
    /// on it in both themes.
    static var accent: String {
        var hex = "#6B4EE6"
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            guard let color = NSColor(AppTheme.Colors.controlTint).usingColorSpace(.sRGB) else { return }
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            hex = "#" + parts.map { String(format: "%02X", min(255, max(0, $0))) }.joined()
        }
        return hex
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, WKURLSchemeHandler, WKDownloadDelegate {
        static let scheme = "localmind-app"

        var page: MiniAppPage
        private var unsaved: [String: String]?
        private var saving: Task<Void, Never>?

        init(page: MiniAppPage) { self.page = page }

        // MARK: What it keeps and says

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            if let error = body["error"] as? String {
                page.failed(error)
            } else if let data = body["data"] as? [String: Any] {
                unsaved = data.compactMapValues { $0 as? String }
                // Some keep every letter that's typed.
                guard saving == nil else { return }
                saving = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    saveNow()
                }
            }
        }

        func saveNow() {
            saving = nil
            guard let data = unsaved else { return }
            unsaved = nil
            page.keep(data)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let question = message.body as? String, !question.isEmpty else { return replyHandler(nil, "There was no question.") }
            Task {
                do {
                    replyHandler(try await page.ask(question), nil)
                } catch {
                    replyHandler(nil, error.localizedDescription)
                }
            }
        }

        // MARK: Its page

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            let isPage = url.path == "/index.html"
            let body = Data((isPage ? MiniApp.document(for: page.code, accent: MiniAppPage.accent) : "").utf8)
            let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Length": "\(body.count)", "Cache-Control": "no-store"]
            guard let response = HTTPURLResponse(url: url, statusCode: isPage ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
            task.didReceive(response)
            task.didReceive(body)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.shouldPerformDownload { return .download }
            guard let url = action.request.url else { return .cancel }
            if url.scheme == Self.scheme || url.scheme == "about" { return .allow }
            // A link that was clicked opens in the browser; the page doesn't
            // send itself anywhere.
            if action.navigationType == .linkActivated { openInBrowser(url) }
            return .cancel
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

        // MARK: Files, through the panels alone

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
            guard let window = download.webView?.window else { return nil }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFilename
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
            // It won't write over a file, and replacing it was agreed to.
            try? FileManager.default.removeItem(at: url)
            return url
        }

        func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
            if (error as? URLError)?.code != .cancelled { page.failed(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
            guard let window = webView.window else { return nil }
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canChooseDirectories = parameters.allowsDirectories
            return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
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
            _ = await say(message, in: webView, buttons: ["OK"])
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await say(message, in: webView, buttons: ["OK", "Cancel"])
        }

        func webView(
            _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo
        ) async -> String? {
            let field = NSTextField(string: defaultText ?? "")
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            return await say(prompt, in: webView, buttons: ["OK", "Cancel"], field: field) ? field.stringValue : nil
        }

        private func say(_ message: String, in webView: WKWebView, buttons: [String], field: NSTextField? = nil) async -> Bool {
            guard let window = webView.window, window.isVisible else { return false }
            let alert = NSAlert()
            alert.messageText = window.title
            alert.informativeText = String(message.prefix(2000))
            buttons.forEach { alert.addButton(withTitle: $0) }
            alert.accessoryView = field
            if let field { alert.window.initialFirstResponder = field }
            return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
        }
    }
}
