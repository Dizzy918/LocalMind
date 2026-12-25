import AppKit
import Charts
import SwiftUI

/// A table in an answer with "Show as Chart" under it, when there are numbers
/// to draw. The numbers were there only to be read one by one.
struct ChartableTable: View {
    let table: MarkdownTable
    @Environment(\.isTextArriving) private var isTextArriving
    @State private var showsChart: Bool

    /// The tables shown as charts. A long chat drops the answers out of sight,
    /// and a chart came back as its table, moving everything under it.
    private static var charted: Set<String> = []

    private static func key(_ table: MarkdownTable) -> String {
        ([table.header] + table.rows).map { $0.joined(separator: "|") }.joined(separator: "\n")
    }

    init(table: MarkdownTable) {
        self.table = table
        _showsChart = State(initialValue: !Self.charted.isEmpty && Self.charted.contains(Self.key(table)))
    }

    var body: some View {
        // Its last rows are still to come while it's written.
        let chart = isTextArriving ? nil : TableChart(rows: TableExport.rows(of: table))
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let chart, showsChart {
                TableChartView(chart: chart)
            } else {
                MarkdownTableView(table: table)
            }
            if chart != nil { HStack(spacing: AppTheme.Spacing.md) {
                Button {
                    showsChart.toggle()
                    if showsChart { Self.charted.insert(Self.key(table)) } else { Self.charted.remove(Self.key(table)) }
                } label: {
                    Label(showsChart ? "Show as Table" : "Show as Chart", systemImage: showsChart ? "tablecells" : "chart.bar.xaxis")
                        .font(AppTheme.Typography.caption)
                }
                OpenInTablesButton { $0.open(table) }
                    .font(AppTheme.Typography.caption)
            }
            .buttonStyle(.roomy)
            .foregroundStyle(AppTheme.Colors.accentPrimary) }
        }
    }
}

struct TableChartView: View {
    let chart: TableChart
    /// What a click on one of its labels does, if anything.
    var pick: ((String) -> Void)?
    @State private var groupIndex = 0
    @State private var hovered: String?
    @State private var didCopy = false
    @Environment(\.colorScheme) private var colorScheme


    private var group: [TableChart.Series] { chart.groups[min(groupIndex, chart.groups.count - 1)] }
    /// Lines from four points on; two or three are compared better as bars.
    private var isLine: Bool { chart.isTimeline && chart.labels.count >= 4 }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.md) {
                if chart.groups.count > 1 {
                    Picker("Shown", selection: $groupIndex) {
                        ForEach(chart.groups.indices, id: \.self) { index in
                            Text(Self.name(chart.groups[index])).tag(index)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } else {
                    Text(Self.name(group))
                        .font(AppTheme.Typography.callout.weight(.medium))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                }
                Spacer()
                Button(action: copy) {
                    Label(didCopy ? "Copied" : "Copy Picture", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(AppTheme.Typography.caption)
                }
                .buttonStyle(.roomy)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .help("Copy the chart as a picture")
            }
            drawing(hovered: hovered)
        }
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Colors.backgroundPrimary, in: RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Dimensions.cornerRadius).stroke(AppTheme.Colors.border, lineWidth: 1)
        }
    }

    private static func name(_ group: [TableChart.Series]) -> String { group.map(\.name).joined(separator: ", ") }

    private func color(of series: TableChart.Series) -> Color {
        guard group.count > 1 else { return AppTheme.Colors.accentPrimary }
        // By its place among all the columns, not among the ones shown.
        let place = chart.groups.flatMap { $0 }.map(\.id).sorted().firstIndex(of: series.id) ?? 0
        return SeriesColor.at(place, colorScheme)
    }

    @ViewBuilder
    private func drawing(hovered: String?) -> some View {
        let shown = Chart {
            ForEach(group) { series in
                ForEach(chart.labels.indices, id: \.self) { row in
                    if let value = series.values[row] { mark(value, row: row, in: series) }
                }
            }
            if isLine, let hovered {
                RuleMark(x: .value("Row", hovered))
                    .foregroundStyle(AppTheme.Colors.textTertiary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartForegroundStyleScale(domain: group.map(\.name), range: group.map(color))
        .chartLegend(group.count > 1 ? .visible : .hidden)
        .chartOverlay { proxy in
            GeometryReader { place in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in follow(phase, proxy: proxy, place: place) }
                    .onTapGesture { point in
                        if let pick, let label = label(at: point, proxy: proxy, place: place) { pick(label) }
                    }
                    .pointerStyle(pick != nil && hovered != nil ? .link : nil)
                    .overlay(alignment: .topTrailing) {
                        if let hovered { details(of: hovered) }
                    }
            }
        }
        .accessibilityLabel("Chart of \(Self.name(group))")

        if standsUp {
            shown
                .chartXAxis { AxisMarks { _ in AxisValueLabel() } }
                .chartYAxis { valueAxis }
                .chartXScale(domain: chart.labels)
                .frame(height: 260)
        } else {
            shown
                .chartXAxis { valueAxis }
                .chartYAxis {
                    AxisMarks(preset: .extended, position: .leading) { mark in
                        AxisValueLabel {
                            Text(mark.as(String.self) ?? "")
                                .lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: 160, alignment: .trailing)
                        }
                    }
                }
                .chartYScale(domain: chart.labels)
                .frame(height: CGFloat(chart.labels.count) * CGFloat(group.count * 12 + 14) + 50)
        }
    }

    /// Time goes from left to right; names are read best one under another.
    private var standsUp: Bool { chart.isTimeline }

    @AxisContentBuilder private var valueAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 5)) { mark in
            AxisGridLine().foregroundStyle(AppTheme.Colors.border)
            AxisValueLabel {
                if let value = mark.as(Double.self) { Text(value.formatted(.number.notation(.compactName))) }
            }
        }
    }

    @ChartContentBuilder
    private func mark(_ value: Double, row: Int, in series: TableChart.Series) -> some ChartContent {
        let label = chart.labels[row]
        if isLine {
            LineMark(x: .value("Row", label), y: .value(series.name, value), series: .value("Column", series.name))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(by: .value("Column", series.name))
            PointMark(x: .value("Row", label), y: .value(series.name, value))
                .symbolSize(hovered == label ? 80 : 36)
                .foregroundStyle(by: .value("Column", series.name))
        } else if standsUp {
            BarMark(x: .value("Row", label), y: .value(series.name, value), width: .automatic)
                .cornerRadius(4)
                .position(by: .value("Column", series.name))
                .foregroundStyle(by: .value("Column", series.name))
                .opacity(hovered == nil || hovered == label ? 1 : 0.5)
        } else {
            BarMark(x: .value(series.name, value), y: .value("Row", label), height: .fixed(group.count == 1 ? 16 : 10))
                .cornerRadius(4)
                .position(by: .value("Column", series.name))
                .foregroundStyle(by: .value("Column", series.name))
                .opacity(hovered == nil || hovered == label ? 1 : 0.5)
                .annotation(position: value < 0 ? .leading : .trailing, spacing: 4) {
                    if group.count == 1 {
                        Text(series.texts[row])
                            .font(AppTheme.Typography.captionSecondary)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                }
        }
    }

    private func follow(_ phase: HoverPhase, proxy: ChartProxy, place: GeometryProxy) {
        guard case .active(let point) = phase else { return hovered = nil }
        let found = label(at: point, proxy: proxy, place: place)
        if hovered != found { hovered = found }
    }

    private func label(at point: CGPoint, proxy: ChartProxy, place: GeometryProxy) -> String? {
        guard let frame = proxy.plotFrame else { return nil }
        let area = place[frame]
        guard area.contains(point) else { return nil }
        return standsUp ? proxy.value(atX: point.x - area.minX, as: String.self) : proxy.value(atY: point.y - area.minY, as: String.self)
    }

    /// The row the pointer is on, as the table has it.
    private func details(of label: String) -> some View {
        let row = chart.labels.firstIndex(of: label) ?? 0
        return VStack(alignment: .leading, spacing: 3) {
            Text(label).fontWeight(.semibold).foregroundStyle(AppTheme.Colors.textPrimary)
            ForEach(group) { series in
                HStack(spacing: 5) {
                    Circle().fill(color(of: series)).frame(width: 7, height: 7)
                    Text(series.name).foregroundStyle(AppTheme.Colors.textSecondary)
                    Text(series.texts[row]).foregroundStyle(AppTheme.Colors.textPrimary).monospacedDigit()
                }
            }
            if pick != nil { Text("Click to look into it").foregroundStyle(AppTheme.Colors.textTertiary) }
        }
        .font(AppTheme.Typography.captionSecondary)
        .padding(AppTheme.Spacing.sm)
        .background(AppTheme.Colors.backgroundTertiary, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(AppTheme.Colors.border, lineWidth: 1) }
        .allowsHitTesting(false)
    }

    private func copy() {
        let picture = VStack(alignment: .leading, spacing: 12) {
            Text(Self.name(group)).font(.headline).foregroundStyle(AppTheme.Colors.textPrimary)
            drawing(hovered: nil)
        }
        .padding(20)
        .frame(width: 720)
        .background(AppTheme.Colors.backgroundPrimary)
        .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: picture)
        renderer.scale = 2
        guard let image = renderer.nsImage else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

/// The colours of a chart's columns and a mind map's branches.
enum SeriesColor {
    /// Told apart by colour-blind readers in this order; a column keeps its
    /// colour whichever columns are shown.
    private static let palette: [(light: UInt32, dark: UInt32)] = [
        (0x257DE0, 0x338CED), (0xF47230, 0xE76624), (0x00B894, 0x00A888),
        (0xF2A600, 0xD28E05), (0xEE7FAC, 0xE24D8B), (0x008A17, 0x0AAC23)
    ]

    static func at(_ place: Int, _ scheme: ColorScheme) -> Color {
        let hex = palette[place % palette.count]
        return Color(nsColor: NSColor(hex: scheme == .dark ? hex.dark : hex.light))
    }
}
