import SwiftUI
import UniformTypeIdentifiers

/// The Tables window: a spreadsheet or a bank statement to look through, ask
/// about and add up.
struct TablesView: View {
    static let windowID = "tables"

    let aiManager: AIServiceManager

    @State private var desk = TableDesk.shared
    @State private var isTargeted = false
    @State private var didCopySummary = false

    var body: some View {
        VStack(spacing: 0) {
            if let table = desk.table {
                header(table)
                Divider().overlay(AppTheme.Colors.divider)
                VSplitView {
                    result(table)
                        .frame(maxWidth: .infinity, minHeight: 330, maxHeight: .infinity)
                    TableRows(desk: desk)
                        // Another file's columns aren't these ones moved about.
                        .id("\(desk.file ?? "") \(desk.tableIndex)")
                        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
                }
            } else {
                empty
            }
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppTheme.Colors.accentPrimary, lineWidth: isTargeted ? 3 : 0)
                .padding(4)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let file = urls.first(where: \.isFileURL) else { return false }
            desk.open(file)
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("Ask a table anything", systemImage: "tablecells")
            } description: {
                Text("Open a spreadsheet, a bank statement or any file with a table, or drop one here. Ask in your own words: LocalMind works out the totals itself, to the cent, so they’re never guessed.")
            } actions: {
                if desk.isReading { ProgressView().controlSize(.small) } else {
                    openMenu("Open a File…")
                    Button("Try an Example") { desk.openExample() }.buttonStyle(.link)
                }
            }
            if let failure = desk.failure { Problem(text: failure).padding(AppTheme.Spacing.lg) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Asking

    private func header(_ table: DataTable) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(desk.file ?? "").font(AppTheme.Typography.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(table.rows.count.formatted()) row\(table.rows.count == 1 ? "" : "s"), \(table.columns.count) column\(table.columns.count == 1 ? "" : "s")")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
                if desk.tables.count > 1 {
                    Picker("Table", selection: $desk.tableIndex) {
                        ForEach(desk.tables.indices, id: \.self) { Text(desk.tables[$0].name).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Spacer(minLength: 0)
                if desk.isReading { ProgressView().controlSize(.small) }
                openMenu("Open…")
            }
            AskField(desk: desk, aiManager: aiManager, table: table)
            if let failure = desk.failure { Problem(text: failure) }
            if desk.isUnclear {
                Problem(text: "That couldn’t be turned into something to look up. Name a column or a value, or set it below.")
            }
        }
        .padding(AppTheme.Spacing.lg)
    }

    private func openMenu(_ title: String) -> some View {
        let documents = KnowledgeBaseStore.shared.documents.filter { TableDesk.isTable($0.file) }
        return Group {
            if documents.isEmpty {
                Button(title, action: choose)
            } else {
                Menu(title) {
                    Button("File…", action: choose)
                    Section("Your Documents") {
                        ForEach(documents.prefix(40)) { document in
                            Button(document.name) { if let file = document.file { desk.open(file) } }
                        }
                    }
                }
                .fixedSize()
            }
        }
        .disabled(desk.isReading)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TableDesk.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a file with a table in it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        desk.open(url)
    }

    // MARK: The answer

    private func result(_ table: DataTable) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                QueryBar(table: table, query: $desk.query)
                if let asked = desk.asked {
                    Text(asked.question)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                    Text(desk.answer.currencies.isEmpty ? desk.answer.value.map(text) ?? "Nothing to add up" : inEachCurrency)
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .textSelection(.enabled)
                        .contentTransition(.numericText())
                    Text(caption(table))
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
                .accessibilityElement(children: .combine)
                if let currency = table.currency, !desk.answer.currencies.isEmpty {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Different currencies aren’t added together.")
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                        ForEach(desk.answer.currencies.filter { !$0.name.isEmpty }.prefix(4)) { one in
                            Button("Only \(one.name)") {
                                desk.query.conditions.removeAll { $0.column == currency }
                                desk.query.conditions.append(.init(column: currency, test: .is, value: one.name))
                            }
                            .controlSize(.small)
                        }
                    }
                    .font(AppTheme.Typography.callout)
                }
                if let found = desk.answer.found, table.rows.indices.contains(found) {
                    Text(table.rows[found].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(AppTheme.Typography.callout)
                        .textSelection(.enabled)
                }
                if let leader = table.leader(of: desk.query, in: desk.answer) {
                    (Text(leaderWord + ": ").foregroundStyle(AppTheme.Colors.textSecondary)
                        + Text("\(name(leader)), \(text(leader.value))").fontWeight(.medium))
                        .font(AppTheme.Typography.callout)
                        .textSelection(.enabled)
                }
                if !desk.trail.isEmpty || desk.answer.groups.count > 1 { groupBar(table) }
                if let chart {
                    TableChartView(chart: chart) { label in
                        if let group = drawn.first(where: { name($0) == label }) { desk.look(into: group) }
                    }
                    .id(chart.labels)
                } else if desk.answer.groups.count > 1 { names }
                if hidden > 0 {
                    Text("The \(isByDate ? "latest" : "first") \(Self.mostBars) of \(desk.answer.groups.count.formatted()) are drawn. The rows below are all of them.")
                        .font(AppTheme.Typography.captionSecondary)
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                }
            }
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Back from a bar that was looked into, the way into one without the
    /// pointer, and the figures to take along.
    private func groupBar(_ table: DataTable) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            if !desk.trail.isEmpty {
                Button { desk.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .help("Back to what was shown before")
            }
            if desk.answer.groups.count > 1 {
                Menu("Look Into") {
                    ForEach(drawn.filter { !$0.id.isEmpty }) { group in
                        Button("\(name(group)), \(text(group.value))") { desk.look(into: group) }
                    }
                }
                .fixedSize()
                .help("See what one of them is made up of. A click on the chart does the same.")
                Button(didCopySummary ? "Copied" : "Copy Summary") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(DataTable.separated(table.summary(of: desk.query, in: desk.answer), by: "\t"), forType: .string)
                    didCopySummary = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        didCopySummary = false
                    }
                }
                .help("Copy the figure of each, to paste into a spreadsheet")
            }
        }
        .controlSize(.small)
    }

    private static let mostBars = 30
    private var isByDate: Bool {
        guard let by = desk.query.by, let table = desk.table, table.columns.indices.contains(by) else { return false }
        return table.columns[by].kind == .date
    }
    /// The latest days or months; of names, those with the most.
    private var drawn: [DataAnswer.Group] {
        // Rows without a date have no place in time.
        let groups = desk.answer.groups.filter { !isByDate || !$0.id.isEmpty }
        return isByDate ? Array(groups.suffix(Self.mostBars)) : Array(groups.prefix(Self.mostBars))
    }
    private var hidden: Int { max(0, desk.answer.groups.count - Self.mostBars) }

    private var chart: TableChart? {
        guard drawn.count > 1, let table = desk.table else { return nil }
        let value = desk.query.measure == .rows ? "Rows" : desk.query.measure.rawValue.capitalized + (desk.query.of.map { " " + table.columns[$0].name } ?? "")
        return TableChart(name: value, labels: drawn.map(name), values: drawn.map(\.value), texts: drawn.map { text($0.value) }, isTimeline: isByDate || drawn.allSatisfy { TableChart.isTime($0.name) })
    }

    private var leaderWord: String {
        switch desk.query.measure {
        case .smallest: "Smallest"
        case .largest: "Largest"
        case .average: "Highest"
        case .rows, .total: "Most"
        }
    }

    private func name(_ group: DataAnswer.Group) -> String {
        guard isByDate else { return group.name }
        let years = Set(drawn.map { $0.id.prefix(4) })
        return DataAnswer.periodName(group.id, showsYear: years.count > 1 || desk.query.part == .month)
    }

    private func text(_ value: Decimal) -> String {
        guard desk.query.measure != .rows, let of = desk.query.of, let table = desk.table, table.columns.indices.contains(of) else { return DataAnswer.text(value) }
        return DataAnswer.text(value, cents: table.columns[of].hasCents)
    }

    /// "312.40 EUR · 20.00 USD"
    private var inEachCurrency: String {
        let measured = desk.answer.currencies.map { $0.name.isEmpty ? text($0.value) : "\(text($0.value)) \($0.name)" }
        return measured.prefix(4).joined(separator: "  ·  ") + (measured.count > 4 ? "  ·  …" : "")
    }

    /// When there's nothing to draw of them.
    private var names: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(drawn) { group in
                HStack {
                    Text(name(group)).lineLimit(1)
                    Spacer()
                    Text(text(group.value)).monospacedDigit()
                }
                .font(AppTheme.Typography.callout)
            }
        }
        .frame(maxWidth: 420)
    }

    private func caption(_ table: DataTable) -> String {
        let rows = desk.answer.rows.count
        guard desk.query.measure != .rows, let of = desk.query.of, table.columns.indices.contains(of) else {
            return rows == table.rows.count ? "rows in all" : "of \(table.rows.count.formatted()) rows"
        }
        return "\(desk.query.measure.rawValue) \(table.columns[of].name), \(rows == table.rows.count ? "all " : "")\(rows.formatted()) row\(rows == 1 ? "" : "s")"
    }
}

private struct AskField: View {
    let desk: TableDesk
    let aiManager: AIServiceManager
    let table: DataTable
    @State private var question = ""
    @FocusState private var isAsking: Bool

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "sparkles").foregroundStyle(AppTheme.Colors.accentPrimary).accessibilityHidden(true)
            TextField("Ask about it", text: $question, prompt: Text(Self.example(for: table)))
                .accessibilityLabel("Ask about it")
                .textFieldStyle(.plain)
                .focused($isAsking)
                .onSubmit(ask)
            if desk.isThinking {
                ProgressView().controlSize(.small)
                Button("Stop") { desk.stop() }.controlSize(.small)
            } else {
                Button("Ask", action: ask).disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false)
        }
        .task(id: desk.file) {
            try? await Task.sleep(for: .milliseconds(250))
            isAsking = true
        }
    }

    private static func example(for table: DataTable) -> String {
        guard let amount = table.measures.first else { return "Ask about it: how many rows mention…?" }
        if let group = table.columns.first(where: { $0.kind == .text }) { return "Ask about it: which \(group.name) has the largest total \(amount.name)?" }
        return "Ask about it: what does \(amount.name) come to?"
    }

    private func ask() {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return }
        desk.ask(asked, aiManager: aiManager)
    }
}

/// The rows an answer is from. On its own, so a long table isn't sorted again
/// with each letter of a question.
private struct TableRows: View {
    @Bindable var desk: TableDesk
    @State private var order: [RowOrder] = []
    @State private var didCopy = false

    private struct Row: Identifiable {
        let id: Int
        let cells: [String]
    }

    /// Only says which column: the numbers and dates are the table's to sort.
    private struct RowOrder: SortComparator, Hashable {
        let column: Int
        var order: SortOrder = .forward
        func compare(_ lhs: Row, _ rhs: Row) -> ComparisonResult { .orderedSame }
    }

    private func sorted(_ table: DataTable) -> [Row] {
        let rows = desk.answer.rows.filter { table.rows.indices.contains($0) }
        guard let first = order.first, table.columns.indices.contains(first.column) else { return rows.map { Row(id: $0, cells: table.rows[$0]) } }
        let column = table.columns[first.column]
        let isForward = first.order == .forward
        func comesFirst(_ a: Int, _ b: Int) -> Bool {
            switch column.kind {
            case .number:
                // Empty ones last, whichever way.
                guard let one = column.numbers[a], let other = column.numbers[b] else { return column.numbers[a] != nil && column.numbers[b] == nil }
                return isForward ? one < other : one > other
            case .date: return isForward ? column.days[a] < column.days[b] : column.days[a] > column.days[b]
            case .text:
                let result = table.rows[a][column.id].localizedStandardCompare(table.rows[b][column.id])
                return result == (isForward ? .orderedAscending : .orderedDescending)
            }
        }
        return rows.sorted(by: comesFirst).map { Row(id: $0, cells: table.rows[$0]) }
    }

    var body: some View {
        if let table = desk.table { grid(table) }
    }

    private func grid(_ table: DataTable) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField("Find", text: $desk.query.search, prompt: Text("Find in the rows"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Spacer()
                Button(didCopy ? "Copied" : "Copy These Rows") { copy(table) }
                Button("Save as CSV…") { save(table) }
            }
            .controlSize(.small)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.sm)
            Table(of: Row.self, sortOrder: $order) {
                TableColumnForEach(table.columns) { column in
                    TableColumn(column.name, sortUsing: RowOrder(column: column.id)) { (row: Row) in
                        Text(row.cells[column.id])
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: column.kind == .number ? .trailing : .leading)
                            .contentShape(Rectangle())
                            .help(row.cells[column.id])
                            .contextMenu { narrowing(column, row.cells[column.id]) }
                    }
                }
            } rows: {
                ForEach(sorted(table)) { TableRow($0) }
            }
            .scrollContentBackground(.hidden)
        }
    }

    /// Conditions could only be taken away: they were a question's to make.
    @ViewBuilder
    private func narrowing(_ column: DataTable.Column, _ cell: String) -> some View {
        let short = cell.count > 30 ? String(cell.prefix(30)) + "…" : cell
        if !cell.isEmpty {
            Button("Only Where \(column.name) Is “\(short)”") { add(.is, cell, to: column) }
            Button("Leave Out “\(short)”") { add(.isNot, cell, to: column) }
            Divider()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cell, forType: .string)
            }
        }
    }

    private func add(_ test: DataQuery.Test, _ cell: String, to column: DataTable.Column) {
        let condition = DataQuery.Condition(column: column.id, test: test, value: cell)
        guard !desk.query.conditions.contains(condition) else { return }
        var changed = desk.query
        // What was chosen before is the other way about.
        changed.conditions.removeAll { $0.column == column.id && $0.value == cell }
        changed.conditions.append(condition)
        desk.query = changed
    }

    private func copy(_ table: DataTable) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DataTable.separated([table.columns.map(\.name)] + sorted(table).map(\.cells), by: "\t"), forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }

    private func save(_ table: DataTable) {
        // With its mark, or Excel garbles the accents.
        let text = "\u{FEFF}" + DataTable.separated([table.columns.map(\.name)] + sorted(table).map(\.cells), by: ",")
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "\(ConversationExport.fileName(for: table.name)).csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                desk.failure = error.localizedDescription
            }
        }
    }
}

private struct Problem: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.statusWarning)
    }
}

/// What's being worked out, in words that can each be changed: a question is
/// turned into this, so it's seen how it was understood.
private struct QueryBar: View {
    let table: DataTable
    @Binding var query: DataQuery

    var body: some View {
        let numbers = table.columns.filter { $0.kind == .number }
        HStack(spacing: AppTheme.Spacing.sm) {
            Picker("Show", selection: measure) {
                ForEach(DataQuery.Measure.allCases.filter { $0 == .rows || !numbers.isEmpty }, id: \.self) {
                    Text($0 == .rows ? "Number of rows" : $0.rawValue.capitalized).tag($0)
                }
            }
            if query.measure != .rows {
                Picker("of", selection: $query.of) {
                    ForEach(numbers) { Text($0.name).tag(Int?.some($0.id)) }
                }
            }
            Picker("by", selection: $query.by) {
                Text("all together").tag(Int?.none)
                Divider()
                ForEach(table.columns.filter { $0.kind != .number || $0.isLabel || $0.id == query.by }) { Text($0.name).tag(Int?.some($0.id)) }
            }
            if let by = query.by, table.columns.indices.contains(by), table.columns[by].kind == .date {
                Picker("per", selection: $query.part) {
                    ForEach(DataQuery.Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .controlSize(.small)
        if !query.conditions.isEmpty {
            HStack(spacing: AppTheme.Spacing.sm) {
                ForEach(query.conditions, id: \.self) { condition in
                    if table.columns.indices.contains(condition.column) {
                        let words = said(condition)
                        Button { query.conditions.removeAll { $0 == condition } } label: {
                            HStack(spacing: 4) {
                                Text(words).lineLimit(1)
                                Image(systemName: "xmark").imageScale(.small)
                            }
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.accentPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(AppTheme.Colors.accentPrimary.opacity(0.13), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Take this condition away")
                        .accessibilityLabel("Only where \(words). Take away")
                    }
                }
            }
        }
    }

    /// "or Category is Fun", after another of its kind.
    private func said(_ condition: DataQuery.Condition) -> String {
        let earlier = query.conditions.prefix { $0 != condition }
        let isOr = earlier.contains { table.isAlternative($0, to: condition) }
        return (isOr ? "or " : "") + "\(table.columns[condition.column].name) \(condition.test.rawValue) \(condition.value)"
    }

    /// A total has to be of something.
    private var measure: Binding<DataQuery.Measure> {
        Binding { query.measure } set: { new in
            var changed = query
            changed.measure = new
            if new == .rows { changed.of = nil } else if changed.of == nil {
                changed.of = (table.measures.first ?? table.columns.first { $0.kind == .number })?.id
            }
            query = changed
        }
    }
}

/// A file or an answer's table, taken to the window.
struct OpenInTablesButton: View {
    let open: (TableDesk) -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            open(.shared)
            openWindow(id: TablesView.windowID)
        } label: {
            Label("Open in Tables", systemImage: "tablecells.badge.ellipsis")
        }
    }
}

/// File → Tables…
struct TablesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Tables…") { openWindow(id: TablesView.windowID) }
            .keyboardShortcut("b", modifiers: [.command, .option])
    }
}
