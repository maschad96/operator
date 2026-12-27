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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showQRScanner = true
                        Haptics.tap()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(OpTheme.canvas)
                                .frame(width: 34, height: 34)
                                .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scan Pairing QR")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(OpTheme.ink)
                                Text("Run `operator up` on your Mac and point your camera")
                                    .font(.system(size: 12))
                                    .foregroundStyle(OpTheme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(OpTheme.muted)
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(testing)
                } header: {
                    Text("5-Second Setup")
                }

                Section {
                    TextField("https://your-mac.your-tailnet.ts.net:8787", text: $hubURL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .font(.system(size: 13, design: .monospaced))

                    SecureField("Bearer token", text: $token)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 13, design: .monospaced))
                } header: {
                    Text("Private Tailscale Hub")
                } footer: {
                    Text("Stored in iOS Keychain. Only reachable inside your private Tailscale network.")
                }

                Section {
                    Button {
                        Task { await testAndSave() }
                    } label: {
                        HStack {
                            Spacer()
                            if testing {
                                ProgressView().tint(OpTheme.mint)
                            } else {
                                Text("Test & Save Connection")
                                    .font(.system(size: 15, weight: .bold))
                            }
                            Spacer()
                        }
                    }

                    Button {
                        store.openTailscaleApp()
                    } label: {
                        Label("Open Tailscale App", systemImage: "lock.shield")
                    }
                }

                if let statusText {
                    Section {
                        Label(statusText, systemImage: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isSuccess ? OpTheme.mint : OpTheme.crimson)
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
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
            statusText = error.localizedDescription
            Haptics.error()
        }
    }
}
