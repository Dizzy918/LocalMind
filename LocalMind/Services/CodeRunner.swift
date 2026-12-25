import WebKit

/// Runs JavaScript, out of sight in a page with nothing around it: no files,
/// no internet, nothing kept. Behind Run on a code block, and for a model
/// that's allowed to work things out with code instead of in its head.
@MainActor
final class CodeRunner: NSObject, WKNavigationDelegate {
    nonisolated struct Outcome: Equatable, Sendable {
        /// What was printed, and what the last line came to.
        var text: String
        var isError = false
    }

    /// The tables a run can use, by the name `tables`: the files attached to
    /// the chat that's being answered.
    @TaskLocal nonisolated static var files: [String] = []

    /// In Settings → Tools.
    nonisolated static let settingsKey = "modelsRunCode"
    nonisolated static let toolName = "run_javascript"

    nonisolated static var tool: AITool {
        AITool(
            id: toolName, name: toolName,
            description: """
            Runs JavaScript and returns what it prints. Use it for calculations, dates, sorting, counting, statistics and anything else that has to be exact. \
            Print results with console.log. There are no files, no internet and no libraries. The tables in the files attached to this chat are in `tables`: \
            each is {name, columns, rows}, and each row an object by column name, with numbers as numbers and dates as "2026-01-31".
            """,
            inputSchema: AnyCodable([
                "type": "object",
                "properties": ["code": ["type": "string", "description": "The JavaScript to run"] as [String: Any]],
                "required": ["code"]
            ] as [String: Any])
        )
    }

    /// Whether a code block can be run here.
    nonisolated static func canRun(_ code: String, language: String) -> Bool {
        guard ["js", "javascript", "mjs", "node"].contains(language.trimmingCharacters(in: .whitespaces).lowercased()) else { return false }
        // Made for a web page or for Node: it could only fail here.
        return !["document.", "window.", "require(", "process.", "import ", "export ", "fetch("].contains(where: code.contains)
    }

    private static let page = """
    <!DOCTYPE html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-eval'"></head><body></body></html>
    """

    /// Gives back what was printed and whether it failed.
    nonisolated static let script = """
    const lines = [];
    let size = 0;
    const cell = value => format(value).replaceAll("|", "\\\\|").replaceAll("\\n", " ");
    const isPlain = value => value !== null && typeof value === "object" && (Object.getPrototypeOf(value) === Object.prototype || Object.getPrototypeOf(value) === null);
    const table = rows => {
        const columns = [...new Set(rows.slice(0, 200).flatMap(row => Object.keys(row)))].slice(0, 20);
        const lines = ["| " + columns.map(cell).join(" | ") + " |", "|" + columns.map(() => " --- |").join("")];
        for (const row of rows.slice(0, 200)) lines.push("| " + columns.map(column => row[column] === undefined ? "" : cell(row[column])).join(" | ") + " |");
        return "\\n" + lines.join("\\n") + "\\n" + (rows.length > 200 ? "\\n… and " + (rows.length - 200) + " more rows" : "");
    };
    const isTable = value => Array.isArray(value) && value.length > 0 && value.every(isPlain)
        && value.slice(0, 50).every(row => Object.values(row).every(cell => cell === null || typeof cell !== "object"));
    const format = value => {
        if (typeof value === "string") return value;
        if (typeof value === "bigint") return value.toString();
        if (typeof value === "number") return Number.isInteger(value) ? String(value) : String(Number(value.toPrecision(15)));
        if (value instanceof Error) return value.name + ": " + value.message;
        if (typeof value === "function") return "[function " + (value.name || "") + "]";
        if (value instanceof Date) return isNaN(value) ? "Invalid Date" : value.toISOString();
        if (value instanceof Map) return format(Object.fromEntries(value));
        if (value instanceof Set) return format([...value]);
        if (value === null || typeof value !== "object") return String(value);
        try {
            return JSON.stringify(value, (key, inner) => typeof inner === "bigint" ? inner.toString() : inner instanceof Map ? Object.fromEntries(inner) : inner instanceof Set ? [...inner] : inner, JSON.stringify(value)?.length > 80 ? 2 : 0) ?? String(value);
        } catch { return String(value); }
    };
    const print = (...values) => {
        if (size > limit) return;
        const line = values.map(value => isTable(value) ? table(value) : format(value)).join(" ");
        size += line.length;
        lines.push(size > limit ? line.slice(0, Math.max(0, line.length - (size - limit))) + "\\n… cut off here" : line);
    };
    const rowsOf = value => Array.isArray(value) ? value.map(row => isPlain(row) ? row : Array.isArray(row) ? Object.assign({}, row) : { Value: row }) : Object.entries(value ?? {}).map(([key, row]) => isPlain(row) ? { "": key, ...row } : { "": key, Value: row });
    const quiet = () => {};
    globalThis.console = { log: print, info: print, warn: print, error: print, debug: print, dir: value => print(value), table: value => print(typeof value === "object" ? table(rowsOf(value)) : value), time: quiet, timeEnd: quiet, group: print, groupEnd: quiet, assert: (ok, ...rest) => { if (!ok) print("Assertion failed:", ...rest); } };
    globalThis.alert = print;
    globalThis.tables = tables;
    let isError = false;
    try {
        const AsyncFunction = (async () => {}).constructor;
        // As a script, its last line has a value. One with "return" or
        // "await" in the open isn't a script.
        let isScript = true;
        try { (0, eval)("if (false) {" + code + "\\n}"); } catch { isScript = false; }
        let value = isScript ? (0, eval)(code) : await new AsyncFunction(code)();
        if (value instanceof Promise) value = await value;
        await new Promise(done => setTimeout(done, 20));
        // "console.log(x)" at the end has none, and one that's been printed
        // isn't said twice.
        if (value !== undefined && typeof value !== "function" && !(lines.length > 0 && lines.at(-1) === (isTable(value) ? table(value) : format(value)))) print(value);
    } catch (error) {
        isError = true;
        print(error instanceof Error ? error.name + ": " + error.message : "Error: " + format(error));
    }
    return [lines.join("\\n").trim(), isError];
    """

    /// How long it may take, so that a loop without an end has one.
    private static let patience: Duration = .seconds(10)

    private let webView: WKWebView
    private var hasLoaded = false
    private var waiting: CheckedContinuation<Outcome, Never>?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // It connects around the page's rules.
        configuration.userContentController.addUserScript(WKUserScript(
            source: "delete window.RTCPeerConnection; delete window.webkitRTCPeerConnection;", injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    /// A page of its own for each run, so that none finds what another left.
    static func run(_ code: String, limit: Int = 12_000) async -> Outcome {
        let texts = files
        let tables = await Task.detached(priority: .userInitiated) { Self.tables(in: texts) }.value
        let runner = CodeRunner()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                runner.waiting = continuation
                runner.start(code, tables: tables, limit: limit)
            }
        } onCancel: {
            Task { @MainActor in runner.end(Outcome(text: "Stopped.", isError: true)) }
        }
    }

    /// What a model that asked for a run is told.
    static func result(of call: AIToolCall) async -> AIToolResult {
        let start = Date()
        // Some send the code itself, not wrapped in anything.
        let code = AIServiceManager.toolArguments(from: call.arguments).map { $0["code"] as? String ?? $0.values.lazy.compactMap { $0 as? String }.first ?? "" } ?? call.arguments
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AIToolResult(toolCallId: call.id, content: "Error — there was no code to run. Send it as {\"code\": \"…\"}.", isError: true)
        }
        let outcome = await run(code)
        return AIToolResult(
            toolCallId: call.id, content: outcome.text.isEmpty ? "It ran and printed nothing. Print the result with console.log." : outcome.text,
            isError: outcome.isError, seconds: Date().timeIntervalSince(start)
        )
    }

    private func start(_ code: String, tables: String, limit: Int) {
        webView.loadHTMLString(Self.page, baseURL: nil)
        Task {
            while !hasLoaded, waiting != nil { try? await Task.sleep(for: .milliseconds(10)) }
            guard waiting != nil else { return }
            webView.callAsyncJavaScript(
                "const tables = JSON.parse(written);\n" + Self.script,
                arguments: ["code": code, "written": tables, "limit": limit], in: nil, in: .page
            ) { result in
                switch result {
                case .success(let value):
                    let parts = value as? [Any]
                    self.end(Outcome(text: parts?.first as? String ?? "", isError: parts?.last as? Bool ?? false))
                case .failure(let error): self.end(Outcome(text: error.localizedDescription, isError: true))
                }
            }
        }
        Task {
            try? await Task.sleep(for: Self.patience)
            end(Outcome(text: "Stopped after 10 seconds: it was still running. A loop in it may never end.", isError: true))
        }
    }

    private func end(_ outcome: Outcome) {
        waiting?.resume(returning: outcome)
        waiting = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { hasLoaded = true }

    /// The code could go to an address to take something along.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.absoluteString == "about:blank" && !hasLoaded ? .allow : .cancel
    }

    /// JSON of the tables in some texts, as the code finds them.
    nonisolated static func tables(in texts: [String]) -> String {
        let found = texts.flatMap { TableQuestions.tables(in: $0) }.prefix(12).compactMap { DataTable($0, file: "table") }
        let written = found.map { table -> [String: Any] in
            [
                "name": table.name, "columns": table.columns.map(\.name),
                "rows": table.rows.indices.prefix(50_000).map { row in
                    Dictionary(table.columns.map { column -> (String, Any) in
                        switch column.kind {
                        case .number: (column.name, column.numbers[row].map { NSDecimalNumber(decimal: $0) } ?? NSNull())
                        case .date: (column.name, column.days[row])
                        case .text: (column.name, table.rows[row][column.id])
                        }
                    }, uniquingKeysWith: { first, _ in first })
                }
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: written) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
