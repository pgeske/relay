import SwiftUI

/// Live native chat view for one omp session on the active host.
/// Supports streaming markdown, tool calls, `ask` interactive panels, image attachments,
/// model/thinking switcher, on-device FluidAudio dictation, and Live Voice calls.
struct ChatScreen: View {
    private let session: Session
    private let api: APIClient
    private let hostName: String
    private let onError: (String) -> Void
    private let onSessionClosed: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appTheme) private var theme
    @State private var chat: ChatStore

    init(
        session: Session,
        api: APIClient,
        hostName: String,
        onError: @escaping (String) -> Void,
        onSessionClosed: @escaping () -> Void
    ) {
        self.session = session
        self.api = api
        self.hostName = hostName
        self.onError = onError
        self.onSessionClosed = onSessionClosed
        _chat = State(initialValue: ChatStore(session: session, api: api))
    }

    var body: some View {
        VStack(spacing: 0) {
            MessageListView(store: chat, api: api)
            // While omp shows its ask dialog, keystrokes go to the dialog, not the message box.
            if let ask = chat.pendingAsk {
                AskPanel(chat: chat, call: ask)
            } else {
                ComposerView(chat: chat) { message in
                    onError(message)
                }
            }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(theme.secondaryBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                ChatHeader(
                    title: chat.info.displayTitle,
                    hostName: hostName,
                    working: chat.working,
                    connection: chat.connection
                )
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await chat.startNewConversation() }
                } label: {
                    if chat.isStartingNewConversation {
                        ProgressView()
                            .tint(theme.accent)
                    } else {
                        Image(systemName: "square.and.pencil")
                    }
                }
                .disabled(chat.isStartingNewConversation)
                .accessibilityLabel("New conversation in this session")
            }
        }
        .task {
            await chat.start()
        }
        .onDisappear {
            chat.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                chat.foregrounded()
            }
        }
        .onChange(of: chat.errorMessage) { _, message in
            guard let message else { return }
            onError(message)
            chat.errorMessage = nil
        }
        .onChange(of: chat.connection) { _, connection in
            if connection == .disconnected {
                onSessionClosed()
            }
        }
    }
}

private struct ChatHeader: View {
    let title: String
    let hostName: String
    let working: Bool
    let connection: ConnectionState

    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 1) {
            Text(sessionTitle: title, textStyle: .headline)
                .foregroundStyle(theme.primaryText)
                .lineLimit(1)

            HStack(spacing: 5) {
                if working {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                        .tint(theme.working)
                } else {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 6, height: 6)
                }

                Text(statusLine)
                    .font(.caption2)
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .frame(maxWidth: 230)
    }

    private var statusLine: String {
        let state: String = switch connection {
        case .connected: working ? "Working" : "Connected"
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .disconnected: "Closed"
        }
        return "\(hostName) · \(state)"
    }

    private var connectionColor: Color {
        switch connection {
        case .connected: theme.connected
        case .connecting, .reconnecting: theme.pending
        case .disconnected: theme.error
        }
    }
}
