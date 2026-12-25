import Foundation

/// The file in the Tables window, what's asked of it, and what comes out.
@Observable
final class TableDesk {
    static let shared = TableDesk()

    private(set) var file: String?
    private(set) var tables: [DataTable] = []
    var tableIndex = 0 {
        didSet { if tableIndex != oldValue { begin() } }
    }
    var query = DataQuery() {
        didSet { if query != oldValue { work() } }
    }
    private(set) var answer = DataAnswer()
    /// What was shown before each look into a bar, to go back to.
    private(set) var trail: [DataQuery] = []
    /// The question the query comes from, while it's still that one.
    private(set) var asked: (question: String, query: DataQuery)?
    /// Asked of this table before, for "And in April?"
    @ObservationIgnored private var lastQuestion: String?
    private(set) var isReading = false
    private(set) var isThinking = false
    var failure: String?
    /// The last question wasn't one to look anything up for.
    private(set) var isUnclear = false
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var thinking: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?

    var table: DataTable? { tables.indices.contains(tableIndex) ? tables[tableIndex] : nil }

    /// Files a table can be read from, which is most that hold one.
    static let extensions = ["csv", "tsv", "xlsx", "xlsm", "xls", "ods", "numbers", "pdf", "docx", "ofx", "qfx", "qif", "sta", "mt940", "940", "xml", "html"]

    func open(_ url: URL) {
        failure = nil
        isReading = true
        reading?.cancel()
        reading = Task {
            let text = await DocumentImporter.extractTextInBackground(from: url)
            let tables = await Self.tables(in: text ?? "", file: url.deletingPathExtension().lastPathComponent)
            // Of two files dropped one after the other, the last counts.
            guard !Task.isCancelled else { return }
            isReading = false
            guard !tables.isEmpty else {
                failure = text?.contains("more rows not imported") == true
                    ? "\u{201C}\(url.lastPathComponent)\u{201D} has more than \(SpreadsheetText.maxRowsPerSheet.formatted()) rows, too many to work with here."
                    : "There’s no table to read in \u{201C}\(url.lastPathComponent)\u{201D}."
                return
            }
            file = url.lastPathComponent
            self.tables = tables
            tableIndex = 0
            begin()
        }
    }

    /// Files that are tables and little else.
    static func isTable(_ file: URL?) -> Bool {
        ["csv", "tsv", "xlsx", "xlsm", "xls", "ods", "numbers", "ofx", "qfx", "qif"].contains(file?.pathExtension.lowercased() ?? "")
    }

    /// A table in an answer.
    func open(_ table: MarkdownTable) {
        let rows = TableExport.rows(of: table)
        guard let header = rows.first else { return }
        stopReading()
        file = "From a chat"
        // Models write 1,240 for a thousand and more.
        tables = [DataTable(name: "Table", header: header, rows: Array(rows.dropFirst()), counted: Set(header))]
        tableIndex = 0
        begin()
    }

    private func stopReading() {
        reading?.cancel()
        isReading = false
    }

    func openExample() {
        stopReading()
        file = "Example household"
        tables = [DataTable.example()]
        tableIndex = 0
        begin()
    }

    @concurrent private nonisolated static func tables(in text: String, file: String) async -> [DataTable] {
        TableQuestions.tables(in: text).compactMap { DataTable($0, file: file) }
    }

    /// Something to see at once: the first amount by month or by name.
    private func begin() {
        // A question still being read was about the other table's columns.
        thinking?.cancel()
        asked = nil
        trail = []
        lastQuestion = nil
        isUnclear = false
        failure = nil
        var first = DataQuery()
        if let table {
            if let amount = table.measures.first {
                first.measure = .total
                first.of = amount.id
            }
            first.by = table.bestGroup?.id
            if let days = table.columns.first(where: { $0.id == first.by && $0.kind == .date })?.days.filter({ !$0.isEmpty }) {
                let months = Set(days.map { $0.prefix(7) }).count
                first.part = months < 2 ? .day : months > 36 ? .year : .month
            }
        }
        // The same query on another table has another answer.
        if first == query { work() } else { query = first }
    }

    private func work() {
        working?.cancel()
        if asked?.query != query { asked = nil }
        guard let table else {
            answer = DataAnswer()
            return
        }
        let query = query
        working = Task {
            let found = await Self.answer(query, from: table)
            if !Task.isCancelled { answer = found }
        }
    }

    @concurrent private nonisolated static func answer(_ query: DataQuery, from table: DataTable) async -> DataAnswer { table.answer(query) }

    func ask(_ question: String, aiManager: AIServiceManager) {
        guard let table, !isThinking else { return }
        guard let service = aiManager.currentService else {
            failure = ChatGenerationService.AutomationError.noBackend.localizedDescription
            return
        }
        failure = nil
        isUnclear = false
        isThinking = true
        // As it stands now, with what was changed by hand.
        let earlier = lastQuestion.map { (question: $0, query: query) }
        thinking = Task {
            aiManager.beginRequest()
            defer {
                aiManager.endRequest()
                isThinking = false
            }
            do {
                let reply = try await service.generateOnce(
                    prompt: DataQuestion.prompt(question, about: table, after: earlier), systemPrompt: DataQuestion.instructions,
                    modelOverride: nil, parameters: aiManager.parameters(temperature: 0), tools: nil
                )
                guard !Task.isCancelled else { return }
                guard let read = DataQuestion.read(reply, for: table) else {
                    isUnclear = true
                    return
                }
                trail = []
                query = read
                asked = (question, read)
                lastQuestion = question
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    /// What makes up one bar of the chart.
    func look(into group: DataAnswer.Group) {
        guard let closer = table?.looking(into: group, of: query) else { return }
        trail.append(query)
        query = closer
    }

    func goBack() {
        if let last = trail.popLast() { query = last }
    }

    func stop() { thinking?.cancel() }
}
