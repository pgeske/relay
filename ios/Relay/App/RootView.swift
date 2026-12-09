import SwiftUI

struct RootView: View {
    @AppStorage(ThemePreference.storageKey) private var themeID = RelayThemeID.default.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel()

    private var theme: AppTheme {
        AppTheme(id: RelayThemeID.resolve(themeID))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let workspace = model.workspace {
                    MainTabShell(model: model, workspace: workspace)
                } else {
                    OnboardingView(model: model)
                }
            }

            if let toast = model.toast {
                ToastBanner(toast: toast) {
                    model.dismissToast()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, model.workspace == nil ? 20 : 62)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.toast)
        .appTheme(theme)
        .onOpenURL { url in
            model.handlePairingLink(url)
        }
        .task {
            model.launch()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.foregrounded()
            }
        }
        .sheet(isPresented: $model.isShowingHostSwitcher) {
            HostSwitcherSheet(model: model)
                .appTheme(theme)
        }
        .sheet(isPresented: $model.isShowingSettings) {
            SettingsView(model: model)
                .appTheme(theme)
        }
        .sheet(isPresented: $model.isShowingQRScanner) {
            QRScannerSheet { code in
                if let url = URL(string: code), model.handlePairingLink(url) {
                    return true
                }
                model.showToast("Not a Relay pairing QR code. Run `relay pair` on your computer.", isError: true)
                return false
            }
            .appTheme(theme)
        }
        .sheet(isPresented: $model.isShowingNewTask) {
            if let workspace = model.workspace {
                NewTaskSheet(workspace: workspace)
                    .appTheme(theme)
            }
        }
        .alert(
            model.workspace?.confirming?.confirm.title ?? "",
            isPresented: confirmingBinding,
            presenting: model.workspace?.confirming
        ) { pending in
            if pending.confirm.destructive {
                Button(pending.confirm.button, role: .destructive) {
                    model.workspace?.confirmPending(pending)
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button(pending.confirm.button) {
                    model.workspace?.confirmPending(pending)
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { pending in
            Text(pending.confirm.message)
        }
    }

    private var confirmingBinding: Binding<Bool> {
        Binding(
            get: { model.workspace?.confirming != nil },
            set: { if !$0 { model.workspace?.confirming = nil } }
        )
    }
}

private struct MainTabShell: View {
    @Bindable var model: AppModel
    var workspace: HostWorkspace

    @Environment(\.appTheme) private var theme

    var body: some View {
        TabView(selection: $model.selectedTab) {
            NavigationStack(path: $model.tasksPath) {
                TasksTabView(model: model, workspace: workspace)
                    .navigationDestination(for: TasksRoute.self) { route in
                        switch route {
                        case .detail(let taskID):
                            TaskDetailView(taskID: taskID, workspace: workspace) { linkedID in
                                model.tasksPath.append(.detail(linkedID))
                            }
                        case .chat(let session):
                            ChatScreen(
                                session: session,
                                api: workspace.api,
                                hostName: workspace.host.name,
                                onError: { model.showToast($0, isError: true) },
                                onSessionClosed: {
                                    if !model.tasksPath.isEmpty { model.tasksPath.removeLast() }
                                }
                            )
                        }
                    }
            }
            .tabItem {
                Label("Tasks", systemImage: "checklist")
            }
            .badge(workspace.tasksWaitingOnYou)
            .tag(AppTab.tasks)

            NavigationStack(path: $model.prsPath) {
                PullRequestsTabView(model: model, workspace: workspace)
                    .navigationDestination(for: Session.self) { session in
                        ChatScreen(
                            session: session,
                            api: workspace.api,
                            hostName: workspace.host.name,
                            onError: { model.showToast($0, isError: true) },
                            onSessionClosed: {
                                if !model.prsPath.isEmpty { model.prsPath.removeLast() }
                            }
                        )
                    }
            }
            .tabItem {
                Label("PRs", systemImage: "arrow.triangle.pull")
            }
            .badge(workspace.prsWaitingOnYou)
            .tag(AppTab.pullRequests)

            NavigationStack(path: $model.sessionsPath) {
                SessionsTabView(model: model, workspace: workspace)
                    .navigationDestination(for: Session.self) { session in
                        ChatScreen(
                            session: session,
                            api: workspace.api,
                            hostName: workspace.host.name,
                            onError: { model.showToast($0, isError: true) },
                            onSessionClosed: {
                                if !model.sessionsPath.isEmpty { model.sessionsPath.removeLast() }
                            }
                        )
                    }
            }
            .tabItem {
                Label("Sessions", systemImage: "terminal")
            }
            .badge(workspace.activeSessionsBadge)
            .tag(AppTab.sessions)
        }
        .tint(theme.accent)
        .toolbarBackground(theme.secondaryBackground, for: .tabBar)
    }
}

private struct OnboardingView: View {
    let model: AppModel
    @Environment(\.appTheme) private var theme

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0x1A1E32), Color(hex: 0x0B0D18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 96, height: 96)
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .shadow(color: theme.accent.opacity(0.28), radius: 22, y: 10)

                    Image(systemName: "checklist.checked")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(hex: 0x38BDF8), Color(hex: 0x34D399)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }

                VStack(spacing: 8) {
                    Text("Welcome to Relay")
                        .font(.title2.bold())
                        .foregroundStyle(theme.primaryText)

                    Text("Drive your coding agents, approve plans, and track pull requests from your phone.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }

                VStack(alignment: .leading, spacing: 10) {
                    stepRow("1", text: "On your computer, run `relay server install`")
                    stepRow("2", text: "Run `relay pair` to show a QR code")
                    stepRow("3", text: "Scan it here — add as many hosts as you like")
                }
                .padding(16)
                .frame(maxWidth: 330, alignment: .leading)
                .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(theme.separator, lineWidth: 1)
                )

                VStack(spacing: 12) {
                    Button {
                        model.isShowingQRScanner = true
                    } label: {
                        Label("Scan Pairing QR Code", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)

                    Button {
                        model.isShowingSettings = true
                    } label: {
                        Text("Add Host Manually")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: 330)

                Spacer()
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background.ignoresSafeArea())
        }
    }

    private func stepRow(_ number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(theme.accentForeground)
                .frame(width: 22, height: 22)
                .background(theme.accent, in: Circle())
            Text(.init(text))
                .font(.subheadline)
                .foregroundStyle(theme.primaryText)
        }
    }
}

private struct ToastBanner: View {
    let toast: AppToast
    let onDismiss: () -> Void

    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(toast.isError ? theme.error : theme.green)

            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.primaryText)
                .lineLimit(3)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(theme.tertiaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(toast.isError ? theme.error.opacity(0.45) : theme.separator, lineWidth: 1)
        )
        .shadow(color: theme.shadowColor, radius: 12, y: 4)
    }
}
