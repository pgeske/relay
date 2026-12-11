import AppKit
import SwiftUI

/// Open sessions no task knows about, folded into one line above the board until you open it.
struct UntrackedStrip: View {
    let sessions: [UntrackedSession]

    @AppStorage("tasks.untracked.open") private var open = false

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        VStack(alignment: .leading, spacing: 6 * space) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 6 * zoom) {
                    Image(systemName: "chevron.right")
                        .font(.zoomed(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 10 * zoom, alignment: .center)
                    Image(systemName: "questionmark.circle")
                        .font(.zoomed(.subheadline))
                    Text("\(sessions.count) open session\(sessions.count == 1 ? "" : "s") not tracked as a task")
                        .font(.zoomed(.subheadline).weight(.medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10 * space)
                .padding(.vertical, 6 * space)
                .background(ThemeStore.shared.current.subtleSurface, in: .rect(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ThemeStore.shared.current.cardBorder, lineWidth: 1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(open ? "Hide them" : "Show them, to track one as a task or say it isn't one")
            if open {
                RowList { ForEach(sessions) { UntrackedRow(session: $0) } }
            }
        }
    }
}

/// A task's color down a card's left edge: its own card's, and its PRs' on the PR board.
struct TaskEdge: View {
    let hue: Int

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(taskColor(hue))
            .frame(width: 3 * Zoom.shared.scale)
            .padding(.vertical, 12)
            .padding(.leading, 1)
            .allowsHitTesting(false)
    }
}

/// The task a PR is part of, on its PR card: a dot in the task's color and its id.
struct TaskChipView: View {
    let chip: TaskChip

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(taskColor(chip.hue)).frame(width: 6 * Zoom.shared.scale)
            Text(chip.ref).monospacedDigit()
        }
        .font(.zoomed(size: 9, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(taskColor(chip.hue))
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(taskColor(chip.hue).opacity(0.12), in: .rect(cornerRadius: 4))
        .help("Part of \(chip.ref): \(chip.title)")
    }
}

/// Whose move it is, as a colored pill, then what exactly it waits on and for how long.
private struct TurnLine: View {
    let turn: Turn

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label(turn.label, systemImage: turn.symbol)
                .font(.zoomed(.caption).weight(.semibold))
                .foregroundStyle(turn.tint)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(turn.tint.opacity(0.14), in: .capsule)
                .fixedSize()
            if let text = detail {
                Text(text)
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    /// "Approve the plan · 12m", or just "12m".
    private var detail: String? {
        switch (turn.reason, turn.since) {
        case (let reason?, let since?): "\(reason) · \(since)"
        case (let reason?, nil): reason
        case (nil, let since?): since
        case (nil, nil): nil
        }
    }
}

/// The latest report, in the agent's words, or relay's when it filled in for an agent that forgot.
private struct StatusText: View {
    let status: TaskStatus

    var body: some View {
        Text("\(Text(status.text).foregroundStyle(.primary.opacity(0.85)))  \(Text(status.auto ? "\(status.ago) · auto" : status.ago).foregroundStyle(.tertiary))")
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(status.auto ? "Relay filled this in from the session because the agent didn't report it" : "")
    }
}

/// Something the agent wrote for you to read: its plan, or why it says the task is done.
struct Note: Hashable {
    var symbol: String
    var title: String
    var text: String
    var at: Date
    /// The card's steps its popover offers while they're on the card, like Approve Plan.
    var steps: [String]
}

/// A note as the agent wrote it, with its steps (Approve Plan; Ship It, Not Yet) while they wait for you.
struct NotePopover: View {
    let note: Note
    let card: TaskCard
    @Binding var isPresented: Bool

    @Environment(BoardModel.self) private var model

    var body: some View {
        let steps = card.steps.filter { note.steps.contains($0.action) }
        let intent = card.reviewLink != nil && note.steps.contains("approve-plan")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(note.title, systemImage: note.symbol).font(.zoomedHeadline)
                Text(card.ref).foregroundStyle(.secondary)
                Spacer()
                Text(note.at, format: .relative(presentation: .named)).foregroundStyle(.secondary)
            }
            Text(card.title).font(.zoomed(.callout)).foregroundStyle(.secondary)
            Divider()
            ScrollView { MarkdownText(text: note.text, style: intent ? .intent : .review) }
                .frame(maxHeight: 420)
                .scrollBounceBehavior(.basedOnSize)
            if !steps.isEmpty || card.session != nil {
                Divider()
                if intent, !steps.isEmpty {
                    Text("Only this revision can be approved on GitHub, and only if the independent review passes.")
                        .font(.zoomed(.callout))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let session = card.session {
                        SecondaryActionButton(
                            title: session.open.label,
                            symbol: "terminal",
                            help: session.open.hint
                        ) {
                            isPresented = false
                            model.request(session.open, on: .task(card.id))
                        }
                    }
                    Spacer(minLength: 8)
                    // The first step is the way forward; the rest come before it, as macOS lays out buttons.
                    ForEach(steps.dropFirst().reversed(), id: \.self) { step in
                        SecondaryActionButton(
                            title: step.label,
                            symbol: step.symbol,
                            help: step.hint
                        ) {
                            run(step)
                        }
                    }
                    if let primary = steps.first {
                        Button { run(primary) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: primary.symbol)
                                Text(primary.label)
                            }
                        }
                        .buttonStyle(StepButtonStyle(tint: primary.tint, fullWidth: false))
                        .keyboardShortcut(.defaultAction)
                        .help(primary.hint)
                    }
                }
            }
        }
        .font(.zoomed(.body))
        .padding(16)
        .frame(width: 520 * Zoom.shared.scale)
        .relayTheme(.presented)
    }

    private func run(_ step: BoardAction) {
        isPresented = false
        // The popover already showed the note: acting on it here needs no second ask.
        var direct = step
        direct.confirm = nil
        model.request(direct, on: .task(card.id))
    }
}


/// The task's PRs, a line each with where it is on the PR board; clicking one opens it.
struct PRLines: View {
    let prs: [TaskPR]
    private let shown = 3

    var body: some View {
        ForEach(prs.prefix(shown)) { PRLine(pr: $0) }
        if prs.count > shown {
            Text("+\(prs.count - shown) more")
                .font(.zoomed(.caption).weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .help(prs.dropFirst(shown).map(\.ref).joined(separator: ", "))
        }
    }
}

private struct PRLine: View {
    let pr: TaskPR

    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    var body: some View {
        Button { openURL(pr.url) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                // A long repo name gives way before where the PR is, which is the point of the line.
                Text(verbatim: "\(pr.repoName)#\(pr.number)").fontWeight(.medium).monospacedDigit().lineLimit(1).truncationMode(.middle)
                ToneDot(tone: pr.tone, running: false)
                Text(pr.state).foregroundStyle(pr.tone.textStyle).lineLimit(1).fixedSize()
                Image(systemName: "arrow.up.right").font(.zoomed(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 5))
            .padding(.horizontal, -4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .help("\(pr.title) — open on GitHub")
    }
}

/// The task's session, on a row of its own: clicking it shows the session in your terminal.
private struct TaskSessionLine: View {
    let card: TaskCard
    let session: TaskSession

    @Environment(BoardModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let sending = model.isSending(session.open, on: .task(card.id))
        Button {
            model.request(session.open, on: .task(card.id))
        } label: {
            HStack(spacing: 6) {
                if sending {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "terminal").imageScale(.medium).foregroundStyle(.secondary)
                }
                Text(session.title).lineLimit(1).truncationMode(.tail)
                if session.others > 0 {
                    Text("+\(session.others)").foregroundStyle(.secondary).help("\(session.others) more session\(session.others == 1 ? "" : "s") on this task")
                }
                if session.state != .open {
                    Text(session.state == .working ? "working" : "closed")
                        .foregroundStyle(session.state == .working ? Color.boardAmber : Color.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.zoomed(.caption))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 6))
            .padding(.horizontal, -6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(session.open.hint)
        .disabled(sending)
    }
}

/// Quiet circular info button beside "…" on task rows to open a task's full details popover.
struct DetailsButton: View {
    let card: TaskCard
    @Binding var showingDetails: Bool

    @State private var hovering = false

    var body: some View {
        let scale = Zoom.shared.scale
        let active = hovering || showingDetails
        Button { showingDetails = true } label: {
            Image(systemName: "info.circle")
                .font(.zoomed(size: 13, weight: .regular))
                .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 24 * scale, height: 24 * scale)
                .background(active ? ThemeStore.shared.current.hoverFill : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: active)
        .help("Show \(card.ref)'s details and history")
        .accessibilityLabel("Show details")
        .popover(isPresented: $showingDetails, arrowEdge: .trailing) {
            TaskDetailsPopover(card: card, isPresented: $showingDetails)
        }
    }
}

/// Matching circular "…" menu button for task rows, sized to align cleanly with `DetailsButton`
/// and the row's action pill without PR-card negative edge offsets.
struct RowMenuButton<Items: View>: View {
    @ViewBuilder let items: Items
    @State private var hovering = false

    var body: some View {
        let scale = Zoom.shared.scale
        Menu { items } label: {
            Image(systemName: "ellipsis")
                .font(.zoomed(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 24 * scale, height: 24 * scale)
                .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .circle)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("More actions")
        .accessibilityLabel("More actions")
    }
}

/// The task's next steps, or in their place what the agent is doing. The first is the way forward,
/// a full-width button; any other (Not Yet beside Ship It) sits at its side, quieter.
struct TaskStepSlot: View {
    let card: TaskCard
    var onAction: (() -> Void)? = nil

    var body: some View {
        Group {
            if let running = card.running {
                RunningLabel(text: running).transition(.blurReplace)
            } else if let primary = card.steps.first {
                HStack(spacing: 6) {
                    StepButton(step: primary, target: .task(card.id), onAction: onAction)
                    ForEach(card.steps.dropFirst(), id: \.self) { SecondaryStepButton(step: $0, target: .task(card.id), onAction: onAction) }
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: card.running)
    }
}

/// A task's actions, in its "…" menu and its right-click menu alike.
struct TaskMenuItems: View {
    let card: TaskCard
    var onShowDetails: (() -> Void)? = nil

    @Environment(BoardModel.self) private var model

    var body: some View {
        if let session = card.session {
            Button(session.open.label, systemImage: "terminal") { model.request(session.open, on: .task(card.id)) }
        }
        if let onShowDetails {
            Button("Show Details", systemImage: "info.circle", action: onShowDetails)
        }
        if card.isIdea {
            Button("Edit Idea…", systemImage: "square.and.pencil") { model.editingIdea = card }
        }
        ForEach(card.steps.filter { $0.action != "open" }, id: \.self) { step in
            Button(step.confirm == nil ? step.label : "\(step.label)…", systemImage: step.symbol) { model.request(step, on: .task(card.id)) }
        }
        Button("Copy ID", systemImage: "number") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(card.ref, forType: .string)
        }
        Button("Rename…", systemImage: "pencil") { model.renamingTask = card }
        if card.dependsOn != nil {
            Button("Dependencies…", systemImage: "link") { model.editingDependencies = card }
        }
        Divider()
        ForEach(card.menu, id: \.self) { item in
            Button(item.label, systemImage: item.symbol, role: item.confirm?.destructive == true ? .destructive : nil) { model.request(item, on: .task(card.id)) }
        }
    }
}

/// Everything about a task: what you asked for, where it stands, and its history.
struct TaskDetailsPopover: View {
    let card: TaskCard
    @Binding var isPresented: Bool

    @Environment(BoardModel.self) private var model
    @State private var planExpanded: Bool

    init(card: TaskCard, isPresented: Binding<Bool>) {
        self.card = card
        self._isPresented = isPresented
        self._planExpanded = State(initialValue: card.plan?.awaiting == true)
    }

    var body: some View {
        let waitsOn = card.unshippedWaitsOn
        let blocks = card.unshippedBlocks
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.ref).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Text(card.stageLabel).fontWeight(.semibold).foregroundStyle(taskColor(card.hue))
            }
            Text(card.title).font(.zoomedHeadline).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let details = card.details {
                        MarkdownText(text: details).foregroundStyle(.secondary)
                    }
                    TurnLine(turn: card.turn)
                    if card.isIdea {
                        ideaSettingsRow
                    }
                    if let status = card.status {
                        StatusText(status: status)
                    }
                    if let session = card.session {
                        Divider()
                        TaskSessionLine(card: card, session: session)
                        if !card.isIdea && card.stage != "done" {
                            TaskModelRow(card: card)
                        }
                    }
                    if !card.prs.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pull Requests").font(.zoomed(.callout).weight(.semibold)).foregroundStyle(.secondary)
                            PRLines(prs: card.prs)
                        }
                    }
                    if let plan = card.plan {
                        Divider()
                        DisclosureGroup(isExpanded: $planExpanded) {
                            MarkdownText(text: plan.text, style: card.reviewLink == nil ? .review : .intent)
                                .padding(.top, 4)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(card.reviewLink == nil ? "Plan" : "PR Intent").font(.zoomed(.callout).weight(.semibold)).foregroundStyle(.secondary)
                                Text(plan.awaiting ? "Waiting for approval" : plan.approved ? "Approved" : "Written")
                                    .font(.zoomed(.caption).weight(.medium))
                                    .foregroundStyle(plan.awaiting ? AnyShapeStyle(Color.boardOrange) : plan.approved ? AnyShapeStyle(Color.boardGreen) : AnyShapeStyle(.secondary))
                            }
                        }
                    }
                    if !waitsOn.isEmpty || !blocks.isEmpty {
                        Divider()
                        TaskDetailsDependencies(
                            waitsOn: waitsOn,
                            blocks: blocks,
                            edit: {
                                isPresented = false
                                model.editingDependencies = card
                            }
                        )
                    }
                    if let finish = card.finish, let text = finish.text {
                        Divider()
                        Text(finish.awaiting || card.stage == "done" ? "What the agent delivered" : "Last delivery (sent back)")
                            .font(.zoomed(.callout).weight(.semibold))
                            .foregroundStyle(.secondary)
                        MarkdownText(text: text, style: .review)
                    }
                    if !card.history.isEmpty {
                        Divider()
                        Text("History").font(.zoomed(.callout).weight(.semibold)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(card.history.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(item.at, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 64 * Zoom.shared.scale, alignment: .leading)
                                    Text(item.text).fixedSize(horizontal: false, vertical: true)
                                    if item.auto {
                                        Text("auto").foregroundStyle(.tertiary).help("Relay filled this in from the session because the agent didn't report it")
                                    }
                                    Spacer(minLength: 0)
                                    Text(item.stage).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .padding(.horizontal, -6)
            .frame(maxHeight: 480 * Zoom.shared.scale)
            .scrollBounceBehavior(.basedOnSize)
            if !card.steps.isEmpty || card.running != nil || card.isIdea {
                Divider()
                HStack(spacing: 6) {
                    if card.isIdea {
                        SecondaryActionButton(
                            title: "Edit",
                            symbol: "square.and.pencil",
                            help: "Edit title, context, and model before starting"
                        ) {
                            isPresented = false
                            model.editingIdea = card
                        }
                    }
                    TaskStepSlot(card: card) { isPresented = false }
                }
            }
        }
        .font(.zoomed(.subheadline))
        .padding(16)
        .frame(width: 460 * Zoom.shared.scale)
        .relayTheme(.presented)
    }

    @ViewBuilder private var ideaSettingsRow: some View {
        let modelText = model.modelChoices?.summary(model: card.model, level: card.thinkingLevel)
            ?? ModelChoices.fallbackSummary(model: card.model, level: card.thinkingLevel)
            ?? "Default model"
        let isCustomModel = card.model != nil || card.thinkingLevel != nil
        let approvePlan = card.approvePlan ?? false
        FlowLayout(spacing: 6) {
            Label(isCustomModel ? modelText : "\(modelText) (default)", systemImage: "cpu")
                .font(.zoomed(.caption).weight(.medium))
                .foregroundStyle(isCustomModel ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isCustomModel ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
            Label(card.reviewLink != nil ? "Approve PR intent" : approvePlan ? "Approve plan first" : "Skips plan approval", systemImage: approvePlan ? "checkmark.circle.fill" : "bolt.fill")
                .font(.zoomed(.caption).weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: .capsule)
        }
    }
}

/// Rows on one rounded surface, a divider between each, for sections with little to say per item.
struct RowList<Rows: View>: View {
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: rows) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 { Divider().padding(.horizontal, 12 * Zoom.shared.spacingScale) }
                    subview
                }
            }
        }
        .background(ThemeStore.shared.current.cardBackground, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ThemeStore.shared.current.cardBorder, lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
    }
}

/// An open session no task knows about: what it's called, where, and whether it's working, with
/// Track, which asks it to register its task. Clicking it shows the session; its "…" menu and
/// right-click menu also close it.
private struct UntrackedRow: View {
    let session: UntrackedSession

    @Environment(BoardModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let space = Zoom.shared.spacingScale
        let target = ActionTarget.session(session.sessionFile)
        HStack(alignment: .center, spacing: 8 * space) {
            Image(systemName: "terminal")
                .font(.zoomed(.subheadline))
                .foregroundStyle(.secondary)
            Text(session.title)
                .font(.zoomed(.callout).weight(.medium))
                .truncationMode(.tail)
            if let folder = session.folder {
                Text(folder).font(.zoomed(.caption)).foregroundStyle(.tertiary).truncationMode(.head)
            }
            Spacer(minLength: 8)
            Text(session.state == "idle" ? session.activeAgo.map { "idle · \($0)" } ?? "idle" : session.state == "asking" ? "asking you" : "working")
                .font(.zoomed(.caption))
                .foregroundStyle(session.state == "idle" ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.boardAmber))
                .fixedSize()
            Button {
                model.request(session.track, on: target)
            } label: {
                if model.isSending(session.track, on: target) { ProgressView().controlSize(.mini) } else { Text(session.track.label) }
            }
            .controlSize(.small)
            .disabled(session.state != "idle" || model.isSending(session.track, on: target))
            .help(session.state == "asking" ? "It's asking you something; answer it, then track it" : session.state == "working" ? "It's working; track it once it's idle" : session.track.hint)
            CardMenu { menuItems(target) }
        }
        .lineLimit(1)
        .padding(.horizontal, 12 * space)
        .padding(.vertical, 8 * space)
        .background(hovering ? ThemeStore.shared.current.hoverFill : .clear)
        .contentShape(.rect)
        .onTapGesture { model.request(session.open, on: target) }
        .contextMenu { menuItems(target) }
        .onHover { hovering = $0 }
    }

    @ViewBuilder private func menuItems(_ target: ActionTarget) -> some View {
        Button(session.open.label, systemImage: "terminal") { model.request(session.open, on: target) }
        Button(session.dismiss.label, systemImage: session.dismiss.symbol) { model.request(session.dismiss, on: target) }
        if let close = session.close {
            Divider()
            Button(close.confirm == nil ? close.label : "\(close.label)…", systemImage: close.symbol, role: .destructive) { model.request(close, on: target) }
        }
    }
}

/// A finished task on a line of its own; clicking it shows its details.
struct DoneRow: View {
    let card: TaskCard

    @State private var hovering = false
    @State private var showingDetails = false

    var body: some View {
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        HStack(alignment: .center, spacing: 10 * space) {
            Image(systemName: "checkmark")
                .font(.zoomed(size: 9, weight: .bold))
                .foregroundStyle(Color.boardGreen.opacity(0.75))
                .frame(width: 16 * zoom, alignment: .center)
            Text(card.title)
                .font(.zoomed(.callout))
                .foregroundStyle(.secondary)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            TaskModelRow(card: card)
            if let ago = card.turn.reason {
                Text(ago)
                    .font(.zoomed(.caption))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .help("Shipped \(ago)")
            }
            RowMenuButton { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
                .padding(.vertical, -5 * zoom)
                .opacity(hovering || showingDetails ? 1 : 0)
                .allowsHitTesting(hovering || showingDetails)
                .animation(.easeOut(duration: 0.12), value: hovering || showingDetails)
        }
        .lineLimit(1)
        .padding(.horizontal, 8 * space)
        .padding(.vertical, 5 * space)
        .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, -8 * space)
        .contentShape(.rect)
        .onTapGesture { showingDetails = true }
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) { TaskDetailsPopover(card: card, isPresented: $showingDetails) }
        .onHover { hovering = $0 }
        .contextMenu { TaskMenuItems(card: card, onShowDetails: { showingDetails = true }) }
    }
}

/// Jots down a task: what you want done (relay titles it from that) and whether you
/// approve its plan first. Start (⌘↩) opens a session on it right away; Save as Idea keeps it for later.
struct NewTaskSheet: View {
    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var details = ""
    @State private var screenshots: [Screenshot] = []
    @State private var approvePlan = false
    @State private var reviewing = false
    @State private var link = ""
    @FocusState private var linkFocused: Bool

    private var reviewLink: String? {
        reviewing ? link.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
    /// The model and thinking level its sessions start on; nil keeps omp's default. They start on
    /// the last ones picked for a new task, kept in `lastModel`/`lastLevel` ("" for omp's default).
    @State private var chosenModel: String?
    @State private var chosenLevel: String?
    @AppStorage("newTaskModel") private var lastModel = ""
    @AppStorage("newTaskThinkingLevel") private var lastLevel = ""
    @State private var dictation = VoiceDictationController()
    @State private var editorFocusTrigger = 0
    @State private var submitting: SubmitAction?
    @State private var submitCount = 0
    @State private var submitError: String?

    private enum SubmitAction: Equatable {
        case start
        case saveIdea
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("New Task")
                        .font(.zoomed(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .kerning(0.6)
                    Spacer()
                    Picker("Task type", selection: $reviewing) {
                        Text("General").tag(false)
                        Text("PR Review").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(isSubmitting)
                    .onChange(of: reviewing) {
                        submitError = nil
                        linkFocused = reviewing
                        if !reviewing { editorFocusTrigger += 1 }
                    }
                    Spacer()
                    closeButton
                }
                // No title to write: relay names the task from what you say here.
                VStack(alignment: .leading, spacing: 14) {
                    if reviewing {
                        TextField("GitHub pull request or Slack message link", text: $link)
                            .textFieldStyle(.roundedBorder)
                            .focused($linkFocused)
                            .disabled(isSubmitting)
                            .onSubmit { submit(start: true) }
                    }
                    DetailsEditor(
                        text: $details,
                        placeholder: dictation.isRecording
                            ? "Listening… click Stop to insert text, or Start (⌘↩) to transcribe and start."
                            : reviewing ? "Optional context: what should the reviewer look for?"
                            : "What do you want done? Add context, links, what done looks like. Paste or drop screenshots here too.",
                        focusOnAppear: true,
                        focusTrigger: editorFocusTrigger,
                        isEditable: !isSubmitting,
                        onSubmit: { submit(start: true) },
                        onCancel: {
                            if dictation.isActive {
                                dictation.cancel()
                            } else {
                                dismiss()
                            }
                        }
                    ) { pasted in
                        screenshots += pasted
                    }
                    .frame(minHeight: 200 * Zoom.shared.scale)
                    if !screenshots.isEmpty { ScreenshotStrip(screenshots: $screenshots).disabled(isSubmitting) }
                    options.disabled(isSubmitting)
                    if let dictationError = dictation.error {
                        DictationErrorBanner(error: dictationError) {
                            dictation.error = nil
                        }
                    }
                    if let submitError {
                        InlineErrorBanner(message: submitError) {
                            self.submitError = nil
                        }
                    }
                }
                .opacity(isSubmitting ? 0.55 : 1)
                .allowsHitTesting(!isSubmitting)
                .animation(.easeOut(duration: 0.18), value: isSubmitting)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 18)
            Divider()
                .overlay {
                    if isSubmitting {
                        IndeterminateBar(tint: ThemeStore.shared.current.accent)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: isSubmitting)
            actions
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .font(.zoomed(.body))
        .frame(width: 640 * Zoom.shared.scale)
        .onAppear {
            chosenModel = lastModel.isEmpty ? nil : lastModel
            chosenLevel = lastLevel.isEmpty ? nil : lastLevel
            dictation.recheckHandy()
        }
        .onDisappear {
            dictation.cancel()
        }
        .onChange(of: chosenModel) { lastModel = chosenModel ?? "" }
        .onChange(of: chosenLevel) { lastLevel = chosenLevel ?? "" }
        .onChange(of: details) {
            if dictation.error == .noSpeechDetected { dictation.error = nil }
        }
        .task {
            await model.loadModelChoices()
            // A remembered model omp no longer offers falls back to its default.
            if let choices = model.modelChoices, let chosen = chosenModel, choices.option(chosen) == nil {
                chosenModel = nil
                chosenLevel = nil
            }
        }
    }

    /// The task's options as chips under the details. They wrap onto another line rather than crowd
    /// the buttons when a long model name (or a smaller zoom) leaves too little room.
    private var options: some View {
        FlowLayout(spacing: 8) {
            if reviewing {
                Label("Only approves after your intent check and a clean review.", systemImage: "checkmark.shield")
                    .font(.zoomed(.callout)).foregroundStyle(.secondary)
            } else {
                Toggle(isOn: $approvePlan) {
                    Label("Approve plan first", systemImage: approvePlan ? "checkmark.circle.fill" : "circle")
                        .lineLimit(1)
                }
                .toggleStyle(ChipToggleStyle())
                .fixedSize()
                .help("Review the agent's plan on the board before it starts the work")
            }
            modelChip
        }
        .controlSize(.large)
    }

    /// Voice dictation on the left, and its two ways in on the right: keep it as an idea, or start it.
    private var actions: some View {
        HStack(spacing: 10) {
            VoiceDictationControl(dictation: dictation, isDisabled: isSubmitting) {
                stopAndInsert()
            }
            Spacer(minLength: 0)
            Button { submit(start: false) } label: {
                HStack(spacing: 6) {
                    Group {
                        if isSavingIdea {
                            Spinner()
                                .foregroundStyle(ThemeStore.shared.current.accent)
                        } else {
                            Image(systemName: "lightbulb")
                        }
                    }
                    .frame(width: 15 * Zoom.shared.scale)
                    .contentTransition(.symbolEffect(.replace))
                    Text(isSavingIdea ? "Saving…" : "Save as Idea")
                }
                .font(.zoomed(.body).weight(.medium))
                .padding(.horizontal, 2)
            }
            .buttonStyle(.glass)
            .fixedSize()
            .disabled(!canSubmit && !isSavingIdea)
            .allowsHitTesting(!isSavingIdea)
            .help(
                isSavingIdea
                    ? "Saving this task in Ideas…"
                    : dictation.isRecording
                        ? "Stop recording, insert text, and save as an idea"
                        : "Keep it in Ideas without starting a session"
            )
            Button { submit(start: true) } label: {
                HStack(spacing: 6) {
                    Group {
                        if isStarting {
                            Spinner()
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                    .font(.zoomed(.body).weight(.semibold))
                    .frame(width: 15 * Zoom.shared.scale)
                    .contentTransition(.symbolEffect(.replace))
                    Text(isStarting ? "Starting…" : "Start")
                        .font(.zoomed(.body).weight(.semibold))
                    if !isStarting {
                        Text("⌘↩")
                            .font(.zoomed(.callout))
                            .opacity(0.65)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 2)
            }
            .buttonStyle(StartButtonStyle(isLoading: isStarting))
            .fixedSize()
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSubmit)
            .sensoryFeedback(.alignment, trigger: submitCount)
            .help(
                isStarting
                    ? "Starting a session on this task…"
                    : dictation.isRecording
                        ? "Stop recording, insert text, and start a session (⌘↩)"
                        : "Open a session on it now (⌘↩)"
            )
        }
        .lineLimit(1)
        .controlSize(.large)
        .animation(.easeOut(duration: 0.16), value: dictation.phase)
        .animation(.smooth(duration: 0.2), value: submitting)
        .animation(.smooth(duration: 0.2), value: isSubmitting)
    }

    /// Only binds Esc when dictation is idle, so pressing Esc while recording discards the recording first.
    @ViewBuilder private var closeButton: some View {
        let button = Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.zoomed(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22 * Zoom.shared.scale, height: 22 * Zoom.shared.scale)
                .background(.quaternary.opacity(0.6), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(dictation.isActive ? "Close" : "Close (Esc)")

        if dictation.isActive {
            button
        } else {
            button.keyboardShortcut(.cancelAction)
        }
    }

    /// The model and thinking level its sessions start on.
    @ViewBuilder private var modelChip: some View {
        if let choices = model.modelChoices {
            ModelChip(choices: choices, model: $chosenModel, level: $chosenLevel, help: "The model and thinking level its sessions start on")
        }
    }

    private var isSubmitting: Bool {
        submitting != nil || model.isCreating
    }

    private var isStarting: Bool {
        submitting == .start || (model.isCreating && submitting == nil)
    }

    private var isSavingIdea: Bool {
        submitting == .saveIdea
    }

    private var canSubmit: Bool {
        guard !isSubmitting, !dictation.isTranscribing else { return false }
        if let reviewLink { return !reviewLink.isEmpty }
        return dictation.isRecording || !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func stopAndInsert() {
        dictation.stop(then: .insert) { transcript, _ in
            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                dictation.error = .noSpeechDetected
            } else {
                details = VoiceDictationController.merge(transcript: transcript, into: details)
            }
            editorFocusTrigger += 1
        }
    }

    private func submit(start: Bool) {
        guard canSubmit else { return }
        if dictation.isRecording {
            dictation.stop(then: start ? .startTask : .saveIdea) { transcript, action in
                let merged = VoiceDictationController.merge(transcript: transcript, into: details)
                details = merged
                if !reviewing && merged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dictation.error = .noSpeechDetected
                    editorFocusTrigger += 1
                    return
                }
                createTask(details: merged, start: action == .startTask)
            }
            return
        }
        createTask(details: details, start: start)
    }

    private func createTask(details: String, start: Bool) {
        submitError = nil
        submitting = start ? .start : .saveIdea
        submitCount += 1
        let images = screenshots.map { NewTask.Image(base64: $0.data.base64EncodedString(), mimeType: $0.mimeType) }
        let task = NewTask(details: details, reviewLink: reviewLink, images: images, approvePlan: reviewing || approvePlan, start: start, model: chosenModel, thinkingLevel: chosenLevel)
        Task {
            switch await model.create(task) {
            case .succeeded:
                dismiss()
            case .busy:
                submitting = nil
            case .failed(let message):
                submitting = nil
                submitError = message
            }
        }
    }

}

/// Ticket-style editor for an unstarted idea: review or update its title, context/details,
/// screenshots, plan-approval toggle, and launch model before starting (⌘↩) or saving for later.
struct EditIdeaSheet: View {
    let card: TaskCard

    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var details: String
    @State private var screenshots: [Screenshot] = []
    @State private var approvePlan: Bool
    @State private var chosenModel: String?
    @State private var chosenLevel: String?
    @State private var dictation = VoiceDictationController()
    @State private var editorFocusTrigger = 0
    @State private var submitting: SubmitAction?
    @State private var submitCount = 0
    @State private var submitError: String?
    @FocusState private var titleFocused: Bool

    private enum SubmitAction: Equatable {
        case start
        case save
    }

    init(card: TaskCard) {
        self.card = card
        _title = State(initialValue: card.title)
        _details = State(initialValue: card.details ?? "")
        _approvePlan = State(initialValue: card.approvePlan ?? false)
        _chosenModel = State(initialValue: card.model)
        _chosenLevel = State(initialValue: card.thinkingLevel)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDetails: String {
        details.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasChanges: Bool {
        trimmedTitle != card.title
            || trimmedDetails != (card.details ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            || !screenshots.isEmpty
            || approvePlan != (card.approvePlan ?? false)
            || chosenModel != card.model
            || chosenLevel != card.thinkingLevel
    }

    private var isSubmitting: Bool {
        submitting != nil || model.isEditingTask(card.id)
    }

    private var isStarting: Bool {
        submitting == .start || (model.isEditingTask(card.id) && submitting == nil)
    }

    private var isSavingOnly: Bool {
        submitting == .save
    }

    private var canSave: Bool {
        guard !isSubmitting, !dictation.isTranscribing, !trimmedTitle.isEmpty else { return false }
        return hasChanges || dictation.isRecording
    }

    private var canStart: Bool {
        !isSubmitting && !dictation.isTranscribing && !trimmedTitle.isEmpty
    }
    var body: some View {
        let depCount = card.unshippedWaitsOn.count + card.unshippedBlocks.count
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(taskColor(card.hue))
                            .frame(width: 7 * Zoom.shared.scale, height: 7 * Zoom.shared.scale)
                        Text("\(card.ref) · Idea")
                            .font(.zoomed(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .kerning(0.6)
                            .monospacedDigit()
                    }
                    Spacer()
                    if card.dependsOn != nil {
                        Button {
                            dismiss()
                            model.editingDependencies = card
                        } label: {
                            Label(depCount > 0 ? "Dependencies (\(depCount))" : "Dependencies", systemImage: "link")
                                .font(.zoomed(.caption).weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmitting)
                        .help("View or edit task dependencies")
                    }
                    closeButton
                }

                VStack(alignment: .leading, spacing: 12) {
                    TextField("Title", text: $title)
                        .font(.zoomed(.title3).weight(.semibold))
                        .textFieldStyle(.plain)
                        .focused($titleFocused)
                        .disabled(isSubmitting)
                        .onSubmit { editorFocusTrigger += 1 }

                    Divider().opacity(0.6)

                    DetailsEditor(
                        text: $details,
                        placeholder: dictation.isRecording
                            ? "Listening… click Stop to insert text, or Start (⌘↩) to transcribe and start."
                            : "Add context, links, or instructions for the agent. Paste or drop screenshots here too.",
                        focusOnAppear: true,
                        focusTrigger: editorFocusTrigger,
                        isEditable: !isSubmitting,
                        onSubmit: { submit(start: true) },
                        onCancel: {
                            if dictation.isActive {
                                dictation.cancel()
                            } else {
                                dismiss()
                            }
                        }
                    ) { pasted in
                        screenshots += pasted
                    }
                    .frame(minHeight: 200 * Zoom.shared.scale)

                    if !screenshots.isEmpty { ScreenshotStrip(screenshots: $screenshots).disabled(isSubmitting) }
                    options.disabled(isSubmitting)
                    if let dictationError = dictation.error {
                        DictationErrorBanner(error: dictationError) {
                            dictation.error = nil
                        }
                    }
                    if let submitError {
                        InlineErrorBanner(message: submitError) {
                            self.submitError = nil
                        }
                    }
                }
                .opacity(isSubmitting ? 0.55 : 1)
                .allowsHitTesting(!isSubmitting)
                .animation(.easeOut(duration: 0.18), value: isSubmitting)
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 18)
            Divider()
                .overlay {
                    if isSubmitting {
                        IndeterminateBar(tint: ThemeStore.shared.current.accent)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: isSubmitting)
            actions
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .font(.zoomed(.body))
        .frame(width: 640 * Zoom.shared.scale)
        .onAppear {
            dictation.recheckHandy()
        }
        .onDisappear {
            dictation.cancel()
        }
        .onChange(of: details) {
            if dictation.error == .noSpeechDetected { dictation.error = nil }
        }
        .task {
            await model.loadModelChoices()
        }
    }

    private var options: some View {
        FlowLayout(spacing: 8) {
            if let link = card.reviewLink {
                Label(link, systemImage: "link").lineLimit(1).truncationMode(.middle).help(link)
            } else {
                Toggle(isOn: $approvePlan) {
                    Label("Approve plan first", systemImage: approvePlan ? "checkmark.circle.fill" : "circle")
                        .lineLimit(1)
                }
                .toggleStyle(ChipToggleStyle())
                .fixedSize()
                .help("Review the agent's plan on the board before it starts the work")
            }
            if let choices = model.modelChoices {
                ModelChip(
                    choices: choices,
                    model: $chosenModel,
                    level: $chosenLevel,
                    help: chosenModel == nil && chosenLevel == nil
                        ? "Using omp's default model — click to change"
                        : "The model and thinking level its sessions start on"
                )
            }
        }
        .controlSize(.large)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            VoiceDictationControl(dictation: dictation, isDisabled: isSubmitting) {
                stopAndInsert()
            }
            Spacer(minLength: 0)
            Button { submit(start: false) } label: {
                HStack(spacing: 6) {
                    Group {
                        if isSavingOnly {
                            Spinner()
                                .foregroundStyle(ThemeStore.shared.current.accent)
                        } else {
                            Image(systemName: "checkmark")
                        }
                    }
                    .frame(width: 15 * Zoom.shared.scale)
                    .contentTransition(.symbolEffect(.replace))
                    Text(isSavingOnly ? "Saving…" : "Save")
                }
                .font(.zoomed(.body).weight(.medium))
                .padding(.horizontal, 2)
            }
            .buttonStyle(.glass)
            .fixedSize()
            .disabled(!canSave && !isSavingOnly)
            .allowsHitTesting(!isSavingOnly)
            .help(
                isSavingOnly
                    ? "Saving changes…"
                    : dictation.isRecording
                        ? "Stop recording, insert text, and save changes"
                        : "Save changes without starting"
            )
            Button { submit(start: true) } label: {
                HStack(spacing: 6) {
                    Group {
                        if isStarting {
                            Spinner()
                        } else {
                            Image(systemName: "play.fill")
                        }
                    }
                    .font(.zoomed(.body).weight(.semibold))
                    .frame(width: 15 * Zoom.shared.scale)
                    .contentTransition(.symbolEffect(.replace))
                    Text(isStarting ? "Starting…" : (hasChanges || dictation.isRecording ? "Save & Start" : "Start"))
                        .font(.zoomed(.body).weight(.semibold))
                    if !isStarting {
                        Text("⌘↩")
                            .font(.zoomed(.callout))
                            .opacity(0.65)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 2)
            }
            .buttonStyle(StartButtonStyle(isLoading: isStarting))
            .fixedSize()
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canStart)
            .sensoryFeedback(.alignment, trigger: submitCount)
            .help(
                isStarting
                    ? "Starting a session on this idea…"
                    : dictation.isRecording
                        ? "Stop recording, save changes, and start a session (⌘↩)"
                        : "Start a session with this context and model (⌘↩)"
            )
        }
        .lineLimit(1)
        .controlSize(.large)
        .animation(.easeOut(duration: 0.16), value: dictation.phase)
        .animation(.smooth(duration: 0.2), value: submitting)
        .animation(.smooth(duration: 0.2), value: isSubmitting)
    }

    @ViewBuilder private var closeButton: some View {
        let button = Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.zoomed(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22 * Zoom.shared.scale, height: 22 * Zoom.shared.scale)
                .background(.quaternary.opacity(0.6), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(dictation.isActive ? "Close" : "Close (Esc)")

        if dictation.isActive {
            button
        } else {
            button.keyboardShortcut(.cancelAction)
        }
    }

    private func stopAndInsert() {
        dictation.stop(then: .insert) { transcript, _ in
            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                dictation.error = .noSpeechDetected
            } else {
                details = VoiceDictationController.merge(transcript: transcript, into: details)
            }
            editorFocusTrigger += 1
        }
    }

    private func submit(start: Bool) {
        guard start ? canStart : canSave else { return }
        if dictation.isRecording {
            dictation.stop(then: start ? .startTask : .saveIdea) { transcript, action in
                let merged = VoiceDictationController.merge(transcript: transcript, into: details)
                details = merged
                if action != .startTask && transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasChanges {
                    dictation.error = .noSpeechDetected
                    editorFocusTrigger += 1
                    return
                }
                save(detailsText: merged, start: action == .startTask)
            }
            return
        }
        save(detailsText: details, start: start)
    }

    private func save(detailsText: String, start: Bool) {
        let restoreTitleFocus = titleFocused
        submitError = nil
        submitting = start ? .start : .save
        submitCount += 1
        let nextDetails = detailsText.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalDetails = (card.details ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let images = screenshots.map { NewTask.Image(base64: $0.data.base64EncodedString(), mimeType: $0.mimeType) }
        let edit = TaskEdit(
            task: card.id,
            title: trimmedTitle != card.title ? trimmedTitle : nil,
            details: nextDetails != originalDetails ? .set(nextDetails.isEmpty ? nil : nextDetails) : .unchanged,
            images: images,
            approvePlan: approvePlan != (card.approvePlan ?? false) ? approvePlan : nil,
            model: chosenModel != card.model ? .set(chosenModel) : .unchanged,
            thinkingLevel: chosenLevel != card.thinkingLevel ? .set(chosenLevel) : .unchanged,
            start: start
        )
        Task {
            switch await model.saveTaskEdit(edit) {
            case .succeeded:
                dismiss()
            case .busy:
                submitting = nil
                if restoreTitleFocus { titleFocused = true }
            case .failed(let message):
                submitting = nil
                submitError = message
                if restoreTitleFocus { titleFocused = true }
            }
        }
    }
}

/// Pasted screenshots as thumbnails, each with a button to take it back out.
private struct ScreenshotStrip: View {
    @Binding var screenshots: [Screenshot]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(screenshots) { screenshot in
                    Image(nsImage: screenshot.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 64)
                        .clipShape(.rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                        .overlay(alignment: .topTrailing) {
                            Button { screenshots.removeAll { $0.id == screenshot.id } } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .padding(4)
                            .help("Remove this screenshot")
                        }
                }
            }
        }
        .scrollIndicators(.never)
    }
}

/// A session's model and thinking level, picked in a finder like omp's `/switch` (⇧⌘M opens it).
/// For a session yet to start, `offersDefault` adds omp's own default (nil) to both lists, and the
/// chip stays untinted while it's on them, so a choice you made stands out. For one already
/// running, it shows what it runs on and switches it.
struct ModelChip: View {
    let choices: ModelChoices
    @Binding var model: String?
    @Binding var level: String?
    var offersDefault = true
    let help: String
    @State private var picking = false

    var body: some View {
        Button { picking.toggle() } label: {
            Label(label, systemImage: "cpu")
                .lineLimit(1)
                .modifier(Chip(on: offersDefault && (model != nil || level != nil)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut("m", modifiers: [.command, .shift])
        .fixedSize()
        .help("\(help) (⇧⌘M)")
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            ModelPicker(choices: choices, model: $model, level: $level, offersDefault: offersDefault) { picking = false }
        }
    }

    /// "Opus 5.5 · Medium": what it runs on, defaults filled in.
    private var label: String {
        choices.summary(model: model, level: level)
    }
}

/// A small capsule for a new task's options: tinted with the accent color when it's set.
private struct Chip: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content
            .font(.zoomed(.callout).weight(.medium))
            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(on ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
            .contentShape(.capsule)
    }
}

/// Lays its views out left to right, starting a new line whenever the next one wouldn't fit.
private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(for: subviews, width: proposal.width ?? .infinity)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(for subviews: Subviews, width maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            if needed > maxWidth, !line.indices.isEmpty {
                lines.append(line)
                line = Line()
            }
            line.width = line.indices.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.indices.append(index)
        }
        if !line.indices.isEmpty { lines.append(line) }
        return lines
    }
}

/// A toggle drawn as a `Chip` that flips when clicked.
private struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label.modifier(Chip(on: configuration.isOn))
        }
        .buttonStyle(.plain)
    }
}

/// The sheet's main button: solid accent color that dims only while it can't be pressed. Glass's
/// prominent style fades whenever the window isn't the active one, which made Start look disabled.
/// While `isLoading`, it stays vibrant with a gentle pulse so an in-flight submit reads as active.
private struct StartButtonStyle: ButtonStyle {
    var isLoading = false

    func makeBody(configuration: Configuration) -> some View {
        StartButtonBody(configuration: configuration, isLoading: isLoading)
    }
}

private struct StartButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isLoading: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let theme = ThemeStore.shared.current
        let active = isEnabled || isLoading
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .foregroundStyle(theme.accentForeground)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background {
                if isLoading && !reduceMotion {
                    Capsule()
                        .fill(theme.accent)
                        .phaseAnimator([1.0, 0.8]) { capsule, opacity in
                            capsule.opacity(opacity)
                        } animation: { _ in
                            .easeInOut(duration: 0.85)
                        }
                } else {
                    Capsule()
                        .fill(theme.accent.opacity(pressed ? 0.82 : hovering && isEnabled ? 0.92 : 1))
                }
            }
            .shadow(color: theme.accent.opacity(active ? 0.35 : 0), radius: isLoading ? 8 : 6, y: 2)
            .opacity(active ? 1 : 0.4)
            .scaleEffect(pressed ? 0.97 : 1)
            .contentShape(.capsule)
            .onHover { hovering = $0 }
            .pointerStyle(isEnabled ? .link : nil)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .animation(.easeOut(duration: 0.16), value: active)
            .animation(.spring(duration: 0.2, bounce: 0.35), value: pressed)
    }
}

/// A thin, sweeping accent bar laid over the sheet's divider while a submission is in flight.
private struct IndeterminateBar: View {
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date.now

    var body: some View {
        if reduceMotion {
            Rectangle()
                .fill(tint.opacity(0.65))
                .frame(height: 2)
        } else {
            GeometryReader { proxy in
                let width = proxy.size.width
                let barWidth = max(80, width * 0.32)
                TimelineView(.animation) { context in
                    let period = 1.15
                    let raw = max(0, context.date.timeIntervalSince(startDate))
                        .truncatingRemainder(dividingBy: period) / period
                    let progress = raw < 0.5 ? 2 * raw * raw : 1 - pow(-2 * raw + 2, 2) / 2
                    let x = -barWidth + (width + barWidth) * progress

                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(tint.opacity(0.18))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.1), tint, tint.opacity(0.1)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: barWidth)
                            .offset(x: x)
                    }
                    .clipped()
                }
            }
            .frame(height: 2)
        }
    }
}

/// Lets you pin a task's title yourself; once renamed here, relay stops auto-updating its title.
struct RenameTaskSheet: View {
    let card: TaskCard

    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(card: TaskCard) {
        self.card = card
        _title = State(initialValue: card.title)
    }

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \(card.ref)").font(.zoomedHeadline)
            TextField("Task title", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .disabled(saving)
                .onSubmit(save)
            Text("Once you set a title here, relay won't auto-rename this task.")
                .font(.zoomed(.caption))
                .foregroundStyle(.secondary)
            if let error {
                InlineErrorBanner(message: error) {
                    self.error = nil
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    HStack(spacing: 6) {
                        if saving { Spinner() }
                        Text(saving ? "Saving…" : "Save")
                    }
                }
                .buttonStyle(StartButtonStyle(isLoading: saving))
                .keyboardShortcut(.defaultAction)
                .disabled(saving || trimmed.isEmpty)
            }
        }
        .font(.zoomed(.body))
        .padding(18)
        .frame(width: 440 * Zoom.shared.scale)
        .onAppear { focused = true }
    }

    private func save() {
        guard !saving, !trimmed.isEmpty else { return }
        error = nil
        saving = true
        Task {
            switch await model.renameTask(card.id, to: trimmed) {
            case .succeeded:
                dismiss()
            case .busy:
                saving = false
                focused = true
            case .failed(let message):
                saving = false
                error = message
                focused = true
            }
        }
    }
}

/// Compact themed inline error banner shown inside modal sheets when saving or starting fails.
private struct InlineErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.boardRed)
            Text(message)
                .font(.zoomed(.callout))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.zoomed(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.boardRed.opacity(0.10), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.boardRed.opacity(0.25), lineWidth: 1)
        }
    }
}
