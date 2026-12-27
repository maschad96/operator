import SwiftUI

struct PairingSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    @State private var hubURL: String = OperatorConfig.hubURL
    @State private var token: String = OperatorConfig.bearerToken
    @State private var testing = false
    @State private var statusText: String?
    @State private var isSuccess = false
    @State private var showQRScanner = false

    private var canTest: Bool {
        !hubURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !testing
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        Button {
                            showQRScanner = true
                            Haptics.tap()
                        } label: {
                            HStack(spacing: OpSpace.md) {
                                OpIconBadge("qrcode.viewfinder", signal: .ready)
                                VStack(alignment: .leading, spacing: OpSpace.xs) {
                                    Text("Scan Pairing QR")
                                        .font(OpFont.label)
                                        .foregroundStyle(OpTheme.ink)
                                    Text("Run `operator up` on your Mac and point your camera")
                                        .font(OpFont.caption)
                                        .foregroundStyle(OpTheme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(OpFont.caption)
                                    .foregroundStyle(OpTheme.muted)
                                    .accessibilityHidden(true)
                            }
                            .multilineTextAlignment(.leading)
                            .opInsetRow()
                        }
                        .buttonStyle(OpPressStyle())
                        .listRowInsets(EdgeInsets())
                        .disabled(testing)
                    } header: {
                        Text("Quick Setup")
                    }
                    .listRowBackground(OpTheme.surface)
                    .listRowSeparatorTint(OpTheme.hairline)

                    Section {
                        TextField("https://mac.example.ts.net:8787", text: $hubURL)
                            .keyboardType(.URL)
                            .accessibilityLabel("Hub URL")
                            .frame(minHeight: OpSpace.hit)

                        SecureField("Bearer token", text: $token)
                            .privacySensitive()
                            .frame(minHeight: OpSpace.hit)
                    } header: {
                        Text("Private Tailscale Hub")
                    } footer: {
                        Text("The bearer token is stored in iOS Keychain. Connect to your private Tailscale network to reach the Mac Hub.")
                            .font(OpFont.caption)
                            .foregroundStyle(OpTheme.muted)
                    }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .listRowBackground(OpTheme.surface)
                    .listRowSeparatorTint(OpTheme.hairline)

                    Section {
                        OpPrimaryButton("Test & Save Connection", systemImage: "link", isLoading: testing) {
                            Task { await testAndSave() }
                        }
                        .disabled(!canTest)
                        .listRowInsets(EdgeInsets())

                        if let statusText {
                            Label(statusText, systemImage: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(OpFont.label)
                                .foregroundStyle(isSuccess ? OpSignal.ready.tint : OpSignal.blocked.tint)
                                .fixedSize(horizontal: false, vertical: true)
                                .id("connection-result")
                        }

                        Button {
                            store.openTailscaleApp()
                        } label: {
                            Label("Open Tailscale App", systemImage: "lock.shield")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OpGhostButtonStyle())
                        .listRowInsets(EdgeInsets())
                    }
                    .listRowBackground(OpTheme.surface)
                    .listRowSeparatorTint(OpTheme.hairline)
                }
                .font(OpFont.body)
                .foregroundStyle(OpTheme.ink)
                .scrollContentBackground(.hidden)
                .background(OpTheme.canvas)
                .onChange(of: statusText) { _, status in
                    if status != nil { proxy.scrollTo("connection-result", anchor: .center) }
                }
            }
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                }
            }
            .fullScreenCover(isPresented: $showQRScanner) {
                QRScannerView { scannedURL, scannedToken in
                    hubURL = scannedURL
                    token = scannedToken
                    Task { await testAndSave() }
                }
            }
        }
    }

    private func testAndSave() async {
        testing = true
        statusText = nil
        defer { testing = false }
        do {
            let cleanURL = hubURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await store.client.checkDevice(baseURL: cleanURL, token: cleanToken)
            OperatorConfig.hubURL = cleanURL
            OperatorConfig.bearerToken = cleanToken
            isSuccess = true
            statusText = "Connected to Mac Operator Hub."
            Haptics.success()
            NotificationManager.shared.connectStream(client: store.client)
            await store.bootstrap()
            try? await Task.sleep(for: .milliseconds(500))
            dismiss()
        } catch {
            isSuccess = false
            // A server response may echo submitted credentials. Only surface known local messages.
            switch error {
            case HubError.server(let code, _):
                statusText = "Mac Hub returned HTTP \(code). Check the hub on your Mac and try again."
            case let hubError as HubError:
                statusText = hubError.localizedDescription
            default:
                statusText = "Couldn’t verify the connection. Check the hub URL and Tailscale, then try again."
            }
            Haptics.error()
        }
    }
}
