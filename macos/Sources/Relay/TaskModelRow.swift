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

struct TaskModelRow: View {
    let id: Int
    let session: TaskSession
    @Environment(BoardModel.self) private var board
    @State private var current: TaskModelState?
    @State private var failure: String?
    @State private var picking = false
    @State private var draft: String?
    @State private var level: String?
    @State private var pending: TaskModelChange?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = board.modelChanges[id] {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Text("You can close this panel.").foregroundStyle(.secondary)
                }
            } else if let failure {
                HStack {
                    Text(failure).foregroundStyle(.secondary)
                    retry
                }
            } else if let current, let choices = board.modelChoices {
                HStack {
                    Label("Model", systemImage: "cpu").foregroundStyle(.secondary)
                    Button {
                        draft = current.model
                        level = current.thinkingLevel
                        pending = nil
                        picking = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(choices.sessionLabel(current.model, level: current.thinkingLevel)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.zoomed(.caption))
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(current.unavailable != nil)
                    .help("Change model or thinking level for this session")
                    .popover(isPresented: $picking) {
                        ModelPicker(choices: choices, model: $draft, level: $level, offersDefault: false) {
                            picking = false
                            if let option = choices.option(draft) {
                                pending = current.change(to: option, level: level)
                            }
                        }
                    }
                }
                if let reason = current.unavailable {
                    HStack {
                        Text(reason).foregroundStyle(.secondary)
                        retry
                    }
                } else if let pending {
                    TaskModelConfirmation(change: pending, choices: choices, closed: current.status == "closed") {
                        self.pending = nil
                    } apply: {
                        self.pending = nil
                        Task { await board.switchModel(id, change: pending) }
                    }
                }
            } else {
                ProgressView("Loading model…").controlSize(.small)
            }
        }
        .task(id: session) { await load() }
        .onChange(of: board.modelChanges[id]) { _, progress in
            if progress == nil { Task { await load() } }
        }
    }

    private var retry: some View {
        Button("Refresh") { Task { await load() } }.buttonStyle(.link)
    }

    private func load() async {
        guard board.modelChanges[id] == nil else { return }
        pending = nil
        failure = nil
        current = nil
        do {
            let state = try await board.client.taskModel(id)
            if board.modelChoices == nil { await board.loadModelChoices() }
            guard !Task.isCancelled else { return }
            if board.modelChoices?.models.isEmpty != false { failure = "No models available in omp." }
            current = state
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
