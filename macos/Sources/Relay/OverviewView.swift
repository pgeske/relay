import SwiftUI

/// Your tasks as a calm, agent-driven to-do list: grouped automatically into projects and
/// sub-projects, with lightweight filters when anything needs you. Clicking a row jumps straight
/// into its session, and its info button opens its full details.
struct OverviewView: View {
    let overview: Overview

    @Environment(BoardModel.self) private var model
    @State private var filter: TaskFilter = .all

    var body: some View {
        let cards = model.taskCards
        let shipped = model.shippedTasks
        if model.taskColumns.allSatisfy(\.cards.isEmpty) && model.untrackedSessions.isEmpty {
            ContentUnavailableView {
                Label("No tasks yet", systemImage: "checklist")
            } description: {
                Text("Start one here, or ask any agent in relay to track what it's doing. Agents keep each task current.")
            } actions: {
                Button("New Task…") { model.composing = true }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
        } else {
            let zoom = Zoom.shared.scale
            let space = Zoom.shared.spacingScale
            let paths = workstreamPaths(in: overview.workstreams)
            let needsYouCards = orderedNeedsYou(cards: cards)
            let toBumpCards = (overview.toBump ?? []).compactMap { cards[$0] }
            let openCount = openTaskCount(in: overview.workstreams, cards: cards)
            let activeFilter = effectiveFilter(needsYou: needsYouCards.count, toBump: toBumpCards.count)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.untrackedSessions.isEmpty {
                        UntrackedStrip(sessions: model.untrackedSessions)
                            .padding(.bottom, 10 * space)
                    }

                    if needsYouCards.count > 0 || toBumpCards.count > 0 {
                        TaskFilterBar(
                            selection: Binding(
                                get: { activeFilter },
                                set: { filter = $0 }
                            ),
                            allCount: openCount,
                            needsYouCount: needsYouCards.count,
                            toBumpCount: toBumpCards.count
                        )
                        .padding(.bottom, 12 * space)
                    }

                    switch activeFilter {
                    case .all:
                        if openCount == 0 {
                            AllCaughtUpRow()
                                .padding(.bottom, 8 * space)
                        } else {
                            VStack(alignment: .leading, spacing: 15 * space) {
                                ForEach(overview.workstreams) { workstream in
                                    WorkstreamBlock(workstream: workstream, cards: cards)
                                }
                            }
                        }
                    case .needsYou:
                        TaskRowList {
                            ForEach(needsYouCards) { card in
                                OverviewRow(card: card, context: paths[card.id])
                            }
                        }
                    case .toBump:
                        TaskRowList {
                            ForEach(toBumpCards) { card in
                                OverviewRow(card: card, context: paths[card.id])
                            }
                        }
                    }

                    if activeFilter == .all {
                        NewTaskRow { model.composing = true }
                            .padding(.top, 8 * space)
                    }

                    if !shipped.isEmpty {
                        ShippedSection(cards: shipped)
                            .padding(.top, 14 * space)
                    }
                }
                .padding(.horizontal, 24 * space)
                .padding(.vertical, 14 * space)
                .frame(maxWidth: 740 * zoom, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: activeFilter) { _, next in
                if filter != next { filter = next }
            }
        }
    }

    private func effectiveFilter(needsYou: Int, toBump: Int) -> TaskFilter {
        switch filter {
        case .all: .all
        case .needsYou: needsYou > 0 ? .needsYou : .all
        case .toBump: toBump > 0 ? .toBump : .all
        }
    }

    /// Needs-you tasks in the server's priority order (unblocking others first, quick actions next,
    /// longest waiting next), including any needs-you card not listed in `upNext`.
    private func orderedNeedsYou(cards: [Int: TaskCard]) -> [TaskCard] {
        var seen: Set<Int> = []
        var result: [TaskCard] = []
        for item in overview.upNext {
            if let card = cards[item.id], seen.insert(card.id).inserted {
                result.append(card)
            }
        }
        for column in model.taskColumns where column.id != "done" {
            for card in column.cards where card.turn.needsYou && seen.insert(card.id).inserted {
                result.append(card)
            }
        }
        return result
    }

    private func openTaskCount(in workstreams: [Workstream], cards: [Int: TaskCard]) -> Int {
        workstreams.reduce(0) { total, ws in
            let own = ws.taskIds.count { cards[$0] != nil }
            let parts = ws.parts.reduce(0) { $0 + $1.taskIds.count { cards[$0] != nil } }
            return total + own + parts
        }
    }

    private func workstreamPaths(in workstreams: [Workstream]) -> [Int: String] {
        var paths: [Int: String] = [:]
        for ws in workstreams where !ws.id.isEmpty {
            for id in ws.taskIds { paths[id] = ws.name }
            for part in ws.parts {
                for id in part.taskIds { paths[id] = "\(ws.name) › \(part.name)" }
            }
        }
        return paths
    }
}

private enum TaskFilter: Hashable {
    case all
    case needsYou
    case toBump
}

/// Lightweight filter pills shown only when tasks need you or need a bump.
private struct TaskFilterBar: View {
    @Binding var selection: TaskFilter
    let allCount: Int
    let needsYouCount: Int
    let toBumpCount: Int

    var body: some View {
        let space = Zoom.shared.spacingScale
        HStack(spacing: 6 * space) {
            FilterPill(
                title: "All",
                count: allCount,
                tint: nil,
                selected: selection == .all
            ) {
                selection = .all
            }
            if needsYouCount > 0 {
                FilterPill(
                    title: "Needs you",
                    count: needsYouCount,
                    tint: .boardOrange,
                    selected: selection == .needsYou
                ) {
                    selection = selection == .needsYou ? .all : .needsYou
                }
            }
            if toBumpCount > 0 {
                FilterPill(
                    title: "To bump",
                    count: toBumpCount,
                    tint: .boardAmber,
                    selected: selection == .toBump
                ) {
                    selection = selection == .toBump ? .all : .toBump
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct FilterPill: View {
    let title: String
    let count: Int
    let tint: Color?
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let theme = ThemeStore.shared.current
        Button(action: action) {
            HStack(spacing: 5 * space) {
                if let tint {
                    Circle()
                        .fill(tint)
                        .frame(width: 6 * zoom, height: 6 * zoom)
                }
                Text(title)
                    .font(.zoomed(.subheadline).weight(selected ? .semibold : .medium))
                Text("\(count)")
                    .font(.zoomed(.caption).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(selected ? AnyShapeStyle(tint ?? .primary) : AnyShapeStyle(.tertiary))
            }
            .foregroundStyle(selected ? AnyShapeStyle(tint ?? .primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 10 * space)
            .padding(.vertical, 4 * space)
            .background(background(theme: theme), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: selected)
    }

    private func background(theme: AppTheme) -> Color {
        if selected {
            return tint.map { $0.opacity(0.15) } ?? theme.chipBackground
        }
        return hovering ? theme.hoverFill : .clear
    }
}

/// Shown when no open tasks remain (for example, only shipped tasks or untracked sessions exist).
private struct AllCaughtUpRow: View {
    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        HStack(spacing: 8 * space) {
            Image(systemName: "checkmark.circle.fill")
                .font(.zoomed(.body))
                .foregroundStyle(Color.boardGreen)
                .frame(width: 18 * zoom)
            Text("All caught up.")
                .font(.zoomed(.body).weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6 * space)
    }
}

/// Quiet Apple Reminders-style "+ New Task" affordance at the bottom of the open list.
private struct NewTaskRow: View {
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        Button(action: action) {
            HStack(spacing: 6 * zoom) {
                Image(systemName: "plus")
                    .font(.zoomed(size: 11, weight: .semibold))
                    .frame(width: 14 * zoom, alignment: .center)
                Text("New Task")
                    .font(.zoomed(.callout).weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, 8 * space)
            .padding(.vertical, 5 * space)
            .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, -8 * space)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("New task (⌘N)")
    }
}

/// A project group: collapsible heading with optional needs-you / to-bump hint, then its tasks and
/// any sub-projects laid out cleanly without nested card chrome.
private struct WorkstreamBlock: View {
    let workstream: Workstream
    let cards: [Int: TaskCard]

    @AppStorage private var folded: Bool

    init(workstream: Workstream, cards: [Int: TaskCard]) {
        self.workstream = workstream
        self.cards = cards
        _folded = AppStorage(wrappedValue: false, "overview.workstream.\(workstream.id).folded")
    }

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let contentIndent = 20 * zoom
        let own = workstream.taskIds.compactMap { cards[$0] }
        let parts = workstream.parts.compactMap { part -> (WorkstreamPart, [TaskCard])? in
            let partCards = part.taskIds.compactMap { cards[$0] }
            return partCards.isEmpty ? nil : (part, partCards)
        }
        let allCards = own + parts.flatMap(\.1)
        let totalCount = allCards.count
        let needsYou = allCards.count { $0.turn.needsYou }
        let toBump = allCards.count { $0.turn.needsBump }

        if totalCount > 0 {
            VStack(alignment: .leading, spacing: 3 * space) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) { folded.toggle() }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6 * zoom) {
                        Image(systemName: "chevron.right")
                            .font(.zoomed(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(folded ? 0 : 90))
                            .frame(width: 14 * zoom, alignment: .center)
                        Text(workstream.name)
                            .font(.zoomed(size: 14, weight: .semibold))
                        if folded {
                            Text("\(totalCount)")
                                .font(.zoomed(.caption).weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 8)
                        if needsYou > 0 {
                            Text("\(needsYou) need\(needsYou == 1 ? "s" : "") you")
                                .font(.zoomed(.caption).weight(.medium))
                                .foregroundStyle(Color.boardOrange)
                        }
                        if toBump > 0 {
                            Text("\(toBump) to bump")
                                .font(.zoomed(.caption).weight(.medium))
                                .foregroundStyle(Color.boardAmber)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(folded ? "Show tasks" : "Hide tasks")

                if !folded {
                    Divider()
                        .opacity(0.55)
                        .padding(.leading, contentIndent)

                    VStack(alignment: .leading, spacing: 6 * space) {
                        if !own.isEmpty {
                            TaskRowList {
                                ForEach(own) { OverviewRow(card: $0) }
                            }
                        }
                        ForEach(parts, id: \.0.id) { part, partCards in
                            WorkstreamPartBlock(part: part, cards: partCards)
                        }
                    }
                    .padding(.leading, contentIndent)
                }
            }
        }
    }
}

/// A sub-project under a project: quiet label, then its tasks.
private struct WorkstreamPartBlock: View {
    let part: WorkstreamPart
    let cards: [TaskCard]

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 2 * space) {
            Text(part.name)
                .font(.zoomed(.subheadline).weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 2 * space)
            TaskRowList {
                ForEach(cards) { OverviewRow(card: $0) }
            }
            .padding(.leading, 10 * zoom)
        }
    }
}

/// Flat list of rows with subtle inset hairline dividers aligned to the title text, like Apple Reminders.
struct TaskRowList<Rows: View>: View {
    var dividerLeading: CGFloat? = nil
    @ViewBuilder let rows: Rows

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let inset = dividerLeading ?? (18 * zoom + 10 * space)
        VStack(spacing: 0) {
            Group(subviews: rows) { subviews in
                let firstId = subviews.first?.id
                ForEach(subviews) { subview in
                    if subview.id != firstId {
                        Divider()
                            .opacity(0.45)
                            .padding(.leading, inset)
                    }
                    subview
                }
            }
        }
    }
}

/// A task row: status icon on the left, title and quiet brief status in the middle, and any direct
/// action button on the right; info and "…" controls fade in on hover. Clicking the row jumps
/// straight into its session (or shows details if it has no session yet).
private struct OverviewRow: View {
    let card: TaskCard
    /// Optional project path shown ahead of the status when viewing a flat filtered list.
    var context: String? = nil

    @Environment(BoardModel.self) private var model
    @State private var hovering = false
    @State private var showingDetails = false
    @State private var showingPlan = false
    @State private var showingDelivery = false

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let openingSession = card.session.map { model.isSending($0.open, on: .task(card.id)) } ?? false
        let showSecondaryControls = hovering || showingDetails

        HStack(alignment: .center, spacing: 10 * space) {
            Image(systemName: card.turn.symbol)
                .font(.zoomed(.callout))
                .foregroundStyle(card.turn.tint)
                .opacity(openingSession ? 0 : 1)
                .overlay {
                    if openingSession { ProgressView().controlSize(.mini) }
                }
                .frame(width: 18 * zoom, alignment: .center)
                .help(card.turn.hint)

            VStack(alignment: .leading, spacing: 1 * space) {
                Text(card.title)
                    .font(.zoomed(.body).weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hasSubtitle {
                    HStack(alignment: .center, spacing: 0) {
                        if hasSubtitleLead {
                            subtitleText
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if card.isIdea {
                            if let modelLabel = ideaModelLabel {
                                if hasSubtitleLead {
                                    Text(" · ").foregroundStyle(.tertiary)
                                }
                                IdeaModelButton(card: card, label: modelLabel)
                            }
                            if card.approvePlan == false {
                                Text(" · Skips plan")
                                    .foregroundStyle(.tertiary)
                                    .fixedSize()
                            }
                        }
                        if let waitAge {
                            Text(hasSubtitleLead ? " · \(waitAge)" : waitAge)
                                .monospacedDigit()
                                .fixedSize()
                                .foregroundStyle(card.turn.needsBump ? AnyShapeStyle(Color.boardAmber) : AnyShapeStyle(.tertiary))
                        }
                    }
                    .font(.zoomed(.subheadline))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .center, spacing: 6 * space) {
                HStack(spacing: 2 * space) {
                    DetailsButton(card: card, showingDetails: $showingDetails)
                    RowMenuButton { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
                }
                .opacity(showSecondaryControls ? 1 : 0)
                .allowsHitTesting(showSecondaryControls)
                .animation(.easeOut(duration: 0.12), value: showSecondaryControls)
                actionSlot
            }
        }
        .frame(minHeight: RowActionMetrics.height)
        .padding(.horizontal, 8 * space)
        .padding(.vertical, 5 * space)
        .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, -8 * space)
        .contentShape(.rect)
        .onTapGesture {
            if let session = card.session {
                model.request(session.open, on: .task(card.id))
            } else if card.isIdea {
                model.editingIdea = card
            } else {
                showingDetails = true
            }
        }
        .contextMenu { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
        .onHover { hovering = $0 }
        .pointerStyle(card.session != nil || card.isIdea ? .link : nil)
    }

    @ViewBuilder private var actionSlot: some View {
        if let running = card.running {
            RowRunningBadge(text: running)
        } else if let step = card.steps.first {
            let sending = model.isSending(step, on: .task(card.id))
            if step.action == "approve-plan", let plan = card.plan {
                RowActionButton(
                    title: "Review",
                    symbol: "list.number",
                    tint: step.tint,
                    sending: sending,
                    help: "Read the plan before approving it"
                ) {
                    showingPlan = true
                }
                .popover(isPresented: $showingPlan, arrowEdge: .bottom) {
                    NotePopover(note: Note(symbol: "list.number", title: "Plan", text: plan.text, at: plan.at, steps: ["approve-plan"]), card: card, isPresented: $showingPlan)
                }
            } else if step.action == "ship", let finish = card.finish, finish.awaiting {
                RowActionButton(
                    title: "Review",
                    symbol: "gift",
                    tint: step.tint,
                    sending: sending,
                    help: "Read what the agent delivered before shipping"
                ) {
                    showingDelivery = true
                }
                .popover(isPresented: $showingDelivery, arrowEdge: .bottom) {
                    NotePopover(
                        note: Note(
                            symbol: "gift",
                            title: "Delivered",
                            text: finish.text ?? "The agent didn't say what it did.",
                            at: finish.at,
                            steps: ["ship", "send-back"]
                        ),
                        card: card,
                        isPresented: $showingDelivery
                    )
                }
            } else {
                RowActionButton(
                    title: step.label,
                    symbol: step.symbol,
                    tint: step.tint,
                    sending: sending,
                    help: step.hint
                ) {
                    model.request(step, on: .task(card.id))
                }
            }
        }
    }

    private var primaryStatus: String {
        (card.brief ?? card.turn.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSubtitleLead: Bool {
        !(context?.isEmpty ?? true) || !primaryStatus.isEmpty
    }

    private var hasSubtitle: Bool {
        hasSubtitleLead || waitAge != nil || (card.isIdea && (ideaModelLabel != nil || card.approvePlan == false))
    }

    private var ideaModelLabel: String? {
        guard card.isIdea else { return nil }
        if let choices = model.modelChoices {
            return choices.summary(model: card.model, level: card.thinkingLevel)
        }
        return ModelChoices.fallbackSummary(model: card.model, level: card.thinkingLevel)
    }

    private var subtitleText: Text {
        let statusStyle: AnyShapeStyle = card.turn.needsYou
            ? AnyShapeStyle(Color.boardOrange)
            : card.turn.needsBump
                ? AnyShapeStyle(Color.boardAmber)
                : AnyShapeStyle(.secondary)
        let statusPart = Text(primaryStatus).foregroundStyle(statusStyle)
        guard let context, !context.isEmpty else { return statusPart }
        let contextPart = Text(context).foregroundStyle(.secondary)
        if primaryStatus.isEmpty { return contextPart }
        return Text("\(contextPart)\(Text(" · ").foregroundStyle(.tertiary))\(statusPart)")
    }

    private var waitAge: String? {
        guard card.turn.isWaiting, let since = card.turn.since, since != "just now" else { return nil }
        return since
    }
}

/// Inline model badge on an Idea row: shows at a glance which model & thinking level the idea will
/// launch with, and pops open `ModelPicker` on click so you can change it before starting.
private struct IdeaModelButton: View {
    let card: TaskCard
    let label: String

    @Environment(BoardModel.self) private var model
    @State private var hovering = false
    @State private var picking = false
    @State private var draftModel: String?
    @State private var draftLevel: String?

    private var isCustom: Bool {
        card.model != nil || card.thinkingLevel != nil
    }

    var body: some View {
        let space = Zoom.shared.spacingScale
        let saving = model.isEditingTask(card.id)
        Button {
            guard !saving else { return }
            draftModel = card.model
            draftLevel = card.thinkingLevel
            picking = true
            Task { await model.loadModelChoices() }
        } label: {
            HStack(spacing: 3 * space) {
                if saving {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "cpu")
                        .font(.zoomed(size: 10, weight: .medium))
                }
                Text(label)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.zoomed(size: 8, weight: .semibold))
                    .opacity(hovering || picking ? 0.85 : 0.45)
            }
            .foregroundStyle(isCustom ? AnyShapeStyle(.tint) : hovering || picking ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5 * space)
            .padding(.vertical, 1 * space)
            .background(
                hovering || picking
                    ? (isCustom ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(ThemeStore.shared.current.hoverFill))
                    : (isCustom ? AnyShapeStyle(.tint.opacity(0.10)) : AnyShapeStyle(.clear)),
                in: .capsule
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(isCustom ? "Starts with \(label) — click to change model" : "Starts with omp's default (\(label)) — click to change model")
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            if let choices = model.modelChoices {
                ModelPicker(choices: choices, model: $draftModel, level: $draftLevel, offersDefault: true) {
                    picking = false
                }
                .relayTheme(.presented)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading models…").foregroundStyle(.secondary)
                }
                .padding(14)
                .relayTheme(.presented)
            }
        }
        .onChange(of: picking) { _, isOpen in
            guard !isOpen else { return }
            guard draftModel != card.model || draftLevel != card.thinkingLevel else { return }
            let nextModel = draftModel
            let nextLevel = draftLevel
            Task { await model.updateTaskModel(card.id, model: nextModel, thinkingLevel: nextLevel) }
        }
    }
}

/// Shared sizing for task row action buttons and the running badge that replaces them, sized to fit
/// every compact action verb (`Start`, `Resume`, `Bump`, `Review`) at a uniform width while longer
/// transient running labels expand cleanly via `minWidth`.
@MainActor private enum RowActionMetrics {
    static var minWidth: CGFloat { 58 * Zoom.shared.scale + 25 * Zoom.shared.spacingScale }
    static var height: CGFloat { 26 * Zoom.shared.scale }
    static var cornerRadius: CGFloat { 7 * Zoom.shared.scale }
}

/// Generous, vertically-centered pill button for a task row's primary next step so it's easy to
/// click without accidentally clicking the surrounding row, with a uniform width across all actions.
private struct RowActionButton: View {
    let title: String
    let symbol: String
    let tint: Color
    let sending: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        Button {
            guard !sending else { return }
            action()
        } label: {
            HStack(spacing: 5 * space) {
                Group {
                    if sending {
                        Spinner()
                    } else {
                        Image(systemName: symbol)
                    }
                }
                .font(.zoomed(size: 10, weight: .semibold))
                .frame(width: 12 * zoom, alignment: .center)
                Text(title)
                    .font(.zoomed(.subheadline).weight(.semibold))
                    .lineLimit(1)
            }
        }
        .buttonStyle(RowActionButtonStyle(tint: tint, sending: sending))
        .fixedSize()
        .help(help)
    }
}

private struct RowActionButtonStyle: ButtonStyle {
    let tint: Color
    let sending: Bool

    func makeBody(configuration: Configuration) -> some View {
        RowActionButtonBody(configuration: configuration, tint: tint, sending: sending)
    }
}

private struct RowActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    let sending: Bool

    @State private var hovering = false

    var body: some View {
        let space = Zoom.shared.spacingScale
        let shape = RoundedRectangle(cornerRadius: RowActionMetrics.cornerRadius, style: .continuous)
        let activeHover = hovering && !sending
        let activePress = configuration.isPressed && !sending
        let wash = activePress ? 0.28 : activeHover ? 0.22 : 0.13
        let borderOpacity = activePress ? 0.55 : activeHover ? 0.45 : 0.25
        configuration.label
            .foregroundStyle(tint)
            .padding(.horizontal, 10 * space)
            .frame(minWidth: RowActionMetrics.minWidth, minHeight: RowActionMetrics.height, alignment: .leading)
            .background(shape.fill(tint.opacity(wash)))
            .overlay(shape.strokeBorder(tint.opacity(borderOpacity), lineWidth: 1))
            .opacity(sending ? 0.65 : 1)
            .contentShape(shape)
            .scaleEffect(activePress ? 0.97 : 1)
            .onHover { hovering = $0 }
            .pointerStyle(sending ? nil : .link)
            .animation(.easeOut(duration: 0.12), value: activeHover)
            .animation(.spring(duration: 0.2, bounce: 0.4), value: activePress)
    }
}

/// Breathing badge matching `RowActionButton`'s geometry while an action is running on a task row.
private struct RowRunningBadge: View {
    let text: String

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let shape = RoundedRectangle(cornerRadius: RowActionMetrics.cornerRadius, style: .continuous)
        HStack(spacing: 5 * space) {
            Spinner()
                .font(.zoomed(size: 10, weight: .semibold))
                .frame(width: 12 * zoom, alignment: .center)
            Text(text)
                .font(.zoomed(.subheadline).weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color.boardPurple)
        .padding(.horizontal, 10 * space)
        .frame(minWidth: RowActionMetrics.minWidth, minHeight: RowActionMetrics.height, alignment: .leading)
        .background {
            shape
                .fill(Color.boardPurple)
                .phaseAnimator([0.1, 0.2]) { fill, opacity in
                    fill.opacity(opacity)
                } animation: { _ in
                    .easeInOut(duration: 0.9)
                }
        }
        .overlay(shape.strokeBorder(Color.boardPurple.opacity(0.3), lineWidth: 1))
        .fixedSize()
        .help("The session is on it")
    }
}

/// Recently shipped tasks, folded quietly at the bottom until you want history or to reopen one.
private struct ShippedSection: View {
    let cards: [TaskCard]

    @AppStorage("overview.shipped.folded") private var folded = true

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let contentIndent = 20 * zoom
        VStack(alignment: .leading, spacing: 6 * space) {
            Button {
                withAnimation(.snappy(duration: 0.22)) { folded.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6 * zoom) {
                    Image(systemName: "chevron.right")
                        .font(.zoomed(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .frame(width: 14 * zoom, alignment: .center)
                    Text("Shipped")
                        .font(.zoomed(.subheadline).weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("\(cards.count)")
                        .font(.zoomed(.caption).weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(folded ? "Show recently shipped tasks" : "Hide shipped tasks")

            if !folded {
                TaskRowList(dividerLeading: 16 * zoom + 10 * space) {
                    ForEach(cards) { DoneRow(card: $0) }
                }
                .padding(.leading, contentIndent)
            }
        }
    }
}
