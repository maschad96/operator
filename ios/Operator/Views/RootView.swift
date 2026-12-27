import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct RootView: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var keyboardVisible = false

    var body: some View {
        // Keep each navigation stack alive. The dock occupies its own row, even on pushes.
        VStack(spacing: 0) {
            TabView(selection: $store.selectedTab) {
                Tab("Command", systemImage: "command", value: OperatorTab.command) {
                    CommandView().toolbarVisibility(.hidden, for: .tabBar)
                }
                Tab("Runs", systemImage: "bolt.horizontal", value: OperatorTab.runs) {
                    RunsView().toolbarVisibility(.hidden, for: .tabBar)
                }
                Tab("Pulse", systemImage: "waveform.path.ecg", value: OperatorTab.pulse) {
                    PulseView().toolbarVisibility(.hidden, for: .tabBar)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !keyboardVisible {
                OperatorDock(selection: $store.selectedTab,
                             active: store.activeRunsCount,
                             pending: store.pendingApprovals.count { $0.status == "pending" },
                             compact: verticalSizeClass == .compact)
                    .layoutPriority(1)
            }
        }
        .background(OpTheme.canvas.ignoresSafeArea())
        #if canImport(UIKit)
        // SwiftUI still owns keyboard avoidance. Return the dock's height to the composer.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        #endif
        .overlay(alignment: .top) {
            ZStack {
                if let message = store.toastMessage {
                    OperatorToast(message: message, isError: store.toastIsError) {
                        store.toastMessage = nil
                    }
                    .transition(reduceMotion ? .opacity : .offset(y: -OpSpace.sm).combined(with: .opacity))
                }
            }
            .padding(.horizontal, OpSpace.lg).padding(.top, OpSpace.sm)
            .animation(reduceMotion ? nil : OpMotion.transition, value: store.toastMessage)
        }
        .sheet(isPresented: $store.showPairing) {
            PairingSheet()
                .environmentObject(store)
                .presentationBackground(OpTheme.canvas)
                .presentationCornerRadius(OpRadius.sheet)
        }
        .sheet(isPresented: $store.showProjectExplorer) {
            ProjectExplorerSheet()
                .environmentObject(store)
                .presentationBackground(OpTheme.canvas)
                .presentationCornerRadius(OpRadius.sheet)
        }
    }
}

private struct OperatorDock: View {
    @Binding var selection: OperatorTab
    let active: Int
    let pending: Int
    let compact: Bool

    var body: some View {
        HStack(spacing: 0) {
            tab(.command, "Command", symbol: "command")
            tab(.runs, "Runs", symbol: "bolt.horizontal")
            tab(.pulse, "Pulse", symbol: "waveform.path.ecg")
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, OpSpace.sm)
        .background(OpTheme.rail.ignoresSafeArea(.container, edges: .bottom))
        .overlay(alignment: .top) { OpDivider(color: OpTheme.hairlineStrong) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func tab(_ tab: OperatorTab, _ title: String, symbol: String) -> some View {
        let selected = selection == tab
        let layout = compact
            ? AnyLayout(HStackLayout(spacing: OpSpace.sm))
            : AnyLayout(VStackLayout(spacing: OpSpace.xxs))

        return Button {
            guard !selected else { return }
            selection = tab
            Haptics.selection()
        } label: {
            layout {
                if tab == .runs && (active > 0 || pending > 0) {
                    HStack(spacing: OpSpace.xs) {
                        if active > 0 { counter(active, symbol: "bolt.fill", signal: .active) }
                        if pending > 0 { counter(pending, symbol: "shield.fill", signal: .pending) }
                    }
                } else {
                    Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                        .frame(height: OpSpace.xxl)
                }
                Text(title).font(OpFont.caption.weight(selected ? .bold : .medium))
            }
            .lineLimit(1)
            .foregroundStyle(selected ? OpTheme.mint : OpTheme.muted)
            .padding(.vertical, compact ? OpSpace.xs : OpSpace.sm)
            .frame(maxWidth: .infinity, minHeight: OpSpace.hit)
            .overlay(alignment: .top) {
                if selected {
                    Capsule().fill(OpTheme.mint).frame(width: OpSpace.section, height: OpSpace.xxs)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(tab == .runs ? runSummary : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: symbol)
        }
    }

    private func counter(_ count: Int, symbol: String, signal: OpSignal) -> some View {
        HStack(spacing: OpSpace.xxs) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(count > 99 ? "99+" : String(count))
                .font(OpFont.caption.bold()).opTabular().minimumScaleFactor(0.8)
        }
        .foregroundStyle(signal.tint)
        .padding(.horizontal, OpSpace.xs)
        .frame(minWidth: OpSpace.section, minHeight: OpSpace.xxl)
        .background(signal.soft, in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
    }

    private var runSummary: String {
        let runs = active == 1 ? "1 active run" : "\(active) active runs"
        let approvals = pending == 1 ? "1 pending approval" : "\(pending) pending approvals"
        return "\(runs), \(approvals)"
    }
}

private struct OperatorToast: View {
    let message: String
    let isError: Bool
    let dismiss: () -> Void

    var body: some View {
        let signal: OpSignal = isError ? .blocked : .ready
        Button(action: dismiss) {
            OpPanel(fill: OpTheme.elevated, stroke: signal.border) {
                HStack(spacing: OpSpace.md) {
                    OpIconBadge(isError ? "exclamationmark.triangle.fill" : "checkmark", signal: signal)
                    Text(message)
                        .font(OpFont.label).foregroundStyle(OpTheme.ink)
                        .multilineTextAlignment(.leading).lineLimit(3)
                    Spacer(minLength: 0)
                    Image(systemName: "xmark").font(OpFont.caption.weight(.semibold))
                        .foregroundStyle(OpTheme.muted)
                }
                .opInsetRow(horizontal: OpSpace.md, vertical: OpSpace.sm)
            }
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel(isError ? "Error. \(message)" : message)
        .accessibilityHint("Dismiss notification")
    }
}
