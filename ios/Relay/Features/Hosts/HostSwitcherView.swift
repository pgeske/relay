import SwiftUI

/// Colored monogram avatar for a host (Twitter / Slack workspace style).
struct HostAvatar: View {
    let host: Host
    var size: CGFloat = 28
    var isConnected: Bool? = nil

    @Environment(\.appTheme) private var theme

    var body: some View {
        let color = theme.taskHue(host.hueIndex)
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [color, color.opacity(0.75)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    Text(host.initials)
                        .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )

            if let isConnected {
                Circle()
                    .fill(isConnected ? theme.connected : theme.pending)
                    .frame(width: max(8, size * 0.30), height: max(8, size * 0.30))
                    .overlay(
                        Circle().strokeBorder(theme.secondaryBackground, lineWidth: 1.5)
                    )
                    .offset(x: 2, y: 2)
            }
        }
    }
}

/// Top-left toolbar switcher pill showing the active host. Tapping opens the Twitter-style host switcher.
struct HostSwitcherButton: View {
    let model: AppModel
    let workspace: HostWorkspace

    @Environment(\.appTheme) private var theme

    var body: some View {
        Button {
            model.isShowingHostSwitcher = true
        } label: {
            HStack(spacing: 7) {
                HostAvatar(host: workspace.host, size: 24, isConnected: workspace.isConnected)
                Text(workspace.host.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(theme.secondaryText)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(theme.elevatedSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.separator, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Switch host, current host \(workspace.host.name)")
    }
}

/// Twitter-style account/workspace switcher for picking which computer's Relay you're viewing.
struct HostSwitcherSheet: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var addingManualHost = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.hosts) { host in
                        let isActive = host.id == model.activeHost?.id
                        Button {
                            model.switchHost(to: host)
                        } label: {
                            HStack(spacing: 12) {
                                HostAvatar(
                                    host: host,
                                    size: 38,
                                    isConnected: isActive ? model.workspace?.isConnected : nil
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(theme.primaryText)
                                    Text(host.displayAddress)
                                        .font(.caption)
                                        .foregroundStyle(theme.secondaryText)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isActive {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(theme.accent)
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(theme.elevatedSurface)
                    }
                } header: {
                    Text("Hosts")
                } footer: {
                    Text("Each host keeps its own tasks, pull requests, and agent sessions separate.")
                        .foregroundStyle(theme.secondaryText)
                }

                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            model.isShowingQRScanner = true
                        }
                    } label: {
                        Label("Pair Computer via QR Code", systemImage: "qrcode.viewfinder")
                            .foregroundStyle(theme.accent)
                    }
                    .listRowBackground(theme.elevatedSurface)

                    Button {
                        addingManualHost = true
                    } label: {
                        Label("Add Host Manually", systemImage: "plus.circle")
                            .foregroundStyle(theme.primaryText)
                    }
                    .listRowBackground(theme.elevatedSurface)

                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            model.isShowingSettings = true
                        }
                    } label: {
                        Label("Manage Hosts & Appearance", systemImage: "gearshape")
                            .foregroundStyle(theme.primaryText)
                    }
                    .listRowBackground(theme.elevatedSurface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("Switch Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $addingManualHost) {
                HostEditorSheet(model: model, existing: nil)
                    .appTheme(theme)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
