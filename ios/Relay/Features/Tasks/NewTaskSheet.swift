import PhotosUI
import SwiftUI

/// Sheet to jot down a new task on the active host: supports on-device FluidAudio dictation,
/// screenshot/photo attachments, model & thinking-level selection, and Start vs Save as Idea.
struct NewTaskSheet: View {
    var workspace: HostWorkspace

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme

    @State private var details = ""
    @State private var approvePlan = AppConfig.approvePlanDefault
    @State private var selectedModel: String? = AppConfig.lastTaskModel
    @State private var selectedThinking: String? = AppConfig.lastTaskThinking
    @State private var attachments: [ComposerAttachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingCamera = false
    @State private var isSubmitting = false
    @State private var openChatAfterStart = false
    @State private var voice = VoiceController()
    @FocusState private var editorFocused: Bool

    private var modelChoices: ModelChoices? { workspace.modelChoices }

    private var activeModelOption: ModelOption? {
        if let selectedModel {
            return modelChoices?.option(selectedModel)
        }
        return modelChoices?.option(modelChoices?.defaults?.model)
    }

    private var canSubmit: Bool {
        !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSubmitting && voice.state != .transcribing
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    promptEditorCard

                    if !attachments.isEmpty {
                        attachmentsStrip
                    }

                    optionsCard
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit(start: true) }
                    } label: {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Start").fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomActionBar
            }
            .task {
                await workspace.loadModelsIfNeeded()
                if let choices = workspace.modelChoices,
                   let selected = selectedModel,
                   choices.option(selected) == nil {
                    selectedModel = nil
                    selectedThinking = nil
                }
                editorFocused = true
            }
            .onDisappear {
                voice.cancel()
            }
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    await loadPhotos(items)
                    photoItems = []
                }
            }
            .fullScreenCover(isPresented: $showingCamera) {
                CameraPicker { image in
                    attachments.append(ComposerAttachment(image: image))
                }
                .ignoresSafeArea()
            }
        }
    }

    private var promptEditorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("On \(workspace.host.name)", systemImage: "desktopcomputer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
                Spacer()
                if let status = voice.statusText {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(theme.accent)
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                    }
                } else if let voiceError = voice.errorMessage {
                    Text(voiceError)
                        .font(.caption)
                        .foregroundStyle(theme.error)
                        .lineLimit(1)
                }
            }

            ZStack(alignment: .topLeading) {
                if details.isEmpty {
                    Text("Describe what you want done — Relay will title it and hand it to an agent.")
                        .font(.body)
                        .foregroundStyle(theme.tertiaryText)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                }

                TextEditor(text: $details)
                    .font(.body)
                    .foregroundStyle(theme.primaryText)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 150)
                    .focused($editorFocused)
            }

            let currentTheme = theme
            HStack(spacing: 12) {
                PhotosPicker(
                    selection: $photoItems,
                    maxSelectionCount: max(1, 6 - attachments.count),
                    matching: .images
                ) {
                    Label("Photos", systemImage: "photo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(currentTheme.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(currentTheme.chipBackground, in: Capsule())
                }
                .disabled(attachments.count >= 6)

                if CameraPicker.isAvailable {
                    Button {
                        showingCamera = true
                    } label: {
                        Label("Camera", systemImage: "camera")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(theme.chipBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(attachments.count >= 6)
                }

                Spacer()

                dictationButton
            }
        }
        .padding(14)
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 1))
    }

    private var dictationButton: some View {
        Button {
            Task { await toggleDictation() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: voice.state == .recording ? "stop.fill" : "mic.fill")
                    .font(.caption.weight(.bold))
                Text(voice.state == .recording ? "Stop" : "Dictate")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(voice.state == .recording ? theme.errorForeground : theme.accentForeground)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(voice.state == .recording ? theme.error : theme.accent, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(voice.state == .preparing || voice.state == .transcribing)
    }

    private var attachmentsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { item in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: item.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            attachments.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(.white, .black.opacity(0.75))
                        }
                        .offset(x: 5, y: -5)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var optionsCard: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $approvePlan) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve plan first")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.primaryText)
                    Text("Agent stops after writing a plan for you to review")
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .tint(theme.accent)
            .padding(14)

            Divider().overlay(theme.separator)

            Toggle(isOn: $openChatAfterStart) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Jump into chat on Start")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.primaryText)
                    Text("Open the live agent session right away")
                        .font(.caption)
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .tint(theme.accent)
            .padding(14)

            if let choices = modelChoices, !choices.models.isEmpty {
                Divider().overlay(theme.separator)

                HStack {
                    Text("Model")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(theme.primaryText)
                    Spacer()
                    Menu {
                        Button("omp Default") {
                            selectedModel = nil
                            selectedThinking = nil
                        }
                        Divider()
                        ForEach(choices.providers, id: \.self) { provider in
                            Menu(provider) {
                                ForEach(choices.models.filter { $0.provider == provider }) { option in
                                    Button {
                                        selectedModel = option.selector
                                        if let lvl = selectedThinking, !option.thinkingLevels.contains(lvl) {
                                            selectedThinking = nil
                                        }
                                    } label: {
                                        if selectedModel == option.selector {
                                            Label(option.name, systemImage: "checkmark")
                                        } else {
                                            Text(option.name)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedModel.flatMap { choices.option($0)?.shortName } ?? "Default")
                                .font(.subheadline.weight(.medium))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(theme.accent)
                    }
                }
                .padding(14)

                if let levels = activeModelOption?.thinkingLevels, !levels.isEmpty {
                    Divider().overlay(theme.separator)
                    HStack {
                        Text("Thinking")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(theme.primaryText)
                        Spacer()
                        Menu {
                            Button("Default") { selectedThinking = nil }
                            Divider()
                            ForEach(levels, id: \.self) { level in
                                Button {
                                    selectedThinking = level
                                } label: {
                                    let label = level == "xhigh" ? "Extra High" : level.capitalized
                                    if selectedThinking == level {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Text(label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(selectedThinking.map { $0 == "xhigh" ? "Extra High" : $0.capitalized } ?? "Default")
                                    .font(.subheadline.weight(.medium))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(theme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.separator, lineWidth: 1))
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await submit(start: false) }
            } label: {
                Text("Save as Idea")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .disabled(!canSubmit)

            Button {
                Task { await submit(start: true) }
            } label: {
                Label(isSubmitting ? "Starting…" : "Start Agent", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(theme.accent)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.secondaryBackground)
        .overlay(alignment: .top) { Divider().overlay(theme.separator) }
    }

    // MARK: - Actions

    private func toggleDictation() async {
        if voice.state == .recording {
            if let transcript = await voice.stopAndTranscribe(), !transcript.isEmpty {
                if !details.isEmpty && !details.hasSuffix(" ") && !details.hasSuffix("\n") {
                    details += " "
                }
                details += transcript
            }
        } else {
            if let error = await voice.start() {
                workspace.onToast?(error, true)
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                attachments.append(ComposerAttachment(image: image))
            }
        }
    }

    private func submit(start: Bool) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        if voice.state == .recording {
            if let transcript = await voice.stopAndTranscribe(), !transcript.isEmpty {
                if !details.isEmpty && !details.hasSuffix(" ") && !details.hasSuffix("\n") {
                    details += " "
                }
                details += transcript
            }
        }

        let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        AppConfig.approvePlanDefault = approvePlan
        AppConfig.lastTaskModel = selectedModel
        AppConfig.lastTaskThinking = selectedThinking

        let encodedImages = attachments.compactMap { ImageEncoder.encode($0.image) }
        let payload = NewTaskPayload(
            details: trimmed,
            images: encodedImages,
            approvePlan: approvePlan,
            start: start,
            model: selectedModel,
            thinkingLevel: selectedThinking
        )

        let ok = await workspace.createTask(payload, openChatWhenStarted: start && openChatAfterStart)
        if ok {
            dismiss()
        }
    }
}
