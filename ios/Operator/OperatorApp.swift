import SwiftUI

@main
struct OperatorApp: App {
    @StateObject private var store = OperatorStore()

    init() {
        OperatorConfig.importBootstrapPairingIfPresent()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(OpTheme.mint)
                .onOpenURL { url in
                    store.handleDeepLink(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: .operatorTriggerVoice)) { _ in
                    store.selectedTab = .command
                    store.shouldStartVoice = true
                }
                .task {
                    await store.bootstrap()
                }
        }
    }
}

extension Notification.Name {
    static let operatorTriggerVoice = Notification.Name("operatorTriggerVoice")
}
