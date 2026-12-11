import AppKit
import Combine
import Darwin
import GhosttyTerminal
import Observation
import SwiftUI

/// Hosts Relay's embedded libghostty terminal, attached to Relay's tmux session.
///
/// Created lazily the first time the user opens Sessions (or clicks a task/PR session) and kept
/// mounted across sidebar switches with rendering paused while hidden, so jumping back into a
/// session is instant and preserves scrollback.
@MainActor @Observable
final class SessionsTerminalController {
    private(set) var hasStarted = false
    private(set) var isDisconnected = false
    private(set) var terminalState: TerminalViewState?
    /// Incremented on each reconnect so SwiftUI builds a fresh surface view.
    private(set) var generation = 0
    /// Live title reported by Ghostty (reflects tmux's active window title).
    private(set) var title = ""
    /// Destination URL under the pointer while holding Cmd over a link.
    private(set) var hoveredLink: String?

    private var titleObservation: AnyObject?
    private var rawHoveredLink: String?
    private var hoverExpandTask: Task<Void, Never>?
    private weak var terminalView: RelayTerminalView?
    /// Ensures a live terminal session exists and toggles rendering + keyboard focus for visibility.
    func setVisible(_ visible: Bool, focus: Bool = true) {
        if visible {
            if !hasStarted || terminalState == nil {
                start()
            }
            terminalState?.isSurfaceVisible = true
            if focus && !isDisconnected {
                terminalState?.requestFocus()
            }
        } else {
            terminalState?.isSurfaceVisible = false
            clearHoveredLink()
            resignFocusIfNeeded()
        }
    }

    func focus() {
        guard !isDisconnected else { return }
        terminalState?.requestFocus()
    }

    func resignFocusIfNeeded() {
        guard let view = terminalState?.attachedPlatformView,
              let window = view.window,
              window.firstResponder === view
        else { return }
        window.makeFirstResponder(nil)
    }

    func reconnect() {
        start()
        terminalState?.isSurfaceVisible = true
        terminalState?.requestFocus()
    }

    private func start() {
        let controller = RelayGhosttyConfig.makeController()
        let state = TerminalViewState(controller: controller)
        state.configuration = RelayTerminalCommand.surfaceOptions()
        state.isSurfaceVisible = true
        state.makePlatformView = { [weak self, weak state] in
            let view = RelayTerminalView(frame: .zero)
            self?.terminalView = view
            view.onClearHoverLink = { [weak self] in
                self?.clearHoveredLink()
            }
            view.onCommandClickFallback = { [weak self, weak state] surfacePoint, scale in
                guard let self, let state, self.terminalState === state else { return }
                self.openWrappedContinuationLink(at: surfacePoint, scale: scale, in: state)
            }
            return view
        }
        state.onHoverLink = { [weak self, weak state] urlString in
            guard let self, let state, self.terminalState === state else { return }
            self.handleHoverLink(urlString)
        }
        state.onOpenURL = { [weak self, weak state] urlString, kind in
            guard let self, let state, self.terminalState === state else { return false }
            self.terminalView?.didOpenURLDuringClick = true
            let resolved = self.resolveActivatedURL(urlString, kind: kind, in: state)
            return Self.openExternalURL(resolved)
        }
        state.onClose = { [weak self, weak state] _ in
            Task { @MainActor [weak self, weak state] in
                guard let self, let state, self.terminalState === state else { return }
                self.isDisconnected = true
                self.title = ""
                self.clearHoveredLink()
            }
        }
        titleObservation = state.$title.sink { [weak self, weak state] next in
            Task { @MainActor [weak self, weak state] in
                guard let self, let state, self.terminalState === state else { return }
                self.title = next
            }
        }

        clearHoveredLink()
        terminalState = state
        hasStarted = true
        isDisconnected = false
        generation += 1
    }

    private func clearHoveredLink() {
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        rawHoveredLink = nil
        hoveredLink = nil
        terminalView?.isHoveringLink = false
    }

    private func handleHoverLink(_ urlString: String?) {
        let normalized = urlString.flatMap { $0.isEmpty ? nil : $0 }
        guard normalized != rawHoveredLink else { return }

        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        rawHoveredLink = normalized

        guard let normalized else {
            hoveredLink = nil
            terminalView?.isHoveringLink = false
            return
        }

        hoveredLink = normalized
        terminalView?.isHoveringLink = true

        // Expand hard-wrapped plain-text URLs asynchronously so the preview pill shows the
        // complete destination without stalling pointer movement.
        guard normalized.hasPrefix("http://") || normalized.hasPrefix("https://") else { return }
        hoverExpandTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) {
                TmuxPaneCapture.captureActivePane()
            }.value
            guard !Task.isCancelled, let self, self.rawHoveredLink == normalized, let snapshot else { return }
            let expanded = WrappedURLExpander.expand(fragment: normalized, in: snapshot)
            if expanded != normalized {
                self.hoveredLink = expanded
            }
        }
    }

    private func resolveActivatedURL(
        _ urlString: String,
        kind: TerminalOpenURLKind,
        in state: TerminalViewState,
    ) -> String {
        // Explicit OSC 8 hyperlinks already carry the complete URI across wrapped lines.
        guard kind != .osc8,
              urlString.hasPrefix("http://") || urlString.hasPrefix("https://"),
              let snapshot = TmuxPaneCapture.captureActivePane()
        else { return urlString }

        let clickedCell: (row: Int, column: Int)? = {
            guard let click = terminalView?.lastCommandClickPoint,
                  let cell = state.surface?.viewportCell(at: click.point, scale: click.scale)
            else { return nil }
            return (cell.row, cell.column)
        }()
        return WrappedURLExpander.expand(fragment: urlString, in: snapshot, preferredViewportCell: clickedCell)
    }

    private func openWrappedContinuationLink(
        at surfacePoint: CGPoint,
        scale: CGFloat,
        in state: TerminalViewState,
    ) {
        guard let cell = state.surface?.viewportCell(at: surfacePoint, scale: scale),
              let snapshot = TmuxPaneCapture.captureActivePane() else { return }
        if let resolved = WrappedURLExpander.url(atViewportRow: cell.row, column: cell.column, in: snapshot) {
            _ = Self.openExternalURL(resolved)
            return
        }

        // A styled label can outlive tmux's bounded hyperlink table. Only consult the clicked
        // pane's conversation after both native activation and plain URL detection missed.
        guard let paneID = snapshot.ompPaneID,
              let coord = snapshot.paneCoordinate(forViewportRow: cell.row, column: cell.column) else { return }
        let line = snapshot.lines[coord.row]
        Task { [weak self, weak state] in
            let url = await Task.detached(priority: .userInitiated) {
                TmuxPaneCapture.recoverLink(paneID: paneID, row: coord.row - snapshot.scrollOffset,
                                            column: coord.column, expectedLine: line)
            }.value
            guard let self, let state, self.terminalState === state, let url else { return }
            _ = Self.openExternalURL(url)
        }
    }

    private static func openExternalURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme)
        else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// The Sessions detail view: the live libghostty terminal, or a reconnect prompt if detached.
struct SessionsTerminalView: View {
    let terminal: SessionsTerminalController

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let state = terminal.terminalState, !terminal.isDisconnected {
                TerminalSurfaceContainer(state: state)
                    .id(terminal.generation)
                if let hoveredLink = terminal.hoveredLink {
                    TerminalLinkPreviewPill(url: hoveredLink)
                        .padding(10)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            } else {
                ContentUnavailableView {
                    Label("Terminal detached", systemImage: "terminal")
                } description: {
                    Text("Your agent sessions keep running in relay's background tmux server.")
                } actions: {
                    Button("Reconnect") { terminal.reconnect() }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TerminalSurfaceContainer: View {
    @ObservedObject var state: TerminalViewState

    var body: some View {
        TerminalSurfaceView(context: state)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(state.backgroundColor), ignoresSafeAreaEdges: .all)
    }
}

private struct TerminalLinkPreviewPill: View {
    let url: String

    var body: some View {
        Text(url)
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
            .frame(maxWidth: 680, alignment: .leading)
    }
}

// MARK: - Command & Environment

enum RelayTerminalCommand {
    static func surfaceOptions() -> TerminalSurfaceOptions {
        let env = ProcessInfo.processInfo.environment
        let shell = loginShell(from: env)
        let relayBinary = resolveRelayBinary(from: env)
        var childEnv: [String: String] = [
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "Relay",
            "RELAY_EMBEDDED_BIN": relayBinary,
        ]
        if let socket = env["RELAY_TMUX_SOCKET"], !socket.isEmpty {
            childEnv["RELAY_TMUX_SOCKET"] = socket
        }

        // Clear TMUX/TMUX_PANE via env(1) so launching Relay.app from inside tmux (`relay board`)
        // doesn't trip relay's "already inside relay" check; passing the binary path through an env
        // var avoids nested quoting across zsh, bash, and fish.
        let command = "\(shell) -l -c 'exec /usr/bin/env -u TMUX -u TMUX_PANE -u RELAY_EMBEDDED_BIN \"$RELAY_EMBEDDED_BIN\"'"

        return TerminalSurfaceOptions(
            backend: .exec,
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path,
            envVars: childEnv,
            command: command,
            waitAfterCommand: false,
            resizeThrottleMilliseconds: 16,
        )
    }

    static func resolveRelayBinary(from env: [String: String]) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            env["RELAY_BIN"],
            "\(home)/.local/bin/relay",
            "/opt/homebrew/bin/relay",
            "/usr/local/bin/relay",
        ].compactMap { $0 }

        for candidate in candidates where !candidate.isEmpty && fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return "relay"
    }

    private static func loginShell(from env: [String: String]) -> String {
        let fm = FileManager.default
        if let shell = env["SHELL"], !shell.isEmpty, fm.isExecutableFile(atPath: shell) {
            return supportedLoginShell(shell)
        }
        if let pw = getpwuid(getuid()), let shellPtr = pw.pointee.pw_shell {
            let shell = String(cString: shellPtr)
            if !shell.isEmpty, fm.isExecutableFile(atPath: shell) {
                return supportedLoginShell(shell)
            }
        }
        return "/bin/zsh"
    }

    /// Only shells that accept `-l -c 'exec ...'` directly; others fall back to macOS's zsh.
    private static func supportedLoginShell(_ path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return ["zsh", "bash", "fish"].contains(name) ? path : "/bin/zsh"
    }
}

// MARK: - Ghostty Config Loader

enum RelayGhosttyConfig {
    /// Builds a `TerminalController` that honors the user's `~/.config/ghostty/config` (inlining any
    /// installed Ghostty theme so libghostty finds it) while keeping Relay's macOS menu shortcuts working.
    @MainActor
    static func makeController() -> TerminalController {
        let appTheme = ThemeStore.shared.current
        let baseLines = defaultLines(for: appTheme)
        let userLines = loadUserConfigLines(isDark: isDarkAppearance(for: appTheme))

        // Try full user config first; if libghostty reports a diagnostic (e.g. a Ghostty-GUI-only
        // option), drop unrecognized lines rather than discarding the user's font and keybinds.
        // Relay's menu unbinds come last so neither Ghostty defaults nor user Ghostty binds swallow
        // Relay's own macOS menu shortcuts (Cmd+1/2/3, Cmd+,, Cmd+N, Cmd+R, Cmd+W, Cmd+Q).
        let full = (baseLines + userLines + relayMenuUnbindLines).joined(separator: "\n") + "\n"
        let controller = TerminalController(configSource: .generated(full), theme: .init())
        if controller.lastConfigurationIssue == nil {
            return controller
        }

        let filtered = filterToSafeKeys(userLines)
        let safeConfig = (baseLines + filtered + relayMenuUnbindLines).joined(separator: "\n") + "\n"
        if controller.updateConfigSource(.generated(safeConfig)) {
            return controller
        }

        let fallback = (baseLines + relayMenuUnbindLines).joined(separator: "\n") + "\n"
        _ = controller.updateConfigSource(.generated(fallback))
        return controller
    }

    /// Unbinds both physical (`super+digit_1`, `super+comma`) and Unicode (`super+1`, `super+,`)
    /// Ghostty triggers for Relay's app-level shortcuts so AppKit menu dispatch receives them.
    private static let relayMenuUnbindLines = [
        "keybind = super+q=unbind",
        "keybind = super+w=unbind",
        "keybind = super+n=unbind",
        "keybind = super+r=unbind",
        "keybind = super+comma=unbind",
        "keybind = super+,=unbind",
        "keybind = super+h=unbind",
        "keybind = super+m=unbind",
        "keybind = super+1=unbind",
        "keybind = super+2=unbind",
        "keybind = super+3=unbind",
        "keybind = super+digit_1=unbind",
        "keybind = super+digit_2=unbind",
        "keybind = super+digit_3=unbind",
    ]

    /// Sensible defaults layered before the user's own Ghostty config lines.
    private static func defaultLines(for appTheme: AppTheme) -> [String] {
        var lines = [
            "window-padding-x = 0",
            "window-padding-y = 0",
            "window-padding-color = extend-always",
            "font-size = 14",
            "mouse-shift-capture = never",
            "cursor-click-to-move = false",
        ]
        if let palette = appTheme.palette {
            lines.append("background = \(hexString(palette.canvas))")
            lines.append("foreground = \(hexString(palette.text))")
            lines.append("cursor-color = \(hexString(palette.accent))")
        }
        return lines
    }

    private static func loadUserConfigLines(isDark: Bool) -> [String] {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdgConfig = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appending(path: ".config", directoryHint: .isDirectory)
        let appSupport = home.appending(path: "Library/Application Support/com.mitchellh.ghostty", directoryHint: .isDirectory)

        // Ghostty loads XDG config first, then macOS Application Support.
        let candidates = [
            xdgConfig.appending(path: "ghostty/config"),
            appSupport.appending(path: "config"),
        ]

        var visited: Set<String> = []
        var lines: [String] = []
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            lines.append(contentsOf: readConfigFile(at: url, isDark: isDark, visited: &visited))
        }
        return lines
    }

    private static func readConfigFile(at url: URL, isDark: Bool, visited: inout Set<String>) -> [String] {
        let canonical = url.standardizedFileURL.path
        guard visited.insert(canonical).inserted else { return [] }
        guard let text = try? String(contentsOfFile: canonical, encoding: .utf8) else { return [] }

        var output: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)

            if key == "theme" {
                if let themeLines = resolveTheme(value, isDark: isDark) {
                    output.append(contentsOf: themeLines)
                }
                continue
            }
            if key == "config-file" {
                let unquoted = unquote(value)
                let rawPath = unquote(unquoted.hasPrefix("?") ? String(unquoted.dropFirst()) : unquoted)
                let resolved = resolveRelativePath(rawPath, relativeTo: url.deletingLastPathComponent())
                if FileManager.default.fileExists(atPath: resolved.path) {
                    output.append(contentsOf: readConfigFile(at: resolved, isDark: isDark, visited: &visited))
                }
                continue
            }
            output.append(trimmed)
        }
        return output
    }

    /// Resolves `theme = Dracula` or `theme = dark:Dracula,light:GitHub` from Ghostty's theme folders.
    private static func resolveTheme(_ rawValue: String, isDark: Bool) -> [String]? {
        let value = unquote(rawValue)
        let themeName: String
        if value.contains("dark:") || value.contains("light:") {
            var darkName: String?
            var lightName: String?
            for part in value.split(separator: ",") {
                let item = part.trimmingCharacters(in: .whitespaces)
                if item.hasPrefix("dark:") {
                    darkName = unquote(String(item.dropFirst("dark:".count)).trimmingCharacters(in: .whitespaces))
                } else if item.hasPrefix("light:") {
                    lightName = unquote(String(item.dropFirst("light:".count)).trimmingCharacters(in: .whitespaces))
                }
            }
            guard let picked = isDark ? (darkName ?? lightName) : (lightName ?? darkName), !picked.isEmpty else {
                return nil
            }
            themeName = picked
        } else {
            themeName = value
        }
        guard !themeName.isEmpty else { return nil }

        if themeName.hasPrefix("/") || themeName.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let file = resolveRelativePath(themeName, relativeTo: home)
            return parseThemeFile(at: file)
        }

        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdgConfig = env["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appending(path: ".config", directoryHint: .isDirectory)

        let searchDirs = [
            xdgConfig.appending(path: "ghostty/themes", directoryHint: .isDirectory),
            home.appending(path: "Library/Application Support/com.mitchellh.ghostty/themes", directoryHint: .isDirectory),
            URL(fileURLWithPath: "/Applications/Ghostty.app/Contents/Resources/ghostty/themes", isDirectory: true),
            home.appending(path: "Applications/Ghostty.app/Contents/Resources/ghostty/themes", directoryHint: .isDirectory),
        ]

        for dir in searchDirs {
            if let lines = parseThemeFile(at: dir.appending(path: themeName)) {
                return lines
            }
        }
        return nil
    }

    private static func parseThemeFile(at url: URL) -> [String]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return (trimmed.isEmpty || trimmed.hasPrefix("#")) ? nil : trimmed
        }
    }

    private static func filterToSafeKeys(_ lines: [String]) -> [String] {
        let exactKeys: Set<String> = [
            "background", "background-opacity", "background-blur", "foreground",
            "palette", "keybind", "minimum-contrast", "copy-on-select", "shell-integration",
        ]
        let allowedPrefixes = [
            "font-", "adjust-", "cursor-", "selection-", "bold-",
            "window-padding-", "mouse-", "scrollback-", "clipboard-",
            "link-", "bell-", "shell-integration-",
        ]
        return lines.filter { line in
            guard let eq = line.firstIndex(of: "=") else { return false }
            let key = String(line[..<eq].trimmingCharacters(in: .whitespaces))
            return exactKeys.contains(key) || allowedPrefixes.contains { key.hasPrefix($0) }
        }
    }

    private static func resolveRelativePath(_ path: String, relativeTo base: URL) -> URL {
        if path.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)))
        }
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return base.appending(path: path)
    }

    private static func unquote(_ value: String) -> String {
        if value.count >= 2, (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    @MainActor
    private static func isDarkAppearance(for theme: AppTheme) -> Bool {
        if let palette = theme.palette { return palette.isDark }
        return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func hexString(_ value: UInt32) -> String {
        String(format: "#%06x", value & 0xFFFFFF)
    }
}
