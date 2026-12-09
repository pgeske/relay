import SwiftUI

struct SettingsView: View {
    let model: AppModel

    @AppStorage(ThemePreference.storageKey) private var themeID = RelayThemeID.default.rawValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var editingHost: Host?
    @State private var isAddingHost = false

    private var currentTheme: RelayThemeID {
        RelayThemeID.resolve(themeID)
    }

    var body: some View {
        NavigationStack {
            List {
                hostsSection
                appearanceSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editingHost) { host in
                HostEditorSheet(model: model, existing: host)
                    .appTheme(theme)
            }
            .sheet(isPresented: $isAddingHost) {
                HostEditorSheet(model: model, existing: nil)
                    .appTheme(theme)
            }
        }
    }

    // MARK: - Hosts

    private var hostsSection: some View {
        Section {
            ForEach(model.hosts) { host in
                let isActive = host.id == model.activeHost?.id
                Button {
                    editingHost = host
                } label: {
                    HStack(spacing: 12) {
                        HostAvatar(host: host, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(host.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(theme.primaryText)
                                if isActive {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(theme.accent.opacity(0.15), in: Capsule())
                                }
                            }
                            Text(host.displayAddress)
                                .font(.caption)
                                .foregroundStyle(theme.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(theme.tertiaryText)
                    }
                }
                .listRowBackground(theme.elevatedSurface)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        model.removeHost(host.id)
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }

            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    model.isShowingQRScanner = true
                }
            } label: {
                Label("Pair via QR Code", systemImage: "qrcode.viewfinder")
                    .foregroundStyle(theme.accent)
            }
            .listRowBackground(theme.elevatedSurface)

            Button {
                isAddingHost = true
            } label: {
                Label("Add Host Manually", systemImage: "plus")
                    .foregroundStyle(theme.primaryText)
            }
            .listRowBackground(theme.elevatedSurface)
        } header: {
            Text("Hosts")
        } footer: {
            Text("Run `relay pair` on any Mac or Linux machine running `relay server install` to pair it.")
                .foregroundStyle(theme.secondaryText)
        }
    }

    // MARK: - Appearance (matches macOS Relay themes)

    private var appearanceSection: some View {
        ForEach(ThemeGroup.allCases) { group in
            Section(group == .system ? "Appearance" : group.title) {
                ForEach(RelayThemeID.themes(in: group)) { option in
                    Button {
                        themeID = option.rawValue
                    } label: {
                        HStack(spacing: 12) {
                            ThemeSwatch(themeID: option)
                            Text(option.title)
                                .foregroundStyle(theme.primaryText)
                            Spacer()
                            if currentTheme == option {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                    }
                    .listRowBackground(theme.elevatedSurface)
                }
            }
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Relay for iPhone")
                    .foregroundStyle(theme.primaryText)
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    .foregroundStyle(theme.secondaryText)
            }
            .listRowBackground(theme.elevatedSurface)
        }
    }
}

private struct ThemeSwatch: View {
    let themeID: RelayThemeID

    var body: some View {
        if let p = themeID.palette {
            HStack(spacing: 2) {
                Circle().fill(Color(hex: p.canvas)).frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color(hex: p.border), lineWidth: 1))
                Circle().fill(Color(hex: p.accent)).frame(width: 10, height: 10)
                Circle().fill(Color(hex: p.green)).frame(width: 10, height: 10)
            }
        } else {
            Image(systemName: "circle.lefthalf.filled")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .leading)
        }
    }
}

/// Add or edit one paired host manually, with live connection test.
struct HostEditorSheet: View {
    let model: AppModel
    let existing: Host?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    @State private var name: String
    @State private var urlText: String
    @State private var token: String
    @State private var isTesting = false
    @State private var testStatus: (ok: Bool, message: String)?

    init(model: AppModel, existing: Host?) {
        self.model = model
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _urlText = State(initialValue: existing?.baseURL.absoluteString ?? "http://")
        _token = State(initialValue: existing?.token ?? "")
    }

    private var parsedURL: URL? {
        Host.baseURL(from: urlText)
    }

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        parsedURL != nil && !trimmedToken.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Host") {
                    TextField("Name (e.g. Work Mac, Home Lab)", text: $name)
                        .listRowBackground(theme.elevatedSurface)
                    TextField("http://100.x.y.z:7878", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .listRowBackground(theme.elevatedSurface)
                    SecureField("Bearer token (~/.config/relay/token)", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .listRowBackground(theme.elevatedSurface)
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(!canSave || isTesting)
                    .listRowBackground(theme.elevatedSurface)

                    if let testStatus {
                        HStack(spacing: 8) {
                            Image(systemName: testStatus.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(testStatus.ok ? theme.green : theme.error)
                            Text(testStatus.message)
                                .font(.caption)
                                .foregroundStyle(theme.primaryText)
                        }
                        .listRowBackground(theme.elevatedSurface)
                    }
                }

                if let existing {
                    Section {
                        Button(role: .destructive) {
                            model.removeHost(existing.id)
                            dismiss()
                        } label: {
                            Text("Remove Host")
                        }
                        .listRowBackground(theme.elevatedSurface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle(existing == nil ? "Add Host" : "Edit Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func testConnection() async {
        guard let url = parsedURL else { return }
        isTesting = true
        testStatus = nil
        defer { isTesting = false }

        let draft = Host(name: name.isEmpty ? Host.defaultName(for: url) : name, baseURL: url, token: trimmedToken)
        let api = APIClient(host: draft)
        defer { api.invalidate() }
        do {
            let health = try await api.health()
            _ = try await api.fetchSessions()
            testStatus = (true, "Connected to relay v\(health.version).")
        } catch {
            testStatus = (false, APIError.describe(error))
        }
    }

    private func save() {
        guard let url = parsedURL else { return }
        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostName = finalName.isEmpty ? Host.defaultName(for: url) : finalName
        if var existing {
            existing.name = hostName
            existing.baseURL = url
            existing.token = trimmedToken
            model.updateHost(existing)
        } else {
            model.addHost(name: hostName, baseURL: url, token: trimmedToken, switchImmediately: true)
        }
        dismiss()
    }
}
