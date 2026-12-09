import SwiftUI

/// Full task detail screen: turn status, Plan viewer + approval, Delivery review + Ship It / Not Yet,
/// one-tap jump into live Chat, linked PRs, dependencies, original prompt details, and history.
struct TaskDetailView: View {
    let taskID: Int
    var workspace: HostWorkspace
    let onSelectTask: (Int) -> Void

    @Environment(\.appTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var isRenaming = false
    @State private var isEditingDeps = false
    @State private var openingChat = false

    private var card: TaskCard? {
        workspace.taskCardsByID[taskID]
    }

    var body: some View {
        Group {
            if let card {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerCard(card)

                        if let session = card.session {
                            chatActionCard(card, session: session)
                        }

                        if let finish = card.finish, finish.awaiting {
                            deliveryCard(card, finish: finish)
                        }

                        if let plan = card.plan {
                            planCard(card, plan: plan)
                        }

                        if !card.steps.isEmpty && card.finish?.awaiting != true && card.plan?.awaiting != true {
                            stepsBar(card)
                        }

                        if !card.prs.isEmpty {
                            prsSection(card.prs)
                        }

                        if !card.unshippedWaitsOn.isEmpty || !card.unshippedBlocks.isEmpty {
                            dependenciesSection(card)
                        }

                        if let details = card.details, !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            detailsSection(details)
                        }

                        if let finish = card.finish, !finish.awaiting, let text = finish.text, !text.isEmpty {
                            sectionBox(title: "Delivery Summary", icon: "checkmark.seal.fill", iconColor: theme.green) {
                                MarkdownText(text: text)
                            }
                        }

                        if !card.history.isEmpty {
                            historySection(card.history)
                        }
                    }
                    .padding(16)
                }
                .background(theme.background.ignoresSafeArea())
                .navigationTitle(card.ref)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Rename…", systemImage: "pencil") { isRenaming = true }
                            Button("Dependencies…", systemImage: "link") { isEditingDeps = true }
                            Divider()
                            ForEach(card.menu, id: \.self) { item in
                                Button(role: item.confirm?.destructive == true ? .destructive : nil) {
                                    workspace.request(item, on: .task(card.id))
                                } label: {
                                    Label(item.label, systemImage: item.symbol)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .sheet(isPresented: $isRenaming) {
                    RenameTaskSheet(card: card, workspace: workspace)
                        .appTheme(theme)
                }
                .sheet(isPresented: $isEditingDeps) {
                    DependenciesSheet(card: card, workspace: workspace)
                        .appTheme(theme)
                }
            } else {
                ContentUnavailableView(
                    "Task not found",
                    systemImage: "checklist",
                    description: Text("This task may have been deleted or archived.")
                )
                .background(theme.background.ignoresSafeArea())
            }
        }
    }

    // MARK: - Sections

    private func headerCard(_ card: TaskCard) -> some View {
        let turnColor = theme.color(forTurn: card.turn.id)
        let hueColor = theme.taskHue(card.hue)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(card.ref)
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(hueColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(hueColor.opacity(0.16), in: Capsule())

                Text(card.stageLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.secondaryText)

                Spacer()

                HStack(spacing: 5) {
                    if card.turn.isWorking {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(turnColor)
                    } else {
                        Image(systemName: card.turn.symbol)
                            .font(.caption)
                    }
                    Text(card.turn.label)
                        .font(.caption.weight(.semibold))
                    if let since = card.turn.since {
                        Text("· \(since)")
                            .font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(turnColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(turnColor.opacity(0.14), in: Capsule())
            }

            Text(card.title)
                .font(.title3.bold())
                .foregroundStyle(theme.primaryText)

            if let reason = card.turn.reason, !reason.isEmpty {
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(card.turn.needsYou ? theme.orange : theme.secondaryText)
            }

            if let status = card.status {
                HStack(alignment: .top, spacing: 6) {
                    Text(status.text)
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                    Spacer(minLength: 4)
                    Text(status.auto ? "\(status.ago) · auto" : status.ago)
                        .font(.caption2)
                        .foregroundStyle(theme.tertiaryText)
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(theme.separator, lineWidth: 1)
        )
    }

    private func chatActionCard(_ card: TaskCard, session: TaskSession) -> some View {
        Button {
            Task {
                openingChat = true
                await workspace.openTaskChat(card)
                openingChat = false
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(theme.accent.opacity(0.16))
                        .frame(width: 38, height: 38)
                    if openingChat {
                        ProgressView().controlSize(.small).tint(theme.accent)
                    } else {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .foregroundStyle(theme.accent)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.state == .closed ? "Reopen & Open Chat" : "Open Agent Chat")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(session.state == .working ? theme.purple : (session.state == .open ? theme.green : theme.tertiaryText))
                            .frame(width: 7, height: 7)
                        Text(session.title)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(theme.tertiaryText)
            }
            .padding(14)
            .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.accent.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(openingChat)
    }

    private func deliveryCard(_ card: TaskCard, finish: Finish) -> some View {
        let shipAction = card.steps.first { $0.action == "ship" }
        let sendBackAction = card.steps.first { $0.action == "send-back" }

        return sectionBox(title: "Ready to Ship", icon: "gift.fill", iconColor: theme.green, borderColor: theme.green.opacity(0.45)) {
            VStack(alignment: .leading, spacing: 14) {
                if let text = finish.text, !text.isEmpty {
                    MarkdownText(text: text)
                } else {
                    Text("The agent marked this task finished.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                }

                HStack(spacing: 10) {
                    if let ship = shipAction {
                        let sending = workspace.isSending(ship, on: .task(card.id))
                        Button {
                            workspace.request(ship, on: .task(card.id))
                        } label: {
                            Label(sending ? "Shipping…" : "Ship It", systemImage: "paperplane.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.green)
                        .disabled(sending)
                    }

                    if let sendBack = sendBackAction {
                        let sending = workspace.isSending(sendBack, on: .task(card.id))
                        Button {
                            workspace.request(sendBack, on: .task(card.id))
                        } label: {
                            Text(sending ? "Opening…" : "Not Yet")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .disabled(sending)
                    }
                }
            }
        }
    }

    private func planCard(_ card: TaskCard, plan: Plan) -> some View {
        let approveAction = card.steps.first { $0.action == "approve-plan" }

        return sectionBox(
            title: plan.awaiting ? "Plan — Waiting for Approval" : (plan.approved ? "Approved Plan" : "Plan"),
            icon: plan.awaiting ? "doc.text.magnifyingglass" : "checkmark.seal.fill",
            iconColor: plan.awaiting ? theme.orange : theme.green,
            borderColor: plan.awaiting ? theme.orange.opacity(0.45) : theme.separator
        ) {
            VStack(alignment: .leading, spacing: 14) {
                MarkdownText(text: plan.text)

                if plan.awaiting, let approve = approveAction {
                    let sending = workspace.isSending(approve, on: .task(card.id))
                    Button {
                        workspace.request(approve, on: .task(card.id), plan: plan.revision)
                    } label: {
                        Label(sending ? "Approving…" : "Approve Plan", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.orange)
                    .disabled(sending)
                }
            }
        }
    }

    private func stepsBar(_ card: TaskCard) -> some View {
        HStack(spacing: 10) {
            ForEach(card.steps, id: \.self) { step in
                let sending = workspace.isSending(step, on: .task(card.id))
                Button {
                    workspace.request(step, on: .task(card.id))
                } label: {
                    Label(sending ? (step.running ?? "Working…") : step.label, systemImage: step.symbol)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(step.action == "bump" ? theme.amber : theme.accent)
                .disabled(sending)
            }
        }
    }

    private func prsSection(_ prs: [TaskPR]) -> some View {
        sectionBox(title: "Pull Requests", icon: "arrow.triangle.pull", iconColor: theme.blue) {
            VStack(spacing: 10) {
                ForEach(prs) { pr in
                    Button {
                        openURL(pr.url)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(pr.repoName)#\(pr.number)")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(theme.secondaryText)
                                Text(pr.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Text(pr.state)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.color(for: pr.tone))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(theme.color(for: pr.tone).opacity(0.14), in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func dependenciesSection(_ card: TaskCard) -> some View {
        sectionBox(title: "Dependencies", icon: "link", iconColor: theme.purple, trailingButton: ("Edit", { isEditingDeps = true })) {
            VStack(alignment: .leading, spacing: 10) {
                if !card.unshippedWaitsOn.isEmpty {
                    dependencyGroup("Waits on", tasks: card.unshippedWaitsOn)
                }
                if !card.unshippedBlocks.isEmpty {
                    dependencyGroup("Blocks", tasks: card.unshippedBlocks)
                }
            }
        }
    }

    private func dependencyGroup(_ label: String, tasks: [RelatedTask]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.secondaryText)
            ForEach(tasks) { related in
                Button {
                    onSelectTask(related.id)
                } label: {
                    HStack(spacing: 8) {
                        let color = theme.taskHue(related.hue ?? related.id)
                        Text(related.ref)
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(color.opacity(0.16), in: Capsule())
                        Text(related.title)
                            .font(.subheadline)
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(theme.tertiaryText)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func detailsSection(_ details: String) -> some View {
        sectionBox(title: "Details", icon: "text.alignleft", iconColor: theme.secondaryText) {
            MarkdownText(text: details)
        }
    }

    private func historySection(_ history: [HistoryItem]) -> some View {
        sectionBox(title: "Recent Activity", icon: "clock", iconColor: theme.secondaryText) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(history, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.text)
                            .font(.caption)
                            .foregroundStyle(theme.primaryText)
                        HStack(spacing: 6) {
                            Text(item.stage)
                                .font(.caption2.weight(.semibold))
                            Text("·")
                            Text(item.at, style: .relative)
                                .font(.caption2)
                            if item.auto {
                                Text("· auto")
                                    .font(.caption2)
                            }
                        }
                        .foregroundStyle(theme.tertiaryText)
                    }
                }
            }
        }
    }

    private func sectionBox<Content: View>(
        title: String,
        icon: String,
        iconColor: Color,
        borderColor: Color? = nil,
        trailingButton: (String, () -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                Spacer()
                if let (label, action) = trailingButton {
                    Button(label, action: action)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderColor ?? theme.separator, lineWidth: 1)
        )
    }
}
