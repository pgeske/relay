@preconcurrency import AVFoundation
import SwiftUI

/// In-app QR scanner for `relay pair` codes (`relay://pair?url=...&token=...&name=...`).
struct QRScannerSheet: View {
    /// Returns true if the scanned string was accepted and the sheet should close.
    let onScan: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var permissionStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var torchOn = false
    @State private var cameraError: String?

    var body: some View {
        NavigationStack {
            ZStack {
                theme.background.ignoresSafeArea()

                switch permissionStatus {
                case .authorized:
                    if let cameraError {
                        ContentUnavailableView(
                            "Camera Unavailable",
                            systemImage: "camera.fill",
                            description: Text(cameraError)
                        )
                    } else {
                        ZStack {
                            QRScannerRepresentable(torchOn: torchOn, onCode: { code in
                                if onScan(code) {
                                    dismiss()
                                }
                            }, onError: { error in
                                cameraError = error
                            })
                            .ignoresSafeArea()

                            viewfinderOverlay
                        }
                    }
                case .notDetermined:
                    ProgressView("Requesting camera access…")
                        .task {
                            let granted = await AVCaptureDevice.requestAccess(for: .video)
                            permissionStatus = granted ? .authorized : .denied
                        }
                default:
                    ContentUnavailableView {
                        Label("Camera Access Needed", systemImage: "camera.fill")
                    } description: {
                        Text("Allow camera access in iOS Settings to scan `relay pair` QR codes, or scan them with the iPhone Camera app instead.")
                    } actions: {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: url)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            .navigationTitle("Pair Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if permissionStatus == .authorized && cameraError == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            torchOn.toggle()
                        } label: {
                            Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                    }
                }
            }
        }
    }

    private var viewfinderOverlay: some View {
        VStack(spacing: 24) {
            Spacer()

            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 3)
                .frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.4), radius: 12)

            VStack(spacing: 6) {
                Text("Point at the QR code from `relay pair`")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Run `relay server install` and `relay pair` on your computer.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Spacer()
        }
        .padding(.horizontal, 24)
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let torchOn: Bool
    let onCode: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.setTorch(torchOn)
    }
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var lastHandledAt: Date = .distantPast
    private var isConfigured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard isConfigured else { return }
        let captureSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            if !captureSession.isRunning {
                captureSession.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(false)
        let captureSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    func setTorch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        try? device.lockForConfiguration()
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?("This device doesn't have a camera.")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                onError?("Couldn't attach camera input.")
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                onError?("Couldn't start QR scanner.")
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            previewLayer = preview
            isConfigured = true
        } catch {
            onError?(error.localizedDescription)
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard Date().timeIntervalSince(self.lastHandledAt) > 1.2 else { return }
            self.lastHandledAt = Date()
            self.onCode?(value)
        }
    }
}
