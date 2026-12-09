import Foundation
import Observation
import UIKit

enum AppTab: Hashable {
    case tasks
    case pullRequests
    case sessions
}

struct AppToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}

/// Top-level app state: manages paired hosts with a Twitter-style active-host switcher,
/// owns the single active `HostWorkspace`, handles `relay://pair` deep links, and routes
/// global sheets and chat navigation.
@MainActor
@Observable
final class AppModel {
    private(set) var hosts: [Host]
    private(set) var activeHostID: UUID?
    private(set) var workspace: HostWorkspace?

    var selectedTab: AppTab = .tasks

    /// Per-tab NavigationPaths so tapping a task, PR, or session opens its detail/chat smoothly.
    var tasksPath: [TasksRoute] = []
    var prsPath: [Session] = []
    var sessionsPath: [Session] = []

    var isShowingHostSwitcher = false
    var isShowingSettings = false
    var isShowingQRScanner = false
    var isShowingNewTask = false

    private(set) var toast: AppToast?
    private var toastDismissTask: Task<Void, Never>?

    init() {
        let savedHosts = AppConfig.hosts
        self.hosts = savedHosts

        let preferredID = AppConfig.activeHostID
        if let preferredID, savedHosts.contains(where: { $0.id == preferredID }) {
            self.activeHostID = preferredID
        } else {
            self.activeHostID = savedHosts.first?.id
        }
        rebuildWorkspace()
    }

    var activeHost: Host? {
        guard let activeHostID else { return hosts.first }
        return hosts.first { $0.id == activeHostID } ?? hosts.first
    }

    // MARK: - Lifecycle

    func launch() {
        workspace?.start()
    }

    func foregrounded() {
        workspace?.foregrounded()
    }

    // MARK: - Host Switching (Twitter-style: one active host at a time)

    func switchHost(to host: Host) {
        guard host.id != activeHostID else {
            isShowingHostSwitcher = false
            return
        }
        activeHostID = host.id
        AppConfig.activeHostID = host.id
        clearNavigationPaths()
        rebuildWorkspace()
        workspace?.start()
        isShowingHostSwitcher = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast("Switched to \(host.name)", isError: false)
    }

    private func rebuildWorkspace() {
        workspace?.stop()
        guard let host = activeHost else {
            workspace = nil
            return
        }
        let next = HostWorkspace(host: host)
        next.onToast = { [weak self, weak next] message, isError in
            guard let self, let next, self.workspace === next else { return }
            self.showToast(message, isError: isError)
        }
        next.onOpenChat = { [weak self, weak next] session in
            guard let self, let next, self.workspace === next else { return }
            self.pushChat(session)
        }
        workspace = next
    }

    private func clearNavigationPaths() {
        tasksPath.removeAll()
        prsPath.removeAll()
        sessionsPath.removeAll()
    }

    func pushChat(_ session: Session) {
        switch selectedTab {
        case .tasks:
            tasksPath.append(.chat(session))
        case .pullRequests:
            prsPath.append(session)
        case .sessions:
            sessionsPath.append(session)
        }
    }

    // MARK: - Host Management & Pairing

    func addHost(name: String, baseURL: URL, token: String, switchImmediately: Bool = true) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostName = trimmedName.isEmpty ? Host.defaultName(for: baseURL) : trimmedName
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

        let targetHost: Host
        if let index = hosts.firstIndex(where: { $0.hasSameBaseURL(as: baseURL) }) {
            hosts[index].name = hostName
            hosts[index].baseURL = baseURL
            hosts[index].token = trimmedToken
            targetHost = hosts[index]
        } else {
            targetHost = Host(name: hostName, baseURL: baseURL, token: trimmedToken)
            hosts.append(targetHost)
        }
        AppConfig.hosts = hosts

        if switchImmediately || activeHostID == nil || activeHostID == targetHost.id {
            activeHostID = targetHost.id
            AppConfig.activeHostID = targetHost.id
            clearNavigationPaths()
            rebuildWorkspace()
            workspace?.start()
        }
    }

    func updateHost(_ host: Host) {
        guard let index = hosts.firstIndex(where: { $0.id == host.id }) else { return }
        hosts[index] = host
        AppConfig.hosts = hosts
        if host.id == activeHostID {
            clearNavigationPaths()
            rebuildWorkspace()
            workspace?.start()
        }
    }

    func removeHost(_ id: UUID) {
        hosts.removeAll { $0.id == id }
        AppConfig.hosts = hosts
        if activeHostID == id {
            activeHostID = hosts.first?.id
            AppConfig.activeHostID = activeHostID
            clearNavigationPaths()
            rebuildWorkspace()
            workspace?.start()
        }
    }

    /// Handles `relay://pair?url=<server>&token=<token>&name=<label>` from Camera app or in-app QR scanner.
    @discardableResult
    func handlePairingLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "relay",
              url.host?.lowercased() == "pair",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }

        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            },
            uniquingKeysWith: { _, latest in latest }
        )

        guard let rawURL = items["url"],
              let baseURL = Host.baseURL(from: rawURL),
              let token = items["token"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            showToast("That QR code didn't look like a Relay pairing link.", isError: true)
            return false
        }

        let name = items["name"] ?? Host.defaultName(for: baseURL)
        let existed = hosts.contains { $0.hasSameBaseURL(as: baseURL) }
        addHost(name: name, baseURL: baseURL, token: token, switchImmediately: true)
        isShowingQRScanner = false
        isShowingHostSwitcher = false
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(existed ? "Updated \(name)" : "Paired \(name)", isError: false)
        return true
    }

    // MARK: - Toasts

    func showToast(_ message: String, isError: Bool) {
        toastDismissTask?.cancel()
        toast = AppToast(message: message, isError: isError)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 4.5 : 2.8))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toast = nil
    }
}

enum TasksRoute: Hashable {
    case detail(Int)
    case chat(Session)
}
