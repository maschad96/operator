@preconcurrency import AVFoundation
import SwiftUI
import UIKit

public struct QRScannerView: View {
    @Environment(\.dismiss) private var dismiss

    public let onScanned: (_ urlString: String, _ token: String) -> Void
    public let onCancel: (() -> Void)?

    @State private var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var cameraUnavailable = false
    @State private var torchOn = false
    @State private var invalidBanner: String?
    @State private var didCompleteScan = false

    public init(
        onScanned: @escaping (_ urlString: String, _ token: String) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.onScanned = onScanned
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            OpTheme.canvasDeep.ignoresSafeArea()

            if authorizationStatus == .authorized && !cameraUnavailable {
                QRCameraPreviewRepresentable(
                    torchOn: torchOn,
                    onCodeDetected: handleRawPayload,
                    onUnavailable: {
                        cameraUnavailable = true
                    }
                )
                .ignoresSafeArea()

                scannerOverlay
            } else {
                fallbackView
            }
        }
        .task {
            await checkPermission()
        }
    }

    // MARK: - Reticle & Controls Overlay

    private var scannerOverlay: some View {
        GeometryReader { bounds in
            VStack(spacing: OpSpace.md) {
                HStack {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.ink))
                    .opCard(radius: OpRadius.control, fill: OpTheme.canvasDeep.opacity(0.76))
                    .accessibilityLabel("Close scanner")

                    Spacer(minLength: OpSpace.sm)

                    Button {
                        torchOn.toggle()
                        Haptics.tap()
                    } label: {
                        Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: torchOn ? OpTheme.amber : OpTheme.ink))
                    .opCard(radius: OpRadius.control, fill: OpTheme.canvasDeep.opacity(0.76))
                    .accessibilityLabel("Flashlight")
                    .accessibilityValue(torchOn ? "On" : "Off")
                }

                // Size the target to the space left by the safe-area controls and instructions.
                GeometryReader { stage in
                    let side = min(240, stage.size.width, stage.size.height)
                    ZStack {
                        RoundedRectangle(cornerRadius: OpRadius.sheet, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
                        ReticleCorners()
                            .stroke(OpTheme.mint, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)

                ViewThatFits(in: .vertical) {
                    instructions
                    ScrollView { instructions }
                }
                .frame(maxHeight: bounds.size.height * 0.4)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            }
            .padding(.horizontal, OpSpace.lg)
            .padding(.vertical, OpSpace.sm)
        }
    }

    private var instructions: some View {
        VStack(spacing: OpSpace.sm) {
            if let invalidBanner {
                Label(invalidBanner, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(OpSignal.blocked.tint)
                    .padding(.horizontal, OpSpace.lg)
                    .padding(.vertical, OpSpace.md)
                    .opCard(radius: OpRadius.panel, stroke: OpSignal.blocked.border, fill: OpTheme.canvasDeep)
            }
            Text("Point at the `operator up` QR code on your Mac")
                .foregroundStyle(OpTheme.ink)
                .padding(.horizontal, OpSpace.lg)
                .padding(.vertical, OpSpace.md)
                .opCard(radius: OpRadius.panel, fill: OpTheme.canvasDeep.opacity(0.78))
        }
        .font(OpFont.label)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Permission / Hardware Fallback

    private var fallbackView: some View {
        ScrollView {
            VStack(spacing: OpSpace.lg) {
                OpIconBadge(cameraUnavailable ? "video.slash.fill" : "camera.badge.ellipsis", signal: .pending)
                    .scaleEffect(2)
                    .padding(OpSpace.lg)
                Text(cameraUnavailable ? "Camera Unavailable" : "Camera Access Required")
                    .font(OpFont.display)
                    .foregroundStyle(OpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(cameraUnavailable
                     ? "No rear camera is available on this device. Enter your Hub URL and bearer token manually instead."
                     : "Allow camera access in Settings so Operator can scan your Mac Hub pairing QR code.")
                    .font(OpFont.body)
                    .foregroundStyle(OpTheme.muted)

                VStack(spacing: OpSpace.sm) {
                    if !cameraUnavailable && (authorizationStatus == .denied || authorizationStatus == .restricted) {
                        OpPrimaryButton("Open Settings", systemImage: "gear") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }

                    Button("Cancel", action: close)
                        .buttonStyle(OpGhostButtonStyle())
                }
                .frame(maxWidth: 280)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(OpSpace.xxl)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(OpTheme.canvas)
    }

    // MARK: - Payload Parsing (never logs tokens)

    public static func parsePairingPayload(_ raw: String) -> (url: String, token: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Format 1: operator://pair?url=...&token=...
        if let comps = URLComponents(string: trimmed),
           comps.scheme?.lowercased() == "operator",
           comps.host?.lowercased() == "pair" || comps.path.lowercased() == "/pair" {
            let items = comps.queryItems ?? []
            let urlVal = items.first(where: { $0.name == "url" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tokenVal = items.first(where: { $0.name == "token" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isValidPairingValues(url: urlVal, token: tokenVal) {
                return (urlVal, tokenVal)
            }
            return nil
        }

        // Format 2: JSON {"url":"...","token":"..."}
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let urlVal = (json["url"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tokenVal = (json["token"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isValidPairingValues(url: urlVal, token: tokenVal) {
                return (urlVal, tokenVal)
            }
        }

        return nil
    }

    private static func isValidPairingValues(url: String, token: String) -> Bool {
        guard !url.isEmpty, !token.isEmpty,
              let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return false
        }
        return true
    }

    private func handleRawPayload(_ raw: String) {
        guard !didCompleteScan else { return }
        guard let parsed = Self.parsePairingPayload(raw) else {
            invalidBanner = "Not an Operator pairing QR code"
            return
        }
        didCompleteScan = true
        invalidBanner = nil
        torchOn = false
        Haptics.success()
        onScanned(parsed.url, parsed.token)
        dismiss()
    }

    private func checkPermission() async {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorizationStatus = granted ? .authorized : .denied
        } else {
            authorizationStatus = status
        }
    }

    private func close() {
        torchOn = false
        onCancel?()
        dismiss()
    }
}

private struct ReticleCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let len: CGFloat = 28
        let r: CGFloat = 18
        var p = Path()

        // Top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        // Top-right
        p.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        // Bottom-right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        // Bottom-left
        p.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))

        return p
    }
}

private struct QRCameraPreviewRepresentable: UIViewRepresentable {
    let torchOn: Bool
    let onCodeDetected: @MainActor @Sendable (String) -> Void
    let onUnavailable: @MainActor @Sendable () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCodeDetected: onCodeDetected, onUnavailable: onUnavailable)
    }

    func makeUIView(context: Context) -> CameraContainerView {
        let view = CameraContainerView()
        context.coordinator.configure(in: view)
        return view
    }

    func updateUIView(_ uiView: CameraContainerView, context: Context) {
        context.coordinator.setTorch(torchOn)
    }

    static func dismantleUIView(_ uiView: CameraContainerView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class CameraContainerView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // Safe because layerClass is overridden above.
            layer as! AVCaptureVideoPreviewLayer
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.example.operator.qr-session")
        private let onCodeDetected: @MainActor @Sendable (String) -> Void
        private let onUnavailable: @MainActor @Sendable () -> Void
        private var configured = false
        private var lastEmitTime: Date = .distantPast

        init(
            onCodeDetected: @escaping @MainActor @Sendable (String) -> Void,
            onUnavailable: @escaping @MainActor @Sendable () -> Void
        ) {
            self.onCodeDetected = onCodeDetected
            self.onUnavailable = onUnavailable
        }

        @MainActor
        func configure(in container: CameraContainerView) {
            guard !configured else { return }
            configured = true

            container.previewLayer.session = session
            container.previewLayer.videoGravity = .resizeAspectFill

            let coordinator = self
            let unavailableHandler = onUnavailable

            sessionQueue.async {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      coordinator.session.canAddInput(input) else {
                    Task { @MainActor in unavailableHandler() }
                    return
                }

                coordinator.session.beginConfiguration()
                coordinator.session.addInput(input)

                let output = AVCaptureMetadataOutput()
                if coordinator.session.canAddOutput(output) {
                    coordinator.session.addOutput(output)
                    output.setMetadataObjectsDelegate(coordinator, queue: .main)
                    if output.availableMetadataObjectTypes.contains(.qr) {
                        output.metadataObjectTypes = [.qr]
                    }
                }
                coordinator.session.commitConfiguration()
                coordinator.session.startRunning()
            }
        }

        func setTorch(_ enabled: Bool) {
            let captureQueue = sessionQueue
            captureQueue.async {
                guard let device = AVCaptureDevice.default(for: .video),
                      device.hasTorch else { return }
                do {
                    try device.lockForConfiguration()
                    device.torchMode = enabled ? .on : .off
                    device.unlockForConfiguration()
                } catch {
                    // Ignore torch errors on devices without active torch lock
                }
            }
        }

        func stop() {
            setTorch(false)
            let coordinator = self
            sessionQueue.async {
                if coordinator.session.isRunning {
                    coordinator.session.stopRunning()
                }
            }
        }

        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            let values: [String] = metadataObjects.compactMap { obj in
                guard let readable = obj as? AVMetadataMachineReadableCodeObject,
                      readable.type == .qr,
                      let value = readable.stringValue,
                      !value.isEmpty else {
                    return nil
                }
                return value
            }
            guard let firstValue = values.first else { return }
            Task { @MainActor in
                let now = Date()
                guard now.timeIntervalSince(self.lastEmitTime) >= 0.8 else { return }
                self.lastEmitTime = now
                self.onCodeDetected(firstValue)
            }
        }
    }
}
