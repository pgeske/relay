import Foundation
import Observation
import UIKit

/// A board action waiting for user confirmation before sending to the server.
struct PendingBoardAction: Identifiable {
    let id = UUID()
    let action: BoardAction
    let target: ActionTarget
    let confirm: ActionConfirm
    let plan: String?
}

/// Live state for the ONE currently active host: its Tasks & PR board (via SSE),
/// its open omp sessions, its available models, and actions on its cards.
///
/// Switching hosts in `AppModel` tears down this workspace and starts a fresh one
/// for the newly selected host — tasks, PRs, and sessions are never mixed across hosts.
@MainActor
@Observable
final class HostWorkspace {
    let host: Host
    let api: APIClient

    // MARK: - Board State
    private(set) var board: Board?
    private(set) var boardError: String?
    private(set) var isBoardLive = false
    private(set) var isRefreshingBoard = false
    private(set) var serverTooOldForBoard = false

    // MARK: - Sessions State
    private(set) var sessions: [Session] = []
    private(set) var sessionsError: String?
    private(set) var isLoadingSessions = false
    private(set) var isCreatingSession = false

    // MARK: - Models
    private(set) var modelChoices: ModelChoices?

    // MARK: - Optimistic UI overlays
    private var sending: Set<String> = []
    private var startedPRs: [String: BoardAction] = [:]
    private var startedTasks: [Int: String] = [:]
    private var removed: Set<String> = []

    /// Incremented whenever a task is shipped so views can trigger celebration feedback.
    private(set) var shipCount = 0

    /// Action awaiting confirmation alert.
    var confirming: PendingBoardAction? {
        didSet {
            if confirming == nil { flushPendingBoard() }
        }
    }

    /// Callbacks back into `AppModel` for global toasts and navigating straight into Chat.
    var onToast: ((String, Bool) -> Void)?
    var onOpenChat: ((Session) -> Void)?

    private var boardStreamTask: Task<Void, Never>?
    private var sessionsPollTask: Task<Void, Never>?
    private var pendingBoard: Board?
    private var started = false

    init(host: Host) {
        self.host = host
        self.api = APIClient(host: host)
    }

    // MARK: - Derived Views (with optimistic state applied)

    var lanes: [Lane] {
        (board?.lanes ?? []).map { lane in
            var copy = lane
            copy.cards = lane.cards
                .filter { !removed.contains(ActionTarget.pr($0.ref).key) }
                .map { card in startedPRs[card.ref].map(card.takingOn) ?? card }
            return copy
        }
    }

    var taskColumns: [TaskColumn] {
        (board?.tasks?.columns ?? []).map { column in
            var copy = column
            copy.cards = column.cards
                .filter { !removed.contains(ActionTarget.task($0.id).key) }
                .map { card in
                    guard let running = startedTasks[card.id] else { return card }
                    var updated = card
                    updated.running = running
                    updated.steps = []
                    return updated
                }
            return copy
        }
    }

    var untrackedSessions: [UntrackedSession] {
        (board?.tasks?.untracked ?? []).filter { !removed.contains(ActionTarget.session($0.sessionFile).key) }
    }

    var taskCardsByID: [Int: TaskCard] {
        Dictionary(taskColumns.lazy.flatMap(\.cards).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var shippedTasks: [TaskCard] {
        taskColumns.first { $0.id == "done" }?.cards ?? []
    }

    var overview: Overview? {
        board?.tasks?.overview
    }

    var tasksWaitingOnYou: Int {
        taskColumns.filter { $0.id != "done" }.reduce(0) { $0 + $1.cards.count { $0.turn.needsYou } }
    }

    var prsWaitingOnYou: Int {
        lanes.filter(\.hot).reduce(0) { $0 + $1.cards.count }
    }

    var activeSessionsBadge: Int {
        sessions.count { $0.status == .working || $0.unread }
    }

    var isConnected: Bool {
        isBoardLive || (sessionsError == nil && (!sessions.isEmpty || board != nil))
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        startBoardStream()
        startSessionsPolling()
        Task { await loadModelsIfNeeded() }
    }

    func stop() {
        started = false
        onToast = nil
        onOpenChat = nil
        boardStreamTask?.cancel()
        boardStreamTask = nil
        sessionsPollTask?.cancel()
        sessionsPollTask = nil
        isBoardLive = false
    }

    func foregrounded() {
        guard started else { return }
        Task {
            await refreshSessions()
            await refreshBoard(localOnly: true)
        }
        if boardStreamTask == nil || boardStreamTask?.isCancelled == true {
            startBoardStream()
        }
    }

    // MARK: - Board Streaming & Refresh

    private func startBoardStream() {
        boardStreamTask?.cancel()
        boardStreamTask = Task { [weak self] in
            var retrySeconds = 1
            while let self, !Task.isCancelled {
                // Seed initial snapshot quickly so the UI fills immediately.
                if self.board == nil {
                    await self.refreshBoard(localOnly: true)
                }
                do {
                    let client = BoardSSEClient(api: self.api)
                    for try await snapshot in client.boards() {
                        retrySeconds = 1
                        self.isBoardLive = true
                        self.boardError = nil
                        self.serverTooOldForBoard = false
                        self.receiveBoard(snapshot)
                    }
                    self.isBoardLive = false
                } catch is CancellationError {
                    break
                } catch {
                    self.isBoardLive = false
                    if let apiError = error as? APIError, apiError.statusCode == 404 || apiError.statusCode == 403 {
                        self.serverTooOldForBoard = apiError.statusCode == 404
                        self.boardError = apiError.statusCode == 403
                            ? "Board access denied on \(self.host.name). Update relay (`relay update`) and connect via a LAN/Tailscale IP, `.local`, or `.ts.net` address."
                            : "Update relay on \(self.host.name) (`relay update`) to enable Tasks and PRs."
                        // Slow retry in case the user updates relay on the host.
                        try? await Task.sleep(for: .seconds(15))
                        continue
                    }
                    if (error as? URLError)?.code != .timedOut {
                        self.boardError = APIError.describe(error)
                    }
                }
                try? await Task.sleep(for: .seconds(retrySeconds))
                retrySeconds = min(retrySeconds * 2, 15)
            }
        }
    }

    func refreshBoard(localOnly: Bool = false) async {
        isRefreshingBoard = true
        defer { isRefreshingBoard = false }
        do {
            let snapshot = try await api.fetchBoard(localOnly: localOnly)
            boardError = nil
            serverTooOldForBoard = false
            receiveBoard(snapshot)
        } catch is CancellationError {
            return
        } catch {
            if let apiError = error as? APIError, apiError.statusCode == 403 || apiError.statusCode == 404 {
                serverTooOldForBoard = apiError.statusCode == 404
                boardError = "Update relay on \(host.name) (`relay update`) so the phone can access Tasks and PRs."
            } else {
                boardError = APIError.describe(error)
            }
        }
    }

    private func receiveBoard(_ snapshot: Board) {
        if confirming != nil {
            pendingBoard = snapshot
            return
        }
        applyBoard(snapshot)
    }

    private func flushPendingBoard() {
        guard let pending = pendingBoard else { return }
        pendingBoard = nil
        applyBoard(pending)
    }

    private func applyBoard(_ snapshot: Board) {
        board = snapshot
        startedPRs.removeAll()
        startedTasks.removeAll()
        removed.removeAll()
    }

    // MARK: - Sessions Polling

    private func startSessionsPolling() {
        sessionsPollTask?.cancel()
        sessionsPollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshSessions()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func refreshSessions() async {
        if sessions.isEmpty { isLoadingSessions = true }
        defer { isLoadingSessions = false }
        do {
            let fetched = try await api.fetchSessions()
            sessions = fetched
            sessionsError = nil
        } catch is CancellationError {
            return
        } catch {
            sessionsError = APIError.describe(error)
        }
    }

    func loadModelsIfNeeded() async {
        guard modelChoices == nil else { return }
        modelChoices = try? await api.fetchModelChoices()
    }

    // MARK: - Board & Task Actions

    func isSending(_ action: BoardAction, on target: ActionTarget) -> Bool {
        sending.contains("\(target.key) \(action.action)")
    }

    func request(_ action: BoardAction, on target: ActionTarget, plan: String? = nil) {
        if let confirm = action.confirm {
            confirming = PendingBoardAction(action: action, target: target, confirm: confirm, plan: plan)
        } else {
            Task { await execute(action, on: target, plan: plan) }
        }
    }

    func confirmPending(_ pending: PendingBoardAction) {
        confirming = nil
        Task { await execute(pending.action, on: pending.target, plan: pending.plan) }
    }

    func execute(_ action: BoardAction, on target: ActionTarget, plan: String? = nil) async {
        let key = "\(target.key) \(action.action)"
        guard sending.insert(key).inserted else { return }
        defer { sending.remove(key) }

        do {
            let result = try await api.performBoardAction(action.action, on: target, plan: plan, focusTerminal: false)
            if result.ok {
                if action.action == "ship" || action.action == "done" {
                    shipCount += 1
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } else {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                applyOptimisticSuccess(action: action, target: target)
                if !result.silent {
                    onToast?(result.message, false)
                }
                if result.openedSession, let paneId = result.paneId {
                    await openChat(paneId: paneId)
                }
                await refreshBoard(localOnly: true)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                onToast?(result.message, true)
            }
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            onToast?(APIError.describe(error), true)
        }
    }

    func renameTask(_ id: Int, to title: String) async -> Bool {
        do {
            let result = try await api.performBoardAction("rename", on: .task(id), title: title, focusTerminal: false)
            onToast?(result.message, !result.ok)
            if result.ok { await refreshBoard(localOnly: true) }
            return result.ok
        } catch {
            onToast?(APIError.describe(error), true)
            return false
        }
    }

    func changeDependency(taskID: Int, prerequisite: Int, add: Bool) async -> Bool {
        let actionName = add ? "add-dependency" : "remove-dependency"
        do {
            let result = try await api.performBoardAction(actionName, on: .task(taskID), prerequisite: prerequisite, focusTerminal: false)
            onToast?(result.message, !result.ok)
            if result.ok { await refreshBoard(localOnly: true) }
            return result.ok
        } catch {
            onToast?(APIError.describe(error), true)
            return false
        }
    }

    func createTask(_ payload: NewTaskPayload, openChatWhenStarted: Bool = false) async -> Bool {
        do {
            let result = try await api.createTask(payload)
            if result.ok {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onToast?(result.message, false)
                await refreshBoard(localOnly: true)
                if openChatWhenStarted, let paneId = result.paneId {
                    await openChat(paneId: paneId)
                }
                return true
            } else {
                onToast?(result.message, true)
                return false
            }
        } catch {
            onToast?(APIError.describe(error), true)
            return false
        }
    }

    private func applyOptimisticSuccess(action: BoardAction, target: ActionTarget) {
        switch target {
        case .pr(let ref):
            if action.action == "close" {
                removed.insert(target.key)
            } else if action.running != nil {
                startedPRs[ref] = action
            }
        case .task(let id):
            if action.action == "delete" {
                removed.insert(target.key)
            } else if let running = action.running {
                startedTasks[id] = running
            }
        case .session:
            if action.action == "dismiss" || action.action == "close-session" {
                removed.insert(target.key)
            }
        }
    }

    // MARK: - Opening Sessions in Native Chat

    /// Opens a live session directly in Chat, or reopens a closed task/PR session first.
    func openTaskChat(_ card: TaskCard) async {
        if let paneId = card.session?.paneId {
            await openChat(paneId: paneId)
            return
        }
        guard let openAction = card.session?.open else { return }
        await execute(openAction, on: .task(card.id))
    }

    func openPRChat(_ card: PRCard) async {
        if let paneId = card.session?.paneId {
            await openChat(paneId: paneId)
            return
        }
        guard let openAction = card.session?.open else { return }
        await execute(openAction, on: .pr(card.ref))
    }

    func openUntrackedChat(_ session: UntrackedSession) async {
        if let paneId = session.paneId {
            await openChat(paneId: paneId)
            return
        }
        await execute(session.open, on: .session(session.sessionFile))
    }

    func openChat(paneId: String) async {
        if let existing = sessions.first(where: { $0.id == paneId }) {
            onOpenChat?(existing)
            return
        }
        await refreshSessions()
        if let fresh = sessions.first(where: { $0.id == paneId }) {
            onOpenChat?(fresh)
        } else {
            onToast?("Couldn't find that live session yet — try again in a moment.", true)
        }
    }

    func createSession(cwd: String? = nil) async {
        guard !isCreatingSession else { return }
        isCreatingSession = true
        defer { isCreatingSession = false }
        do {
            let created = try await api.createSession(cwd: cwd)
            sessions.insert(created, at: 0)
            onOpenChat?(created)
        } catch {
            onToast?(APIError.describe(error), true)
        }
    }

    func closeSession(_ session: Session) async {
        do {
            try await api.deleteSession(id: session.id)
            sessions.removeAll { $0.id == session.id }
            onToast?("Closed \"\(session.displayTitle)\"", false)
        } catch {
            onToast?(APIError.describe(error), true)
        }
    }
}
