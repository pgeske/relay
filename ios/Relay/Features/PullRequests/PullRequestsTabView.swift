import SwiftUI

/// Pull Requests tab: lanes in work order from Draft to Ready to merge (plus collapsible Merged),
/// with horizontal lane filter chips, rich PR cards, inline Fix CI, Markdown review/CI details,
/// one-tap jump into native Chat, and primary step buttons.
struct PullRequestsTabView: View {
    let model: AppModel
    var workspace: HostWorkspace

    @Environment(\.appTheme) private var theme
    @State private var selectedLaneID: String? = nil
    @State private var collapsedLanes: Set<String> = ["merged"]
    @State private var inspectingDetail: AgentDetail?

    private var openLanes: [Lane] {
        workspace.lanes.filter { $0.id != "merged" && !$0.cards.isEmpty }
    }

    private var mergedLane: Lane? {
        workspace.lanes.first { $0.id == "merged" && !$0.cards.isEmpty }
    }

    private var displayedLanes: [Lane] {
        if let selectedLaneID {
            return workspace.lanes.filter { $0.id == selectedLaneID && !$0.cards.isEmpty }
        }
        return workspace.lanes.filter { !$0.cards.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error = workspace.boardError {
                    ConnectionBanner(message: error, isLive: workspace.isBoardLive) {
                        Task { await workspace.refreshBoard(localOnly: false) }
                    }
                } else if let ghError = workspace.board?.error {
                    ConnectionBanner(message: "GitHub refresh failed: \(ghError)", isLive: workspace.isBoardLive) {
                        Task { await workspace.refreshBoard(localOnly: false) }
                    }
                }

                if workspace.board == nil && workspace.isRefreshingBoard {
                    VStack(spacing: 12) {
                        ProgressView().tint(theme.accent)
                        Text("Loading pull requests…")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 80)
                } else if openLanes.isEmpty && mergedLane == nil {
                    emptyState
                } else {
                    laneFilterChips

                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(displayedLanes) { lane in
                            laneSection(lane)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(theme.background.ignoresSafeArea())
        .refreshable {
            await workspace.refreshBoard(localOnly: false)
        }
        .navigationTitle("Pull Requests")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HostSwitcherButton(model: model, workspace: workspace)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await workspace.refreshBoard(localOnly: false) }
                } label: {
                    if workspace.isRefreshingBoard {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Refresh pull requests")

                Button {
                    model.isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(item: $inspectingDetail) { detail in
            AgentDetailSheet(detail: detail)
                .appTheme(theme)
        }
    }

    private var laneFilterChips: some View {
        let totalOpen = openLanes.reduce(0) { $0 + $1.cards.count }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                laneChip(id: nil, title: "All", count: totalOpen, tint: theme.accent)
                ForEach(openLanes) { lane in
                    laneChip(id: lane.id, title: lane.title, count: lane.cards.count, tint: laneTint(lane.id))
                }
                if let merged = mergedLane {
                    laneChip(id: merged.id, title: merged.title, count: merged.cards.count, tint: theme.green)
                }
            }
        }
    }

    private func laneChip(id: String?, title: String, count: Int, tint: Color) -> some View {
        let isSelected = selectedLaneID == id
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedLaneID = id
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text("\(count)")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(isSelected ? Color.white.opacity(0.22) : tint.opacity(0.16), in: Capsule())
            }
            .foregroundStyle(isSelected ? theme.accentForeground : theme.primaryText)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(isSelected ? tint : theme.elevatedSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : theme.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func laneSection(_ lane: Lane) -> some View {
        let isCollapsed = selectedLaneID == nil && collapsedLanes.contains(lane.id)
        let tint = laneTint(lane.id)

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                guard selectedLaneID == nil else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isCollapsed { collapsedLanes.remove(lane.id) }
                    else { collapsedLanes.insert(lane.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: lane.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                    Text(lane.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(theme.primaryText)
                    Text("\(lane.cards.count)")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(lane.hot ? .white : theme.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(lane.hot ? tint : theme.chipBackground, in: Capsule())
                    Spacer()
                    if selectedLaneID == nil {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(theme.tertiaryText)
                    }
                }
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                VStack(spacing: 12) {
                    ForEach(lane.cards) { card in
                        PRCardView(
                            card: card,
                            laneTint: tint,
                            workspace: workspace,
                            onInspectDetail: { inspectingDetail = $0 }
                        )
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 40))
                .foregroundStyle(theme.tertiaryText)
            Text("No pull requests")
                .font(.headline)
                .foregroundStyle(theme.primaryText)
            Text("Open pull requests on \(workspace.host.name) will appear here, sorted by what needs your attention.")
                .font(.subheadline)
                .foregroundStyle(theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    private func laneTint(_ id: String) -> Color {
        switch id {
        case "draft": theme.secondaryText
        case "agent-review": theme.blue
        case "changes-requested": theme.red
        case "human-review": theme.amber
        case "approved-blocked": theme.orange
        case "ready": theme.green
        case "merged": theme.purple
        default: theme.accent
        }
    }
}

// MARK: - PR Card

private struct PRCardView: View {
    let card: PRCard
    let laneTint: Color
    let workspace: HostWorkspace
    let onInspectDetail: (AgentDetail) -> Void

    @Environment(\.appTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var openingChat = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            headerRow

            Button {
                openURL(card.url)
            } label: {
                Text(card.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if !card.rows.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(card.rows, id: \.self) { row in
                        statusRow(row)
                    }
                }
            }

            if !card.notices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(card.notices, id: \.self) { notice in
                        noticeRow(notice)
                    }
                }
            }

            if card.session != nil || !card.steps.isEmpty || card.running != nil {
                Divider().overlay(theme.separator)

                VStack(spacing: 9) {
                    if let session = card.session {
                        sessionRow(session)
                    }
                    stepSlot
                }
            }
        }
        .padding(14)
        .padding(.leading, card.task == nil ? 0 : 4)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(theme.separator, lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            if let task = card.task {
                UnevenRoundedRectangle(
                    topLeadingRadius: 16,
                    bottomLeadingRadius: 16,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0
                )
                .fill(theme.taskHue(task.hue))
                .frame(width: 4)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text("\(card.repoName)#\(card.number)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.secondaryText)
                .lineLimit(1)

            if let ticket = card.ticket {
                Text(ticket)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.secondaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(theme.chipBackground, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            if let task = card.task {
                let color = theme.taskHue(task.hue)
                Text(task.ref)
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.16), in: Capsule())
            }

            Spacer(minLength: 4)

            Text(card.age.text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(card.age.tone == .muted ? theme.tertiaryText : theme.color(for: card.age.tone))

            Menu {
                Button("Open in Safari", systemImage: "safari") { openURL(card.url) }
                Button("Copy Link", systemImage: "link") {
                    UIPasteboard.general.string = card.url.absoluteString
                    workspace.onToast?("Copied PR link", false)
                }
                if card.session != nil {
                    Divider()
                    Button("Open Chat", systemImage: "bubble.left.and.bubble.right") {
                        Task { await workspace.openPRChat(card) }
                    }
                }
                ForEach(card.steps, id: \.self) { step in
                    Button(step.label, systemImage: step.symbol) {
                        workspace.request(step, on: .pr(card.ref))
                    }
                }
                ForEach(card.menu ?? [], id: \.self) { item in
                    Button(item.label, systemImage: item.symbol) {
                        workspace.request(item, on: .pr(card.ref))
                    }
                }
                if let close = card.close {
                    Divider()
                    Button(close.label, systemImage: "xmark.circle", role: .destructive) {
                        workspace.request(close, on: .pr(card.ref))
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func statusRow(_ row: CardRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(row.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(theme.tertiaryText)
                .frame(width: 72, alignment: .leading)

            if let items = row.items, !items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items, id: \.self) { item in
                        rowItemView(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    if row.running {
                        ProgressView().controlSize(.mini).tint(theme.color(for: row.tone))
                    }
                    if let action = row.action {
                        Button {
                            workspace.request(action, on: .pr(card.ref))
                        } label: {
                            HStack(spacing: 4) {
                                Text(row.value)
                                Image(systemName: action.symbol)
                                    .font(.caption2)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.color(for: row.tone))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(theme.color(for: row.tone).opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if let detail = row.detail {
                        Button {
                            onInspectDetail(detail)
                        } label: {
                            HStack(spacing: 4) {
                                Text(row.value)
                                Image(systemName: "doc.text")
                                    .font(.caption2)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.color(for: row.tone))
                        }
                        .buttonStyle(.plain)
                    } else if let link = row.link {
                        Button {
                            openURL(link)
                        } label: {
                            HStack(spacing: 4) {
                                Text(row.value)
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.color(for: row.tone))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(row.value)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.color(for: row.tone))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func rowItemView(_ item: RowItem) -> some View {
        let content = HStack(spacing: 5) {
            if item.done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(theme.green)
            }
            Text(item.text)
                .font(.caption.weight(.medium))
                .foregroundStyle(item.done ? theme.tertiaryText : theme.color(for: item.tone))
                .strikethrough(item.done)
            if let note = item.note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(theme.tertiaryText)
            }
            if item.link != nil {
                Image(systemName: "arrow.up.right")
                    .font(.caption2)
                    .foregroundStyle(theme.tertiaryText)
            }
        }
        return Group {
            if let link = item.link {
                Button { openURL(link) } label: { content }.buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    private func noticeRow(_ notice: CardNotice) -> some View {
        let tint = theme.color(for: notice.tone)
        let row = HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(tint)
            Text(notice.text)
                .font(.caption)
                .foregroundStyle(theme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            if notice.detail != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(theme.tertiaryText)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        return Group {
            if let detail = notice.detail {
                Button { onInspectDetail(detail) } label: { row }.buttonStyle(.plain)
            } else {
                row
            }
        }
    }

    private func sessionRow(_ session: PRSession) -> some View {
        Button {
            Task {
                openingChat = true
                await workspace.openPRChat(card)
                openingChat = false
            }
        } label: {
            HStack(spacing: 8) {
                if openingChat || session.state == .working {
                    ProgressView().controlSize(.mini).tint(theme.purple)
                } else {
                    Circle()
                        .fill(session.state == .open ? theme.green : theme.tertiaryText)
                        .frame(width: 7, height: 7)
                }
                Text(session.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                Spacer()
                Label(session.state == .closed ? "Reopen Chat" : "Chat", systemImage: "bubble.left.and.bubble.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(openingChat)
    }

    @ViewBuilder
    private var stepSlot: some View {
        if let running = card.running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(laneTint)
                Text(running)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(theme.chipBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if let step = card.steps.first {
            let sending = workspace.isSending(step, on: .pr(card.ref))
            let buttonTint = step.stalled == true ? theme.orange : laneTint
            Button {
                workspace.request(step, on: .pr(card.ref))
            } label: {
                HStack(spacing: 6) {
                    if sending {
                        ProgressView().controlSize(.small).tint(theme.accentForeground)
                    } else {
                        Image(systemName: step.symbol).font(.caption.weight(.bold))
                    }
                    Text(sending ? (step.running ?? "Sending…") : step.label)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(theme.accentForeground)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(buttonTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(sending)
        }
    }
}
