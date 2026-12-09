import SwiftUI

private enum TaskFilter: Hashable {
    case all
    case needsYou
    case toBump
}

/// Primary Tasks tab: calm, Reminders-style agent-driven to-do list grouped by workstreams,
/// with Needs You / To Bump filters, untracked sessions strip, Shipped section, and quick actions.
struct TasksTabView: View {
    let model: AppModel
    var workspace: HostWorkspace

    @Environment(\.appTheme) private var theme
    @State private var filter: TaskFilter = .all
    @State private var collapsedWorkstreams: Set<String> = []
    @State private var showShipped = false
    @State private var showUntracked = false
    @State private var renamingTask: TaskCard?
    @State private var editingDepsFor: TaskCard?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error = workspace.boardError {
                    ConnectionBanner(message: error, isLive: workspace.isBoardLive) {
                        Task { await workspace.refreshBoard(localOnly: false) }
                    }
                }

                if workspace.board == nil && workspace.isRefreshingBoard {
                    loadingState
                } else if let overview = workspace.overview {
                    tasksBody(overview: overview)
                } else if !workspace.taskColumns.isEmpty {
                    fallbackColumnsBody
                } else if workspace.boardError == nil {
                    emptyState
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(theme.background.ignoresSafeArea())
        .refreshable {
            await workspace.refreshBoard(localOnly: false)
        }
        .navigationTitle("Tasks")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HostSwitcherButton(model: model, workspace: workspace)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.isShowingNewTask = true
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                }
                .disabled(workspace.board?.tasks == nil && workspace.serverTooOldForBoard)
                .accessibilityLabel("New Task")

                Button {
                    model.isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(item: $renamingTask) { card in
            RenameTaskSheet(card: card, workspace: workspace)
                .appTheme(theme)
        }
        .sheet(item: $editingDepsFor) { card in
            DependenciesSheet(card: card, workspace: workspace)
                .appTheme(theme)
        }
    }

    // MARK: - Main Content

    @ViewBuilder
    private func tasksBody(overview: Overview) -> some View {
        let cards = workspace.taskCardsByID
        let shipped = workspace.shippedTasks
        let untracked = workspace.untrackedSessions

        if workspace.taskColumns.allSatisfy(\.cards.isEmpty) && untracked.isEmpty {
            emptyState
        } else {
            let paths = workstreamPaths(in: overview.workstreams)
            let needsYouCards = orderedNeedsYou(overview: overview, cards: cards)
            let toBumpCards = (overview.toBump ?? []).compactMap { cards[$0] }
            let openCount = openTaskCount(in: overview.workstreams, cards: cards)
            let activeFilter = effectiveFilter(needsYou: needsYouCards.count, toBump: toBumpCards.count)

            if !untracked.isEmpty {
                UntrackedSessionsStrip(
                    sessions: untracked,
                    expanded: $showUntracked,
                    workspace: workspace
                )
            }

            if !needsYouCards.isEmpty || !toBumpCards.isEmpty {
                filterBar(
                    selection: Binding(get: { activeFilter }, set: { filter = $0 }),
                    allCount: openCount,
                    needsYouCount: needsYouCards.count,
                    toBumpCount: toBumpCards.count
                )
            }

            switch activeFilter {
            case .all:
                if openCount == 0 {
                    allCaughtUpCard
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(overview.workstreams) { workstream in
                            workstreamSection(workstream, cards: cards)
                        }
                    }
                }
            case .needsYou:
                taskGroupCard(needsYouCards, paths: paths)
            case .toBump:
                taskGroupCard(toBumpCards, paths: paths)
            }

            if activeFilter == .all {
                Button {
                    model.isShowingNewTask = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(theme.accent)
                        Text("New Task")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.secondaryText)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(theme.elevatedSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(theme.separator.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    )
                }
                .buttonStyle(.plain)
            }

            if !shipped.isEmpty {
                shippedSection(shipped)
            }
        }
    }

    @ViewBuilder
    private var fallbackColumnsBody: some View {
        let open = workspace.taskColumns.filter { $0.id != "done" }.flatMap(\.cards)
        if !open.isEmpty {
            taskGroupCard(open, paths: [:])
        }
        if !workspace.shippedTasks.isEmpty {
            shippedSection(workspace.shippedTasks)
        }
    }

    private func filterBar(
        selection: Binding<TaskFilter>,
        allCount: Int,
        needsYouCount: Int,
        toBumpCount: Int
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill("All", count: allCount, tint: theme.accent, isSelected: selection.wrappedValue == .all) {
                    selection.wrappedValue = .all
                }
                if needsYouCount > 0 {
                    filterPill("Needs you", count: needsYouCount, tint: theme.orange, isSelected: selection.wrappedValue == .needsYou) {
                        selection.wrappedValue = .needsYou
                    }
                }
                if toBumpCount > 0 {
                    filterPill("To bump", count: toBumpCount, tint: theme.amber, isSelected: selection.wrappedValue == .toBump) {
                        selection.wrappedValue = .toBump
                    }
                }
            }
        }
    }

    private func filterPill(_ title: String, count: Int, tint: Color, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text("\(count)")
                    .font(.caption.bold().monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.white.opacity(0.22) : tint.opacity(0.16),
                        in: Capsule()
                    )
            }
            .foregroundStyle(isSelected ? theme.accentForeground : theme.primaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSelected ? tint : theme.elevatedSurface, in: Capsule())
            .overlay(
                Capsule().strokeBorder(isSelected ? Color.clear : theme.separator, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func workstreamSection(_ workstream: Workstream, cards: [Int: TaskCard]) -> some View {
        let ownCards = workstream.taskIds.compactMap { cards[$0] }
        let nonEmptyParts = workstream.parts.compactMap { part -> (WorkstreamPart, [TaskCard])? in
            let partCards = part.taskIds.compactMap { cards[$0] }
            return partCards.isEmpty ? nil : (part, partCards)
        }
        let total = ownCards.count + nonEmptyParts.reduce(0) { $0 + $1.1.count }

        if total > 0 {
            let key = workstream.id.isEmpty ? "__ungrouped__" : workstream.id
            let isCollapsed = collapsedWorkstreams.contains(key)

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isCollapsed { collapsedWorkstreams.remove(key) }
                        else { collapsedWorkstreams.insert(key) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(theme.tertiaryText)
                            .frame(width: 14)

                        Text(workstream.name.isEmpty ? "Other Tasks" : workstream.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(theme.primaryText)

                        if workstream.needsYou > 0 {
                            Text("\(workstream.needsYou)")
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(theme.orange, in: Capsule())
                        }

                        Spacer()

                        Text("\(total)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.tertiaryText)
                    }
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isCollapsed {
                    if let summary = workstream.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .padding(.horizontal, 4)
                    }

                    if !ownCards.isEmpty {
                        taskGroupCard(ownCards, paths: [:])
                    }

                    ForEach(nonEmptyParts, id: \.0.id) { part, partCards in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(part.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.secondaryText)
                                .padding(.leading, 8)
                                .padding(.top, 4)
                            taskGroupCard(partCards, paths: [:])
                        }
                    }
                }
            }
        }
    }

    private func taskGroupCard(_ cards: [TaskCard], paths: [Int: String]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                TaskRowView(
                    card: card,
                    contextPath: paths[card.id],
                    workspace: workspace,
                    onOpenDetail: {
                        model.tasksPath.append(.detail(card.id))
                    },
                    onRename: { renamingTask = card },
                    onEditDependencies: { editingDepsFor = card }
                )
                if index < cards.count - 1 {
                    Divider()
                        .overlay(theme.separator.opacity(0.6))
                        .padding(.leading, 44)
                }
            }
        }
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(theme.separator, lineWidth: 1)
        )
    }

    private func shippedSection(_ shipped: [TaskCard]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showShipped.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showShipped ? "chevron.down" : "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(theme.tertiaryText)
                        .frame(width: 14)
                    Text("Shipped")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.secondaryText)
                    Text("\(shipped.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.tertiaryText)
                    Spacer()
                }
                .padding(.horizontal, 4)
                .padding(.top, 4)
            }
            .buttonStyle(.plain)

            if showShipped {
                taskGroupCard(shipped, paths: [:])
                    .opacity(0.85)
            }
        }
    }

    private var allCaughtUpCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title2)
                .foregroundStyle(theme.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("All caught up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                Text("No open tasks on \(workspace.host.name) right now.")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer()
        }
        .padding(16)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "checklist")
                .font(.system(size: 42))
                .foregroundStyle(theme.tertiaryText)
            Text("No tasks yet")
                .font(.headline)
                .foregroundStyle(theme.primaryText)
            Text("Start a task here and an agent on \(workspace.host.name) will pick it up, keep you posted, and hand it back to ship.")
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button {
                model.isShowingNewTask = true
            } label: {
                Label("New Task", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(theme.accent)
            Text("Connecting to \(workspace.host.name)…")
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    // MARK: - Helpers

    private func effectiveFilter(needsYou: Int, toBump: Int) -> TaskFilter {
        switch filter {
        case .all: .all
        case .needsYou: needsYou > 0 ? .needsYou : .all
        case .toBump: toBump > 0 ? .toBump : .all
        }
    }

    private func orderedNeedsYou(overview: Overview, cards: [Int: TaskCard]) -> [TaskCard] {
        var seen: Set<Int> = []
        var result: [TaskCard] = []
        for item in overview.upNext {
            if let card = cards[item.id], seen.insert(card.id).inserted {
                result.append(card)
            }
        }
        for column in workspace.taskColumns where column.id != "done" {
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

// MARK: - Task Row

private struct TaskRowView: View {
    let card: TaskCard
    let contextPath: String?
    let workspace: HostWorkspace
    let onOpenDetail: () -> Void
    let onRename: () -> Void
    let onEditDependencies: () -> Void

    @Environment(\.appTheme) private var theme

    private var turnColor: Color {
        theme.color(forTurn: card.turn.id)
    }

    private var primaryStep: BoardAction? {
        card.steps.first
    }

    private var needsReviewSheet: Bool {
        (card.plan?.awaiting == true) || (card.finish?.awaiting == true)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            turnIcon
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                if let contextPath {
                    Text(contextPath)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.tertiaryText)
                }

                Text(card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(card.stage == "done" ? theme.secondaryText : theme.primaryText)
                    .lineLimit(2)

                if let subtitle = subtitleText, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(card.turn.needsYou ? theme.orange : theme.secondaryText)
                        .lineLimit(2)
                }

                if !card.prs.isEmpty || !card.unshippedWaitsOn.isEmpty || card.turn.since != nil {
                    HStack(spacing: 8) {
                        if let since = card.turn.since {
                            Text(since)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.tertiaryText)
                        }
                        if !card.prs.isEmpty {
                            Label("\(card.prs.count) PR\(card.prs.count == 1 ? "" : "s")", systemImage: "arrow.triangle.pull")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(theme.secondaryText)
                        }
                        if !card.unshippedWaitsOn.isEmpty {
                            Label("Waits on \(card.unshippedWaitsOn.count)", systemImage: "link")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(theme.tertiaryText)
                        }
                    }
                    .padding(.top, 1)
                }
            }

            Spacer(minLength: 4)

            trailingControl
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenDetail()
        }
        .contextMenu {
            if card.session != nil {
                Button {
                    Task { await workspace.openTaskChat(card) }
                } label: {
                    Label("Open Chat", systemImage: "bubble.left.and.bubble.right")
                }
            }
            Button {
                onOpenDetail()
            } label: {
                Label("Task Details", systemImage: "info.circle")
            }
            Divider()
            Button {
                onRename()
            } label: {
                Label("Rename…", systemImage: "pencil")
            }
            Button {
                onEditDependencies()
            } label: {
                Label("Dependencies…", systemImage: "link")
            }
            Divider()
            ForEach(card.menu, id: \.self) { item in
                Button(role: item.confirm?.destructive == true ? .destructive : nil) {
                    workspace.request(item, on: .task(card.id))
                } label: {
                    Label(item.label, systemImage: item.symbol)
                }
            }
        }
    }

    @ViewBuilder
    private var turnIcon: some View {
        if card.turn.isWorking || card.running != nil {
            ProgressView()
                .controlSize(.small)
                .tint(theme.purple)
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: card.turn.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(turnColor)
                .frame(width: 20, height: 20)
        }
    }

    private var subtitleText: String? {
        if let running = card.running { return running }
        if let brief = card.brief, !brief.isEmpty { return brief }
        if let reason = card.turn.reason, !reason.isEmpty { return reason }
        return card.status?.text
    }

    @ViewBuilder
    private var trailingControl: some View {
        if let running = card.running {
            Text(running)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.purple)
                .padding(.top, 2)
        } else if needsReviewSheet {
            Button {
                onOpenDetail()
            } label: {
                Text(card.plan?.awaiting == true ? "Review Plan" : "Review")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accentForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.orange, in: Capsule())
            }
            .buttonStyle(.plain)
        } else if let step = primaryStep {
            let sending = workspace.isSending(step, on: .task(card.id))
            Button {
                workspace.request(step, on: .task(card.id))
            } label: {
                if sending {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                } else {
                    Text(step.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(step.action == "bump" ? .black : theme.accentForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(stepTint(for: step.action), in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .disabled(sending)
        } else if card.session != nil {
            Button {
                Task { await workspace.openTaskChat(card) }
            } label: {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 30, height: 30)
                    .background(theme.chipBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open chat for \(card.title)")
        }
    }

    private func stepTint(for action: String) -> Color {
        switch action {
        case "bump": theme.amber
        case "start", "resume": theme.accent
        case "ship": theme.green
        default: theme.orange
        }
    }
}

// MARK: - Untracked Sessions Strip

private struct UntrackedSessionsStrip: View {
    let sessions: [UntrackedSession]
    @Binding var expanded: Bool
    let workspace: HostWorkspace

    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.blue)
                    Text("\(sessions.count) untracked session\(sessions.count == 1 ? "" : "s")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.bold())
                        .foregroundStyle(theme.tertiaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(theme.separator)
                ForEach(sessions) { session in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(1)
                            if let folder = session.folder {
                                Text(folder)
                                    .font(.caption2)
                                    .foregroundStyle(theme.tertiaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button("Chat") {
                            Task { await workspace.openUntrackedChat(session) }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Track") {
                            workspace.request(session.track, on: .session(session.sessionFile))
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(theme.accent)
                        .controlSize(.small)

                        Menu {
                            Button(session.dismiss.label, systemImage: "eye.slash") {
                                workspace.request(session.dismiss, on: .session(session.sessionFile))
                            }
                            if let close = session.close {
                                Button(close.label, systemImage: "xmark.circle", role: .destructive) {
                                    workspace.request(close, on: .session(session.sessionFile))
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(theme.secondaryText)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.separator, lineWidth: 1))
    }
}

// MARK: - Shared Connection Banner

struct ConnectionBanner: View {
    let message: String
    let isLive: Bool
    let onRetry: () -> Void

    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(theme.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(theme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry", action: onRetry)
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(12)
        .background(theme.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.orange.opacity(0.35), lineWidth: 1)
        )
    }
}
