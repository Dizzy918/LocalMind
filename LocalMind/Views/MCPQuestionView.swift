//
//  MCPQuestionView.swift
//  LocalMind
//
//  The window an MCP server's question is answered in. It's a window of its
//  own because the answer behind it may be for any chat, the bubble, the menu
//  bar panel or a Shortcut, with or without a main window open.
//

import SwiftUI

/// The questions waiting for an answer, shown one at a time.
@MainActor @Observable
final class MCPQuestionDesk {
    static let shared = MCPQuestionDesk()

    struct Pending: Identifiable {
        let id: UUID
        let question: MCPQuestion
        fileprivate let answer: (MCPQuestion.Answer) -> Void
    }

    private(set) var current: Pending?
    private var queue: [Pending] = []
    /// Off in tests, which answer without a window.
    @ObservationIgnored var showsWindow = true
    @ObservationIgnored private var window: MCPQuestionWindow?

    func ask(_ question: MCPQuestion) async -> MCPQuestion.Answer {
        if Task.isCancelled { return .cancel }
        let id = UUID()
        KeepAwake.shared.startedWaitingForAnswer()
        defer { KeepAwake.shared.gotAnswer() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.append(Pending(id: id, question: question) { continuation.resume(returning: $0) })
                showNext()
            }
        } onCancel: {
            // The tool was stopped, or the server gave up: nobody wants to
            // know any more.
            Task { @MainActor [weak self] in self?.finish(id, with: .cancel) }
        }
    }

    /// Answers a question once; a second answer finds it gone.
    func finish(_ id: UUID, with answer: MCPQuestion.Answer) {
        if let pending = current, pending.id == id {
            current = nil
            window?.close()
            window = nil
            pending.answer(answer)
            showNext()
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).answer(answer)
        }
    }

    private func showNext() {
        guard current == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        current = next
        guard showsWindow else { return }
        window = MCPQuestionWindow(next) { [weak self] in self?.finish(next.id, with: $0) }
        window?.show()
    }
}

@MainActor
private final class MCPQuestionWindow: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let answer: (MCPQuestion.Answer) -> Void
    private var isDone = false

    init(_ pending: MCPQuestionDesk.Pending, answer: @escaping (MCPQuestion.Answer) -> Void) {
        self.answer = answer
        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        let content = NSHostingController(rootView: MCPQuestionView(question: pending.question, answer: answer))
        content.sizingOptions = .preferredContentSize
        panel.contentViewController = content
        panel.title = "Question from \(pending.question.server)"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
    }

    func show() {
        panel.layoutIfNeeded()
        panel.center()
        if NSApp.isActive {
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Someone typing in another app keeps typing there.
            panel.orderFrontRegardless()
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func close() {
        isDone = true
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !isDone { answer(.cancel) }
    }
}

struct MCPQuestionView: View {
    let question: MCPQuestion
    let answer: (MCPQuestion.Answer) -> Void

    @State private var values: [String: MCPQuestion.Value] = [:]
    /// Set once the page was opened, for a tool that is run again after it.
    @State private var isInBrowser = false
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("\(question.server) asks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(question.message.isEmpty ? "The tool needs to know more to go on." : question.message)
                    .font(.headline)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch question.content {
            case .form(let fields): form(fields)
            case .page(let url): page(url)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: 420, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Fields

    @ViewBuilder
    private func form(_ fields: [MCPQuestion.Field]) -> some View {
        if !fields.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    ForEach(fields) { field in
                        MCPQuestionField(field: field, value: binding(for: field), focus: $focused)
                    }
                }
                .padding(2) // room for the focus ring
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            Text("Your answer goes to \(question.server). Don't give it passwords or keys here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let isReady = fields.allSatisfy { MCPQuestion.problem(with: values[$0.name] ?? $0.start, in: $0) == nil }
        HStack {
            Button("Decline") { answer(.decline) }
            Spacer()
            Button("Cancel", role: .cancel) { answer(.cancel) }
                .keyboardShortcut(.cancelAction)
            // Return answers only once something was filled in: the window
            // can come up while a message is being typed.
            Button(fields.isEmpty ? "Confirm" : "Send") { answer(.accept(values)) }
                .keyboardShortcut(values.isEmpty ? nil : .defaultAction)
                .disabled(!isReady)
        }
        .onAppear { focused = fields.first?.name }
    }

    private func binding(for field: MCPQuestion.Field) -> Binding<MCPQuestion.Value> {
        Binding(get: { values[field.name] ?? field.start }, set: { new in
            guard new != values[field.name] ?? field.start else { return }
            values[field.name] = new
        })
    }

    // MARK: A page

    @ViewBuilder
    private func page(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(isInBrowser ? "Finish on \(url.host() ?? "the page"), then come back and continue." : "It wants to open a page on")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if !isInBrowser {
                Text(url.host() ?? "")
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Text(url.absoluteString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if url.scheme?.lowercased() == "http" {
                    Label("This page isn't encrypted.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        HStack {
            if isInBrowser {
                Button("Open Again") { NSWorkspace.shared.open(url) }
            } else {
                Button("Decline") { answer(.decline) }
            }
            Spacer()
            Button("Cancel", role: .cancel) { answer(.cancel) }
                .keyboardShortcut(.cancelAction)
            if isInBrowser {
                Button("Continue") { answer(.accept([:])) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Open in Browser") {
                    guard NSWorkspace.shared.open(url) else { return }
                    if question.asksWhenDone { isInBrowser = true } else { answer(.accept([:])) }
                }
            }
        }
    }
}

private struct MCPQuestionField: View {
    let field: MCPQuestion.Field
    @Binding var value: MCPQuestion.Value
    var focus: FocusState<String?>.Binding
    @State private var wasChanged = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if case .yesOrNo = field.kind {
                Toggle(field.label, isOn: flag)
            } else {
                Text(field.isRequired ? field.label : "\(field.label) (optional)")
                    .font(.callout.weight(.medium))
                    .accessibilityHidden(true)
                control.accessibilityLabel(field.isRequired ? field.label : "\(field.label), optional")
            }
            if let details = field.details {
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Not before anything was typed: an empty form isn't a mistake.
            if wasChanged, let problem = MCPQuestion.problem(with: value, in: field) {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onChange(of: value) { wasChanged = true }
    }

    @ViewBuilder
    private var control: some View {
        switch field.kind {
        case .text(let format, _) where format == .date || format == .dateTime:
            day(withTime: format == .dateTime)
        case .text, .number:
            TextField("", text: text)
                .textFieldStyle(.roundedBorder)
                .focused(focus, equals: field.name)
        case .oneOf(let options):
            Picker("", selection: text) {
                if text.wrappedValue.isEmpty || !field.isRequired {
                    Text(field.isRequired ? "Choose…" : "None").tag("")
                }
                ForEach(options, id: \.self) { Text($0.title).tag($0.value) }
            }
            .labelsHidden()
            .fixedSize()
        case .anyOf(let options, _):
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                ForEach(options, id: \.self) { option in
                    Toggle(option.title, isOn: picks(option.value))
                }
            }
        case .yesOrNo:
            EmptyView()
        }
    }

    /// Off until a day is wanted: a date picker always shows one, which
    /// would look like an answer.
    private func day(withTime: Bool) -> some View {
        HStack {
            Toggle(withTime ? "Pick a time" : "Pick a day", isOn: Binding(
                get: { value != .day(nil) }, set: { value = .day($0 ? Date() : nil) }
            ))
            if case .day(let day?) = value {
                DatePicker(
                    "", selection: Binding(get: { day }, set: { value = .day($0) }),
                    displayedComponents: withTime ? [.date, .hourAndMinute] : [.date]
                )
                .labelsHidden()
            }
        }
    }

    private var text: Binding<String> {
        Binding(get: { if case .text(let text) = value { text } else { "" } }, set: { value = .text($0) })
    }

    private var flag: Binding<Bool> {
        Binding(get: { value == .flag(true) }, set: { value = .flag($0) })
    }

    private func picks(_ option: String) -> Binding<Bool> {
        var picked: Set<String> { if case .picked(let picked) = value { picked } else { [] } }
        return Binding(get: { picked.contains(option) }, set: { isOn in
            value = .picked(isOn ? picked.union([option]) : picked.subtracting([option]))
        })
    }
}
