import AppKit
import Observation

/// A failure from a user-triggered action, shown briefly until dismissed.
struct ActionErrorNotice: Identifiable, Equatable {
    let id = UUID()
    var message: String
}

/// Outcome of a sheet mutation: succeeded, ignored because already in flight, or failed with a message.
enum SubmitOutcome: Equatable {
    case succeeded
    case busy
    case failed(String)
}

/// A task just shipped, celebrated with a chime and confetti; each shipment starts a new burst.
struct Shipment: Identifiable, Equatable {
    let id = UUID()
}

/// A control waiting for the user to confirm it.
struct PendingAction: Identifiable {
    let id = UUID()
    var action: BoardAction
    var target: ActionTarget
    var confirm: Confirm
}

/// The board and everything the window does with it: streaming live updates from relay's server
/// (falling back to a timer on older servers), running a card's controls, and what the window shows
/// until the server's board catches up.
@MainActor @Observable
final class BoardModel {
    private(set) var board: Board?
    /// Why the latest refresh failed; `board` may still hold an older one.
    private(set) var failure: BoardError?
    private(set) var isRefreshing = false
    /// True while connected to the server's live SSE stream.
    private(set) var isLive = false
    var actionError: ActionErrorNotice?
    /// The task just shipped, while its confetti falls.
    var shipment: Shipment?
    var confirming: PendingAction? {
        didSet {
            if confirming == nil { flushPendingBoard() }
        }
    }
    /// The New Task sheet is up.
    var composing = false
    var editingDependencies: TaskCard?
    var editingIdea: TaskCard?
    var renamingTask: TaskCard?
    private(set) var modelChoices: ModelChoices?
    /// Handoffs outlive the details popover, including when a live board update moves the card.
    private(set) var modelChanges: [Int: String] = [:]
    /// Controls on their way to the server, as "<target> <action>".
    private var sending: Set<String> = []
    /// Requests the server took on that its board doesn't show yet, by PR card ref.
    private var started: [String: BoardAction] = [:]
    /// Task controls the server took on that its board doesn't show yet, by task id: their `running` text.
    private var startedTasks: [Int: String] = [:]
    /// Cards closed or deleted since the last refresh, by target key.
    private var removed: Set<String> = []

    let client = BoardClient(server: .fromEnvironment())
    /// Embedded libghostty terminal attached to relay's tmux session.
    let terminal = SessionsTerminalController()
    /// The sidebar's pick: which view the window shows.
    var section: SidebarItem? = .tasks
    private var streamLoop: Task<Void, Never>?
    private var pollLoop: Task<Void, Never>?
    private var pendingBoard: Board?
    private var streamRetrySeconds = 1
    private var refreshes = 0

    /// The lanes as the window shows them: the server's, with the requests and closes it hasn't caught up with.
    var lanes: [Lane] {
        (board?.lanes ?? []).map { lane in
            var lane = lane
            lane.cards = lane.cards.filter { !removed.contains(ActionTarget.pr($0.ref).key) }.map { card in started[card.ref].map(card.takingOn) ?? card }
            return lane
        }
    }

    /// The task columns as the window shows them, with what the server hasn't caught up with.
    var taskColumns: [TaskColumn] {
        (board?.tasks?.columns ?? []).map { column in
            var column = column
            column.cards = column.cards.filter { !removed.contains(ActionTarget.task($0.id).key) }.map { card in
                guard let running = modelChanges[card.id] ?? startedTasks[card.id] else { return card }
                var card = card
                card.running = running
                card.steps = []
                return card
            }
            return column
        }
    }

    /// Open sessions no task knows about, without the ones the window just closed or dismissed.
    var untrackedSessions: [UntrackedSession] {
        (board?.tasks?.untracked ?? []).filter { !removed.contains(ActionTarget.session($0.sessionFile).key) }
    }

    /// PR cards waiting on you, in the lanes that are.
    var prsWaitingOnYou: Int { lanes.filter(\.hot).reduce(0) { $0 + $1.cards.count } }

    /// Tasks waiting on you.
    var tasksWaitingOnYou: Int { taskColumns.reduce(0) { $0 + $1.cards.count { $0.turn.needsYou } } }

    /// Every task card the window shows, by id, for the task list's rows.
    var taskCards: [Int: TaskCard] {
        Dictionary(taskColumns.lazy.flatMap(\.cards).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Recently shipped tasks, newest first, for the collapsible Shipped section.
    var shippedTasks: [TaskCard] {
        taskColumns.first { $0.id == "done" }?.cards ?? []
    }

    /// The window came to the front: fetch fresh local state right away and make sure live streaming is up.
    func startedLooking() {
        if isLive {
            Task { await refreshLocal() }
        } else if pollLoop != nil {
            schedulePoll(after: .zero)
        } else {
            startStream()
        }
    }
    func start() {
        if streamLoop == nil && pollLoop == nil { startStream() }
        Task { await loadModelChoices() }
    }

    /// Forces a full refresh, including GitHub PR data.
    func refreshNow() {
        Task { await refresh(localOnly: false) }
        if !isLive && pollLoop == nil && streamLoop == nil { startStream() }
    }
    func isSending(_ action: BoardAction, on target: ActionTarget) -> Bool {
        sending.contains("\(target.key) \(action.action)")
    }

    func isSending(_ action: BoardAction, on card: Card) -> Bool {
        isSending(action, on: .pr(card.ref))
    }

    /// Runs a control, asking first when it changes something.
    func request(_ action: BoardAction, on target: ActionTarget) {
        if let confirm = action.confirm {
            confirming = PendingAction(action: action, target: target, confirm: confirm)
        } else {
            Task { await run(action, on: target) }
        }
    }

    func request(_ action: BoardAction, on card: Card) {
        request(action, on: .pr(card.ref))
    }

    func confirm(_ pending: PendingAction) {
        confirming = nil
        Task { await run(pending.action, on: pending.target) }
    }

    /// Sends the New Task sheet's task. If the sheet is dismissed before a failure arrives, surfaces it on the main window.
    func create(_ task: NewTask) async -> SubmitOutcome {
        let key = "new-task"
        guard !sending.contains(key) else { return .busy }
        sending.insert(key)
        defer { sending.remove(key) }
        do {
            let result = try await client.create(task)
            if result.ok {
                if !isLive { schedulePoll(after: .milliseconds(300)) }
                return .succeeded
            }
            return sheetFailure(result.message, sheetOpen: composing)
        } catch {
            return sheetFailure(errorMessage(for: error), sheetOpen: composing)
        }
    }

    var isCreating: Bool { sending.contains("new-task") }

    func changeDependency(on task: Int, prerequisite: Int, adding: Bool) async -> SubmitOutcome {
        do {
            let action = adding ? "add-dependency" : "remove-dependency"
            let result = try await client.perform(action, on: .task(task), prerequisite: prerequisite)
            if result.ok {
                if !isLive { refreshNow() }
                return .succeeded
            }
            return sheetFailure(result.message, sheetOpen: editingDependencies?.id == task)
        } catch {
            return sheetFailure(errorMessage(for: error), sheetOpen: editingDependencies?.id == task)
        }
    }

    func renameTask(_ id: Int, to title: String) async -> SubmitOutcome {
        do {
            let result = try await client.perform("rename", on: .task(id), title: title)
            if result.ok {
                if !isLive { refreshNow() }
                return .succeeded
            }
            return sheetFailure(result.message, sheetOpen: renamingTask?.id == id)
        } catch {
            return sheetFailure(errorMessage(for: error), sheetOpen: renamingTask?.id == id)
        }
    }

    func isEditingTask(_ id: Int) -> Bool {
        sending.contains("edit-task-\(id)")
    }

    /// Saves edits to a task (and optionally starts a session on it right away).
    func saveTaskEdit(_ edit: TaskEdit) async -> SubmitOutcome {
        let key = "edit-task-\(edit.task)"
        guard !sending.contains(key) else { return .busy }
        sending.insert(key)
        defer { sending.remove(key) }
        do {
            let result = try await client.editTask(edit)
            if result.ok {
                if edit.start {
                    startedTasks[edit.task] = "Starting…"
                }
                if !isLive { schedulePoll(after: .milliseconds(300)) }
                return .succeeded
            }
            return sheetFailure(result.message, sheetOpen: editingIdea?.id == edit.task)
        } catch {
            return sheetFailure(errorMessage(for: error), sheetOpen: editingIdea?.id == edit.task)
        }
    }

    func switchModel(_ id: Int, change: TaskModelChange) async {
        guard modelChanges[id] == nil else { return }
        actionError = nil
        modelChanges[id] = change.needsHandoff ? "Handing off…" : "Updating thinking…"
        defer { modelChanges[id] = nil }
        do {
            let result = try await client.switchModel(id, change: change)
            if !result.ok { actionError = ActionErrorNotice(message: result.message) }
            if !isLive { schedulePoll(after: .milliseconds(300)) }
        } catch {
            actionError = ActionErrorNotice(message: errorMessage(for: error))
        }
    }

    /// Quickly updates an idea's launch model and thinking level from its row without opening the full editor.
    func updateTaskModel(_ id: Int, model chosenModel: String?, thinkingLevel: String?) async {
        actionError = nil
        let edit = TaskEdit(
            task: id,
            model: .set(chosenModel),
            thinkingLevel: .set(thinkingLevel)
        )
        _ = await saveTaskEdit(edit)
    }

    private func sheetFailure(_ message: String, sheetOpen: Bool) -> SubmitOutcome {
        if !sheetOpen {
            actionError = ActionErrorNotice(message: message)
        }
        return .failed(message)
    }

    /// Asks omp which models it has each time the New Task sheet opens, so a provider added while
    /// the board stays open shows up. A failed fetch keeps the last list.
    func loadModelChoices() async {
        if let choices = try? await client.models() { modelChoices = choices }
    }

    /// Connects to the server's live SSE stream, reconnecting automatically on drops and falling back
    /// to polling if talking to an older relay without `/api/board/events`.
    private func startStream() {
        pollLoop?.cancel()
        pollLoop = nil
        streamLoop?.cancel()
        streamRetrySeconds = 1
        streamLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await client.streamBoards { [weak self] incoming in
                        await MainActor.run {
                            guard let self else { return }
                            self.isLive = true
                            self.streamRetrySeconds = 1
                            self.failure = nil
                            self.receive(incoming)
                        }
                    }
                    // Clean EOF or timeout: reconnect quickly.
                    if Task.isCancelled { return }
                    isLive = false
                    streamRetrySeconds = 1
                } catch BoardError.serverTooOld {
                    // Older server with no SSE endpoint: fall back to polling.
                    isLive = false
                    streamLoop = nil
                    schedulePoll(after: .zero)
                    return
                } catch let error as BoardError {
                    isLive = false
                    failure = error
                    streamRetrySeconds = error == .serverNotRunning ? min(streamRetrySeconds * 2, 5) : 15
                } catch {
                    if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
                    isLive = false
                    failure = .server(status: 0, message: error.localizedDescription)
                    streamRetrySeconds = min(streamRetrySeconds * 2, 5)
                }
                do { try await Task.sleep(for: .seconds(streamRetrySeconds)) } catch { return }
            }
        }
    }

    /// Fallback timer for older servers without live streaming, holding off while a control is being confirmed or sent.
    private func schedulePoll(after delay: Duration) {
        pollLoop?.cancel()
        pollLoop = Task { [weak self] in
            var wait = delay
            while true {
                do { try await Task.sleep(for: wait) } catch { return }
                guard let self else { return }
                if confirming != nil || !sending.isEmpty {
                    wait = .milliseconds(500)
                    continue
                }
                await refresh(localOnly: false)
                if Task.isCancelled { return }
                wait = nextRefresh
            }
        }
    }

    private var nextRefresh: Duration {
        switch failure {
        case .serverNotRunning?: .seconds(5)
        case .some: .seconds(15)
        case nil: .seconds(board?.refreshSeconds ?? 60)
        }
    }

    private func receive(_ incoming: Board) {
        if confirming != nil {
            pendingBoard = incoming
            return
        }
        apply(incoming)
    }

    private func flushPendingBoard() {
        guard confirming == nil, let pending = pendingBoard else { return }
        pendingBoard = nil
        apply(pending)
    }

    private func apply(_ incoming: Board) {
        board = incoming
        failure = nil
        started = [:]
        startedTasks = [:]
        removed = []
        if modelChoices == nil { Task { await loadModelChoices() } }
        let waiting = prsWaitingOnYou + tasksWaitingOnYou
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
    }

    /// Quick local-only refresh on window focus so state is current even right after sleep/wake.
    private func refreshLocal() async {
        guard confirming == nil else { return }
        if let fresh = try? await client.board(localOnly: true) {
            receive(fresh)
        }
    }

    private func refresh(localOnly: Bool) async {
        refreshes += 1
        let current = refreshes
        isRefreshing = true
        defer { if current == refreshes { isRefreshing = false } }
        do {
            let fresh = try await client.board(localOnly: localOnly)
            receive(fresh)
        } catch let error as BoardError {
            failure = error
        } catch {
            // A newer refresh replaced this one.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
            failure = .server(status: 0, message: error.localizedDescription)
        }
        let waiting = prsWaitingOnYou + tasksWaitingOnYou
        NSApp.dockTile.badgeLabel = waiting > 0 ? "\(waiting)" : nil
    }

    /// Switches the window to the embedded Sessions terminal and gives it keyboard focus.
    func showSessions() {
        section = .sessions
        terminal.setVisible(true)
    }

    private func run(_ action: BoardAction, on target: ActionTarget) async {
        let key = "\(target.key) \(action.action)"
        guard !sending.contains(key) else { return }
        sending.insert(key)
        actionError = nil
        defer { sending.remove(key) }
        do {
            // A board update may have arrived while confirming. Send the revision on the button we clicked.
            var plan = action.planRevision
            if plan == nil, action.action == "approve-plan", case .task(let id) = target {
                plan = taskColumns.lazy.flatMap(\.cards).first { $0.id == id }?.plan?.revision
            }
            let opensInline = ["open", "open-session", "resume", "send-back"].contains(action.action)
            let result = try await client.perform(
                action.action,
                on: target,
                plan: plan,
                focusTerminal: opensInline ? false : nil
            )
            let openedSession = result.ok && (result.openedSession || ["open", "open-session"].contains(action.action))
            if openedSession {
                showSessions()
            } else if !result.ok {
                actionError = ActionErrorNotice(message: result.message)
            }
            if result.ok, ["ship", "done"].contains(action.action), case .task = target {
                celebrate()
            }
            if result.ok, let running = action.running {
                switch target {
                case .pr(let ref): started[ref] = action
                case .task(let id): startedTasks[id] = running
                case .session: break
                }
            }
            if result.ok, ["close", "delete", "dismiss", "close-session", "ship", "done"].contains(action.action) { removed.insert(target.key) }
            // The session took a step on, a menu control moved the card (skipping its agent review) or
            // refreshed it, or the card was out of date (the PR merged, or its session is already on a
            // request): show what's true now. Task controls change whose move it is, or the task's column,
            // so they show soon too.
            if !isLive {
                let isTask = if case .pr = target { false } else { true }
                let movedCard = result.ok && ["skip-review", "require-review", "refresh"].contains(action.action)
                if (result.ok && (action.running != nil || isTask)) || movedCard || result.status == 409 { schedulePoll(after: .milliseconds(400)) }
            }
        } catch {
            report(error)
        }
    }

    /// Shipping is the last click of a task: make it feel like one. The card leaves at once (the
    /// next refresh shows it under Shipped), with a chime and confetti.
    private func celebrate() {
        shipment = Shipment()
        NSSound(named: "Hero")?.play()
    }

    private func report(_ error: any Error) {
        actionError = ActionErrorNotice(message: errorMessage(for: error))
    }

    private func errorMessage(for error: any Error) -> String {
        switch error {
        case BoardError.serverNotRunning: "Couldn't reach relay's server"
        case BoardError.noToken(let path): "Couldn't read relay's token at \(path)"
        default: error.localizedDescription
        }
    }
}
