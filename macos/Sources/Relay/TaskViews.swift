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

/// Turns a Markdown note into a few plain lines for inline previews, keeping inline styling.
private func markdownPreview(_ text: String) -> AttributedString {
    let lines = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("```") else { return nil }
        return trimmed.replacing(/^(#+|[-*+]|\d+[.)])\s+/, with: "")
    }
    let plain = lines.joined(separator: "\n")
    return (try? AttributedString(markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(plain)
}

/// The agent's plan, unwrapped right on the lead card while it waits for your approval.
/// Clicking it shows the whole plan, with Approve Plan.
struct PlanNote: View {
    let card: TaskCard
    let plan: Plan

    @State private var hovering = false
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "list.number")
                    Text("Plan")
                    if let since = card.turn.since {
                        Text(verbatim: "· \(since)").foregroundStyle(Color.boardBlue.opacity(0.75))
                    }
                    Spacer(minLength: 4)
                    Text("Read it all").font(.zoomed(.caption)).opacity(hovering ? 1 : 0)
                }
                .font(.zoomed(.subheadline).weight(.semibold))
                .foregroundStyle(Color.boardBlue)
                Text(markdownPreview(plan.text))
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.boardBlue.opacity(hovering ? 0.14 : 0.09), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Read the full plan before approving")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            NotePopover(note: Note(symbol: "list.number", title: "Plan", text: plan.text, at: plan.at, steps: ["approve-plan"]), card: card, isPresented: $showing)
        }
    }
}

/// What the agent delivered, unwrapped right on its card: when, and the start of its note on what
/// it did and how it checked, to look over before you ship it. Clicking it shows the whole note,
/// with Ship It and Not Yet.
struct DeliveryNote: View {
    let card: TaskCard
    let finish: Finish

    @State private var hovering = false
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "gift.fill")
                    Text("Delivered")
                    if let since = card.turn.since {
                        Text(verbatim: "· \(since)").foregroundStyle(Color.boardGreen.opacity(0.75))
                    }
                    Spacer(minLength: 4)
                    Text("Read it all").font(.zoomed(.caption)).opacity(hovering ? 1 : 0)
                }
                .font(.zoomed(.subheadline).weight(.semibold))
                .foregroundStyle(Color.boardGreen)
                Text(markdownPreview(text))
                    .font(.zoomed(.subheadline))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.boardGreen.opacity(hovering ? 0.14 : 0.09), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help("Read what the agent did and how it checked")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            NotePopover(note: Note(symbol: "gift", title: "Delivered", text: text, at: finish.at, steps: ["ship", "send-back"]), card: card, isPresented: $showing)
        }
    }

    private var text: String { finish.text ?? "The agent didn't say what it did." }
}

/// A note as the agent wrote it, with its steps (Approve Plan; Ship It, Not Yet) while they wait for you.
struct NotePopover: View {
    let note: Note
    let card: TaskCard
    @Binding var isPresented: Bool

    @Environment(BoardModel.self) private var model

    var body: some View {
        let steps = card.steps.filter { note.steps.contains($0.action) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(note.title).font(.zoomedHeadline)
                Text(card.ref).foregroundStyle(.secondary)
                Spacer()
                Text(note.at, format: .relative(presentation: .named)).foregroundStyle(.secondary)
            }
            Text(card.title).font(.zoomed(.callout)).foregroundStyle(.secondary)
            Divider()
            ScrollView { MarkdownText(text: note.text) }
                .frame(maxHeight: 420)
                .scrollBounceBehavior(.basedOnSize)
            if !steps.isEmpty || card.session != nil {
                HStack {
                    if let session = card.session {
                        Button {
                            isPresented = false
                            model.request(session.open, on: .task(card.id))
                        } label: {
                            Label(session.open.label, systemImage: "terminal")
                        }
                        .help(session.open.hint)
                    }
                    Spacer()
                    // The first step is the way forward; the rest come before it, as macOS lays out buttons.
                    ForEach(steps.dropFirst().reversed(), id: \.self) { step in
                        Button(step.label) { run(step) }
                    }
                    if let primary = steps.first {
                        Button(primary.label) { run(primary) }
                            .buttonStyle(StartButtonStyle())
                            .keyboardShortcut(.defaultAction)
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

/// Quiet borderless info button beside "…" to open a task's full details popover.
struct DetailsButton: View {
    let card: TaskCard
    let rowHovering: Bool
    @Binding var showingDetails: Bool

    @State private var hovering = false

    var body: some View {
        let scale = Zoom.shared.scale
        Button { showingDetails = true } label: {
            Image(systemName: "info.circle")
                .font(.zoomed(size: 12, weight: .regular))
                .foregroundStyle(hovering ? AnyShapeStyle(.primary) : rowHovering ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                .frame(width: 24 * scale, height: 20 * scale)
                .background(hovering ? ThemeStore.shared.current.hoverFill : .clear, in: .rect(cornerRadius: 6 * scale))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.vertical, -5 * scale)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: rowHovering)
        .help("Show \(card.ref)'s details and history")
        .accessibilityLabel("Show details")
        .popover(isPresented: $showingDetails, arrowEdge: .trailing) {
            TaskDetailsPopover(card: card, isPresented: $showingDetails)
        }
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
                    if let status = card.status {
                        StatusText(status: status)
                    }
                    if let session = card.session {
                        Divider()
                        TaskSessionLine(card: card, session: session)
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
                            MarkdownText(text: plan.text)
                                .padding(.top, 4)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("Plan").font(.zoomed(.callout).weight(.semibold)).foregroundStyle(.secondary)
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
                        MarkdownText(text: text)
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
            if !card.steps.isEmpty || card.running != nil {
                Divider()
                TaskStepSlot(card: card) { isPresented = false }
            }
        }
        .font(.zoomed(.subheadline))
        .padding(16)
        .frame(width: 460 * Zoom.shared.scale)
        .relayTheme(.presented)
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
        HStack(alignment: .center, spacing: 8 * space) {
            Image(systemName: "checkmark").font(.zoomed(size: 9, weight: .bold)).foregroundStyle(Color.boardGreen.opacity(0.7))
            Text(card.ref).font(.zoomed(.caption)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 30 * zoom, alignment: .leading).fixedSize()
            Text(card.title).font(.zoomed(.callout).weight(.medium)).truncationMode(.tail).help(card.title)
            Spacer(minLength: 8)
            if let ago = card.turn.reason {
                Text(ago).font(.zoomed(.caption)).foregroundStyle(.tertiary).fixedSize().help("Shipped \(ago)")
            }
            CardMenu { TaskMenuItems(card: card) }
        }
        .lineLimit(1)
        .padding(.horizontal, 12 * space)
        .padding(.vertical, 8 * space)
        .background(hovering ? ThemeStore.shared.current.hoverFill : .clear)
        .contentShape(.rect)
        .onTapGesture { showingDetails = true }
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) { TaskDetailsPopover(card: card, isPresented: $showingDetails) }
        .onHover { hovering = $0 }
        .contextMenu { TaskMenuItems(card: card) }
    }
}

/// Jots down a task: what you want done (relay titles it from that) and whether you
/// approve its plan first. Start (⌘↩) opens a session on it right away; Save as Idea keeps it for later.
struct NewTaskSheet: View {
    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var details = ""
    @State private var screenshots: [Screenshot] = []
    @State private var approvePlan = true
    /// The model and thinking level its sessions start on; nil keeps omp's default. They start on
    /// the last ones picked for a new task, kept in `lastModel`/`lastLevel` ("" for omp's default).
    @State private var chosenModel: String?
    @State private var chosenLevel: String?
    @AppStorage("newTaskModel") private var lastModel = ""
    @AppStorage("newTaskThinkingLevel") private var lastLevel = ""
    @State private var dictation = VoiceDictationController()
    @State private var editorFocusTrigger = 0
    /// Non-nil from the instant task creation starts until it fails (or the sheet dismisses).
    @State private var creatingStart: Bool?

    /// Unifies voice transcription and server task creation into one continuous state on the
    /// clicked submit button, so Start / Save as Idea never looks idle or jumps between spinners.
    private enum SubmissionStage: Equatable {
        case transcribing(start: Bool)
        case creating(start: Bool)

        var isStart: Bool {
            switch self {
            case .transcribing(let start), .creating(let start): start
            }
        }

        var isTranscribing: Bool {
            if case .transcribing = self { return true }
            return false
        }

        var buttonLabel: String {
            switch self {
            case .transcribing: "Transcribing…"
            case .creating(start: true): "Starting…"
            case .creating(start: false): "Saving…"
            }
        }
    }

    private var submissionStage: SubmissionStage? {
        switch dictation.phase {
        case .transcribing(.startTask): return .transcribing(start: true)
        case .transcribing(.saveIdea): return .transcribing(start: false)
        case .idle, .recording, .transcribing(.insert): break
        }
        if let start = creatingStart { return .creating(start: start) }
        return nil
    }

    private var isSubmitting: Bool { submissionStage != nil }

    private var editorPlaceholder: String {
        switch dictation.phase {
        case .recording:
            "Listening… click Stop to insert text, or Start (⌘↩) to transcribe and start."
        case .transcribing(.startTask):
            "Transcribing your voice to start the task…"
        case .transcribing(.saveIdea):
            "Transcribing your voice to save as an idea…"
        case .transcribing(.insert):
            "Transcribing your voice…"
        case .idle:
            "What do you want done? Add context, links, what done looks like. Paste or drop screenshots here too."
        }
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
                    closeButton
                }
                // No title to write: relay names the task from what you say here.
                DetailsEditor(
                    text: $details,
                    placeholder: editorPlaceholder,
                    focusOnAppear: true,
                    focusTrigger: editorFocusTrigger,
                    isEditable: !isSubmitting && !dictation.isTranscribing,
                    onSubmit: { submit(start: true) },
                    onCancel: {
                        if dictation.isActive {
                            dictation.cancel()
                            editorFocusTrigger += 1
                        } else if !isSubmitting {
                            dismiss()
                        }
                    }
                ) { pasted in
                    screenshots += pasted
                }
                .frame(minHeight: 200 * Zoom.shared.scale)
                .opacity(isSubmitting ? 0.65 : 1)
                if !screenshots.isEmpty {
                    screenshotStrip
                        .opacity(isSubmitting ? 0.65 : 1)
                        .disabled(isSubmitting)
                }
                options
                    .opacity(isSubmitting ? 0.65 : 1)
                    .disabled(isSubmitting)
                if let dictationError = dictation.error {
                    DictationErrorBanner(error: dictationError) {
                        dictation.error = nil
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 18)
            .animation(.easeOut(duration: 0.16), value: isSubmitting)
            SheetProgressDivider(active: isSubmitting || dictation.isTranscribing)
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
            Toggle(isOn: $approvePlan) {
                Label("Approve plan first", systemImage: approvePlan ? "checkmark.circle.fill" : "circle")
                    .lineLimit(1)
            }
            .toggleStyle(ChipToggleStyle())
            .fixedSize()
            .help("Review the agent's plan on the board before it starts the work")
            modelChip
        }
        .controlSize(.large)
    }

    /// Voice dictation on the left, and its two ways in on the right: keep it as an idea, or start it.
    private var actions: some View {
        let workingStart = submissionStage?.isStart == true
        let workingSave = submissionStage?.isStart == false
        return HStack(spacing: 10) {
            VoiceDictationControl(dictation: dictation, isDisabled: isSubmitting || model.isCreating) {
                stopAndInsert()
            }
            Spacer(minLength: 0)
            if let stage = submissionStage, stage.isTranscribing {
                Button("Cancel") {
                    dictation.cancel()
                    editorFocusTrigger += 1
                }
                .buttonStyle(.glass)
                .fixedSize()
                .keyboardShortcut(.cancelAction)
                .help("Cancel transcription (Esc)")
            }
            if let stage = submissionStage, workingSave {
                HStack(spacing: 7) {
                    ActivitySpinner(color: ThemeStore.shared.current.accent)
                    Text(stage.buttonLabel)
                        .font(.zoomed(.body).weight(.medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel(stage.buttonLabel)
            } else if !workingStart {
                Button { submit(start: false) } label: {
                    Label("Save as Idea", systemImage: "lightbulb")
                        .font(.zoomed(.body).weight(.medium))
                        .padding(.horizontal, 2)
                }
                .buttonStyle(.glass)
                .fixedSize()
                .disabled(!canSubmit)
                .help(dictation.isRecording ? "Stop recording, insert text, and save as an idea" : "Keep it in Ideas without starting a session")
            }
            Button { submit(start: true) } label: {
                HStack(spacing: workingStart ? 7 : 6) {
                    if let stage = submissionStage, workingStart {
                        ActivitySpinner(color: ThemeStore.shared.current.accentForeground)
                        Text(stage.buttonLabel)
                            .font(.zoomed(.body).weight(.semibold))
                    } else {
                        Label("Start", systemImage: "play.fill")
                            .font(.zoomed(.body).weight(.semibold))
                        Text("⌘↩").font(.zoomed(.callout)).opacity(0.65)
                    }
                }
                .padding(.horizontal, 2)
            }
            .buttonStyle(StartButtonStyle(isWorking: workingStart))
            .fixedSize()
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSubmit)
            .help(workingStart
                ? (submissionStage?.buttonLabel ?? "")
                : (dictation.isRecording ? "Stop recording, insert text, and start a session (⌘↩)" : "Open a session on it now (⌘↩)"))
        }
        .lineLimit(1)
        .controlSize(.large)
    }

    /// Only binds Esc when nothing is in flight, so pressing Esc while recording or transcribing cancels that first.
    @ViewBuilder private var closeButton: some View {
        let blocksEscape = dictation.isActive || isSubmitting
        let button = Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.zoomed(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22 * Zoom.shared.scale, height: 22 * Zoom.shared.scale)
                .background(.quaternary.opacity(0.6), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(blocksEscape ? "Close" : "Close (Esc)")

        if blocksEscape {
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

    private var canSubmit: Bool {
        guard !isSubmitting, !model.isCreating, !dictation.isTranscribing else { return false }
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
                if merged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
        creatingStart = start
        let images = screenshots.map { NewTask.Image(base64: $0.data.base64EncodedString(), mimeType: $0.mimeType) }
        let task = NewTask(details: details, images: images, approvePlan: approvePlan, start: start, model: chosenModel, thinkingLevel: chosenLevel)
        Task {
            if await model.create(task) {
                dismiss()
            } else {
                creatingStart = nil
                editorFocusTrigger += 1
            }
        }
    }

    /// The pasted screenshots as thumbnails, each with a button to take it back out.
    private var screenshotStrip: some View {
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
        let selector = model ?? choices.defaults.model
        let option = choices.option(selector)
        let name = option?.shortName ?? selector?.split(separator: "/").last.map(String.init) ?? "Default model"
        guard let level = level ?? choices.defaults.thinkingLevel, option?.thinkingLevels.isEmpty == false else { return name }
        return "\(name) · \(ModelOption.levelLabel(level))"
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

/// The sheet's main button: solid accent color that dims only while unavailable (staying vivid
/// while actively transcribing or starting). Glass's prominent style fades whenever the window
/// isn't the active one, which made Start look disabled.
private struct StartButtonStyle: ButtonStyle {
    var isWorking = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let theme = ThemeStore.shared.current
        let active = isEnabled || isWorking
        return configuration.label
            .foregroundStyle(theme.accentForeground)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(theme.accent.opacity(configuration.isPressed && isEnabled ? 0.8 : 1), in: .capsule)
            .shadow(color: theme.accent.opacity(active ? 0.35 : 0), radius: 6, y: 2)
            .opacity(active ? 1 : 0.4)
            .contentShape(.capsule)
    }
}

/// Smooth, zoom-aware spinning ring that stays crisp and high-contrast on tinted buttons in both
/// light and dark mode. Driven by wall-clock time so it never stutters when its sibling label changes.
struct ActivitySpinner: View {
    var color: Color = .primary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var zoom: CGFloat { Zoom.shared.scale }

    var body: some View {
        let size = 13 * zoom
        let lineWidth = max(1.6, 1.8 * zoom)
        if reduceMotion {
            ZStack {
                Circle()
                    .stroke(color.opacity(0.24), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
            .frame(width: size, height: size)
        } else {
            TimelineView(.animation) { context in
                let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85 * 360
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.24), lineWidth: lineWidth)
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(angle))
                }
                .frame(width: size, height: size)
            }
        }
    }
}

/// Replaces the sheet's divider with a sleek animated accent sweep while transcription or task
/// creation is in flight, keeping the sheet visually alive with zero vertical layout shift.
private struct SheetProgressDivider: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let accent = ThemeStore.shared.current.accent
        ZStack {
            Divider()
            if active {
                if reduceMotion {
                    accent.opacity(0.65)
                        .frame(height: 2)
                } else {
                    TimelineView(.animation) { context in
                        let cycle = 1.35
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
                        let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                        GeometryReader { geo in
                            let barWidth = geo.size.width * 0.36
                            let travel = geo.size.width + barWidth
                            let offset = -barWidth + eased * travel
                            ZStack(alignment: .leading) {
                                accent.opacity(0.16)
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                accent.opacity(0),
                                                accent,
                                                accent.opacity(0),
                                            ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: barWidth, height: 2)
                                    .offset(x: offset)
                            }
                        }
                        .frame(height: 2)
                        .clipped()
                    }
                }
            }
        }
        .frame(height: 2)
        .animation(.easeInOut(duration: 0.2), value: active)
        .accessibilityHidden(true)
    }
}

/// Lets you pin a task's title yourself; once renamed here, relay stops auto-updating its title.
struct RenameTaskSheet: View {
    let card: TaskCard

    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var saving = false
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
                .onSubmit(save)
            Text("Once you set a title here, relay won't auto-rename this task.")
                .font(.zoomed(.caption))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(StartButtonStyle())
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
        saving = true
        Task {
            let ok = await model.renameTask(card.id, to: trimmed)
            saving = false
            if ok { dismiss() }
        }
    }
}
