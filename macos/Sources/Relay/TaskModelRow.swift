import SwiftUI

/// The session's actual selection, which may differ from its launch settings.
struct TaskModelState: Decodable, Sendable {
    let session: String
    let status: String
    let model: String
    let thinkingLevel: String?

    var unavailable: String? {
        switch status {
        case "idle", "closed": nil
        case "asking": "Answer the session's question first."
        default: "Wait for the session to finish before switching."
        }
    }

    func change(to option: ModelOption, level: String?) -> TaskModelChange? {
        let next = level.flatMap { option.thinkingLevels.contains($0) ? $0 : nil }
        if model == option.selector && (next == nil || next == thinkingLevel) { return nil }
        return TaskModelChange(session: session, fromModel: model, model: option.selector, thinkingLevel: next)
    }
}

struct TaskModelChange: Encodable, Sendable {
    let session: String
    let fromModel: String
    let model: String
    let thinkingLevel: String?
    var needsHandoff: Bool { fromModel != model }
}

extension TaskCard {
    var hasModelSession: Bool { !isIdea && session != nil && session?.onTask != false }

    func modelBadge(_ choices: ModelChoices?) -> String {
        if hasModelSession, let current = session?.model {
            return choices?.option(current)?.shortName ?? ModelChoices.fallbackSummary(model: current, level: nil) ?? current
        }
        if stage == "done" && model == nil { return "Unknown model" }
        if hasModelSession && model == nil { return "Check model" }
        return choices?.summary(model: model, level: thinkingLevel)
            ?? ModelChoices.fallbackSummary(model: model, level: thinkingLevel) ?? "Default model"
    }
}

/// Keep distinguishing variants like (Thinking) and any launch effort, but omit vendor credits.
private func compactLabel(_ label: String) -> String {
    guard let start = label.range(of: " (") else { return label }
    let suffix = label[start.lowerBound...]
    for vendor in [" (OpenAI)", " (Google)", " (Anthropic)"] where suffix.hasPrefix(vendor) {
        return String(label[..<start.lowerBound]) + suffix.dropFirst(vendor.count)
    }
    return label
}

/// One quiet control for launch settings and live sessions. The full session is read only on click.
struct TaskModelRow: View {
    let card: TaskCard
    @Environment(BoardModel.self) private var board
    @State private var hovering = false
    @State private var picking = false

    var body: some View {
        let label = card.modelBadge(board.modelChoices)
        let busy = board.modelChanges[card.id] != nil || board.isEditingTask(card.id)
        let shipped = card.stage == "done"
        let space = Zoom.shared.spacingScale
        Button { picking = true } label: {
            HStack(spacing: 3 * space) {
                if busy { ProgressView().controlSize(.mini) }
                Text(compactLabel(label)).lineLimit(1).truncationMode(.middle)
                if !shipped {
                    Image(systemName: "chevron.down").font(.zoomed(size: 8, weight: .medium))
                }
            }
            .font(.zoomed(.caption))
            .foregroundStyle(hovering || picking ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .padding(.vertical, 2 * space)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(shipped || busy)
        .onHover { hovering = $0 && !shipped && !busy }
        .help(shipped ? label : card.hasModelSession ? "\(label) — switch model or thinking level" : "\(label) — choose the model this task starts on")
        .accessibilityLabel("Model: \(label)")
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            TaskModelPopover(card: card) { picking = false }
                .relayTheme(.presented)
        }
    }
}

private struct TaskModelPopover: View {
    let card: TaskCard
    let close: () -> Void
    @Environment(BoardModel.self) private var board
    @State private var current: TaskModelState?
    @State private var failure: String?
    @State private var ready = false
    @State private var draft: String?
    @State private var level: String?
    @State private var pending: TaskModelChange?

    var body: some View {
        Group {
            if let failure {
                HStack {
                    Text(failure)
                    Button("Retry") { Task { await load() } }
                }.padding()
            } else if ready, let choices = board.modelChoices {
                if let pending {
                    TaskModelConfirmation(change: pending, choices: choices, closed: current?.status == "closed", cancel: close) {
                        close()
                        Task { await board.switchModel(card.id, change: pending) }
                    }
                    .padding(12)
                    .frame(width: 400 * Zoom.shared.scale)
                } else {
                    ModelPicker(choices: choices, model: $draft, level: $level, offersDefault: current == nil) {
                        if let current {
                            guard let option = choices.option(draft), let change = current.change(to: option, level: level) else {
                                close()
                                return
                            }
                            pending = change
                        } else {
                            close()
                        }
                    }
                }
            } else {
                ProgressView("Loading models…").controlSize(.small).padding()
            }
        }
        .task(id: card.hasModelSession) { await load() }
        .onDisappear {
            // A thinking-only launch choice doesn't trigger the picker's model callback.
            // Live sessions must always go through the explicit confirmation above.
            guard ready, current == nil, !card.hasModelSession,
                  draft != card.model || level != card.thinkingLevel else { return }
            Task { [draft, level] in await board.updateTaskModel(card.id, model: draft, thinkingLevel: level) }
        }
    }

    private func load() async {
        ready = false
        pending = nil
        failure = nil
        do {
            let state = card.hasModelSession ? try await board.client.taskModel(card.id) : nil
            guard !Task.isCancelled else { return }
            if let reason = state?.unavailable { failure = reason; return }
            if board.modelChoices == nil { await board.loadModelChoices() }
            guard !Task.isCancelled else { return }
            guard board.modelChoices?.models.isEmpty == false else { failure = "No models available in omp."; return }
            current = state
            draft = state?.model ?? card.model
            level = state == nil ? card.thinkingLevel : state?.thinkingLevel
            ready = true
        } catch BoardError.server(_, let message) {
            failure = message
        } catch {
            if !Task.isCancelled { failure = "Couldn't load the session model." }
        }
    }
}

private extension ModelChoices {
    func sessionLabel(_ selector: String, level: String?) -> String {
        let name = option(selector)?.shortName ?? selector
        guard let level, option(selector)?.thinkingLevels.isEmpty == false else { return name }
        return "\(name) · \(ModelOption.levelLabel(level))"
    }
}

struct TaskModelConfirmation: View {
    let change: TaskModelChange
    let choices: ModelChoices
    let closed: Bool
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if change.needsHandoff {
                Text(choices.sessionLabel(change.fromModel, level: nil)).foregroundStyle(.secondary)
            }
            Label(choices.sessionLabel(change.model, level: change.thinkingLevel), systemImage: "arrow.right")
                .fontWeight(.medium)
            if let option = choices.option(change.model) {
                Text(option.provider).font(.zoomed(.caption)).foregroundStyle(.secondary)
            }
            if closed { Text("Relay will reopen this session.") }
            Text(change.needsHandoff
                ? "The current model will summarize the conversation first. The new model takes your next message."
                : "Only the thinking level changes. No handoff needed.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button(change.needsHandoff ? "Hand Off & Switch" : "Apply Thinking Level", action: apply)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}
