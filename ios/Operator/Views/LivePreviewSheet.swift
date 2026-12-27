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
                portBar

                Divider().overlay(OpTheme.hairline)

                ZStack {
                    if let session = activeSession {
                        PreviewWebView(urlString: session.preview_url, controller: webController)
                            .ignoresSafeArea(edges: [])

                        if webController.isLoading {
                            VStack {
                                ProgressView()
                                    .progressViewStyle(.linear)
                                    .tint(OpTheme.mint)
                                Spacer()
                            }
                        }
                    } else if isLoadingState || isStartingSession {
                        VStack(spacing: 12) {
                            ProgressView().tint(OpTheme.mint)
                            Text(isStartingSession ? "Starting tailnet preview proxy…" : "Probing dev server ports…")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(OpTheme.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(OpTheme.canvas)
                    } else {
                        emptyOrPickerState
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let banner = statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(OpTheme.mint)
                        Text(banner)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OpTheme.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OpTheme.elevated)
                }

                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(OpTheme.crimson)
                        Text(errorMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(OpTheme.crimson)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OpTheme.crimson.opacity(0.12))
                }

                Divider().overlay(OpTheme.hairline)

                bottomBar
            }
            .background(OpTheme.canvas)
            .navigationTitle("Live Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        closeSheet()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if activeSession != nil {
                            Button(role: .destructive) {
                                Task { await revokeSession() }
                            } label: {
                                Label("Revoke", systemImage: "xmark.shield")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(OpTheme.crimson)
                            }
                        }
                        Button {
                            Task { await loadState(autoStartListening: false) }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        .accessibilityLabel("Refresh detected ports")
                    }
                }
            }
            .fullScreenCover(item: $snapshotItem) { item in
                AnnotationCanvasView(
                    baseImage: item.image,
                    title: "Circle & Send Back"
                ) { prompt, imageBase64, annotations in
                    try await submitAnnotation(prompt: prompt, imageBase64: imageBase64, annotations: annotations)
                }
            }
            .task {
                await loadState(autoStartListening: true)
            }
        }
    }

    // MARK: - Port Picker Strip

    private var portBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availablePortOptions) { info in
                    let isSelected = (activeSession?.port ?? selectedPort) == info.port
                    Button {
                        Task { await startSession(port: info.port) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(info.listening ? OpTheme.mint : OpTheme.muted.opacity(0.45))
                                .frame(width: 7, height: 7)
                            Text(":\(info.port)")
                                .font(.system(size: 12, weight: .black, design: .monospaced))
                            if !info.framework.isEmpty {
                                Text(info.framework)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .opacity(0.85)
                            }
                        }
                        .foregroundStyle(isSelected ? OpTheme.canvas : OpTheme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(isSelected ? OpTheme.mint : OpTheme.surface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(isSelected ? OpTheme.mint : OpTheme.hairline, lineWidth: 1)
                        )
                    }
                    .disabled(isStartingSession)
                }

                if let session = activeSession {
                    Text(expiryLabel(session.expires_at))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(OpTheme.amber)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(OpTheme.amber.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(OpTheme.surface)
    }

    private var emptyOrPickerState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("No Active Dev Server Detected", systemImage: "network.slash")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OpTheme.ink)
                    Text("Start your local dev server in \(run.repo_name) (e.g. port 3000 or 5173) or pick a port below to open an expiring tailnet preview.")
                        .font(.system(size: 13))
                        .foregroundStyle(OpTheme.muted)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opCard(radius: 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text("CONNECT TO PORT")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)

                    HStack(spacing: 8) {
                        TextField("Custom port (3000–9999)", text: $customPortText)
                            .keyboardType(.numberPad)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(OpTheme.hairline, lineWidth: 1))

                        Button {
                            let port = Int(customPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? selectedPort
                            Task { await startSession(port: port) }
                        } label: {
                            Text("Connect")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(OpTheme.canvas)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .disabled(isStartingSession)
                    }

                    Button {
                        Task { await loadState(autoStartListening: true) }
                    } label: {
                        Label("Re-scan Local Ports", systemImage: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .tint(OpTheme.sky)
                }
                .padding(16)
                .opCard(radius: 16)
            }
            .padding(16)
        }
        .background(OpTheme.canvas)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                webController.goBack()
                Haptics.tap()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(webController.canGoBack ? OpTheme.ink : OpTheme.muted.opacity(0.45))
                    .frame(width: 40, height: 40)
                    .background(OpTheme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(OpTheme.hairline, lineWidth: 1))
            }
            .disabled(!webController.canGoBack || activeSession == nil)

            Button {
                webController.reload()
                Haptics.tap()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(activeSession != nil ? OpTheme.ink : OpTheme.muted.opacity(0.45))
                    .frame(width: 40, height: 40)
                    .background(OpTheme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(OpTheme.hairline, lineWidth: 1))
            }
            .disabled(activeSession == nil)

            Spacer()

            Button {
                Task { await snapAndAnnotate() }
            } label: {
                HStack(spacing: 7) {
                    if isCapturing {
                        ProgressView().controlSize(.small).tint(OpTheme.canvas)
                    } else {
                        Image(systemName: "pencil.tip.crop.circle.fill")
                            .font(.system(size: 15, weight: .bold))
                    }
                    Text("Snap & Annotate")
                        .font(.system(size: 14.5, weight: .bold))
                }
                .foregroundStyle(activeSession != nil ? OpTheme.canvas : OpTheme.muted)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(activeSession != nil ? OpTheme.mint : OpTheme.elevated, in: Capsule())
            }
            .disabled(activeSession == nil || isCapturing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(OpTheme.canvas)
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
