import SwiftUI

struct PairingSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    @State private var hubURL: String = OperatorConfig.hubURL
    @State private var token: String = OperatorConfig.bearerToken
    @State private var testing = false
    @State private var statusText: String?
    @State private var isSuccess = false

    var body: some View {
        NavigationStack {
            Form {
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
