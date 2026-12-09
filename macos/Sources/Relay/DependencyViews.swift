import SwiftUI

/// Another task named on a card: a dot in its color and its id, like its own card's header.
private struct RelatedTaskChip: View {
    let task: RelatedTask

    var body: some View {
        let color = task.hue.map(taskColor) ?? .secondary
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6 * Zoom.shared.scale)
            Text(task.ref).monospacedDigit()
        }
        .fontWeight(.semibold)
        .foregroundStyle(.primary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(color.opacity(0.16), in: .rect(cornerRadius: 4))
        .help("\(task.ref): \(task.title)")
    }
}

/// A task's unshipped dependencies inside its details popover, with a button to open the editor.
struct TaskDetailsDependencies: View {
    let waitsOn: [RelatedTask]
    let blocks: [RelatedTask]
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dependencies")
                    .font(.zoomed(.callout).weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Edit…", action: edit)
                    .buttonStyle(.borderless)
                    .font(.zoomed(.caption).weight(.medium))
            }
            if !waitsOn.isEmpty {
                relationRow("Waits on", waitsOn)
            }
            if !blocks.isEmpty {
                relationRow("Blocks", blocks)
            }
        }
    }

    private func relationRow(_ label: String, _ tasks: [RelatedTask]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.zoomed(.caption))
                .foregroundStyle(.secondary)
            ForEach(tasks) { task in
                HStack(spacing: 6) {
                    RelatedTaskChip(task: task)
                    Text(task.title)
                        .font(.zoomed(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

struct DependencySheet: View {
    let card: TaskCard

    @Environment(BoardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dependencies").font(.zoomedHeadline)
            Text("\(card.ref) · \(card.title)").foregroundStyle(.secondary)
            TextField("Find a prerequisite by title or ID", text: $query)
                .textFieldStyle(.roundedBorder)
            List {
                if let linked = card.dependsOn, !linked.isEmpty {
                    Section("Depends on") {
                        ForEach(linked) { task in
                            HStack {
                                relationLabel(task)
                                Spacer()
                                Button("Remove") { change(task.id, adding: false) }
                                    .accessibilityLabel("Remove dependency on \(task.ref)")
                            }
                        }
                    }
                }
                if let dependents = card.neededBy, !dependents.isEmpty {
                    Section("Needed by") { ForEach(dependents) { relationLabel($0) } }
                }
                Section("Add a prerequisite") {
                    let choices = candidates
                    if choices.isEmpty { Text("No matching tasks").foregroundStyle(.secondary) }
                    ForEach(choices) { task in
                        HStack {
                            Text(task.ref).monospacedDigit().foregroundStyle(.secondary)
                            Text(task.title).lineLimit(1).help(task.title)
                            Spacer()
                            Button("Add") { change(task.id, adding: true) }
                                .accessibilityLabel("Add dependency on \(task.ref)")
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(ThemeStore.shared.current.isCustom ? .hidden : .automatic)
            .background(ThemeStore.shared.current.isCustom ? ThemeStore.shared.current.cardBackground : .clear, in: .rect(cornerRadius: 8))
            .disabled(sending)
            HStack {
                if let error { Text(error).foregroundStyle(Color.boardRed) }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(.zoomed(.body))
        .padding(18)
        .frame(width: 480 * Zoom.shared.scale, height: 420 * Zoom.shared.scale)
    }

    private func relationLabel(_ task: RelatedTask) -> some View {
        HStack {
            Text(task.ref).monospacedDigit().foregroundStyle(.secondary)
            Text(task.title).lineLimit(1).help(task.title)
            if task.shipped { Text("Shipped").font(.zoomed(.caption)).foregroundStyle(.secondary) }
        }
    }

    private var candidates: [TaskCard] {
        let linked = Set((card.dependsOn ?? []).map(\.id))
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Shipped tasks can still be found by searching.
        return model.taskColumns.flatMap(\.cards).filter { task in
            task.id != card.id && !linked.contains(task.id) && (search.isEmpty ? task.stage != "done" :
                task.title.localizedCaseInsensitiveContains(search) || task.ref.localizedCaseInsensitiveContains(search))
        }.sorted { $0.id > $1.id }
    }

    private func change(_ prerequisite: Int, adding: Bool) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            switch await model.changeDependency(on: card.id, prerequisite: prerequisite, adding: adding) {
            case .succeeded:
                dismiss()
            case .busy:
                break
            case .failed(let message):
                error = message
            }
        }
    }
}
