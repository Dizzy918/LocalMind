#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A subject laid out as branches from the middle.
nonisolated struct MindMap: Codable, Identifiable, Equatable, Sendable {
    /// One thought and those that hang from it.
    struct Node: Codable, Identifiable, Equatable, Sendable {
        /// The root's is 0; the others count up in the order written, so a map
        /// that's still being written keeps the ones it has.
        var id: Int
        var text: String
        var children: [Node] = []
        /// Its children are put away.
        var isFolded = false

        /// How many hang from it, all the way down.
        var count: Int { children.reduce(children.count) { $0 + $1.count } }
        var highestID: Int { children.reduce(id) { max($0, $1.highestID) } }

        func find(_ id: Int) -> Node? {
            if self.id == id { return self }
            for child in children { if let found = child.find(id) { return found } }
            return nil
        }

        /// From here to the one with `id`, both included.
        func path(to id: Int) -> [Node]? {
            if self.id == id { return [self] }
            for child in children { if let rest = child.path(to: id) { return [self] + rest } }
            return nil
        }

        mutating func change(_ id: Int, _ change: (inout Node) -> Void) {
            if self.id == id { return change(&self) }
            for index in children.indices { children[index].change(id, change) }
        }

        mutating func remove(_ id: Int) {
            children.removeAll { $0.id == id }
            for index in children.indices { children[index].remove(id) }
        }
    }

    var id = UUID()
    var root: Node
    /// What it was made from, for going deeper later.
    var source: String?
    var profileID: UUID?
    var createdAt = Date()

    var title: String { root.text }

    /// Hangs `added` from the one with `id`, which opens to show them.
    /// Returns the first one's id.
    @discardableResult
    mutating func add(_ added: [Node], under id: Int) -> Int? {
        var next = root.highestID + 1
        func numbered(_ node: Node) -> Node {
            var node = node
            node.id = next
            next += 1
            node.children = node.children.map(numbered)
            return node
        }
        let new = added.map(numbered)
        guard !new.isEmpty, root.find(id) != nil else { return nil }
        root.change(id) {
            $0.children += new
            $0.isFolded = false
        }
        return new[0].id
    }

    /// Hangs `added` right after the one with `id`, from the same thought.
    @discardableResult
    mutating func add(_ added: Node, beside id: Int) -> Int? {
        guard let parent = root.path(to: id)?.dropLast().last?.id, let new = add([added], under: parent) else { return nil }
        root.change(parent) { above in
            guard let node = above.children.popLast(), let place = above.children.firstIndex(where: { $0.id == id }) else { return }
            above.children.insert(node, at: place + 1)
        }
        return new
    }

    /// Whether the one with `id` could hang from `target`: not from itself,
    /// from what hangs from it, or from where it is already.
    func canMove(_ id: Int, under target: Int) -> Bool {
        guard id != root.id, let node = root.find(id), node.find(target) == nil, root.find(target) != nil else { return false }
        return root.path(to: id)?.dropLast().last?.id != target
    }

    /// Takes the one with `id`, and all that hangs from it, to `target`.
    @discardableResult
    mutating func move(_ id: Int, under target: Int) -> Bool {
        guard canMove(id, under: target), let node = root.find(id) else { return false }
        root.remove(id)
        root.change(target) {
            $0.children.append(node)
            $0.isFolded = false
        }
        return true
    }

    /// Up or down among those it hangs beside.
    @discardableResult
    mutating func move(_ id: Int, by way: Int) -> Bool {
        guard let parent = root.path(to: id)?.dropLast().last, let place = parent.children.firstIndex(where: { $0.id == id }),
              parent.children.indices.contains(place + way) else { return false }
        root.change(parent.id) { $0.children.swapAt(place, place + way) }
        return true
    }

    /// As the outline other mind map apps open.
    var opml: String {
        func safe(_ text: String) -> String {
            var text = text.filter { $0.unicodeScalars.allSatisfy { $0.value >= 32 } }
            for (mark, name) in [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;")] {
                text = text.replacingOccurrences(of: mark, with: name)
            }
            return text
        }
        func lines(_ node: Node, _ depth: Int) -> [String] {
            let space = String(repeating: "  ", count: depth)
            let start = "\(space)<outline text=\"\(safe(node.text))\""
            guard !node.children.isEmpty else { return [start + "/>"] }
            return [start + ">"] + node.children.flatMap { lines($0, depth + 1) } + [space + "</outline>"]
        }
        return ([
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<opml version=\"2.0\">",
            "  <head><title>\(safe(title))</title></head>", "  <body>"
        ] + lines(root, 2) + ["  </body>", "</opml>"]).joined(separator: "\n") + "\n"
    }

    /// As a list any notes app takes.
    var outline: String {
        func lines(_ nodes: [Node], _ depth: Int) -> [String] {
            nodes.flatMap { [String(repeating: "  ", count: depth) + "- " + $0.text] + lines($0.children, depth + 1) }
        }
        return (["# " + root.text, ""] + lines(root.children, 0)).joined(separator: "\n") + "\n"
    }

    /// A question for a new chat about one of its thoughts.
    func question(about id: Int) -> String? {
        guard let path = root.path(to: id), let node = path.last else { return nil }
        guard path.count > 1 else { return "Give me an overview of \u{201C}\(node.text)\u{201D}." }
        let under = path.dropFirst().dropLast().map { "\u{201C}\($0.text)\u{201D}" }.joined(separator: " and ")
        return "Explain \u{201C}\(node.text)\u{201D} to me. It\u{2019}s part of \u{201C}\(root.text)\u{201D}" + (under.isEmpty ? "." : ", under \(under).")
    }
}

nonisolated enum MindMapWriting {
    static let instructions = "You draw mind maps as nested lists. Reply with the list in the format asked for, and nothing else."

    static func prompt(topic: String, text: String?, language: String? = nil) -> String {
        """
        Draw a mind map \(text.map { "of this text. Use only what it says.\n\n<text>\n\($0)\n</text>\n" } ?? "about: \(topic)\n")
        - 4 to 7 main branches, 2 to 5 points under each, and details under a point only where they help
        - Each entry is 1 to 7 words that say something of their own: a name, a number, a reason. No full sentences, and nothing said twice
        - \(WritingLanguage.rule(language, of: text == nil ? "the subject" : "the text", isAsked: text == nil))

        Format:
        # The subject in a few words
        - Main branch
          - Point
            - Detail
        """
    }

    /// Asks for more under one thought of `map`.
    static func deeper(_ id: Int, in map: MindMap, language: String? = nil) -> String? {
        guard let path = map.root.path(to: id), let node = path.last else { return nil }
        var parts = ["This is a mind map:\n\n\(map.outline)"]
        if let source = map.source { parts.append("It was made from this text. Use only what it says.\n\n<text>\n\(source)\n</text>") }
        parts.append("""
        Go deeper into one entry: \(path.map(\.text).joined(separator: " > "))

        - Write 3 to 6 \(node.children.isEmpty ? "" : "more ")points to hang under "\(node.text)", each 1 to 8 words that say something of their own
        - Nothing that's in the map already
        - Write in \(language ?? "the language of the map")

        Format:
        - Point
        - Point
        """)
        return parts.joined(separator: "\n\n")
    }

    /// Asked for more, a model also writes what's there: that isn't hung
    /// twice.
    static func new(_ found: [MindMap.Node], for map: MindMap) -> [MindMap.Node] {
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        var known = Set<String>()
        func learn(_ node: MindMap.Node) {
            known.insert(key(node.text))
            node.children.forEach(learn)
        }
        learn(map.root)
        func fresh(_ nodes: [MindMap.Node]) -> [MindMap.Node] {
            nodes.flatMap { node -> [MindMap.Node] in
                let children = fresh(node.children)
                guard known.insert(key(node.text)).inserted else { return children }
                var node = node
                node.children = children
                return [node]
            }
        }
        return fresh(found)
    }

    private static let entry = try! NSRegularExpression(pattern: #"^([ \t]*)(?:(#{1,6})\s+|([-*+•–◦▪]|\d{1,2}[.)])\s+)(.+)$"#)
    private static let bold = try! NSRegularExpression(pattern: #"^\s*\*\*([^*]+)\*\*:?\s*$"#)
    /// "│   ├── Point", as folders are drawn.
    private static let drawn = try! NSRegularExpression(pattern: #"^([\s│┃|]*)[├└┣┗]\s*[─━-]*\s*(.+)$"#)
    /// "root((Bees))", "a[Work]": Mermaid's shapes.
    private static let shape = try! NSRegularExpression(pattern: #"^[\w-]*(?:\(\(|\{\{|\)\)|\(|\[|\))\s*"?(.+?)"?\s*(?:\)\)|\}\}|\(\(|\)|\]|\()$"#)
    /// The format's own words, copied along with it.
    private static let role = try! NSRegularExpression(pattern: #"^(?:main branch|branch|sub-?branch|point|sub-?point|detail)\s*\d{0,2}\s*[:\uFF1A]\s*(?=\S)"#, options: .caseInsensitive)
    static let mostEntries = 150

    /// The entries of a reply, hung from one another by how far in they are.
    static func entries(in reply: String) -> [MindMap.Node] {
        /// How far in, how deep in the tree, and what it says.
        var found: [(indent: Int, text: String)] = []
        // What the list at each indent began with. "1. Work" and then
        // "- Honey" as far in: the dashes belong to the number.
        var began: [Int: (rank: Int, holds: Bool?)] = [:]
        var isMermaid = false
        for line in reply.strippingThinkBlocks.components(separatedBy: .newlines) {
            let whole = NSRange(line.startIndex..., in: line)
            func group(_ match: NSTextCheckingResult, _ number: Int) -> String? {
                Range(match.range(at: number), in: line).map { String(line[$0]) }
            }
            func width(_ space: String) -> Int { space.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
            let words = line.trimmingCharacters(in: .whitespaces)
            if words == "mindmap" {
                isMermaid = true
            } else if isMermaid {
                if words.hasPrefix("```") { isMermaid = false }
                guard isMermaid, !words.isEmpty, !words.hasPrefix("%%"), !words.hasPrefix("::") else { continue }
                found.append((width(String(line.prefix { $0.isWhitespace })) * 2, clean(ReplyText.replacing(shape, in: words, with: "$1"))))
            } else if let match = drawn.firstMatch(in: line, range: whole), let text = group(match, 2) {
                found.append((width(group(match, 1) ?? "") * 2 + 1, clean(text)))
            } else if let match = bold.firstMatch(in: line, range: whole), let text = group(match, 1) {
                // A bold line stands over a list as a heading does.
                found.append((-10, clean(text)))
                began = [:]
            } else if let match = entry.firstMatch(in: line, range: whole), let text = group(match, 4) {
                if let marks = group(match, 2) {
                    found.append((marks.count - 20, clean(text)))
                    began = [:]
                } else {
                    let indent = width(group(match, 1) ?? "") * 2
                    let isBold = bold.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                    let rank = group(match, 3)?.first?.isNumber == true ? 2 : isBold ? 1 : 0
                    began = began.filter { $0.key <= indent }
                    let first = began[indent]?.rank ?? rank
                    // Unless its own are further in already.
                    let last = found.last?.indent ?? indent
                    let holds = rank < first && (began[indent]?.holds ?? (last == indent))
                    began[indent] = (first, rank < first ? holds : nil)
                    found.append((holds ? indent + 1 : indent, clean(text)))
                }
            }
            if found.count == mostEntries { break }
        }
        found.removeAll { $0.text.isEmpty }

        var place = 0
        func below(_ indent: Int) -> [MindMap.Node] {
            var nodes: [MindMap.Node] = []
            while place < found.count, found[place].indent > indent {
                let (own, text) = found[place]
                place += 1
                let id = place
                nodes.append(MindMap.Node(id: id, text: text, children: below(own)))
            }
            return nodes
        }
        return below(-100)
    }

    /// The map in a reply, whole or as far as it's written.
    static func read(_ reply: String, title: String) -> MindMap.Node? {
        var entries = entries(in: reply)
        guard !entries.isEmpty else { return nil }
        // One that everything hangs from is the middle.
        if entries.count == 1, !entries[0].children.isEmpty || reply.contains("# ") {
            entries[0].id = 0
            return entries[0]
        }
        return MindMap.Node(id: 0, text: title, children: entries)
    }

    /// Puts the details of a big map away, so that its branches are seen first.
    static func folded(_ root: MindMap.Node) -> MindMap.Node {
        guard root.count > 45 else { return root }
        var root = root
        for branch in root.children.indices {
            for point in root.children[branch].children.indices where !root.children[branch].children[point].children.isEmpty {
                root.children[branch].children[point].isFolded = true
            }
        }
        return root
    }

    private static func clean(_ text: String) -> String {
        var text = text
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        text = ReplyText.replacing(role, in: ReplyText.plain(text), with: "")
        text = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*#")))
        if text.hasSuffix(":") { text = String(text.dropLast()) }
        guard text.count > 120 else { return text }
        let start = text.prefix(118)
        return (start.lastIndex(of: " ").map { String(start[..<$0]) } ?? String(start)) + "…"
    }
}

/// Where everything in a map goes: the subject in the middle, and its
/// branches to the right and then the left.
nonisolated struct MindMapLayout: Equatable, Sendable {
    struct Place: Identifiable, Equatable, Sendable {
        var id: Int
        /// The one it hangs from.
        var parent: Int?
        var text: String
        /// 0 is the subject.
        var depth: Int
        /// Which main branch it's on, for its colour.
        var branch: Int
        var isLeft: Bool
        var frame: CGRect
        var hasChildren: Bool
        /// How many are put away under it.
        var hidden: Int
    }

    /// From a thought to one that hangs from it, whose id it has.
    struct Line: Identifiable, Equatable, Sendable {
        var id: Int
        var branch: Int
        var from: CGPoint
        var to: CGPoint
    }

    private(set) var places: [Place] = []
    private(set) var lines: [Line] = []
    private(set) var size = CGSize.zero

    /// `measure` gives a thought's size by its text and depth.
    init(_ root: MindMap.Node, measure: (String, Int) -> CGSize) {
        var sizes: [Int: CGSize] = [:]
        var heights: [Int: CGFloat] = [:]
        func shown(_ node: MindMap.Node) -> [MindMap.Node] { node.isFolded ? [] : node.children }
        func gap(_ depth: Int) -> CGFloat { depth == 0 ? 24 : 9 }
        func stack(_ nodes: [MindMap.Node], _ depth: Int) -> CGFloat {
            nodes.reduce(0) { $0 + (heights[$1.id] ?? 0) } + gap(depth) * CGFloat(max(nodes.count - 1, 0))
        }
        func weigh(_ node: MindMap.Node, _ depth: Int) {
            let size = measure(node.text, depth)
            sizes[node.id] = size
            for child in shown(node) { weigh(child, depth + 1) }
            heights[node.id] = max(size.height, stack(shown(node), depth))
        }
        weigh(root, 0)

        func put(_ node: MindMap.Node, under parent: Int, depth: Int, branch: Int, isLeft: Bool, edge: CGFloat, middle: CGFloat) {
            let size = sizes[node.id] ?? .zero
            let frame = CGRect(x: isLeft ? edge - size.width : edge, y: middle - size.height / 2, width: size.width, height: size.height)
            places.append(Place(
                id: node.id, parent: parent, text: node.text, depth: depth, branch: branch, isLeft: isLeft, frame: frame,
                hasChildren: !node.children.isEmpty, hidden: node.isFolded ? node.count : 0
            ))
            hang(shown(node), under: node.id, from: frame, depth: depth, branch: branch, isLeft: isLeft)
        }
        func hang(_ nodes: [MindMap.Node], under id: Int, from parent: CGRect, depth: Int, branch: Int, isLeft: Bool) {
            var top = parent.midY - stack(nodes, depth) / 2
            let start = isLeft ? parent.minX : parent.maxX
            let edge = start + (isLeft ? -1 : 1) * (depth == 0 ? 56 : 40)
            for (index, node) in nodes.enumerated() {
                let height = heights[node.id] ?? 0
                let middle = top + height / 2
                let own = depth == 0 ? branch + index : branch
                lines.append(Line(id: node.id, branch: own, from: CGPoint(x: start, y: parent.midY), to: CGPoint(x: edge, y: middle)))
                put(node, under: id, depth: depth + 1, branch: own, isLeft: isLeft, edge: edge, middle: middle)
                top += height + gap(depth)
            }
        }

        let size = sizes[root.id] ?? .zero
        let middle = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        places.append(Place(id: root.id, text: root.text, depth: 0, branch: 0, isLeft: false, frame: middle, hasChildren: !root.children.isEmpty, hidden: root.isFolded ? root.count : 0))
        let branches = shown(root)
        let onRight = Self.rightCount(root.children.map { $0.count + 1 })
        hang(Array(branches.prefix(onRight)), under: root.id, from: middle, depth: 0, branch: 0, isLeft: false)
        hang(Array(branches.dropFirst(onRight)), under: root.id, from: middle, depth: 0, branch: onRight, isLeft: true)

        let bounds = places.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -28, dy: -28)
        self.size = bounds.size
        for index in places.indices { places[index].frame = places[index].frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
        for index in lines.indices {
            lines[index].from.x -= bounds.minX; lines[index].from.y -= bounds.minY
            lines[index].to.x -= bounds.minX; lines[index].to.y -= bounds.minY
        }
    }

    /// How many of the branches go right, so that both sides carry about as
    /// much. By everything on them, folded or not: folding one mustn't send
    /// others across.
    static func rightCount(_ weights: [Int]) -> Int {
        guard weights.count > 1 else { return weights.count }
        let all = weights.reduce(0, +)
        var best = (count: 1, difference: Int.max), sum = 0
        for (index, weight) in weights.dropLast().enumerated() {
            sum += weight
            let difference = abs(2 * sum - all)
            if difference < best.difference { best = (index + 1, difference) }
        }
        return best.count
    }

    enum Direction { case left, right, up, down }

    /// Where an arrow key goes from the thought with `id`.
    func next(from id: Int, _ direction: Direction) -> Int? {
        guard let from = places.first(where: { $0.id == id }) else { return nil }
        let here = from.frame
        // Sideways along a line, up and down to whatever is nearest.
        func isJoined(_ place: Place) -> Bool { place.parent == id || from.parent == place.id }
        let middle = CGPoint(x: here.midX, y: here.midY)
        func distance(_ place: Place) -> CGFloat? {
            let across = place.frame.midX - middle.x, down = place.frame.midY - middle.y
            switch direction {
            case .left: return isJoined(place) && across < 0 ? abs(down) : nil
            case .right: return isJoined(place) && across > 0 ? abs(down) : nil
            case .up: return down < -1 ? -down + 2 * abs(across) : nil
            case .down: return down > 1 ? down + 2 * abs(across) : nil
            }
        }
        return places.filter { $0.id != id }
            .compactMap { place in distance(place).map { (place.id, $0) } }
            .min { $0.1 < $1.1 }?.0
    }
}
