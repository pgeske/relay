import SwiftUI

/// Sessions tab: every live omp session on the active host (never mixed across hosts).
struct SessionsTabView: View {
    let model: AppModel
    var workspace: HostWorkspace

    @Environment(\.appTheme) private var theme
    @State private var showingFolderPrompt = false
    @State private var customFolder = ""

    var body: some View {
        List {
            if let error = workspace.sessionsError {
                Section {
                    ConnectionBanner(message: error, isLive: false) {
                        Task { await workspace.refreshSessions() }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if workspace.sessions.isEmpty && !workspace.isLoadingSessions {
                Section {
                    VStack(spacing: 14) {
                        Image(systemName: "terminal")
                            .font(.system(size: 38))
                            .foregroundStyle(theme.tertiaryText)
                        Text("No open sessions")
                            .font(.headline)
                            .foregroundStyle(theme.primaryText)
                        Text("Start a new omp session on \(workspace.host.name) to chat, dictate, or run live voice calls.")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 280)
                        Button {
                            Task { await workspace.createSession() }
                        } label: {
                            Label(workspace.isCreatingSession ? "Starting…" : "New Session", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(theme.accent)
                        .disabled(workspace.isCreatingSession)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 54)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(workspace.sessions) { session in
                        NavigationLink(value: session) {
                            SessionRowView(session: session)
                        }
                        .listRowBackground(theme.elevatedSurface)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await workspace.closeSession(session) }
                            } label: {
                                Label("Close", systemImage: "xmark.circle")
                            }
                        }
                    }
                } header: {
                    Text("\(workspace.sessions.count) live session\(workspace.sessions.count == 1 ? "" : "s") on \(workspace.host.name)")
                        .foregroundStyle(theme.secondaryText)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.background.ignoresSafeArea())
        .refreshable {
            await workspace.refreshSessions()
        }
        .navigationTitle("Sessions")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HostSwitcherButton(model: model, workspace: workspace)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("New Session", systemImage: "plus") {
                        Task { await workspace.createSession() }
                    }
                    Button("New Session in Folder…", systemImage: "folder.badge.plus") {
                        customFolder = ""
                        showingFolderPrompt = true
                    }
                } label: {
                    if workspace.isCreatingSession {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus").fontWeight(.semibold)
                    }
                }
                .disabled(workspace.isCreatingSession)
                .accessibilityLabel("New Session")

                Button {
                    model.isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .alert("New Session Folder", isPresented: $showingFolderPrompt) {
            TextField("/path/to/repo", text: $customFolder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Start") {
                let folder = customFolder.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { await workspace.createSession(cwd: folder.isEmpty ? nil : folder) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a directory path on \(workspace.host.name), or leave blank for default.")
        }
    }
}

private struct SessionRowView: View {
    let session: Session
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            statusIndicator
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                Text(sessionTitle: session.displayTitle, textStyle: .body)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(shortCwd(session.cwd))
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)

                    if let modelName = shortModel(session.model) {
                        Text(modelName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.tertiaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(theme.chipBackground, in: Capsule())
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if let updated = session.updatedDate, updated.timeIntervalSince1970 > 0 {
                        Text(updated, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(theme.tertiaryText)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if session.status == .working {
            ProgressView()
                .controlSize(.small)
                .tint(theme.working)
        } else if session.unread {
            Circle()
                .fill(theme.unread)
                .frame(width: 10, height: 10)
        } else {
            Circle()
                .fill(theme.separator)
                .frame(width: 8, height: 8)
        }
    }

    private func shortCwd(_ path: String) -> String {
        let components = path.split(separator: "/")
        if components.count >= 2 && (components[0] == "Users" || components[0] == "home") {
            let rest = components.dropFirst(2).joined(separator: "/")
            return rest.isEmpty ? "~" : "~/\(rest)"
        }
        return path
    }

    private func shortModel(_ selector: String?) -> String? {
        guard let selector, !selector.isEmpty else { return nil }
        return selector.split(separator: "/").last.map(String.init) ?? selector
    }
}
