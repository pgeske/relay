import AppKit
import AVFoundation
import Observation
import SwiftUI
import os

/// Locates a local Handy installation for headless speech-to-text transcription.
enum HandyLocator {
    static let bundleIdentifier = "com.pais.handy"
    static let downloadURL = URL(string: "https://handy.computer")!

    /// Finds the Handy executable, checking the macOS app bundle first so this works even when
    /// Relay is launched from Finder (where PATH excludes Homebrew and ~/.local/bin).
    @MainActor
    static func findBinary() -> URL? {
        var candidates: [URL] = []
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
           let exec = Bundle(url: appURL)?.executableURL {
            candidates.append(exec)
        }
        candidates.append(URL(filePath: "/Applications/Handy.app/Contents/MacOS/handy"))
        candidates.append(URL.homeDirectory.appending(path: "Applications/Handy.app/Contents/MacOS/handy"))

        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let extraDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            URL.homeDirectory.appending(path: ".local/bin").path(percentEncoded: false),
        ]
        var seen: Set<String> = []
        for dir in pathDirs + extraDirs where !dir.isEmpty && seen.insert(dir).inserted {
            candidates.append(URL(filePath: dir, directoryHint: .isDirectory).appending(path: "handy"))
        }

        let fm = FileManager.default
        for url in candidates {
            if fm.isExecutableFile(atPath: url.path(percentEncoded: false)) {
                return url
            }
        }
        return nil
    }

    /// Launches Handy.app so the user can finish setup or download a speech model.
    @MainActor
    @discardableResult
    static func openApp() -> Bool {
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? [
                URL(filePath: "/Applications/Handy.app"),
                URL.homeDirectory.appending(path: "Applications/Handy.app"),
            ].first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        guard let appURL else { return false }
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}

/// What happens once Handy finishes transcribing a recording.
enum DictationFinishAction: Equatable {
    case insert
    case startTask
    case saveIdea

    var statusLabel: String {
        switch self {
        case .insert: "Transcribing…"
        case .startTask: "Transcribing & starting…"
        case .saveIdea: "Transcribing & saving…"
        }
    }
}

enum DictationPhase: Equatable {
    case idle
    case recording
    case transcribing(DictationFinishAction)
}

enum DictationError: Error, Equatable {
    case handyNotInstalled
    case unsupportedHandyVersion
    case noModelInstalled(String?)
    case microphoneDenied
    case noMicrophone
    case recordingFailed(String)
    case transcriptionFailed(String)
    case noSpeechDetected

    var message: String {
        switch self {
        case .handyNotInstalled:
            "Voice dictation requires Handy. Install Handy and download a speech model to use it."
        case .unsupportedHandyVersion:
            "Update Handy to a version that supports headless file transcription (--transcribe-file)."
        case .noModelInstalled(let detail):
            detail ?? "Download and select a speech model in Handy before dictating."
        case .microphoneDenied:
            "Relay doesn't have microphone access. Allow it in System Settings → Privacy & Security → Microphone."
        case .noMicrophone:
            "No microphone input device is available."
        case .recordingFailed(let detail):
            "Couldn't record audio: \(detail)"
        case .transcriptionFailed(let detail):
            "Handy couldn't transcribe that recording: \(detail)"
        case .noSpeechDetected:
            "No speech detected in that recording."
        }
    }

    var isWarning: Bool {
        self == .noSpeechDetected
    }
}

/// Records microphone audio into a 16 kHz mono 16-bit PCM WAV file (what `handy --transcribe-file`
/// expects) while exposing a live normalized audio level for the waveform meter.
final class AudioRecorder: @unchecked Sendable {
    private struct WriterState {
        var file: AVAudioFile?
        var converter: AVAudioConverter?
        var inputFormat: AVAudioFormat?
        var targetFormat: AVAudioFormat?
        var writeError: Error?
        var stopped = false
    }

    private let engine = AVAudioEngine()
    private let fileURL: URL
    private let levelLock = OSAllocatedUnfairLock<Float>(initialState: 0)
    private let writerLock = NSLock()
    private var writerState = WriterState()

    init() {
        self.fileURL = FileManager.default.temporaryDirectory
            .appending(path: "relay-dictation-\(UUID().uuidString).wav")
    }

    var isEngineRunning: Bool { engine.isRunning }

    func currentLevel() -> Float {
        levelLock.withLock { $0 }
    }

    func start() throws {
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationError.noMicrophone
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let file = try AVAudioFile(
            forWriting: fileURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let targetFormat = file.processingFormat
        let needsConversion = inputFormat.sampleRate != targetFormat.sampleRate
            || inputFormat.channelCount != targetFormat.channelCount
            || inputFormat.commonFormat != targetFormat.commonFormat
        let converter: AVAudioConverter?
        if needsConversion {
            guard let created = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                try? FileManager.default.removeItem(at: fileURL)
                throw DictationError.recordingFailed("Couldn't set up 16 kHz audio converter.")
            }
            converter = created
        } else {
            converter = nil
        }

        writerLock.lock()
        writerState = WriterState(
            file: file,
            converter: converter,
            inputFormat: inputFormat,
            targetFormat: targetFormat,
            writeError: nil,
            stopped: false
        )
        writerLock.unlock()

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self, buffer.frameLength > 0 else { return }
            let level = Self.rmsLevel(of: buffer)
            self.levelLock.withLock { $0 = level }
            self.writeBuffer(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            writerLock.lock()
            writerState.stopped = true
            writerState.file = nil
            writerState.converter = nil
            writerLock.unlock()
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
    }

    func stop() -> Result<URL, Error> {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writerLock.lock()
        writerState.stopped = true
        writerState.file = nil
        writerState.converter = nil
        let writeError = writerState.writeError
        writerLock.unlock()
        if let writeError {
            try? FileManager.default.removeItem(at: fileURL)
            return .failure(writeError)
        }
        return .success(fileURL)
    }

    func cancel() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writerLock.lock()
        writerState.stopped = true
        writerState.file = nil
        writerState.converter = nil
        writerLock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func writeBuffer(_ buffer: AVAudioPCMBuffer) {
        writerLock.lock()
        defer { writerLock.unlock() }
        guard !writerState.stopped, let file = writerState.file, let targetFormat = writerState.targetFormat else { return }
        do {
            if let converter = writerState.converter, let inputFormat = writerState.inputFormat {
                let ratio = targetFormat.sampleRate / inputFormat.sampleRate
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
                var provided = false
                var convertError: NSError?
                let status = converter.convert(to: converted, error: &convertError) { _, outStatus in
                    if provided {
                        // Use .noDataNow (not .endOfStream) so the resampler stays active for later buffers.
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    provided = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                if status == .error {
                    if writerState.writeError == nil {
                        writerState.writeError = convertError ?? DictationError.recordingFailed("Audio conversion failed.")
                    }
                    return
                }
                if converted.frameLength > 0 {
                    try file.write(from: converted)
                }
            } else {
                try file.write(from: buffer)
            }
        } catch {
            if writerState.writeError == nil { writerState.writeError = error }
        }
    }

    /// Maps buffer RMS amplitude (-52 dB ... -8 dB) onto 0...1 so speech drives the waveform clearly.
    private static func rmsLevel(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData, buffer.format.channelCount > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<frames {
            let s = samples[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(frames))
        let db = 20 * log10(max(rms, 1e-6))
        return min(max((db + 52) / 44, 0), 1)
    }
}

/// Runs `handy --transcribe-file <wav> --json` headlessly so dictation uses Handy's installed model
/// and GPU backend without touching the clipboard, focus, or external paste scripts.
enum HandyTranscriber {
    private struct Output: Decodable {
        let text: String
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<(process: Process?, cancelled: Bool)>(initialState: (nil, false))

        func set(_ process: Process) -> Bool {
            lock.withLock { state in
                if state.cancelled { return false }
                state.process = process
                return true
            }
        }

        func cancel() {
            let running: Process? = lock.withLock { state in
                state.cancelled = true
                return state.process
            }
            if let running, running.isRunning {
                running.terminate()
            }
        }

        var isCancelled: Bool {
            lock.withLock { $0.cancelled }
        }
    }

    static func transcribe(wavURL: URL, handyURL: URL) async throws -> String {
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = handyURL
                    process.arguments = ["--transcribe-file", wavURL.path(percentEncoded: false), "--json"]
                    process.standardInput = FileHandle.nullDevice
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    guard !box.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: DictationError.transcriptionFailed(error.localizedDescription))
                        return
                    }

                    if !box.set(process) {
                        process.terminate()
                    }

                    // Drain stdout and stderr concurrently so Handy's verbose metal logs can't fill the stderr pipe and deadlock.
                    let stdoutData = OSAllocatedUnfairLock<Data>(initialState: Data())
                    let stderrData = OSAllocatedUnfairLock<Data>(initialState: Data())
                    let group = DispatchGroup()

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        stdoutData.withLock { $0 = data }
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        stderrData.withLock { $0 = data }
                        group.leave()
                    }

                    process.waitUntilExit()
                    group.wait()

                    if box.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let out = stdoutData.withLock { $0 }
                    let err = stderrData.withLock { $0 }
                    guard process.terminationStatus == 0 else {
                        continuation.resume(throwing: classifyFailure(stderr: err, status: process.terminationStatus))
                        return
                    }

                    do {
                        let decoded = try JSONDecoder().decode(Output.self, from: out)
                        continuation.resume(returning: decoded.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    } catch {
                        let fallback = String(data: out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !fallback.isEmpty, !fallback.hasPrefix("{") {
                            continuation.resume(returning: fallback)
                        } else {
                            continuation.resume(throwing: DictationError.transcriptionFailed("Unexpected response from Handy."))
                        }
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func classifyFailure(stderr: Data, status: Int32) -> DictationError {
        let text = String(data: stderr, encoding: .utf8) ?? ""
        let lower = text.lowercased()
        if lower.contains("unexpected argument '--transcribe-file'") || lower.contains("unrecognized option '--transcribe-file'") {
            return .unsupportedHandyVersion
        }
        let detail = extractErrorLine(from: text)
        if lower.contains("no model") || lower.contains("not downloaded") || lower.contains("model file not found") || lower.contains("no selected model") {
            return .noModelInstalled(detail)
        }
        return .transcriptionFailed(detail ?? "Handy exited with status \(status).")
    }

    private static func extractErrorLine(from stderr: String) -> String? {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let errLine = lines.last(where: { $0.lowercased().hasPrefix("error:") }) {
            let trimmed = errLine.dropFirst("error:".count).trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let nonLog = lines.last(where: { !$0.hasPrefix("[") }) {
            return nonLog
        }
        return nil
    }
}

/// Manages the New Task sheet's voice dictation lifecycle: recording mic input, driving the live
/// waveform and timer, and handing the WAV off to Handy for local transcription.
@MainActor @Observable
final class VoiceDictationController {
    static let barCount = 18

    private(set) var phase: DictationPhase = .idle
    private(set) var handyURL: URL?
    private(set) var levels: [CGFloat] = Array(repeating: 0, count: barCount)
    private(set) var elapsedSeconds = 0
    private(set) var isRequestingPermission = false
    var error: DictationError?

    private var recorder: AudioRecorder?
    private var meterTask: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private var cancelledDuringPermission = false

    init() {
        self.handyURL = HandyLocator.findBinary()
    }

    var isHandyInstalled: Bool { handyURL != nil }
    var isRecording: Bool { phase == .recording }
    var isTranscribing: Bool {
        if case .transcribing = phase { return true }
        return false
    }
    var isActive: Bool { phase != .idle }

    var formattedElapsed: String {
        let minutes = elapsedSeconds / 60
        let seconds = elapsedSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    func recheckHandy() {
        handyURL = HandyLocator.findBinary()
        if handyURL != nil, error == .handyNotInstalled {
            error = nil
        }
    }

    func startRecording() {
        guard phase == .idle, !isRequestingPermission else { return }
        if handyURL == nil {
            recheckHandy()
        }
        guard handyURL != nil else {
            error = .handyNotInstalled
            return
        }
        error = nil
        cancelledDuringPermission = false

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginAudioCapture()
        case .notDetermined:
            isRequestingPermission = true
            Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard let self else { return }
                self.isRequestingPermission = false
                guard !self.cancelledDuringPermission else { return }
                if granted {
                    self.beginAudioCapture()
                } else {
                    self.error = .microphoneDenied
                }
            }
        case .denied, .restricted:
            error = .microphoneDenied
        @unknown default:
            error = .microphoneDenied
        }
    }

    private func beginAudioCapture() {
        let recorder = AudioRecorder()
        do {
            try recorder.start()
        } catch let dictationError as DictationError {
            error = dictationError
            return
        } catch {
            self.error = .recordingFailed(error.localizedDescription)
            return
        }

        self.recorder = recorder
        levels = Array(repeating: 0, count: Self.barCount)
        elapsedSeconds = 0
        phase = .recording
        let startedAt = Date()

        meterTask?.cancel()
        meterTask = Task { [weak self] in
            var smoothed: CGFloat = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, self.phase == .recording, let activeRecorder = self.recorder else { return }
                if !activeRecorder.isEngineRunning {
                    activeRecorder.cancel()
                    self.recorder = nil
                    self.phase = .idle
                    self.error = .recordingFailed("Microphone input stopped unexpectedly.")
                    return
                }
                let raw = CGFloat(activeRecorder.currentLevel())
                // Fast attack, gentle decay so syllables pop like Claude's voice meter.
                smoothed = raw > smoothed ? raw : smoothed * 0.65 + raw * 0.35
                var next = self.levels
                next.removeFirst()
                next.append(smoothed)
                self.levels = next
                self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(startedAt)))
            }
        }
    }

    func stop(then action: DictationFinishAction, onComplete: @escaping @MainActor (String, DictationFinishAction) -> Void) {
        guard phase == .recording, let activeRecorder = recorder else { return }
        meterTask?.cancel()
        meterTask = nil
        recorder = nil

        let stopResult = activeRecorder.stop()
        let wavURL: URL
        switch stopResult {
        case .success(let url):
            wavURL = url
        case .failure(let err):
            phase = .idle
            error = .recordingFailed(err.localizedDescription)
            return
        }

        guard let handyURL = handyURL ?? HandyLocator.findBinary() else {
            try? FileManager.default.removeItem(at: wavURL)
            phase = .idle
            error = .handyNotInstalled
            return
        }
        self.handyURL = handyURL
        phase = .transcribing(action)

        transcribeTask?.cancel()
        transcribeTask = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: wavURL) }
            do {
                let text = try await HandyTranscriber.transcribe(wavURL: wavURL, handyURL: handyURL)
                guard let self, !Task.isCancelled else { return }
                self.phase = .idle
                self.transcribeTask = nil
                onComplete(text, action)
            } catch is CancellationError {
                return
            } catch let err as DictationError {
                guard let self, !Task.isCancelled else { return }
                self.phase = .idle
                self.transcribeTask = nil
                self.error = err
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.phase = .idle
                self.transcribeTask = nil
                self.error = .transcriptionFailed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        cancelledDuringPermission = true
        meterTask?.cancel()
        meterTask = nil
        recorder?.cancel()
        recorder = nil
        transcribeTask?.cancel()
        transcribeTask = nil
        phase = .idle
    }

    /// Appends a transcript cleanly to existing task details without introducing double spaces.
    static func merge(transcript: String, into existing: String) -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return existing }
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return clean
        }
        if let last = existing.last, last.isWhitespace || last.isNewline {
            return existing + clean
        }
        return existing + " " + clean
    }
}

/// The microphone / recording control in the New Task sheet's action bar.
struct VoiceDictationControl: View {
    let dictation: VoiceDictationController
    let isDisabled: Bool
    let onStopAndInsert: () -> Void

    @State private var showingHandyPopover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var zoom: CGFloat { Zoom.shared.scale }

    var body: some View {
        switch dictation.phase {
        case .idle:
            idleButton
        case .recording:
            recordingPill
        case .transcribing(let action):
            transcribingPill(action: action)
        }
    }

    @ViewBuilder
    private var idleButton: some View {
        if dictation.isHandyInstalled {
            Button {
                dictation.startRecording()
            } label: {
                Image(systemName: "mic.fill")
                    .font(.zoomed(.body).weight(.medium))
                    .frame(width: 18 * zoom, height: 18 * zoom)
            }
            .buttonStyle(.glass)
            .fixedSize()
            .disabled(isDisabled || dictation.isRequestingPermission)
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .help("Dictate with Handy (⇧⌘D)")
        } else {
            Button {
                showingHandyPopover.toggle()
            } label: {
                Label("Needs Handy", systemImage: "mic.slash")
                    .font(.zoomed(.callout).weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.45), in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Voice dictation requires Handy — click for details")
            .popover(isPresented: $showingHandyPopover, arrowEdge: .top) {
                HandyMissingPopover(
                    onRecheck: {
                        dictation.recheckHandy()
                        if dictation.isHandyInstalled { showingHandyPopover = false }
                    }
                )
            }
        }
    }

    private var recordingPill: some View {
        HStack(spacing: 8) {
            Button {
                dictation.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.zoomed(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22 * zoom, height: 22 * zoom)
                    .background(.quaternary.opacity(0.65), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Discard recording (Esc)")

            RecordingDot(reduceMotion: reduceMotion)

            WaveformView(levels: dictation.levels)
                .frame(height: 18 * zoom)

            Text(dictation.formattedElapsed)
                .font(.zoomed(.callout).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 32 * zoom, alignment: .trailing)

            Button {
                onStopAndInsert()
            } label: {
                Label("Stop", systemImage: "stop.fill")
                    .font(.zoomed(.callout).weight(.semibold))
                    .foregroundStyle(ThemeStore.shared.current.accentForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.boardRed, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .help("Stop recording and insert text (⇧⌘D)")
        }
        .padding(.leading, 5)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .background(Color.boardRed.opacity(0.09), in: .capsule)
        .overlay {
            Capsule().strokeBorder(Color.boardRed.opacity(0.28), lineWidth: 1)
        }
        .fixedSize()
    }

    private func transcribingPill(action: DictationFinishAction) -> some View {
        HStack(spacing: 8) {
            Button {
                dictation.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.zoomed(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22 * zoom, height: 22 * zoom)
                    .background(.quaternary.opacity(0.65), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Cancel transcription (Esc)")

            Spinner()
                .font(.zoomed(.callout).weight(.medium))
                .foregroundStyle(ThemeStore.shared.current.accent)

            Text(action.statusLabel)
                .font(.zoomed(.callout).weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.45), in: .capsule)
        .fixedSize()
    }
}

private struct RecordingDot: View {
    let reduceMotion: Bool
    @State private var pulsed = false
    private var zoom: CGFloat { Zoom.shared.scale }

    var body: some View {
        Circle()
            .fill(Color.boardRed)
            .frame(width: 7 * zoom, height: 7 * zoom)
            .opacity(reduceMotion ? 1 : (pulsed ? 0.35 : 1))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    pulsed = true
                }
            }
    }
}

/// Scrolling live audio bars driven by microphone RMS levels while recording.
private struct WaveformView: View {
    let levels: [CGFloat]
    private var zoom: CGFloat { Zoom.shared.scale }

    var body: some View {
        HStack(alignment: .center, spacing: 2 * zoom) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(Color.boardRed.opacity(0.45 + 0.55 * level))
                    .frame(width: 2.5 * zoom, height: max(3, 3 + 13 * level) * zoom)
            }
        }
        .animation(.linear(duration: 0.05), value: levels)
    }
}

private struct HandyMissingPopover: View {
    let onRecheck: () -> Void
    @Environment(\.openURL) private var openURL
    private var zoom: CGFloat { Zoom.shared.scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Handy is not installed", systemImage: "mic.slash")
                .font(.zoomedHeadline)
            Text("Voice dictation in Relay runs locally through Handy. Install Handy and download a speech model to enable recording here.")
                .font(.zoomed(.subheadline))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Get Handy") {
                    openURL(HandyLocator.downloadURL)
                }
                .buttonStyle(.glass)
                Button("Check Again", action: onRecheck)
                    .buttonStyle(.plain)
                    .foregroundStyle(ThemeStore.shared.current.accent)
                    .font(.zoomed(.callout).weight(.medium))
                    .padding(.horizontal, 6)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 300 * zoom)
        .relayTheme(.presented)
    }
}

/// Inline status banner shown inside the New Task sheet if dictation fails or hears silence.
struct DictationErrorBanner: View {
    let error: DictationError
    let onDismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let tint: Color = error.isWarning ? .boardAmber : .boardRed
        HStack(spacing: 8) {
            Image(systemName: error.isWarning ? "waveform.slash" : "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            Text(error.message)
                .font(.zoomed(.callout))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actionButton
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.zoomed(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(tint.opacity(0.25), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch error {
        case .microphoneDenied:
            Button("Open Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    openURL(url)
                }
            }
            .buttonStyle(.link)
            .font(.zoomed(.callout).weight(.medium))
            .fixedSize()
        case .noModelInstalled:
            Button("Open Handy") {
                HandyLocator.openApp()
            }
            .buttonStyle(.link)
            .font(.zoomed(.callout).weight(.medium))
            .fixedSize()
        case .handyNotInstalled, .unsupportedHandyVersion:
            Button("Get Handy") {
                openURL(HandyLocator.downloadURL)
            }
            .buttonStyle(.link)
            .font(.zoomed(.callout).weight(.medium))
            .fixedSize()
        default:
            EmptyView()
        }
    }
}
