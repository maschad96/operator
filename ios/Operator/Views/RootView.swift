import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: OperatorStore

    var body: some View {
        ZStack(alignment: .top) {
            OpTheme.canvas.ignoresSafeArea()

            TabView(selection: $store.selectedTab) {
                CommandView()
                    .tabItem {
                        Label("Command", systemImage: "command.square.fill")
                    }
                    .tag(OperatorTab.command)

                RunsView()
                    .tabItem {
                        Label("Runs", systemImage: "bolt.horizontal.fill")
                    }
                    .badge(store.activeRunsCount)
                    .tag(OperatorTab.runs)

                PulseView()
                    .tabItem {
                        Label("Pulse", systemImage: "waveform.path.ecg")
                    }
                    .tag(OperatorTab.pulse)
            }
            .toolbarBackground(OpTheme.canvas.opacity(0.95), for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)

            if let toast = store.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: store.toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(store.toastIsError ? OpTheme.crimson : OpTheme.mint)
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OpTheme.ink)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(OpTheme.elevated, in: Capsule())
                .overlay(Capsule().strokeBorder((store.toastIsError ? OpTheme.crimson : OpTheme.mint).opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                .padding(.top, 8)
                .padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(99)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: store.toastMessage)
        .sheet(isPresented: $store.showPairing) {
            PairingSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showProjectExplorer) {
            ProjectExplorerSheet()
                .environmentObject(store)
        }
    }
}
