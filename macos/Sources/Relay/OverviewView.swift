import SwiftUI

/// Your tasks at a glance, for coming back to the board without rereading every card: what needs
/// you, best first, with the top one ready to act on; then each workstream relay found in a line,
/// with its open tasks a row each, grouped by its parts. Clicking a row jumps straight into its
/// session, and its info button opens its full details.
struct OverviewView: View {
    let overview: Overview

    @Environment(BoardModel.self) private var model

    var body: some View {
        let cards = model.taskCards
        let changes = model.changesSinceLastLook
        let shipped = model.shippedTasks
        if model.taskColumns.allSatisfy(\.cards.isEmpty) && model.untrackedSessions.isEmpty {
            ContentUnavailableView {
                Label("No tasks yet", systemImage: "checklist")
            } description: {
                Text("Start one here, or ask any agent in relay to track what it's doing. Agents keep each task's stage and status current.")
            } actions: {
                Button("New Task…") { model.composing = true }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }
        } else {
            let zoom = Zoom.shared.scale
            let space = Zoom.shared.spacingScale
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.untrackedSessions.isEmpty {
                        UntrackedStrip(sessions: model.untrackedSessions)
                            .padding(.bottom, 16 * space)
                    }
                    let toBump = (overview.toBump ?? []).compactMap { cards[$0] }
                    UpNextSection(items: overview.upNext.compactMap { item in cards[item.id].map { (item, $0) } }, counts: overview.counts)
                    if !toBump.isEmpty {
                        OverviewSectionDivider()
                        TimeToBumpSection(cards: toBump)
                    }
                    if let since = model.lastLook?.at, !changes.isEmpty {
                        OverviewSectionDivider()
                        SinceLastLookSection(since: since, changes: changes.compactMap { change in cards[change.id].map { (change, $0) } })
                    }
                    if !overview.workstreams.isEmpty {
                        OverviewSectionDivider()
                        VStack(alignment: .leading, spacing: 12 * space) {
                            OverviewHeader(title: "Workstreams", symbol: "square.stack.3d.up", tint: .secondary)
                            VStack(alignment: .leading, spacing: 16 * space) {
                                ForEach(overview.workstreams) { WorkstreamBlock(workstream: $0, cards: cards) }
                            }
                        }
                    }
                    if !shipped.isEmpty {
                        OverviewSectionDivider()
                        ShippedSection(cards: shipped)
                    }
                }
                .padding(.horizontal, 24 * space)
                .padding(.vertical, 20 * space)
                .frame(maxWidth: 920 * zoom, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.changedTaskIds, Set(changes.map(\.id)))
        }
    }
}

/// Clean visual break between top-level sections of the Overview page.
private struct OverviewSectionDivider: View {
    var body: some View {
        Divider()
            .opacity(0.6)
            .padding(.vertical, 16 * Zoom.shared.spacingScale)
    }
}

private struct ChangedTaskIdsKey: EnvironmentKey {
    static let defaultValue: Set<Int> = []
}

extension EnvironmentValues {
    /// The tasks that moved since you last looked, which the Overview's rows mark.
    var changedTaskIds: Set<Int> {
        get { self[ChangedTaskIdsKey.self] }
        set { self[ChangedTaskIdsKey.self] = newValue }
    }
}

/// What moved while you were away, a row each, what needs you first; Mark Seen clears it.
private struct SinceLastLookSection: View {
    let since: Date
    let changes: [(TaskChange, TaskCard)]

    @Environment(BoardModel.self) private var model

    /// More than this and the rest go behind a count: it's news, not a second board.
    private let shown = 6

    var body: some View {
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 10 * space) {
            HStack(alignment: .center, spacing: 8 * space) {
                OverviewHeader(title: "Since you last looked", symbol: "clock.arrow.circlepath", tint: .boardBlue)
                Text(since, format: .relative(presentation: .named))
                    .font(.zoomed(.caption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Mark Seen") { withAnimation(.snappy(duration: 0.25)) { model.markSeen() } }
                    .controlSize(.small)
                    .help("Clear this list; it fills again with what moves from here on")
            }
            RowList {
                // A shipped task's own line already says so ("Shipped 3h ago").
                ForEach(changes.prefix(shown), id: \.0.id) { change, card in OverviewRow(card: card, detail: card.stage == "done" ? nil : change.label) }
            }
            if changes.count > shown {
                Text("and \(changes.count - shown) more")
                    .font(.zoomed(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4 * space)
            }
        }
    }
}

/// Tasks that have been waiting on people for 24h+ and may need a follow-up.
private struct TimeToBumpSection: View {
    let cards: [TaskCard]

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * Zoom.shared.spacingScale) {
            OverviewHeader(title: "Time to bump", symbol: "bell.badge.fill", tint: .boardAmber)
            RowList {
                ForEach(cards) { OverviewRow(card: $0, detail: nil) }
            }
        }
    }
}

private struct OverviewHeader: View {
    let title: String
    let symbol: String
    let tint: Color

    var body: some View {
        let zoom = Zoom.shared.scale
        HStack(alignment: .center, spacing: 8 * zoom) {
            Image(systemName: symbol)
                .font(.zoomed(.body).weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 20 * zoom, alignment: .center)
            Text(title)
                .font(.zoomed(.title3).weight(.bold))
        }
    }
}

/// What needs you: the best next move on a card of its own, the rest a row each, then how much is
/// moving without you.
private struct UpNextSection: View {
    let items: [(UpNext, TaskCard)]
    let counts: OverviewCounts

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 10 * space) {
            OverviewHeader(title: "Up next", symbol: "hand.raised.fill", tint: .boardOrange)
            if let (first, card) = items.first {
                UpNextLead(card: card, item: first)
                    .id(card.id)
                if items.count > 1 {
                    RowList {
                        ForEach(items.dropFirst(), id: \.0.id) { item, card in OverviewRow(card: card, meta: item.why) }
                    }
                }
                Text(othersLine)
                    .font(.zoomed(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4 * space)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8 * space) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.zoomed(.subheadline))
                        .foregroundStyle(Color.boardGreen)
                        .frame(width: 16 * zoom)
                    VStack(alignment: .leading, spacing: 3 * space) {
                        Text("Nothing needs you right now.")
                            .font(.zoomed(.subheadline).weight(.medium))
                            .foregroundStyle(Color.boardGreen)
                        Text(othersLine)
                            .font(.zoomed(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12 * space)
                .padding(.vertical, 10 * space)
                .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                }
            }
        }
    }

    /// "3 moving without you · 1 to bump · 4 waiting on others · 2 on hold · 1 parked", leaving out what's zero.
    private var othersLine: String {
        let parts = [
            counts.moving > 0 ? "\(counts.moving) moving without you" : nil,
            (counts.bump ?? 0) > 0 ? "\(counts.bump!) to bump" : nil,
            counts.waiting > 0 ? "\(counts.waiting) waiting on others" : nil,
            (counts.hold ?? 0) > 0 ? "\(counts.hold!) on hold" : nil,
            counts.parked > 0 ? "\(counts.parked) parked" : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? "Nothing else open." : parts.joined(separator: " · ")
    }
}

/// The best next move: which task it is, what to do next, why it's first, and the buttons that do
/// it; for a delivery, what the agent did, to look over first.
private struct UpNextLead: View {
    let card: TaskCard
    let item: UpNext

    @State private var showingDetails = false

    var body: some View {
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 8 * space) {
            VStack(alignment: .leading, spacing: 4 * space) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(card.ref).monospacedDigit()
                    if let workstream = item.workstream { Text("·"); Text(workstream) }
                    if !item.why.isEmpty { Text("·"); Text(item.why) }
                    Spacer(minLength: 4)
                    CardMenu { TaskMenuItems(card: card) }
                }
                .font(.zoomed(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                Text(card.title)
                    .font(.zoomed(.body).weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.right")
                    .font(.zoomed(.caption).weight(.semibold))
                Text(card.brief ?? card.turn.reason ?? card.turn.label)
                    .font(.zoomed(.subheadline).weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.boardOrange)
            if let plan = card.plan, plan.awaiting {
                PlanNote(card: card, plan: plan)
            }
            if let finish = card.finish, finish.awaiting {
                DeliveryNote(card: card, finish: finish)
            }
            if !card.prs.isEmpty {
                VStack(alignment: .leading, spacing: 3) { PRLines(prs: card.prs) }
                    .font(.zoomed(.subheadline))
            }
            if card.running != nil || !card.steps.isEmpty || card.session != nil {
                Group {
                    // Nothing to click through: it asked you something, which you answer in its session.
                    if card.running == nil, card.steps.isEmpty, let open = card.session?.open {
                        StepButton(step: open, target: .task(card.id))
                    } else {
                        HStack(spacing: 6) {
                            TaskStepSlot(card: card)
                            if let session = card.session {
                                SecondaryStepButton(step: session.open, target: .task(card.id))
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14 * space)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.boardOrange.opacity(0.55), lineWidth: 1.5)
        }
        .contentShape(.rect(cornerRadius: 12))
        .onTapGesture { showingDetails = true }
        .popover(isPresented: $showingDetails, arrowEdge: .trailing) { TaskDetailsPopover(card: card, isPresented: $showingDetails) }
        .contextMenu { TaskMenuItems(card: card) }
        .help("Show \(card.ref)'s details and history")
    }
}

/// A workstream on a line: its name, a dot per open task in its turn's color, and what relay says of
/// it; then its own tasks a row each, then each of its parts, unless you folded it.
private struct WorkstreamBlock: View {
    let workstream: Workstream
    /// Every task card, by id.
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
        // Chevron column + gap equals the leading indent so title, summary, and tasks share one left rail.
        let contentIndent = 20 * zoom
        let own = workstream.taskIds.compactMap { cards[$0] }
        let parts = workstream.parts.map { part in (part, part.taskIds.compactMap { cards[$0] }) }
        VStack(alignment: .leading, spacing: 8 * space) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { folded.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 3 * space) {
                    HStack(alignment: .center, spacing: 6 * zoom) {
                        Image(systemName: "chevron.right")
                            .font(.zoomed(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(folded ? 0 : 90))
                            .frame(width: 14 * zoom, alignment: .center)
                        Text(workstream.name)
                            .font(.zoomed(.body).weight(.semibold))
                        TurnDots(cards: own + parts.flatMap(\.1))
                        Spacer(minLength: 8)
                        if workstream.needsYou > 0 {
                            Text("\(workstream.needsYou) need\(workstream.needsYou == 1 ? "s" : "") you")
                                .font(.zoomed(.caption).weight(.semibold))
                                .foregroundStyle(Color.boardOrange)
                        }
                        if let toBump = workstream.toBump, toBump > 0 {
                            Text("\(toBump) to bump")
                                .font(.zoomed(.caption).weight(.semibold))
                                .foregroundStyle(Color.boardAmber)
                        }
                        if workstream.shipped > 0 {
                            Text("\(workstream.shipped) shipped this week")
                                .font(.zoomed(.caption))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if let summary = workstream.summary {
                        Text(summary)
                            .font(.zoomed(.subheadline))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, contentIndent)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(folded ? "Show its tasks" : "Fold its tasks away")
            if !folded && (!own.isEmpty || !parts.isEmpty) {
                VStack(alignment: .leading, spacing: 10 * space) {
                    if !own.isEmpty {
                        RowList { ForEach(own) { OverviewRow(card: $0, detail: nil) } }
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

/// A part of a workstream, set in under it: its name and a dot per open task, then its tasks a row each.
private struct WorkstreamPartBlock: View {
    let part: WorkstreamPart
    let cards: [TaskCard]

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let rowIndent = 16 * zoom
        VStack(alignment: .leading, spacing: 6 * space) {
            HStack(alignment: .center, spacing: 4 * zoom) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.zoomed(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 12 * zoom, alignment: .center)
                Text(part.name)
                    .font(.zoomed(.subheadline).weight(.semibold))
                    .foregroundStyle(.secondary)
                TurnDots(cards: cards)
            }
            RowList { ForEach(cards) { OverviewRow(card: $0, detail: nil) } }
                .padding(.leading, rowIndent)
        }
        .padding(.top, 2 * space)
    }
}

/// A dot per task in its turn's color.
private struct TurnDots: View {
    let cards: [TaskCard]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(cards) { card in
                Circle().fill(card.turn.tint).frame(width: 7 * Zoom.shared.scale).help("\(card.ref): \(card.turn.label)")
            }
        }
    }
}

/// A task on one line: whose move it is, its title, where it stands in a few words, and its step
/// forward when it has one. Clicking it jumps straight into its terminal session (or shows details
/// if it has no session yet); the quiet info button opens its full details.
private struct OverviewRow: View {
    let card: TaskCard
    /// Said before where it stands, like what changed since you last looked.
    var detail: String? = nil
    /// Secondary context shown after where it stands, like why it's up next.
    var meta: String? = nil
    @Environment(BoardModel.self) private var model
    @Environment(\.changedTaskIds) private var changedTaskIds
    @State private var hovering = false
    @State private var showingDetails = false
    @State private var showingPlan = false
    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let changed = changedTaskIds.contains(card.id)
        HStack(alignment: .center, spacing: 8 * space) {
            Image(systemName: card.turn.symbol)
                .font(.zoomed(.subheadline))
                .foregroundStyle(card.turn.tint)
                .frame(width: 16 * zoom)
                // Keep the changed-task dot inside the row's layout bounds so high zoom levels
                // don't push it past the rounded clip edge, while keeping icons aligned across rows.
                .padding(.leading, changedTaskIds.isEmpty ? 0 : 7 * zoom)
                .overlay(alignment: .leading) {
                    if changed {
                        Circle().fill(Color.boardBlue).frame(width: 5 * zoom, height: 5 * zoom)
                    }
                }
                .help(changed ? "\(card.turn.hint) · moved since you last looked" : card.turn.hint)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.title)
                    .font(.zoomed(.callout).weight(.medium))
                    .truncationMode(.tail)
                if let session = card.session {
                    let sending = model.isSending(session.open, on: .task(card.id))
                    Image(systemName: "terminal")
                        .font(.zoomed(.caption))
                        .foregroundStyle(.secondary)
                        .opacity(sending ? 0 : hovering ? 0.8 : 0)
                        .animation(.easeOut(duration: 0.12), value: hovering)
                        .overlay {
                            if sending { ProgressView().controlSize(.mini) }
                        }
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                statusText
                    .truncationMode(.tail)
                if let waitAge {
                    Text("· \(waitAge)")
                        .monospacedDigit()
                        .fixedSize()
                        .foregroundStyle(card.turn.needsBump ? AnyShapeStyle(Color.boardAmber) : AnyShapeStyle(.secondary))
                }
            }
            .font(.zoomed(.caption))
            .frame(maxWidth: 380 * zoom, alignment: .trailing)
            if let running = card.running {
                Text(running).font(.zoomed(.caption)).foregroundStyle(Color.boardPurple).fixedSize()
            } else if let step = card.steps.first {
                let sending = model.isSending(step, on: .task(card.id))
                if step.action == "approve-plan", let plan = card.plan {
                    Button { showingPlan = true } label: {
                        if sending { ProgressView().controlSize(.mini) } else { Text("Review Plan") }
                    }
                    .controlSize(.small)
                    .disabled(sending)
                    .help("Read the plan before approving it")
                    .popover(isPresented: $showingPlan, arrowEdge: .trailing) {
                        NotePopover(note: Note(symbol: "list.number", title: "Plan", text: plan.text, at: plan.at, steps: ["approve-plan"]), card: card, isPresented: $showingPlan)
                    }
                } else {
                    Button { model.request(step, on: .task(card.id)) } label: {
                        if sending { ProgressView().controlSize(.mini) } else { Text(step.label) }
                    }
                    .controlSize(.small)
                    .disabled(sending)
                    .help(step.hint)
                }
            }
            HStack(spacing: 2) {
                DetailsButton(card: card, rowHovering: hovering, showingDetails: $showingDetails)
                CardMenu { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12 * space)
        .padding(.vertical, 8 * space)
        .background(Color.primary.opacity(hovering ? 0.05 : 0))
        .contentShape(.rect)
        .onTapGesture {
            if let session = card.session {
                model.request(session.open, on: .task(card.id))
            } else {
                showingDetails = true
            }
        }
        .contextMenu { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
        .onHover { hovering = $0 }
        .pointerStyle(card.session != nil ? .link : nil)
        .help(rowTooltip)
    }

    private var rowTooltip: String {
        if let session = card.session {
            return "\(session.open.label): \(session.title) — \(session.open.hint)"
        }
        return "Show \(card.ref)'s details and history"
    }

    private var statusText: Text {
        let primary = [detail, card.brief ?? card.turn.reason].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        let primaryStyle: AnyShapeStyle = card.turn.needsYou ? AnyShapeStyle(Color.boardOrange) : card.turn.needsBump ? AnyShapeStyle(Color.boardAmber) : AnyShapeStyle(.secondary)
        let primaryPart = Text(primary).foregroundStyle(primaryStyle)
        guard let meta, !meta.isEmpty else { return primaryPart }
        let metaPart = Text(primary.isEmpty ? meta : " · \(meta)").foregroundStyle(.secondary)
        return primary.isEmpty ? metaPart : Text("\(primaryPart)\(metaPart)")
    }

    /// How long a waiting task has been waiting, so rows show at a glance whether a wait is fresh or stale.
    private var waitAge: String? {
        guard card.turn.isWaiting, let since = card.turn.since, since != "just now" else { return nil }
        return since
    }
}

/// Recently shipped tasks, folded away at the bottom until you want history or to reopen one.
private struct ShippedSection: View {
    let cards: [TaskCard]

    @AppStorage("overview.shipped.folded") private var folded = true

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 10 * space) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { folded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 8 * zoom) {
                    OverviewHeader(title: "Shipped", symbol: "checkmark.seal.fill", tint: .boardGreen)
                    Text("\(cards.count)")
                        .font(.zoomed(.caption).weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7 * space)
                        .padding(.vertical, 2 * space)
                        .background(Color.primary.opacity(0.07), in: .capsule)
                    Image(systemName: "chevron.right")
                        .font(.zoomed(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(folded ? "Show recently shipped tasks" : "Hide shipped tasks")
            if !folded {
                RowList { ForEach(cards) { DoneRow(card: $0) } }
            }
        }
    }
}
