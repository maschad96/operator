import SwiftUI
import UIKit
import WebKit

public struct LivePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let run: AgentRun
    public let client: HubClient
    public let onSendAnnotation: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)?
    public let onDismiss: (() -> Void)?

    @StateObject private var webController = PreviewWebController()
    @State private var previewState: PreviewStateResponse?
    @State private var activeSession: PreviewSessionInfo?
    @State private var selectedPort: Int = 3000
    @State private var customPortText: String = ""
    @State private var isLoadingState = true
    @State private var isStartingSession = false
    @State private var isCapturing = false
    @State private var errorMessage: String?
    @State private var statusBanner: String?
    @State private var snapshotItem: SnapshotItem?
    @State private var showingPorts = false

    public init(
        run: AgentRun,
        client: HubClient = .shared,
        onSendAnnotation: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.run = run
        self.client = client
        self.onSendAnnotation = onSendAnnotation
        self.onDismiss = onDismiss
    }

    private var availablePortOptions: [PreviewPortInfo] {
        let detected = previewState?.ports ?? []
        if !detected.isEmpty {
            return detected
        }
        return [
            PreviewPortInfo(port: 3000, framework: "Next / Node", listening: false),
            PreviewPortInfo(port: 5173, framework: "Vite", listening: false),
            PreviewPortInfo(port: 3001, framework: "Web", listening: false),
            PreviewPortInfo(port: 4321, framework: "Astro", listening: false),
            PreviewPortInfo(port: 8000, framework: "Python", listening: false)
        ]
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if activeSession != nil || errorMessage != nil || statusBanner != nil {
                    statusBand
                    OpDivider()
                }
                Group {
                    if let session = activeSession {
                        PreviewWebView(urlString: session.preview_url, controller: webController)
                            .overlay(alignment: .top) {
                                if webController.isLoading {
                                    ProgressView().progressViewStyle(.linear).tint(OpTheme.mint)
                                        .allowsHitTesting(false)
                                }
                            }
                    } else if isLoadingState || isStartingSession {
                        VStack(spacing: OpSpace.md) {
                            ProgressView().tint(OpTheme.mint)
                            Text(isStartingSession ? "Starting tailnet preview…" : "Checking local ports…")
                                .font(OpFont.body).foregroundStyle(OpTheme.muted)
                        }
                    } else {
                        emptyOrPickerState
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                OpDivider()
                bottomBar
            }
            .background(OpTheme.canvas)
            .navigationTitle("Live preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        closeSheet()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        if activeSession != nil {
                            Button(role: .destructive) {
                                Task { await revokeSession() }
                            } label: {
                                Label("Revoke", systemImage: "xmark.shield")
                                    .font(OpFont.label)
                                    .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                                    .foregroundStyle(OpTheme.crimson)
                            }
                        }
                        Button {
                            Task { await loadState(autoStartListening: false) }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                        }
                        .accessibilityLabel("Refresh detected ports")
                    }
                }
            }
            .fullScreenCover(item: $snapshotItem) { item in
                AnnotationCanvasView(
                    baseImage: item.image,
                    title: "Circle & send back"
                ) { prompt, imageBase64, annotations in
                    try await submitAnnotation(prompt: prompt, imageBase64: imageBase64, annotations: annotations)
                }
                .runSheetSurface()
            }
            .task {
                await loadState(autoStartListening: true)
            }
        }
    }

    // Keep the web view mounted while selecting a different port.
    private var statusBand: some View {
        HStack(spacing: OpSpace.sm) {
            if let session = activeSession {
                Button {
                    showingPorts = true
                } label: {
                    HStack(spacing: OpSpace.xs) {
                        Text(":\(String(session.port))").opTelemetry()
                        Image(systemName: "chevron.down").font(OpFont.caption)
                    }
                }
                .buttonStyle(OpGhostButtonStyle(tint: OpTheme.ink))
                .accessibilityLabel("Change preview port")
                .accessibilityValue(String(session.port))
                .disabled(isStartingSession)
                .sheet(isPresented: $showingPorts) {
                    NavigationStack {
                        ScrollView { portSelector.padding(OpSpace.lg) }
                            .background(OpTheme.canvas)
                            .navigationTitle("Preview port")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Cancel") { showingPorts = false }
                                }
                            }
                    }
                    .presentationDetents([.medium, .large])
                    .runSheetSurface()
                }
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(OpTheme.crimson).lineLimit(2)
            } else if let statusBanner {
                Label(statusBanner, systemImage: "checkmark.circle").foregroundStyle(OpTheme.inkSecondary)
            } else if isStartingSession || isLoadingState {
                ProgressView().controlSize(.small).tint(OpTheme.sky).accessibilityLabel("Checking ports")
            } else {
                OpStatusPill("Live", signal: .ready, systemImage: "network")
            }
            Spacer(minLength: 0)
            if let session = activeSession {
                Text(expiryLabel(session.expires_at))
                    .opTelemetry().foregroundStyle(OpTheme.muted)
                    .accessibilityLabel("Time to expiry")
                    .accessibilityValue(expiryLabel(session.expires_at))
            }
        }
        .font(OpFont.caption)
        .padding(.horizontal, OpSpace.md)
        .frame(minHeight: OpSpace.hit)
        .background(OpTheme.rail)
    }

    private var portSelector: some View {
        OpPanel(specular: false) {
            ForEach(Array(availablePortOptions.enumerated()), id: \.element.port) { index, info in
                let selected = (activeSession?.port ?? selectedPort) == info.port
                if index > 0 { OpDivider(inset: OpSpace.lg) }
                Button {
                    showingPorts = false
                    Task { await startSession(port: info.port) }
                } label: {
                    HStack(spacing: OpSpace.md) {
                        Text(":\(String(info.port))").opTelemetry().foregroundStyle(OpTheme.ink)
                        if !info.framework.isEmpty {
                            Text(info.framework).font(OpFont.label).foregroundStyle(OpTheme.inkSecondary)
                        }
                        Spacer(minLength: 0)
                        if info.listening {
                            Text("Listening").font(OpFont.caption).foregroundStyle(OpTheme.mint)
                        }
                        Image(systemName: "checkmark")
                            .font(OpFont.label)
                            .foregroundStyle(selected ? OpTheme.mint : .clear)
                            .accessibilityHidden(true)
                    }
                    .opInsetRow()
                    .background(selected ? OpTheme.subtleFill : .clear)
                }
                .buttonStyle(OpPressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue(info.listening ? "Listening" : "Not listening")
                .disabled(isStartingSession)
            }
        }
    }

    private var emptyOrPickerState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OpSpace.md) {
                OpSectionHeader("Choose a port")
                Text("Start a server in \(run.repo_name) and choose its port for a temporary tailnet preview.")
                    .font(OpFont.body).foregroundStyle(OpTheme.muted)
                portSelector
                HStack(spacing: OpSpace.sm) {
                    TextField("Custom port (3000–9999)", text: $customPortText)
                        .keyboardType(.numberPad)
                        .opTelemetry().foregroundStyle(OpTheme.ink)
                        .padding(.horizontal, OpSpace.md)
                        .frame(minHeight: OpSpace.hit)
                        .background(OpTheme.recessed, in: RoundedRectangle(cornerRadius: OpRadius.control))
                    Button("Connect") {
                        let port = Int(customPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? selectedPort
                        Task { await startSession(port: port) }
                    }
                    .buttonStyle(OpHairlineButtonStyle(tint: OpTheme.mint))
                    .disabled(isStartingSession)
                }
                Button {
                    Task { await loadState(autoStartListening: true) }
                } label: {
                    Label("Rescan local ports", systemImage: "arrow.clockwise")
                }
                .buttonStyle(OpGhostButtonStyle())
            }
            .padding(OpSpace.lg)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: OpSpace.sm) {
            Button {
                webController.goBack()
                Haptics.tap()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(OpGhostButtonStyle())
            .accessibilityLabel("Go back")
            .disabled(!webController.canGoBack || activeSession == nil)

            Button {
                webController.reload()
                Haptics.tap()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(OpGhostButtonStyle())
            .accessibilityLabel("Reload preview")
            .disabled(activeSession == nil)

            OpPrimaryButton("Capture & annotate", systemImage: "pencil.tip.crop.circle", isLoading: isCapturing) {
                Task { await snapAndAnnotate() }
            }
            .disabled(activeSession == nil || isCapturing)
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }

    // MARK: - Networking & Actions

    private func loadState(autoStartListening: Bool) async {
        isLoadingState = true
        errorMessage = nil
        defer { isLoadingState = false }

        do {
            let state = try await client.getPreviewState(runId: run.id)
            previewState = state
            if let existing = state.active_session {
                activeSession = existing
                selectedPort = existing.port
                return
            }
            if let firstListening = state.ports.first(where: \.listening) {
                selectedPort = firstListening.port
                if autoStartListening {
                    await startSession(port: firstListening.port)
                }
            } else if let firstPort = state.ports.first {
                selectedPort = firstPort.port
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startSession(port: Int) async {
        isStartingSession = true
        errorMessage = nil
        statusBanner = nil
        selectedPort = port
        defer { isStartingSession = false }

        do {
            let session = try await client.startPreviewSession(runId: run.id, port: port)
            activeSession = session
            Haptics.tap()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }

    private func revokeSession() async {
        errorMessage = nil
        do {
            _ = try await client.revokePreviewSession(runId: run.id)
            activeSession = nil
            statusBanner = "Preview session revoked"
            Haptics.tap()
            await loadState(autoStartListening: false)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }

    private func snapAndAnnotate() async {
        isCapturing = true
        errorMessage = nil
        defer { isCapturing = false }

        do {
            let image = try await webController.takeSnapshot()
            Haptics.firm()
            snapshotItem = SnapshotItem(image: image)
        } catch {
            errorMessage = "Snapshot failed: \(error.localizedDescription)"
            Haptics.error()
        }
    }

    private func submitAnnotation(prompt: String, imageBase64: String, annotations: [AnnotationPin]) async throws {
        if let onSendAnnotation {
            try await onSendAnnotation(prompt, imageBase64, annotations)
        } else {
            _ = try await client.followupAgentRun(
                id: run.id,
                prompt: prompt,
                mode: "execute",
                imageBase64: imageBase64,
                annotations: annotations
            )
        }
        statusBanner = "Sent annotated screenshot to \(run.agent.uppercased())"
        closeSheet()
    }

    private func closeSheet() {
        onDismiss?()
        dismiss()
    }

    private func expiryLabel(_ expiresAt: Double) -> String {
        let secs = max(0, Int(expiresAt - Date().timeIntervalSince1970))
        let mins = secs / 60
        if mins >= 1 { return "\(mins)m TTL" }
        return "\(secs)s TTL"
    }
}

private struct SnapshotItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

@MainActor
private final class PreviewWebController: NSObject, ObservableObject {
    weak var webView: WKWebView?
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var lastLoadedURL: String?

    func reload() {
        webView?.reload()
    }

    func goBack() {
        webView?.goBack()
    }

    func takeSnapshot() async throws -> UIImage {
        guard let webView else {
            throw NSError(domain: "LivePreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "Preview web view is not ready."])
        }
        return try await webView.takeSnapshot(configuration: nil)
    }
}

private struct PreviewWebView: UIViewRepresentable {
    let urlString: String
    @ObservedObject var controller: PreviewWebController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(OpTheme.canvas)
        webView.scrollView.backgroundColor = UIColor(OpTheme.canvas)

        controller.webView = webView
        if let url = URL(string: urlString) {
            controller.lastLoadedURL = urlString
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        if controller.lastLoadedURL != urlString, let url = URL(string: urlString) {
            controller.lastLoadedURL = urlString
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let controller: PreviewWebController

        init(controller: PreviewWebController) {
            self.controller = controller
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            controller.isLoading = true
            controller.canGoBack = webView.canGoBack
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.isLoading = false
            controller.canGoBack = webView.canGoBack
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            controller.isLoading = false
            controller.canGoBack = webView.canGoBack
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            controller.isLoading = false
            controller.canGoBack = webView.canGoBack
        }
    }
}
