import AppKit
import SwiftUI

enum SidebarItem: Hashable {
    case tasks
    case sessions
    case all
    case lane(String)
}

struct BoardWindow: View {
    @Environment(BoardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(selection: $model.section)
                .navigationSplitViewColumnWidth(min: 190 * zoom, ideal: 215 * zoom, max: 280 * zoom)
        } detail: {
            BoardContent(selection: model.section ?? .tasks)
                // Only failures interrupt: successful actions already show up right where you clicked.
                .overlay(alignment: .topTrailing) { ActionErrorOverlay() }
        }
        // Text without a font of its own, like sidebar rows, follows the zoom too.
        .font(.zoomed(.body))
        .navigationTitle("Relay")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.composing = true } label: {
                    Label("New Task", systemImage: "plus")
                }
                .help("New task (⌘N)")
                .disabled(model.board?.tasks == nil)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.refreshNow() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate.byLayer, options: .repeat(.continuous), isActive: model.isRefreshing)
                }
                .help("Refresh the board (⌘R)")
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings (⌘,)")
            }
        }
        .sheet(isPresented: $model.composing) { NewTaskSheet().relayTheme(.presented) }
        .sheet(item: $model.editingDependencies) { DependencySheet(card: $0).relayTheme(.presented) }
        .sheet(item: $model.editingIdea) { EditIdeaSheet(card: $0).relayTheme(.presented) }
        .sheet(item: $model.renamingTask) { RenameTaskSheet(card: $0).relayTheme(.presented) }
        .overlay { ShipCelebration() }
        .alert(model.confirming?.confirm.title ?? "", isPresented: confirmingBinding, presenting: model.confirming) { pending in
            if pending.confirm.destructive {
                Button(pending.confirm.button, role: .destructive) { model.confirm(pending) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button(pending.confirm.button) { model.confirm(pending) }.keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            }
        } message: { pending in
            Text(pending.confirm.message)
        }
        .task {
            model.start()
            // The app may have come to the front before the window listened for it.
            if NSApp.isActive { model.startedLooking() }
        }
        // Keep the embedded terminal's rendering and focus aligned with the active view and modal sheets.
        .onChange(of: model.section) { _, next in
            model.terminal.setVisible(next == .sessions, focus: !hasModalOverlay)
        }
        .onChange(of: hasModalOverlay) { _, presenting in
            guard model.section == .sessions else { return }
            if presenting {
                model.terminal.resignFocusIfNeeded()
            } else {
                model.terminal.focus()
            }
        }
        // Refresh local state when returning to the window, and restore terminal focus if needed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.startedLooking()
            if model.section == .sessions && !hasModalOverlay {
                model.terminal.focus()
            }
        }
    }

    private var hasModalOverlay: Bool {
        model.composing || model.editingDependencies != nil || model.editingIdea != nil || model.renamingTask != nil || model.confirming != nil
    }

    private var subtitle: String {
        if model.section == .sessions {
            return model.terminal.title.isEmpty ? "Sessions" : model.terminal.title
        }
        return status
    }

    private var zoom: CGFloat { Zoom.shared.scale }

    private var confirmingBinding: Binding<Bool> {
        Binding(get: { model.confirming != nil }, set: { if !$0 { model.confirming = nil } })
    }

    /// When the board is from, and how it updates.
    private var status: String {
        if model.isLive {
            guard let updatedAt = model.board?.updatedAt else { return "Live · loading PRs…" }
            let time = updatedAt.formatted(date: .omitted, time: .shortened)
            return "Live · PRs updated \(time)"
        }
        guard let updatedAt = model.board?.updatedAt else { return model.isRefreshing ? "Loading…" : "" }
        let time = updatedAt.formatted(date: .omitted, time: .shortened)
        let cadence = model.board?.agentWorking == true ? "every \(model.board?.refreshSeconds ?? 10)s while an agent works" : "every minute"
        return "Updated \(time) · refreshes \(cadence)"
    }
}

private struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(BoardModel.self) private var model

    private var openPRCount: Int {
        model.lanes.filter { $0.id != "merged" }.reduce(0) { $0 + $1.cards.count }
    }

    var body: some View {
        let theme = ThemeStore.shared.current
        List(selection: $selection) {
            Section {
                sidebarLabel("Tasks", systemImage: "checklist", item: .tasks, theme: theme)
                    .badge(model.tasksWaitingOnYou)
                    .tag(SidebarItem.tasks)
                    .listRowBackground(selectionPill(for: .tasks, theme: theme))
                sidebarLabel("Sessions", systemImage: "terminal", item: .sessions, theme: theme)
                    .tag(SidebarItem.sessions)
                    .listRowBackground(selectionPill(for: .sessions, theme: theme))
            }
            Section("Pull Requests") {
                sidebarLabel("All Lanes", systemImage: "rectangle.grid.1x2", item: .all, theme: theme)
                    .badge(openPRCount)
                    .tag(SidebarItem.all)
                    .listRowBackground(selectionPill(for: .all, theme: theme))
                ForEach(model.lanes) { lane in
                    let item = SidebarItem.lane(lane.id)
                    Label {
                        Text(lane.title)
                    } icon: {
                        Image(systemName: lane.symbol).foregroundStyle(lane.tint)
                    }
                    .badge(lane.cards.count)
                    .tag(item)
                    .listRowBackground(selectionPill(for: item, theme: theme))
                }
            }
        }
        .scrollContentBackground(theme.isCustom ? .hidden : .automatic)
        .background(SidebarSelectionStyleBridge(suppressSystemHighlight: theme.isCustom))
        .background(theme.isCustom ? theme.sidebarBackground : .clear, ignoresSafeAreaEdges: .all)
        .safeAreaInset(edge: .bottom) {
            if model.tasksWaitingOnYou > 0 || model.prsWaitingOnYou > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    if model.tasksWaitingOnYou > 0 {
                        Label("\(model.tasksWaitingOnYou) task\(model.tasksWaitingOnYou == 1 ? "" : "s") need\(model.tasksWaitingOnYou == 1 ? "s" : "") you", systemImage: "bell.badge.fill")
                    }
                    if model.prsWaitingOnYou > 0 {
                        Label("\(model.prsWaitingOnYou) PR\(model.prsWaitingOnYou == 1 ? "" : "s") waiting on you", systemImage: "arrow.triangle.pull")
                    }
                }
                .font(.zoomed(.callout).weight(.medium))
                .foregroundStyle(theme.sidebarSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }
        }
    }

    @ViewBuilder
    private func sidebarLabel(_ title: String, systemImage: String, item: SidebarItem, theme: AppTheme) -> some View {
        if theme.isCustom && (selection ?? .tasks) == item {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(theme.accent)
            }
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    private func selectionPill(for item: SidebarItem, theme: AppTheme) -> SidebarSelectionPill? {
        guard theme.isCustom && (selection ?? .tasks) == item else { return nil }
        return SidebarSelectionPill(fill: theme.sidebarSelection)
    }
}

private struct SidebarSelectionPill: View {
    let fill: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(fill)
            .padding(.horizontal, 10)
    }
}

/// Suppresses AppKit's system NSTableView selection highlight on custom themes so our
/// palette-matched `.listRowBackground` pill draws cleanly without the gray unfocused
/// highlight showing through when focus moves to the embedded terminal.
private struct SidebarSelectionStyleBridge: NSViewRepresentable {
    let suppressSystemHighlight: Bool

    final class AnchorView: NSView {
        var onWindowAttach: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onWindowAttach?(self)
            }
        }
    }

    @MainActor
    final class Coordinator {
        var suppress = false
        private weak var observedTableView: NSTableView?
        private var originalStyle: NSTableView.SelectionHighlightStyle?
        private var observation: NSKeyValueObservation?

        func scheduleSync(from anchor: NSView, suppress: Bool? = nil) {
            if let suppress {
                self.suppress = suppress
            }
            DispatchQueue.main.async { [weak self, weak anchor] in
                guard let self, let anchor else { return }
                self.sync(from: anchor)
            }
        }

        func invalidate() {
            restoreAndStopObserving()
        }

        private func restoreAndStopObserving() {
            observation?.invalidate()
            observation = nil
            if let tv = observedTableView, let originalStyle {
                applyStyle(originalStyle, to: tv)
            }
            observedTableView = nil
            originalStyle = nil
        }

        private func sync(from anchor: NSView) {
            guard suppress else {
                // In System mode, restore once and stop observing so AppKit owns the highlight style.
                restoreAndStopObserving()
                return
            }
            guard let tv = findSidebarTableView(from: anchor) else { return }
            if observedTableView !== tv {
                restoreAndStopObserving()
                observedTableView = tv
                originalStyle = tv.selectionHighlightStyle
                observation = tv.observe(\.selectionHighlightStyle, options: [.new]) { [weak self] tableView, _ in
                    Task { @MainActor in
                        guard let self, self.suppress, self.observedTableView === tableView else { return }
                        self.applyStyle(.none, to: tableView)
                    }
                }
            }
            applyStyle(.none, to: tv)
        }

        private func applyStyle(_ target: NSTableView.SelectionHighlightStyle, to tv: NSTableView) {
            if tv.selectionHighlightStyle != target {
                tv.selectionHighlightStyle = target
            }
            tv.enumerateAvailableRowViews { rowView, _ in
                if rowView.selectionHighlightStyle != target {
                    rowView.selectionHighlightStyle = target
                    rowView.needsDisplay = true
                }
            }
        }

        private func findSidebarTableView(from anchor: NSView) -> NSTableView? {
            // Stay within the sidebar split-view column so we never touch tables in the detail pane.
            var root: NSView = anchor
            while let parent = root.superview, !(parent is NSSplitView) {
                root = parent
            }
            return findTableView(in: root)
        }

        private func findTableView(in view: NSView) -> NSTableView? {
            if let tv = view as? NSTableView { return tv }
            for sub in view.subviews {
                if let found = findTableView(in: sub) { return found }
            }
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isHidden = true
        let coordinator = context.coordinator
        coordinator.suppress = suppressSystemHighlight
        view.onWindowAttach = { [weak coordinator] anchor in
            coordinator?.scheduleSync(from: anchor)
        }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        context.coordinator.scheduleSync(from: nsView, suppress: suppressSystemHighlight)
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.onWindowAttach = nil
        coordinator.invalidate()
    }
}

/// The board, or why there isn't one.
private struct BoardContent: View {
    let selection: SidebarItem
    @Environment(BoardModel.self) private var model

    var body: some View {
        let theme = ThemeStore.shared.current
        let showingSessions = selection == .sessions
        ZStack {
            if !showingSessions {
                Group {
                    switch selection {
                    case .tasks, .sessions:
                        tasksContent
                    case .all, .lane:
                        pullRequestsContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.isCustom ? theme.canvasBackground : .clear, ignoresSafeAreaEdges: .all)
            }

            if model.terminal.hasStarted {
                SessionsTerminalView(terminal: model.terminal)
                    .opacity(showingSessions ? 1 : 0)
                    .allowsHitTesting(showingSessions)
                    .accessibilityHidden(!showingSessions)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if showingSessions {
                model.terminal.setVisible(true)
            }
        }
    }

    /// Tasks don't need GitHub: they show whenever relay's server answers.
    @ViewBuilder private var tasksContent: some View {
        if let overview = model.board?.tasks?.overview {
            VStack(spacing: 0) {
                if let failure = model.failure {
                    Banner(text: "\(failure.headline). Showing your tasks as they were.").padding([.horizontal, .top], 16)
                }
                OverviewView(overview: overview)
            }
        } else if let failure = model.failure {
            FailureView(failure: failure)
        } else if model.board != nil {
            ContentUnavailableView {
                Label("relay's server is older than this app", systemImage: "arrow.down.app")
            } description: {
                Text("Tasks need a newer relay. Update it with relay update.")
            }
        } else {
            ProgressView("Loading your tasks…")
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var pullRequestsContent: some View {
        if let board = model.board, !board.lanes.isEmpty {
            VStack(spacing: 0) {
                if let problem = staleBoardProblem(board) {
                    Banner(text: problem).padding([.horizontal, .top], 16)
                }
                lanesView
            }
        } else if let failure = model.failure {
            FailureView(failure: failure)
        } else if let error = model.board?.error {
            ContentUnavailableView {
                Label("Couldn't load the board from GitHub", systemImage: "exclamationmark.icloud")
            } description: {
                Text(error).textSelection(.enabled)
                Text("Relay tries again every minute.")
            } actions: {
                Button("Try Again") { model.refreshNow() }
            }
        } else {
            ProgressView("Loading your pull requests…")
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var lanesView: some View {
        let lanes = model.lanes
        if lanes.allSatisfy(\.cards.isEmpty) {
            ContentUnavailableView("No pull requests", systemImage: "arrow.triangle.pull", description: Text("Your open pull requests show up here, from draft to merged."))
        } else if case .lane(let id) = selection, let lane = lanes.first(where: { $0.id == id }) {
            LaneGridView(lane: lane)
        } else {
            LanesView(lanes: lanes)
        }
    }

    /// Why the board on screen may be out of date: the server's GitHub fetch failed, or the server stopped answering.
    private func staleBoardProblem(_ board: Board) -> String? {
        let from = board.updatedAt.map { " Showing the board from \($0.formatted(date: .omitted, time: .shortened))." } ?? ""
        if let failure = model.failure {
            return "\(failure.headline).\(from)"
        }
        if let error = board.error {
            return "Couldn't refresh from GitHub: \(error).\(from)"
        }
        return nil
    }
}

private struct Banner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.zoomed(.callout))
            .foregroundStyle(Color.boardOrange)
            .lineLimit(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.boardOrange.opacity(0.12), in: .rect(cornerRadius: 12))
    }
}

extension BoardError {
    var headline: String {
        switch self {
        case .serverNotRunning: "relay's server isn't running"
        case .noToken: "Can't read relay's token"
        case .unauthorized: "relay's server didn't accept this app's token"
        case .serverTooOld: "relay's server is older than this app"
        case .server(_, let message): "relay's server had a problem: \(message)"
        }
    }
}

/// No board to show, and what to do about it.
private struct FailureView: View {
    let failure: BoardError
    @Environment(BoardModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label(failure.headline, systemImage: symbol)
        } description: {
            Text(explanation)
            if let command {
                CommandLine(command: command).padding(.top, 6)
            }
        } actions: {
            Button("Try Again") { model.refreshNow() }
                .buttonStyle(.glass)
                .controlSize(.large)
        }
    }

    private var symbol: String {
        switch failure {
        case .serverNotRunning: "server.rack"
        case .noToken, .unauthorized: "lock.shield"
        case .serverTooOld: "arrow.down.app"
        case .server: "exclamationmark.triangle"
        }
    }

    private var explanation: String {
        switch failure {
        case .serverNotRunning:
            "The board comes from relay's server on port \(model.client.server.port). Start it in the background, and it starts at every login:"
        case .noToken(let path):
            "Relay signs in to relay's server with the token at \(path), which the server creates when it first runs. Start it with:"
        case .unauthorized:
            "The token at \(model.client.server.tokenPath) doesn't match the server's. Restart the server so it reads the current one:"
        case .serverTooOld:
            "This version of relay has no board for the app. Update it:"
        case .server:
            "Relay tries again shortly."
        }
    }

    private var command: String? {
        switch failure {
        case .serverNotRunning, .noToken, .unauthorized: "relay server install"
        case .serverTooOld: "relay update"
        case .server: nil
        }
    }
}

/// A command to run in a terminal, with a button that copies it.
private struct CommandLine: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Text(command).font(.zoomed(.body).monospaced()).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Brief, theme-matched error banner for failed actions, tucked into the top-trailing corner so it
/// never shifts layout or covers the terminal prompt.
private struct ActionErrorOverlay: View {
    @Environment(BoardModel.self) private var model

    var body: some View {
        let space = Zoom.shared.spacingScale
        ZStack {
            if let notice = model.actionError {
                ActionErrorBanner(notice: notice) {
                    if model.actionError?.id == notice.id { model.actionError = nil }
                }
                .padding(.top, 12 * space)
                .padding(.trailing, 16 * space)
                .transition(.offset(y: -8).combined(with: .opacity))
                .id(notice.id)
            }
        }
        .animation(.snappy(duration: 0.22), value: model.actionError)
    }
}

private struct ActionErrorBanner: View {
    let notice: ActionErrorNotice
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var hoveringClose = false

    var body: some View {
        let theme = ThemeStore.shared.current
        let zoom = Zoom.shared.scale
        let space = Zoom.shared.spacingScale
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isLight = colorScheme == .light

        HStack(alignment: .top, spacing: 8 * space) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.zoomed(size: 12, weight: .semibold))
                .foregroundStyle(Color.boardRed)
                .padding(.top, 2 * zoom)
            Text(notice.message)
                .font(.zoomed(.callout))
                .foregroundStyle(theme.primaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.zoomed(size: 9, weight: .bold))
                    .foregroundStyle(hoveringClose ? theme.primaryText : theme.secondaryText)
                    .frame(width: 18 * zoom, height: 18 * zoom)
                    .background(hoveringClose ? theme.hoverFill : .clear, in: .rect(cornerRadius: 4, style: .continuous))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .help("Dismiss")
        }
        .padding(.leading, 12 * space)
        .padding(.trailing, 8 * space)
        .padding(.vertical, 8 * space)
        .background {
            shape.fill(theme.cardBackground)
                .overlay(shape.fill(Color.boardRed.opacity(theme.isCustom ? 0.12 : 0.08)))
        }
        .overlay {
            shape.strokeBorder(Color.boardRed.opacity(0.32), lineWidth: 1)
        }
        .shadow(color: .black.opacity(isLight ? 0.08 : 0.18), radius: 10, y: 4)
        .onHover { hovering = $0 }
        .frame(maxWidth: 420 * zoom, alignment: .trailing)
        // Auto-dismisses after a few seconds, but pauses while hovered so you can read or copy it.
        .task(id: hovering) {
            guard !hovering else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            dismiss()
        }
    }
}

/// Confetti over the whole window for a task just shipped, unless you asked macOS to reduce motion.
private struct ShipCelebration: View {
    @Environment(BoardModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let shipment = model.shipment, !reduceMotion {
            ConfettiBurst()
                .id(shipment.id)
                .task(id: shipment.id) {
                    try? await Task.sleep(for: .seconds(ConfettiBurst.duration))
                    if model.shipment?.id == shipment.id { model.shipment = nil }
                }
        }
    }
}
