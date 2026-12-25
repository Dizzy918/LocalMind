import Foundation

/// A small app of one's own: a page a model wrote from a wish, kept with
/// everything it was before and what's been put into it. A page made in a
/// chat was gone from sight with the chat, and forgot what was typed in it
/// as soon as its window closed.
nonisolated struct MiniApp: Codable, Identifiable, Equatable, Sendable {
    struct Version: Codable, Equatable, Sendable {
        var code: String
        /// What was asked for to get it.
        var wish: String
        var date = Date()
    }

    var id = UUID()
    var profileID: UUID?
    var name: String
    var emoji: String?
    var versions: [Version]
    /// Which of them is used.
    var shown = 0
    /// What it keeps, as a web page keeps things in `localStorage`.
    var data: [String: String] = [:]
    var createdAt = Date()

    /// The oldest go first.
    private static let mostVersions = 30

    init(code: String, wish: String) {
        name = Self.name(in: code) ?? Self.name(from: wish)
        emoji = Self.emoji(in: code)
        versions = [Version(code: code, wish: wish)]
    }

    var code: String { versions.indices.contains(shown) ? versions[shown].code : versions.last?.code ?? "" }
    var canUndo: Bool { shown > 0 }
    var canRedo: Bool { shown < versions.count - 1 }

    /// What was undone is given up, as in any editor.
    mutating func change(to code: String, wish: String) {
        versions = Array(versions.prefix(shown + 1)) + [Version(code: code, wish: wish)]
        versions = Array(versions.suffix(Self.mostVersions))
        shown = versions.count - 1
        if emoji == nil { emoji = Self.emoji(in: code) }
    }

    /// Another with nothing in it yet.
    func copy() -> MiniApp {
        var copy = self
        copy.id = UUID()
        copy.name = name + " copy"
        copy.data = [:]
        copy.createdAt = Date()
        return copy
    }
}

// MARK: - Asking for one

nonisolated extension MiniApp {
    static let instructions = """
    You make small apps. Each is one HTML file with its style and script inside. Reply with the whole file in one ```html block, from <!DOCTYPE html> to </html>, and nothing else.
    \(rules)
    """

    static let editingInstructions = """
    You change small apps. Each is one HTML file with its style and script inside.
    \(rules)
    """

    private static let rules = """
    - It has to work without internet: no libraries, fonts, pictures or data from other addresses. Use emoji, SVG or canvas for pictures.
    - Right after <head>: <title>a name of one to three words</title> and <meta name="emoji" content="one emoji that fits">.
    - Keep it small: one screen with what was asked for and nothing more, under 200 lines.
    - Everything on it works. No placeholders, no "coming soon", no buttons without a purpose.
    - Keep what the person enters in localStorage, and show it again the next time.
    - Make it calm and modern: font-family system-ui, one clear main button in var(--accent, #6B4EE6) with white text, rounded corners, plenty of room. Put ":root { color-scheme: light dark }" in the style and use light-dark(#fff, #1e1e1e) style colors, so it can be read in light and in dark. It has to fit a window 420 pixels wide, and wider ones.
    - Use the language the person wrote in for every word on it.
    - Only if it needs text written or understood, it can ask a language model: const answer = await localmind.ask("…"), which takes a few seconds and gives plain text. Say that it's working meanwhile.
    """

    static func prompt(for wish: String) -> String {
        "Make this app: \(wish)"
    }

    static func prompt(changing code: String, wish: String) -> String {
        """
        This is the app as it is:

        ```html
        \(code)
        ```

        Change this: \(wish)

        Leave everything else as it is, along with the names it keeps things under in localStorage. Reply with the whole file.
        """
    }

    /// The same, for only the lines that change: writing all of an app again
    /// to rename a button took as long as making it.
    static func prompt(editing code: String, wish: String) -> String {
        """
        This is the app as it is:

        ```html
        \(code)
        ```

        Change this: \(wish)

        Leave everything else as it is, along with the names it keeps things under in localStorage. Don't write the whole file again. Reply only with the parts that change, each like this, with the old lines copied exactly as they are above, a few lines at most:

        <<<<<<< SEARCH
        the old lines
        =======
        the new lines
        >>>>>>> REPLACE
        """
    }

    static func wish(toFix error: String) -> String {
        "It stops with this error, find out why and put it right: \(error)"
    }

    static let ideas = [
        "Scale a recipe to more or fewer people",
        "Quiz me on the capitals of the world",
        "Keep track of what I spend, by category",
        "Play tic-tac-toe against the computer"
    ]

    /// Those that come with LocalMind, to use as they are or have changed.
    static let readyMade: [MiniApp] = {
        let files = ["bill", "habits", "rounds", "countdown", "packing", "reword", "wheel", "score"]
        return files.compactMap { name in
            guard let url = Bundle.main.url(forResource: "miniapp-" + name, withExtension: "html"), let code = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return MiniApp(code: code, wish: "Came with LocalMind")
        }
    }()
}

// MARK: - Reading what comes back

nonisolated extension MiniApp {
    enum Unreadable: LocalizedError, Equatable {
        case nothing, cutOff

        var errorDescription: String? {
            switch self {
            case .nothing: "The model didn’t write an app. Try again, or choose a larger model."
            case .cutOff: "The model ran out of room before the app was finished. Ask for something smaller, or give it a larger context window in Settings → Chat."
            }
        }
    }

    /// The page in a model's reply, whatever it says around it.
    static func read(_ reply: String) throws -> String {
        let start = reply.range(of: "<!doctype html", options: .caseInsensitive) ?? reply.range(of: #"<html[\s>]"#, options: [.caseInsensitive, .regularExpression])
        if let start {
            guard let end = reply.range(of: "</html>", options: [.caseInsensitive, .backwards]), end.lowerBound > start.lowerBound else {
                // Some leave the end out, but not the script's.
                if let fence = reply.range(of: "\n```", range: start.upperBound..<reply.endIndex) {
                    return String(reply[start.lowerBound..<fence.lowerBound])
                }
                throw Unreadable.cutOff
            }
            return String(reply[start.lowerBound..<end.upperBound])
        }
        // Only what goes in the page's body, in a block.
        guard let open = reply.range(of: "```html", options: .caseInsensitive) else { throw Unreadable.nothing }
        guard let close = reply.range(of: "\n```", range: open.upperBound..<reply.endIndex) else { throw Unreadable.cutOff }
        let inside = reply[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard inside.contains("<") else { throw Unreadable.nothing }
        return "<!DOCTYPE html>\n<html>\n<head><meta charset=\"utf-8\"></head>\n<body>\n\(inside)\n</body>\n</html>"
    }

    /// The app with the parts put in that a model says to change; nil when
    /// one of them isn't in it, or could be in two places.
    static func applying(_ reply: String, to code: String) -> String? {
        var old: [String] = [], new: [String] = [], isOld = false, isNew = false
        var lines = code.components(separatedBy: "\n"), count = 0
        for line in reply.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let mark = line.trimmingCharacters(in: .whitespaces)
            if mark.hasPrefix("<<<<<<<") {
                (old, new, isOld, isNew) = ([], [], true, false)
            } else if isOld, mark.hasPrefix("=======") {
                (isOld, isNew) = (false, true)
            } else if isNew, mark.hasPrefix(">>>>>>>") {
                isNew = false
                guard replace(old, with: new, in: &lines) else { return nil }
                count += 1
            } else if isOld {
                old.append(line)
            } else if isNew {
                new.append(line)
            }
        }
        let changed = lines.joined(separator: "\n")
        return count > 0 && !isOld && !isNew && changed != code ? changed : nil
    }

    private static func replace(_ old: [String], with new: [String], in lines: inout [String]) -> Bool {
        let isBlank = { (line: String) in line.allSatisfy(\.isWhitespace) }
        let old = Array(old.drop(while: isBlank).reversed().drop(while: isBlank).reversed())
        guard !old.isEmpty, old.count <= lines.count else { return false }
        func places(_ same: (String, String) -> Bool) -> [Int] {
            (0...(lines.count - old.count)).filter { start in old.indices.allSatisfy { same(lines[start + $0], old[$0]) } }
        }
        let exact = places(==)
        if exact.count > 1 { return false }
        // Models are careless about how far lines are set in.
        let loose = exact.isEmpty ? places { $0.trimmingCharacters(in: .whitespaces) == $1.trimmingCharacters(in: .whitespaces) } : exact
        guard loose.count == 1, let start = loose.first else { return false }
        lines.replaceSubrange(start..<(start + old.count), with: new)
        return true
    }

    static func name(in code: String) -> String? {
        guard let match = code.firstMatch(of: #/<title[^>]*>(.*?)</title>/#.dotMatchesNewlines().ignoresCase()) else { return nil }
        let words = unescaped(String(match.1)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // The emoji is shown beside it.
        let isAside = { (character: Character) in character.isWhitespace || firstEmoji(in: String(character)) != nil }
        let name = String(String(words.drop(while: isAside)).reversed().drop(while: isAside).reversed())
        return name.isEmpty || ["document", "app", "title", "html"].contains(name.lowercased()) ? nil : String(name.prefix(40))
    }

    /// The wish itself, for a page without a name.
    static func name(from wish: String) -> String {
        let line = wish.split(whereSeparator: \.isNewline).first.map(String.init) ?? "App"
        guard line.count > 32 else { return line }
        let cut = line.prefix(32)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }

    static func emoji(in code: String) -> String? {
        for tag in code.matches(of: #/<meta\s[^>]*>/#.ignoresCase()) where tag.output.lowercased().contains("emoji") {
            if let content = tag.output.firstMatch(of: #/content\s*=\s*["']([^"']+)["']/#.ignoresCase()), let found = firstEmoji(in: String(content.1)) { return found }
        }
        return code.firstMatch(of: #/<title[^>]*>(.*?)</title>/#.dotMatchesNewlines().ignoresCase()).flatMap { firstEmoji(in: String($0.1)) }
    }

    static func firstEmoji(in text: String) -> String? {
        text.first { character in
            guard let first = character.unicodeScalars.first?.properties else { return false }
            return first.isEmojiPresentation || (first.isEmoji && character.unicodeScalars.count > 1)
        }.map(String.init)
    }

    private static func unescaped(_ text: String) -> String {
        [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// A page with the style sheets and scripts it asks for by name put into
    /// it, so that it's one file.
    static func merged(_ page: String, files: [String: String]) -> String {
        var page = page
        for (name, text) in files {
            let isStyle = name.hasSuffix(".css")
            let pattern = isStyle ? #"<link\s[^>]*href\s*=\s*["'][^"']*"# : #"<script\s[^>]*src\s*=\s*["'][^"']*"#
            let end = isStyle ? #"[^"']*["'][^>]*>"# : #"[^"']*["'][^>]*>\s*</script>"#
            guard let tag = page.range(of: pattern + NSRegularExpression.escapedPattern(for: name) + end, options: [.regularExpression, .caseInsensitive]) else { continue }
            if isStyle {
                page.replaceSubrange(tag, with: "<style>\n\(text)\n</style>")
            } else {
                // Where it stands it would run before the page is there.
                page.removeSubrange(tag)
                let script = "<script>\n\(text)\n</script>\n"
                if let body = page.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
                    page.insert(contentsOf: script, at: body.lowerBound)
                } else {
                    page += script
                }
            }
        }
        return page
    }
}

// MARK: - Running one

nonisolated extension MiniApp {
    /// The page as it's loaded: with nothing from anywhere else, and the
    /// app's own colour for its buttons.
    static func document(for code: String, accent: String) -> String {
        let head = """
        <meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; connect-src data: blob:; worker-src blob:">\
        <style>:root { --accent: \(accent) }</style>
        """
        for tag in [#"<head[^>]*>"#, #"<html[^>]*>"#, #"<!doctype[^>]*>"#] {
            if let place = code.range(of: tag, options: [.regularExpression, .caseInsensitive]) {
                return String(code[..<place.upperBound]) + head + String(code[place.upperBound...])
            }
        }
        return head + code
    }

    /// What a page finds before it starts: a `localStorage` that's kept with
    /// the app, `localmind.ask`, and word sent of what goes wrong in it.
    static func bridge(data: [String: String]) -> String {
        let seed = (try? JSONSerialization.data(withJSONObject: data)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "(seed => {" + bridgeScript + "})(" + seed.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029") + ");"
    }

    static let bridgeScript = """
    delete window.RTCPeerConnection; delete window.webkitRTCPeerConnection;
    const app = webkit.messageHandlers.app, model = webkit.messageHandlers.model;
    const kept = new Map(Object.entries(seed));
    let size = [...kept].reduce((sum, [key, value]) => sum + key.length + value.length, 0);
    const send = () => app.postMessage({ data: Object.fromEntries(kept) });
    const own = {
        getItem: key => kept.has(String(key)) ? kept.get(String(key)) : null,
        setItem: (key, value) => {
            key = String(key); value = String(value);
            const grown = size + value.length - (kept.has(key) ? kept.get(key).length : -key.length);
            if (grown > 5000000) throw new DOMException("There is no more room.", "QuotaExceededError");
            if (kept.get(key) === value) return;
            size = grown; kept.set(key, value); send();
        },
        removeItem: key => {
            key = String(key);
            if (!kept.has(key)) return;
            size -= key.length + kept.get(key).length; kept.delete(key); send();
        },
        clear: () => { if (kept.size) { kept.clear(); size = 0; send(); } },
        key: index => [...kept.keys()][index] ?? null
    };
    const storage = new Proxy({}, {
        get: (target, key) => key === "length" ? kept.size : typeof key === "symbol" ? undefined : Object.hasOwn(own, key) ? own[key] : kept.get(key),
        set: (target, key, value) => { own.setItem(key, value); return true; },
        has: (target, key) => kept.has(key) || Object.hasOwn(own, key) || key === "length",
        deleteProperty: (target, key) => { own.removeItem(key); return true; },
        ownKeys: () => [...kept.keys()],
        getOwnPropertyDescriptor: (target, key) => kept.has(key) ? { value: kept.get(key), writable: true, enumerable: true, configurable: true } : undefined
    });
    Object.defineProperty(window, "localStorage", { value: storage, configurable: true });
    window.localmind = Object.freeze({ ask: question => model.postMessage(String(question)) });
    let told = 0;
    const tell = (what, line) => { if (told++ < 5) app.postMessage({ error: String(what).slice(0, 500) + (line ? " (line " + line + ")" : "") }); };
    window.addEventListener("error", event => { if (event.message && event.message !== "Script error.") tell(event.message, event.lineno); });
    window.addEventListener("unhandledrejection", event => tell(event.reason?.message ?? event.reason));
    """
}
