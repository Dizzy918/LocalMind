import SwiftUI

/// The Plans window: goals with their steps, ticked off as they're done.
struct PlansView: View {
    static let windowID = "plans"

    let dataStore: DataStore
    let aiManager: AIServiceManager
    let generationService: ChatGenerationService

    @State private var maker = PlanMaker.shared
    @State private var openID: UUID?
    @State private var isAsking = false
    @State private var pendingDeletion: Plan?

    private var plans: [Plan] { dataStore.plansForActiveProfile }
    private var opened: Plan? { plans.first { $0.id == openID } }

    var body: some View {
        VStack(spacing: 0) {
            if let making = maker.making {
                PlanBeingMade(goal: making, steps: maker.draft) { maker.stop() }
            } else if let opened {
                PlanPage(
                    plan: opened, dataStore: dataStore, aiManager: aiManager, help: help,
                    back: { openID = nil }, delete: { pendingDeletion = opened }
                )
                .id(opened.id)
            } else if plans.isEmpty || isAsking {
                NewPlanForm(failure: maker.failure, cancel: plans.isEmpty ? nil : { isAsking = false }) { goal, about, by in
                    isAsking = false
                    maker.make(goal, about: about, by: by, dataStore: dataStore, aiManager: aiManager)
                }
            } else {
                all
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .background(AppTheme.Colors.backgroundPrimary)
        .onAppear(perform: openWanted)
        .onChange(of: maker.wanted) { openWanted() }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.goal ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { plan in
            Button("Delete", role: .destructive) {
                if openID == plan.id { openID = nil }
                dataStore.deletePlan(plan)
            }
        } message: { _ in
            Text("The plan and what’s ticked off in it are gone for good.")
        }
    }

    private var all: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack {
                Text("Plans").font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.Colors.accentGradient)
                Spacer()
                Button("New Plan", systemImage: "plus") { isAsking = true }.disabled(maker.isBusy)
            }
            if let failure = maker.failure { PlanFailure(text: failure) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: AppTheme.Spacing.md, alignment: .top)], spacing: AppTheme.Spacing.md) {
                    ForEach(plans) { plan in
                        PlanCard(plan: plan) { openID = plan.id }
                            .contextMenu { Button("Delete…", role: .destructive) { pendingDeletion = plan } }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
    }

    private func openWanted() {
        guard let wanted = maker.wanted else { return }
        maker.wanted = nil
        openID = wanted
    }

    private func help(_ step: Plan.Step, in plan: Plan) {
        let chat = dataStore.newChat(asking: plan.question(about: step), title: step.title)
        dataStore.saveConversation(chat)
        FrontWindow.show(chat.id)
        generationService.start(conversationID: chat.id)
    }

    /// "Today", "Tomorrow", "Fri, 8 Jan".
    static func day(_ date: Date, now: Date = Date()) -> String {
        switch Plan.days(from: now, to: date) {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        default: date.formatted(.dateTime.weekday().day().month())
        }
    }
}

private struct PlanFailure: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(AppTheme.Typography.caption)
            .foregroundStyle(AppTheme.Colors.statusWarning)
    }
}

// MARK: - A new one

private struct NewPlanForm: View {
    let failure: String?
    let cancel: (() -> Void)?
    let make: (_ goal: String, _ about: String, _ by: Date?) -> Void

    @State private var goal = ""
    @State private var about = ""
    @State private var hasDay = false
    @State private var by = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    @FocusState private var isGoalFocused: Bool

    private var asked: String { goal.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("What do you want to get done?")
                    .font(.system(size: 24, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.Colors.accentGradient)
                Text("It becomes steps with a day for each, to tick off here. When something takes longer, the rest moves along.")
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            box(TextField("Goal", text: $goal, prompt: Text("For example: move to a new flat, run 10 km, finish my thesis"), axis: .vertical).lineLimit(1...3).focused($isGoalFocused).onSubmit(start).accessibilityLabel("Goal"))
            box(TextField("What else to know", text: $about, prompt: Text("What else to know: what’s done already, how much time you have, what worries you"), axis: .vertical).lineLimit(2...6).accessibilityLabel("What else to know"))
            HStack(spacing: AppTheme.Spacing.md) {
                Toggle("It has to be done by", isOn: $hasDay).toggleStyle(.checkbox)
                DatePicker("The day it has to be done by", selection: $by, in: Date()..., displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!hasDay)
                Spacer()
                if let cancel { Button("Cancel", action: cancel).keyboardShortcut(.cancelAction) }
                Button("Make a Plan", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(asked.isEmpty)
            }
            if let failure { PlanFailure(text: failure) }
        }
        .frame(maxWidth: 560)
        .padding(AppTheme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            isGoalFocused = true
        }
    }

    private func box(_ field: some View) -> some View {
        field
            .textFieldStyle(.plain)
            .padding(AppTheme.Spacing.md)
            .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.Colors.backgroundSecondary))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false))
    }

    private func start() {
        guard !asked.isEmpty else { return }
        make(asked, about.trimmingCharacters(in: .whitespacesAndNewlines), hasDay ? by : nil)
    }
}

private struct PlanBeingMade: View {
    let goal: String
    let steps: [Plan.Step]
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            HStack(spacing: AppTheme.Spacing.sm) {
                ProgressView().controlSize(.small)
                Text("Planning \u{201C}\(goal)\u{201D}…").font(AppTheme.Typography.headline).lineLimit(1)
                Spacer(minLength: 0)
                Button("Stop", action: stop).keyboardShortcut(.cancelAction)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                Label(step.title, systemImage: "circle").foregroundStyle(AppTheme.Colors.textSecondary)
            }
            Spacer()
        }
        .padding(AppTheme.Spacing.lg)
    }
}

// MARK: - All of them

private struct PlanCard: View {
    let plan: Plan
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                PlanRing(progress: plan.progress).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.goal).font(AppTheme.Typography.callout.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    if let next = plan.next {
                        Text(next.title).font(AppTheme.Typography.caption).foregroundStyle(AppTheme.Colors.textSecondary).lineLimit(1)
                        if let due = next.due {
                            Text(PlansView.day(due))
                                .font(AppTheme.Typography.captionSecondary)
                                .foregroundStyle(next.isLate() ? AppTheme.Colors.statusWarning : AppTheme.Colors.textTertiary)
                        }
                    } else {
                        Text("Done").font(AppTheme.Typography.caption).foregroundStyle(AppTheme.Colors.statusOnline)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(isHovering ? AppTheme.Colors.hover : AppTheme.Colors.backgroundSecondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(AppTheme.Colors.border, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(plan.goal), \(plan.doneCount) of \(plan.steps.count) done")
    }
}

private struct PlanRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(AppTheme.Colors.border, lineWidth: 4)
            Circle().trim(from: 0, to: progress)
                .stroke(progress >= 1 ? AppTheme.Colors.statusOnline : AppTheme.Colors.accentPrimary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if progress >= 1 {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AppTheme.Colors.statusOnline)
            }
        }
        .animation(AppTheme.Animations.quick, value: progress)
        .accessibilityHidden(true)
    }
}

// MARK: - One

private struct PlanPage: View {
    let plan: Plan
    let dataStore: DataStore
    let aiManager: AIServiceManager
    let help: (Plan.Step, Plan) -> Void
    let back: () -> Void
    let delete: () -> Void

    private struct Reminders: Identifiable {
        let id = UUID()
        let toDos: [ToDo]
    }

    @State private var maker = PlanMaker.shared
    @State private var newStep = ""
    @State private var reminders: Reminders?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.Colors.divider)
            if plan.isLate() || plan.isTight() { late }
            List {
                ForEach(plan.steps) { step in
                    PlanStepRow(
                        step: step, isNext: step.id == plan.next?.id, isBreaking: maker.breaking == step.id, isBusy: maker.isBusy,
                        change: { changed in
                            change { plan in
                                if let index = plan.steps.firstIndex(where: { $0.id == step.id }) { plan.steps[index] = changed }
                            }
                        },
                        tick: { isDone in change { $0.setDone(isDone, step: step.id) } },
                        breakDown: { maker.breakDown(step, in: plan, dataStore: dataStore, aiManager: aiManager) },
                        help: { help(step, plan) },
                        remove: { change { $0.steps.removeAll { $0.id == step.id } } }
                    )
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .onMove { from, to in change { $0.steps.move(fromOffsets: from, toOffset: to) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            if let failure = maker.failure { PlanFailure(text: failure).padding(AppTheme.Spacing.sm) }
            Divider().overlay(AppTheme.Colors.divider)
            HStack(spacing: AppTheme.Spacing.sm) {
                Image(systemName: "plus").foregroundStyle(AppTheme.Colors.textTertiary)
                TextField("Add a step", text: $newStep, prompt: Text("Add a step"))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Add a step")
                    .onSubmit(add)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
        }
        .sheet(item: $reminders) { shown in ToDosView(toDos: shown.toDos) { reminders = nil } }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            HoverIconButton(systemName: "chevron.left", size: 14, helpText: "All plans", action: back)
            PlanRing(progress: plan.progress).frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.goal).font(AppTheme.Typography.headline).lineLimit(1)
                Text("\(plan.doneCount) of \(plan.steps.count) done").font(AppTheme.Typography.captionSecondary).foregroundStyle(AppTheme.Colors.textSecondary)
            }
            Spacer(minLength: 0)
            if let by = plan.by {
                DatePicker("Done by", selection: Binding { by } set: { day in
                    change {
                        $0.by = day
                        $0.schedule()
                    }
                }, displayedComponents: .date)
                .font(AppTheme.Typography.caption)
                .fixedSize()
                .help("The steps move with it")
            }
            Menu {
                Button("Add to Reminders…", action: remind).disabled(plan.next == nil)
                Button("Copy as Checklist") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plan.checklist { PlansView.day($0) }, forType: .string)
                }
                Button("Plan What’s Left from Today") { change { $0.schedule() } }.disabled(plan.next == nil)
                if plan.by == nil {
                    Button("Set a Day to Be Done") {
                        change {
                            $0.by = $0.steps.last?.due ?? Date()
                            $0.schedule()
                        }
                    }
                } else {
                    Button("No Day to Be Done By") {
                        change {
                            $0.by = nil
                            $0.schedule()
                        }
                    }
                }
                Divider()
                Button("Delete…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.md)
    }

    private var late: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Label(
                plan.isLate() ? "Some of it was to be done already." : "What’s left takes longer than there is time for.",
                systemImage: plan.isLate() ? "clock.badge.exclamationmark" : "hourglass"
            )
            .foregroundStyle(AppTheme.Colors.statusWarning)
            Spacer()
            if plan.isLate() {
                Button("Catch Up") { change { $0.schedule() } }
                    .help("Gives what’s left new days, from today")
            }
        }
        .font(AppTheme.Typography.caption)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(AppTheme.Colors.statusWarning.opacity(0.08))
    }

    /// The plan as it's stored by now, changed.
    private func change(_ change: (inout Plan) -> Void) {
        guard var current = dataStore.plans.first(where: { $0.id == plan.id }) else { return }
        change(&current)
        dataStore.savePlan(current)
    }

    private func add() {
        let title = newStep.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        newStep = ""
        change { $0.steps.append(Plan.Step(title: title, days: 1, due: $0.by ?? $0.steps.last?.due)) }
    }

    private func remind() {
        reminders = Reminders(toDos: plan.steps.filter { !$0.isDone }.map { step in
            ToDo(title: step.title, due: step.due.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) })
        })
    }
}

private struct PlanStepRow: View {
    let step: Plan.Step
    let isNext: Bool
    let isBreaking: Bool
    let isBusy: Bool
    let change: (Plan.Step) -> Void
    let tick: (Bool) -> Void
    let breakDown: () -> Void
    let help: () -> Void
    let remove: () -> Void
    @State private var isHovering = false
    @State private var title = ""
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                TickButton(isDone: step.isDone, size: 18, name: step.title) { tick(!step.isDone) }
                TextField("Step", text: $title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: isNext ? .semibold : .regular))
                    .strikethrough(step.isDone)
                    .foregroundStyle(step.isDone ? AppTheme.Colors.textTertiary : AppTheme.Colors.textPrimary)
                    .focused($isNaming)
                    .onSubmit { isNaming = false }
                if isBreaking { ProgressView().controlSize(.small) }
                if !step.isDone, let due = step.due {
                    Text(PlansView.day(due))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(step.isLate() ? AppTheme.Colors.statusWarning : isNext ? AppTheme.Colors.accentPrimary : AppTheme.Colors.textTertiary)
                        .fixedSize()
                }
                menu.opacity(isHovering || isNext ? 1 : 0.35)
            }
            if !step.parts.isEmpty, !step.isDone {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(step.parts) { part in
                        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                            TickButton(isDone: part.isDone, size: 14, name: part.title) {
                                var changed = step
                                if let index = changed.parts.firstIndex(where: { $0.id == part.id }) { changed.parts[index].isDone.toggle() }
                                change(changed)
                            }
                            Text(part.title)
                                .font(AppTheme.Typography.callout)
                                .strikethrough(part.isDone)
                                .foregroundStyle(part.isDone ? AppTheme.Colors.textTertiary : AppTheme.Colors.textSecondary)
                        }
                    }
                }
                .padding(.leading, 30)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(isNext ? AppTheme.Colors.accentPrimary.opacity(0.08) : isHovering ? AppTheme.Colors.hover.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onAppear { title = step.title }
        .onChange(of: step.title) { title = step.title }
        .onChange(of: isNaming) { if !isNaming { rename() } }
        .onDisappear(perform: rename)
    }

    private var menu: some View {
        Menu {
            Button("Break It Down", systemImage: "list.bullet.indent", action: breakDown).disabled(isBusy || step.isDone)
            Button("Help Me with It", systemImage: "bubble.left", action: help)
            Divider()
            Button("Delete", role: .destructive, action: remove)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More for \(step.title)")
    }

    private func rename() {
        let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words != step.title else { return title = step.title }
        var changed = step
        changed.title = words
        change(changed)
    }
}

private struct TickButton: View {
    let isDone: Bool
    let size: CGFloat
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size))
                .foregroundStyle(isDone ? AppTheme.Colors.statusOnline : AppTheme.Colors.textTertiary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.roomy)
        .accessibilityLabel("\(isDone ? "Done" : "Not done"): \(name)")
    }
}

/// File → Plans…
struct PlansButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Plans…") { openWindow(id: PlansView.windowID) }
            .keyboardShortcut("s", modifiers: [.command, .option])
    }
}
