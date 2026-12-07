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
    @State private var browsingSidebar = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(selection: $model.section, browsingSidebar: $browsingSidebar, hasModalOverlay: hasModalOverlay)
                .navigationSplitViewColumnWidth(min: 190 * zoom, ideal: 215 * zoom, max: 280 * zoom)
        } detail: {
            BoardContent(selection: model.section ?? .tasks)
                // Centered under the board you're looking at, not the whole window with its sidebar.
                .overlay(alignment: .bottom) { ToastView() }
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
            if next != .sessions {
                browsingSidebar = false
            }
            model.terminal.setVisible(next == .sessions, focus: !hasModalOverlay && !browsingSidebar)
        }
        .onChange(of: hasModalOverlay) { _, presenting in
            guard model.section == .sessions else { return }
            if presenting {
                model.terminal.resignFocusIfNeeded()
            } else if !browsingSidebar {
                model.terminal.focus()
            }
        }
        // Tasks says what moved since you last looked away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.startedLooking()
            if model.section == .sessions && !hasModalOverlay && !browsingSidebar {
                model.terminal.focus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.stoppedLooking() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.stoppedLooking() }
    }

    private var hasModalOverlay: Bool {
        model.composing || model.editingDependencies != nil || model.renamingTask != nil || model.confirming != nil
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
    @Binding var browsingSidebar: Bool
    let hasModalOverlay: Bool
    @Environment(BoardModel.self) private var model
    @FocusState private var sidebarFocused: Bool
    @State private var typeQuery = ""
    @State private var lastTypeAt: Date = .distantPast

    private var openPRCount: Int {
        model.lanes.filter { $0.id != "merged" }.reduce(0) { $0 + $1.cards.count }
    }

    var body: some View {
        let theme = ThemeStore.shared.current
        Group {
            if theme.isCustom {
                themedList(theme: theme)
            } else {
                systemList
            }
        }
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
        .background(theme.isCustom ? theme.sidebarBackground : .clear, ignoresSafeAreaEdges: .all)
    }

    private var systemList: some View {
        List(selection: $selection) {
            Section {
                Label("Tasks", systemImage: "checklist")
                    .badge(model.tasksWaitingOnYou)
                    .tag(SidebarItem.tasks)
                Label("Sessions", systemImage: "terminal")
                    .tag(SidebarItem.sessions)
            }
            Section("Pull Requests") {
                Label("All Lanes", systemImage: "rectangle.grid.1x2")
                    .badge(openPRCount)
                    .tag(SidebarItem.all)
                ForEach(model.lanes) { lane in
                    Label {
                        Text(lane.title)
                    } icon: {
                        Image(systemName: lane.symbol).foregroundStyle(lane.tint)
                    }
                    .badge(lane.cards.count)
                    .tag(SidebarItem.lane(lane.id))
                }
            }
        }
    }

    /// Custom-themed sidebar using palette-matched selection pills instead of AppKit's
    /// unemphasized gray list selection (which loses focus whenever the terminal is active).
    private func themedList(theme: AppTheme) -> some View {
        let active = selection ?? .tasks
        let spacing = Zoom.shared.spacingScale
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2 * spacing) {
                    SidebarRow(
                        title: "Tasks",
                        symbol: "checklist",
                        badge: model.tasksWaitingOnYou,
                        isSelected: active == .tasks,
                        isFocused: sidebarFocused
                    ) { select(.tasks) }
                    .id(SidebarItem.tasks)

                    SidebarRow(
                        title: "Sessions",
                        symbol: "terminal",
                        isSelected: active == .sessions,
                        isFocused: sidebarFocused
                    ) {
                        browsingSidebar = false
                        model.showSessions()
                    }
                    .id(SidebarItem.sessions)

                    Text("Pull Requests")
                        .font(.zoomed(.subheadline).weight(.semibold))
                        .foregroundStyle(theme.sidebarSecondaryText)
                        .padding(.horizontal, 10 * spacing)
                        .padding(.top, 14 * spacing)
                        .padding(.bottom, 4 * spacing)

                    SidebarRow(
                        title: "All Lanes",
                        symbol: "rectangle.grid.1x2",
                        badge: openPRCount,
                        isSelected: active == .all,
                        isFocused: sidebarFocused
                    ) { select(.all) }
                    .id(SidebarItem.all)

                    ForEach(model.lanes) { lane in
                        let item = SidebarItem.lane(lane.id)
                        SidebarRow(
                            title: lane.title,
                            symbol: lane.symbol,
                            iconTint: lane.tint,
                            badge: lane.cards.count,
                            isSelected: active == item,
                            isFocused: sidebarFocused
                        ) { select(item) }
                        .id(item)
                    }
                }
                .padding(.horizontal, 10 * spacing)
                .padding(.vertical, 6 * spacing)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($sidebarFocused)
            .onChange(of: sidebarFocused) { _, focused in
                if focused {
                    if (selection ?? .tasks) == .sessions {
                        browsingSidebar = true
                    }
                } else if !hasModalOverlay && NSApp.isActive {
                    // Only clear sidebar-browsing when focus moves elsewhere inside the active window
                    // (e.g. clicking the terminal), not when switching apps or opening a modal sheet.
                    browsingSidebar = false
                }
            }
            .onChange(of: hasModalOverlay) { _, presenting in
                if !presenting && browsingSidebar {
                    sidebarFocused = true
                }
            }
            .onMoveCommand { moveSelection($0) }
            .onKeyPress(.return) {
                guard (selection ?? .tasks) == .sessions else { return .ignored }
                browsingSidebar = false
                model.showSessions()
                return .handled
            }
            .onKeyPress(phases: .down) { handleTypeSelect($0) }
            .onAppear {
                if let current = selection {
                    proxy.scrollTo(current)
                }
            }
            .onChange(of: selection) { _, next in
                guard let next else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(next)
                }
            }
        }
    }

    private var orderedRows: [(item: SidebarItem, title: String)] {
        [(.tasks, "Tasks"), (.sessions, "Sessions"), (.all, "All Lanes")]
            + model.lanes.map { (.lane($0.id), $0.title) }
    }

    private func select(_ item: SidebarItem) {
        browsingSidebar = false
        selection = item
        sidebarFocused = true
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let items = orderedRows.map(\.item)
        guard !items.isEmpty else { return }
        let current = selection ?? .tasks
        guard let index = items.firstIndex(of: current) else {
            browsingSidebar = true
            selection = items.first
            return
        }
        switch direction {
        case .up where index > 0:
            browsingSidebar = true
            selection = items[index - 1]
        case .down where index + 1 < items.count:
            browsingSidebar = true
            selection = items[index + 1]
        default:
            break
        }
    }

    private func handleTypeSelect(_ press: KeyPress) -> KeyPress.Result {
        let now = Date()
        let currentPrefix = now.timeIntervalSince(lastTypeAt) <= 0.8 ? typeQuery : ""
        guard press.modifiers.subtracting([.shift, .capsLock]).isEmpty,
              let ch = press.characters.first,
              ch.isLetter || ch.isNumber || (ch == " " && !currentPrefix.isEmpty)
        else { return .ignored }
        lastTypeAt = now
        typeQuery = currentPrefix + String(ch)
        let query = typeQuery.lowercased()
        if let match = orderedRows.first(where: { $0.title.lowercased().hasPrefix(query) }) {
            browsingSidebar = true
            selection = match.item
        }
        return .handled
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    var iconTint: Color? = nil
    var badge: Int = 0
    let isSelected: Bool
    let isFocused: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let theme = ThemeStore.shared.current
        let zoom = Zoom.shared.scale
        let spacing = Zoom.shared.spacingScale
        let iconColor = iconTint ?? (isSelected ? theme.accent : theme.primaryText)
        let cornerRadius = min(10, 8 * spacing)

        Button(action: action) {
            HStack(spacing: 8 * spacing) {
                Image(systemName: symbol)
                    .foregroundStyle(iconColor)
                    .frame(width: 20 * zoom, alignment: .center)

                Text(title)
                    .font(.zoomed(.body).weight(isSelected ? .medium : .regular))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if badge > 0 {
                    Text("\(badge)")
                        .font(.zoomed(.callout).monospacedDigit())
                        .foregroundStyle(isSelected ? theme.primaryText : theme.sidebarSecondaryText)
                }
            }
            .padding(.horizontal, 10 * spacing)
            .padding(.vertical, 6 * spacing)
            .background(
                isSelected ? theme.sidebarSelection : (hovering ? theme.hoverFill : .clear),
                in: .rect(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                if isSelected && isFocused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(theme.accent.opacity(0.85), lineWidth: 1.5)
                }
            }
            .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

/// What the server said about the last control, floating over the board for a few seconds.
private struct ToastView: View {
    @Environment(BoardModel.self) private var model

    var body: some View {
        ZStack {
            if let toast = model.toast {
                ToastPill(toast: toast) {
                    if model.toast?.id == toast.id { model.toast = nil }
                }
                .padding(.bottom, 26)
                // Rises out of the bottom edge with a little give, and settles away in place.
                .transition(.asymmetric(
                    insertion: .offset(y: 24).combined(with: .scale(scale: 0.92, anchor: .bottom)).combined(with: .opacity),
                    removal: .scale(scale: 0.96).combined(with: .opacity)
                ))
                .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.3), value: model.toast)
    }
}

/// One toast: its icon in a soft badge of its color, then the message, on a slightly tinted glass pill.
private struct ToastPill: View {
    let toast: Toast
    let dismiss: () -> Void
    @State private var hovering = false
    @State private var shown = false

    private var tint: Color { toast.failed ? .boardRed : .boardGreen }

    var body: some View {
        let zoom = Zoom.shared.scale
        HStack(spacing: 10 * zoom) {
            Image(systemName: toast.failed ? "exclamationmark.triangle.fill" : toast.symbol)
                .font(.zoomed(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, value: shown)
                .frame(width: 28 * zoom, height: 28 * zoom)
                .background(tint.opacity(0.16), in: .circle)
            Text(toast.message)
                .font(.zoomed(.callout))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 7 * zoom)
        .padding(.trailing, 18 * zoom)
        .padding(.vertical, 7 * zoom)
        .frame(maxWidth: 520 * zoom)
        .glassEffect(.regular.tint(tint.opacity(0.07)).interactive(), in: .capsule)
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .contentShape(.capsule)
        .onTapGesture(perform: dismiss)
        .onHover { hovering = $0 }
        .onAppear { shown = true }
        // Gone after a few seconds, but never from under the pointer: hovering holds it.
        .task(id: hovering) {
            guard !hovering else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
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
