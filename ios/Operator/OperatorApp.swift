import SwiftUI

@main
struct OperatorApp: App {
    @UIApplicationDelegateAdaptor(OperatorAppDelegate.self) private var appDelegate
    @StateObject private var store = OperatorStore()
    @StateObject private var notifications = NotificationManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        OperatorConfig.importBootstrapPairingIfPresent()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(notifications)
                .environmentObject(store.voiceRouter)
                .preferredColorScheme(.dark)
                .tint(OpTheme.mint)
                .onOpenURL { url in
                    Task {
                        await store.handleDeepLink(url)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .operatorTriggerVoice)) { _ in
                    triggerVoiceMode()
                }
                .onChange(of: notifications.lastTappedRunId) { _, runID in
                    guard let runID, !runID.isEmpty else { return }
                    notifications.lastTappedRunId = nil
                    store.selectedRunID = runID
                    store.selectedTab = .runs
                    Task { await store.refreshRunsAndThreads() }
                }
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    consumePendingVoiceTriggerIfNeeded()
                    if OperatorConfig.isConfigured {
                        notifications.connectStream(client: store.client)
                        Task {
                            await notifications.refreshPendingApprovals(client: store.client)
                        }
                    }
                }
                .task {
                    consumePendingVoiceTriggerIfNeeded()
                    await notifications.requestPermissionsAndRegister()
                    await store.bootstrap()
                }
        }
    }

    @MainActor
    private func triggerVoiceMode() {
        let defaults = UserDefaults(suiteName: OperatorConfig.appGroupID) ?? .standard
        defaults.set(false, forKey: "pendingVoiceTrigger")
        store.selectedTab = .command
        store.shouldStartVoice = true
    }

    @MainActor
    private func consumePendingVoiceTriggerIfNeeded() {
        let defaults = UserDefaults(suiteName: OperatorConfig.appGroupID) ?? .standard
        if defaults.bool(forKey: "pendingVoiceTrigger") {
            triggerVoiceMode()
        }
    }
}

extension Notification.Name {
    static let operatorTriggerVoice = Notification.Name("operatorTriggerVoice")
}
