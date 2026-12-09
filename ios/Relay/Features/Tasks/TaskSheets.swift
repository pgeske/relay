import SwiftUI

/// Sheet to rename a task.
struct RenameTaskSheet: View {
    let card: TaskCard
    var workspace: HostWorkspace

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var title: String
    @State private var isSaving = false
    @FocusState private var focused: Bool

    init(card: TaskCard, workspace: HostWorkspace) {
        self.card = card
        self.workspace = workspace
        _title = State(initialValue: card.title)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title for \(card.ref)") {
                    TextField("Task title", text: $title, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focused)
                }
                .listRowBackground(theme.elevatedSurface)
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .navigationTitle("Rename Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            isSaving = true
                            let ok = await workspace.renameTask(card.id, to: title)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.height(220)])
    }
}

/// Sheet to add or remove prerequisite tasks (`Waits on`) for a task.
struct DependenciesSheet: View {
    let card: TaskCard
    var workspace: HostWorkspace

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var search = ""
    @State private var busyID: Int?

    private var liveCard: TaskCard {
        workspace.taskCardsByID[card.id] ?? card
    }

    private var prerequisiteIDs: Set<Int> {
        Set((liveCard.dependsOn ?? []).map(\.id))
    }

    private var candidates: [TaskCard] {
        let all = workspace.taskColumns.flatMap(\.cards).filter { $0.id != card.id }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all.filter { $0.stage != "done" } }
        return all.filter {
            $0.ref.lowercased().contains(q) || $0.title.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let current = liveCard.dependsOn, !current.isEmpty {
                    Section("Waits on") {
                        ForEach(current) { dep in
                            HStack(spacing: 10) {
                                Text(dep.ref)
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(theme.taskHue(dep.hue ?? dep.id))
                                Text(dep.title)
                                    .font(.subheadline)
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(2)
                                Spacer()
                                Button {
                                    Task {
                                        busyID = dep.id
                                        _ = await workspace.changeDependency(taskID: card.id, prerequisite: dep.id, add: false)
                                        busyID = nil
                                    }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(theme.error)
                                }
                                .buttonStyle(.plain)
                                .disabled(busyID == dep.id)
                            }
                            .listRowBackground(theme.elevatedSurface)
                        }
                    }
                }

                Section("Add prerequisite") {
                    ForEach(candidates.filter { !prerequisiteIDs.contains($0.id) }) { candidate in
                        HStack(spacing: 10) {
                            Text(candidate.ref)
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(theme.taskHue(candidate.hue))
                            Text(candidate.title)
                                .font(.subheadline)
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(2)
                            Spacer()
                            Button("Add") {
                                Task {
                                    busyID = candidate.id
                                    _ = await workspace.changeDependency(taskID: card.id, prerequisite: candidate.id, add: true)
                                    busyID = nil
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(busyID == candidate.id)
                        }
                        .listRowBackground(theme.elevatedSurface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background)
            .searchable(text: $search, prompt: "Search by task ID or title")
            .navigationTitle("Dependencies for \(card.ref)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Reusable Markdown write-up sheet (Agent Review summaries, CI Fix notes, etc.).
struct AgentDetailSheet: View {
    let detail: AgentDetail

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(detail.verdict)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.color(for: detail.tone))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(theme.color(for: detail.tone).opacity(0.16), in: Capsule())

                        Text(String(detail.commit.prefix(7)))
                            .font(.caption.monospaced())
                            .foregroundStyle(theme.secondaryText)

                        Spacer()

                        Text(detail.at, style: .relative)
                            .font(.caption)
                            .foregroundStyle(theme.tertiaryText)
                    }

                    if let note = detail.note, !note.isEmpty {
                        Text(note)
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    }

                    if let summary = detail.summary, !summary.isEmpty {
                        Divider().overlay(theme.separator)
                        MarkdownText(text: summary)
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle(detail.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
