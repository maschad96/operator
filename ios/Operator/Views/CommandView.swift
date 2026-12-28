import PhotosUI
import SwiftUI
import UIKit

struct CommandView: View {
    @EnvironmentObject private var store: OperatorStore
    @EnvironmentObject private var voiceRouter: VoiceIntentRouter
    @StateObject private var speech = SpeechDictation()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isVoiceCommandSession = false
    @State private var playbookScrollEdges = PlaybookScrollEdges(left: false, right: true)
    @State private var isNearBottom = true
    @State private var isUserDragging = false
    @State private var lastAutoScrollTime: Date = .distantPast
    @AppStorage("operator.voiceAutoSpeak") private var autoSpeakVoiceReplies = true
    @FocusState private var composerFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.pixelLength) private var pixel
    @ScaledMetric(relativeTo: .body) private var pinnedHeaderThreshold: CGFloat = 460

    var body: some View {
        NavigationStack {
            GeometryReader { bounds in
                VStack(spacing: 0) {
                    conversation(pinHeader: bounds.size.height >= pinnedHeaderThreshold)
                    composerBar(availableHeight: bounds.size.height)
                }
            }
            .background(OpTheme.canvas)
            .toolbar(.hidden, for: .navigationBar)
        }
        .onChange(of: store.shouldStartVoice, initial: true) { _, trigger in
            if trigger {
                store.shouldStartVoice = false
                startActionButtonVoiceSession()
            }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    store.attachImage(image)
                }
                selectedPhotoItem = nil
            }
        }
    }

    // Let the controls scroll away when the keyboard or larger type leaves little room.
    private func conversation(pinHeader: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: OpSpace.lg,
                           pinnedViews: pinHeader ? [.sectionHeaders] : []) {
                    Section {
                        if store.messages.isEmpty {
                            if store.mode == .agent {
                                agentHeroCard
                            } else {
                                brainHeroCard
                            }
                        } else {
                            ForEach(store.messages) { msg in
                                MessageBubbleView(
                                    bubble: msg,
                                    isStreaming: store.isStreaming && msg.id == store.messages.last?.id && msg.role == "assistant"
                                )
                                .id(msg.id)
                            }
                        }
                        if let status = store.streamingStatus {
                            HStack(spacing: OpSpace.sm) {
                                ProgressView().controlSize(.small).tint(OpTheme.mint)
                                Text(status).opTelemetry().foregroundStyle(OpTheme.muted)
                            }
                            .id("streaming-status")
                        }
                        Color.clear.frame(height: OpSpace.sm).id("bottom-anchor")
                    } header: {
                        VStack(spacing: OpSpace.xs) {
                            topBar.padding(.horizontal, OpSpace.lg)
                            modeAndContextBar.padding(.horizontal, OpSpace.lg)
                            if store.mode == .brain {
                                playbookStrip
                            }
                            OpDivider()
                        }
                        .padding(.top, OpSpace.xs)
                        .background(OpTheme.canvas)
                        .padding(.horizontal, -OpSpace.lg)
                    }
                }
                .padding(.horizontal, OpSpace.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geo in
                let distance = geo.contentSize.height + geo.contentInsets.bottom - geo.contentOffset.y - geo.containerSize.height
                return distance <= 90
            } action: { _, nearBottom in
                if isNearBottom != nearBottom {
                    isNearBottom = nearBottom
                }
            }
            .onScrollPhaseChange { _, newPhase in
                let dragging = (newPhase == .interacting || newPhase == .decelerating)
                if isUserDragging != dragging {
                    isUserDragging = dragging
                }
            }
            .onChange(of: store.messages.count) { _, _ in
                isNearBottom = true
                lastAutoScrollTime = Date()
                withAnimation(reduceMotion ? nil : OpMotion.press) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: store.messages.last?.content) { _, _ in
                guard store.isStreaming, isNearBottom, !isUserDragging else { return }
                let now = Date()
                guard now.timeIntervalSince(lastAutoScrollTime) >= 0.16 else { return }
                lastAutoScrollTime = now
                proxy.scrollTo("bottom-anchor", anchor: .bottom)
            }
            .overlay(alignment: .bottom) {
                if store.isStreaming && !isNearBottom {
                    Button {
                        isNearBottom = true
                        isUserDragging = false
                        lastAutoScrollTime = Date()
                        withAnimation(reduceMotion ? nil : OpMotion.press) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    } label: {
                        Label("Latest", systemImage: "arrow.down")
                            .font(OpFont.caption.weight(.semibold))
                            .foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, OpSpace.md)
                            .padding(.vertical, OpSpace.xs)
                            .background(OpTheme.mint, in: Capsule())
                    }
                    .buttonStyle(OpPressStyle())
                    .padding(.bottom, OpSpace.sm)
                    .accessibilityLabel("Jump to latest output")
                }
            }
        }
    }

    // MARK: - Connection and model

    private var topBar: some View {
        VStack(alignment: .leading, spacing: OpSpace.xs) {
            HStack(spacing: OpSpace.sm) {
                Text("OP")
                    .font(.system(size: 15, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.canvas)
                    .padding(.horizontal, OpSpace.sm)
                    .padding(.vertical, OpSpace.xs)
                    .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                    .accessibilityHidden(true)

                if !typeSize.isAccessibilitySize { connectionControl }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    if !store.messages.isEmpty {
                        Button { store.newChat() } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel("New thread")
                    }
                    Button { store.showPairing = true } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Connection settings")
                }
                .buttonStyle(OpGhostButtonStyle())
                .layoutPriority(1)
            }
            if typeSize.isAccessibilitySize { connectionControl }
        }
    }

    @ViewBuilder private var connectionControl: some View {
        if store.isConnected {
            Menu {
                Section("Brain Model") {
                    modelOption("auto", title: "Auto (TensorFold + Vision)")
                    ForEach(store.models.filter { $0.id != "auto" }) { model in
                        modelOption(model.id, title: model.vision ? "\(model.label) · Vision" : model.label)
                    }
                }
                Divider()
                Button(action: refreshMac) {
                    Label("Refresh Mac Status", systemImage: "arrow.clockwise")
                }
            } label: {
                HStack(spacing: OpSpace.xs) {
                    OpStatusPill(store.activeModelShortLabel, signal: .ready)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                        .accessibilityHidden(true)
                }
                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())
            .accessibilityLabel("Brain model")
            .accessibilityValue("Connected, \(store.activeModelShortLabel)")
        } else {
            let status = connectionStatus
            Button {
                if store.isTailscaleError {
                    store.openTailscaleApp()
                } else {
                    refreshMac()
                }
            } label: {
                OpStatusPill(status.title, signal: status.signal)
                    .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())
            .accessibilityHint(store.isTailscaleError ? "Open Tailscale" : "Refresh Mac status")
        }
    }

    private var connectionStatus: (title: String, signal: OpSignal) {
        if store.isTailscaleError { return ("Tailscale off", .pending) }
        if !OperatorConfig.isConfigured { return ("Pair Mac Hub", .pending) }
        if store.connectionError == nil { return ("Connecting…", .active) }
        return (store.isRefreshingPulse ? "Reconnecting…" : "Offline", .blocked)
    }

    private func refreshMac() {
        Task {
            await store.refreshPulse()
            await store.refreshModels()
        }
    }

    private func modelOption(_ id: String, title: String) -> some View {
        let selected = store.selectedModel == id
        return Button {
            store.selectedModel = id
            store.savePreferences()
            if !selected { Haptics.selection() }
        } label: {
            HStack {
                Text(title)
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Command mode and context

    private var modeAndContextBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm) {
                modeSelector
                effortMenuPill
                if store.mode == .agent { workspaceButton }
                modeOptions
            }
            if store.mode == .agent && typeSize < .xxLarge {
                VStack(spacing: OpSpace.xs) {
                    HStack(spacing: OpSpace.sm) {
                        modeSelector
                        effortMenuPill
                    }
                    HStack(spacing: OpSpace.sm) {
                        workspaceButton
                        Spacer(minLength: 0)
                        agentMenu
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    modeSelector
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            effortMenuPill
                            Spacer(minLength: OpSpace.sm)
                            modeOptions
                        }
                        VStack(alignment: .leading, spacing: OpSpace.xs) {
                            effortMenuPill
                            modeOptions
                        }
                    }
                    if store.mode == .agent { workspaceButton }
                }
            }
        }
    }

    private var modeSelector: some View {
        let layout = typeSize >= .accessibility4
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(CommandMode.allCases) { mode in
                let selected = mode == store.mode
                Button {
                    guard !selected else { return }
                    store.mode = mode
                    Haptics.selection()
                } label: {
                    Text(mode.rawValue)
                        .font(OpFont.label)
                        .foregroundStyle(selected ? OpTheme.canvas : OpTheme.inkSecondary)
                        .padding(.horizontal, OpSpace.sm)
                        .frame(minWidth: OpSpace.hit, maxWidth: .infinity, minHeight: OpSpace.hit)
                        .background(selected ? (mode == .brain ? OpTheme.mint : OpTheme.amber) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(OpPressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(OpSpace.xxs)
        .opCard(radius: OpRadius.control, fill: OpTheme.rail)
    }

    @ViewBuilder private var modeOptions: some View {
        if store.mode == .brain {
            Button {
                store.useVault.toggle()
                store.savePreferences()
                Haptics.selection()
            } label: {
                HStack(spacing: OpSpace.xs) {
                    Image(systemName: store.useVault ? "checkmark" : "brain.head.profile")
                        .accessibilityHidden(true)
                    Text("Vault")
                }
                .font(OpFont.label)
                .foregroundStyle(store.useVault ? OpTheme.mint : OpTheme.inkSecondary)
                .padding(.horizontal, OpSpace.sm)
                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                .background(store.useVault ? OpTheme.mintSoft : OpTheme.subtleFill,
                            in: RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())
            .accessibilityValue(store.useVault ? "On" : "Off")
            .accessibilityAddTraits(store.useVault ? .isSelected : [])
        } else {
            agentMenu
        }
    }

    private var workspaceButton: some View {
        Button {
            store.showProjectExplorer = true
            Haptics.tap()
        } label: {
            HStack(spacing: OpSpace.sm) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(OpTheme.amber)
                    .accessibilityHidden(true)
                Text("\(store.selectedAgent.uppercased()) · \(store.selectedWorkspaceLabel)")
                    .opTelemetry()
                    .foregroundStyle(OpTheme.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
            }
            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel("Choose workspace")
        .accessibilityValue("\(store.selectedAgent), \(store.selectedWorkspaceLabel)")
    }

    private var executing: Bool { store.agentExecutionMode == "execute" }

    private var agentMenu: some View {
        Menu {
            Picker("Agent", selection: $store.selectedAgent) {
                ForEach(store.availableAgents, id: \.self) { agent in
                    Text(agent.uppercased()).tag(agent)
                }
            }
            Divider()
            Picker("Mode", selection: $store.agentExecutionMode) {
                Label("Plan (Read-Only)", systemImage: "eye").tag("plan")
                Label("Execute (Edit & Run)", systemImage: "bolt.fill").tag("execute")
            }
        } label: {
            HStack(spacing: OpSpace.xs) {
                Text(executing ? "Execute" : "Plan")
                Image(systemName: "chevron.down")
                    .font(OpFont.caption)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(OpGhostButtonStyle(tint: executing ? OpTheme.amber : OpTheme.sky))
        .accessibilityLabel("Agent and execution mode")
        .accessibilityValue("\(store.selectedAgent), \(executing ? "Execute" : "Plan")")
        .layoutPriority(1)
    }

    private var effortMenuPill: some View {
        let level = EffortLevel(rawValue: store.selectedEffort) ?? .medium
        let tint = level == .low ? OpTheme.sky : (level == .medium ? OpTheme.inkSecondary : OpTheme.amber)
        return Menu {
            Section("Reasoning Effort") {
                ForEach(EffortLevel.allCases) { item in
                    let selected = store.selectedEffort == item.rawValue
                    Button {
                        store.selectedEffort = item.rawValue
                        store.savePreferences()
                        if !selected { Haptics.selection() }
                    } label: {
                        HStack {
                            Text(item.label)
                            if selected { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        } label: {
            HStack(spacing: OpSpace.xs) {
                Text(level.shortLabel).opTelemetry()
                Image(systemName: "chevron.down").font(OpFont.caption).accessibilityHidden(true)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, OpSpace.sm)
            .padding(.vertical, OpSpace.sm)
            .background(OpTheme.surface, in: Capsule())
            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel("Reasoning effort")
        .accessibilityValue(level.label)
    }

    private struct PlaybookScrollEdges: Equatable {
        var left: Bool
        var right: Bool
    }

    private var playbookStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OpSpace.sm) {
                ForEach(Playbook.allCases) { playbook in
                    let selected = store.playbook == playbook
                    Button {
                        guard !selected else { return }
                        store.playbook = playbook
                        Haptics.selection()
                    } label: {
                        HStack(spacing: OpSpace.xs) {
                            Image(systemName: playbook.icon).accessibilityHidden(true)
                            Text(playbook.label)
                        }
                        .font(OpFont.label)
                        .foregroundStyle(selected ? OpTheme.mint : OpTheme.inkSecondary)
                        .padding(.horizontal, OpSpace.md)
                        .padding(.vertical, OpSpace.sm)
                        .background(selected ? OpSignal.ready.soft : OpTheme.rail, in: Capsule())
                        .overlay {
                            if selected {
                                Capsule().strokeBorder(OpSignal.ready.border, lineWidth: pixel)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(OpPressStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, OpSpace.lg)
        }
        .onScrollGeometryChange(for: PlaybookScrollEdges.self) { geo in
            let left = geo.contentOffset.x + geo.contentInsets.leading > 2
            let right = geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width + geo.contentInsets.trailing - 2
            return PlaybookScrollEdges(left: left, right: right)
        } action: { _, next in
            if playbookScrollEdges != next {
                playbookScrollEdges = next
            }
        }
        .overlay(alignment: .leading) {
            if playbookScrollEdges.left {
                LinearGradient(
                    stops: [
                        .init(color: OpTheme.canvas, location: 0),
                        .init(color: OpTheme.canvas.opacity(0.65), location: 0.45),
                        .init(color: OpTheme.canvas.opacity(0), location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 28)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .trailing) {
            if playbookScrollEdges.right {
                LinearGradient(
                    stops: [
                        .init(color: OpTheme.canvas.opacity(0), location: 0),
                        .init(color: OpTheme.canvas.opacity(0.65), location: 0.55),
                        .init(color: OpTheme.canvas, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: OpSpace.hit)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: - Starters

    private var brainHeroCard: some View {
        VStack(alignment: .leading, spacing: OpSpace.lg) {
            VStack(alignment: .leading, spacing: OpSpace.sm) {
                Text("Operator Command")
                    .font(OpFont.display)
                    .foregroundStyle(OpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("Local models, optional notes vault, and live coding agents — one thumb away.")
                    .font(OpFont.body)
                    .foregroundStyle(OpTheme.inkSecondary)
            }

            OpPanel {
                starterRow(icon: "square.grid.2x2", title: "Browse Hub modules & status", subtitle: "Live repo health, vault inbox, and custom modules") {
                    store.selectedTab = .pulse
                }
                OpDivider(inset: 60)
                starterRow(icon: "link", title: "Distill a SaaS landing page or X link", subtitle: "Paste URL — pull signal & SaaS pitch angle") {
                    store.playbook = .distillURL
                    composerFocused = true
                }
                OpDivider(inset: 60)
                starterRow(icon: "waveform", title: "Voice dump → structured action plan", subtitle: "Tap mic, ramble 30s, save straight to vault") {
                    store.playbook = .voiceDocket
                    speech.toggle { store.draftText = $0 }
                }
                OpDivider(inset: 60)
                starterRow(icon: "terminal", title: "Dispatch Claude or Codex to a repo", subtitle: "Runs live on your Mac with streaming logs") {
                    store.mode = .agent
                    composerFocused = true
                }
            }
        }
    }

    private var agentHeroCard: some View {
        VStack(alignment: .leading, spacing: OpSpace.lg) {
            VStack(alignment: .leading, spacing: OpSpace.sm) {
                let title = Text("Dispatch Agent")
                    .font(OpFont.display)
                    .foregroundStyle(OpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                let status = OpStatusPill(executing ? "Execute" : "Plan", signal: executing ? .pending : .active)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OpSpace.sm) {
                        title
                        Spacer(minLength: 0)
                        status
                    }
                    VStack(alignment: .leading, spacing: OpSpace.sm) {
                        title
                        status
                    }
                }
                Text("Run \(store.selectedAgent.uppercased()) in \(store.selectedWorkspaceLabel) on your Mac. You can lock your phone and follow progress in Runs.")
                    .font(OpFont.body)
                    .foregroundStyle(OpTheme.inkSecondary)
            }

            OpPanel {
                starterRow(icon: "magnifyingglass", title: "Audit dirty changes & summarize risk", subtitle: "Read-only plan mode") {
                    store.agentExecutionMode = "plan"
                    store.draftText = "Check git status and recent diffs. Summarize what changed, any bugs/risks, and exact next step."
                }
                OpDivider(inset: 60)
                starterRow(icon: "checkmark.seal", title: "Run tests & report failures", subtitle: "Verify build health from your pocket") {
                    store.agentExecutionMode = "plan"
                    store.draftText = "Inspect the test suite and CI setup, run checks if safe, and give me a tight summary of status."
                }
                OpDivider(inset: 60)
                starterRow(
                    icon: "hammer.fill",
                    title: "Ship a small focused fix",
                    subtitle: executing
                        ? "Runs directly in \(store.selectedWorkspaceLabel) with live logs"
                        : "Switch to Execute mode before sending"
                ) {
                    store.agentExecutionMode = "execute"
                    composerFocused = true
                }

                HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                    Image(systemName: "shield.checkmark.fill")
                        .foregroundStyle(OpTheme.mint)
                        .accessibilityHidden(true)
                    Text("Hard guardrail active: agents cannot delete photos/videos or run destructive wipes.")
                        .foregroundStyle(OpTheme.inkSecondary)
                }
                .font(OpFont.caption)
                .opInsetRow()
                .background(OpTheme.recessed)
            }
        }
    }

    private func starterRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: OpSpace.md) {
                OpIconBadge(icon, signal: store.mode == .agent ? .pending : .ready)
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    Text(title).font(OpFont.label).foregroundStyle(OpTheme.ink)
                    Text(subtitle).font(OpFont.caption).foregroundStyle(OpTheme.muted)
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
    }

    // MARK: - Composer

    private static let toolFont = Font.system(size: 17, weight: .semibold)

    private func composerBar(availableHeight: CGFloat) -> some View {
        // Only the action strip and the three local gaps have a fixed cost.
        // Measure the field and context at their ideal heights up to their limits.
        let budget = max(0, availableHeight - OpSpace.hit - 3 * OpSpace.sm)
        return VStack(spacing: OpSpace.sm) {
            ViewThatFits(in: .vertical) {
                composerContext.fixedSize(horizontal: false, vertical: true)
                ScrollView { composerContext }
                    .scrollDismissesKeyboard(.interactively)
            }
            .frame(maxHeight: max(OpSpace.hit, budget * 0.5))
            .fixedSize(horizontal: false, vertical: true)

            OpPanel(stroke: composerFocused ? OpTheme.hairlineStrong : OpTheme.hairline, specular: false) {
                TextField(
                    store.mode == .agent ? "Tell \(store.selectedAgent.uppercased()) what to do in \(store.selectedWorkspaceLabel)…" : store.playbook.placeholder,
                    text: $store.draftText,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .focused($composerFocused)
                .font(OpFont.body)
                .foregroundStyle(OpTheme.ink)
                .padding(.horizontal, OpSpace.lg)
                .padding(.top, OpSpace.xs)
                .frame(minHeight: OpSpace.hit, maxHeight: max(OpSpace.hit, budget * 0.5))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(store.mode == .agent ? "Agent instruction" : "Message")

                composerActions
                    .padding(.horizontal, OpSpace.sm)
                    .padding(.bottom, OpSpace.sm)
            }
        }
        .padding(.horizontal, OpSpace.md)
        .padding(.bottom, OpSpace.sm)
        .background(OpTheme.canvas)
    }

    private var composerContext: some View {
        VStack(spacing: OpSpace.sm) {
            if let micErr = speech.errorMessage {
                Label(micErr, systemImage: "exclamationmark.triangle.fill")
                    .font(OpFont.label)
                    .foregroundStyle(OpSignal.blocked.tint)
                    .opInsetRow()
                    .background(OpSignal.blocked.soft, in: RoundedRectangle(cornerRadius: OpRadius.control))
            }

            voiceIntentOverlay

            if store.mode == .agent && store.agentExecutionMode == "execute" && store.selectedProjectIsMobile {
                Toggle(isOn: $store.autoDeployMobile) {
                    HStack(spacing: OpSpace.sm) {
                        Image(systemName: "iphone.and.arrow.forward")
                            .foregroundStyle(store.autoDeployMobile ? OpTheme.amber : OpTheme.muted)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: OpSpace.xxs) {
                            Text("Install on phone when done")
                                .font(OpFont.label)
                                .foregroundStyle(OpTheme.ink)
                            if let platform = store.selectedProjectMobilePlatform, !platform.isEmpty {
                                Text(platform.uppercased()).opTelemetry().foregroundStyle(OpTheme.amber)
                            }
                        }
                    }
                }
                .tint(OpTheme.amber)
                .opInsetRow(horizontal: OpSpace.md, vertical: OpSpace.xs)
                .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: OpRadius.control))
            }

            if store.attachedImage != nil || store.attachedURL != nil {
                attachmentStrip
            }
            if speech.isRecording {
                recordingIndicator
            }
        }
    }

    private var attachmentStrip: some View {
        HStack(spacing: OpSpace.sm) {
            if let image = store.attachedImage {
                HStack(spacing: 0) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: OpSpace.hit, height: OpSpace.hit)
                        .clipShape(RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                        .accessibilityLabel("Attached image")
                    Button {
                        store.attachedImage = nil
                        store.attachedImageBase64 = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Self.toolFont)
                    }
                    .buttonStyle(OpGhostButtonStyle())
                    .accessibilityLabel("Remove image")
                }
                .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: OpRadius.control))
            }

            if let url = store.attachedURL {
                HStack(spacing: OpSpace.xs) {
                    Image(systemName: "link")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(url).opTelemetry().lineLimit(1).truncationMode(.middle)
                    Button { store.attachedURL = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Self.toolFont)
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                    .accessibilityLabel("Remove link")
                }
                .foregroundStyle(OpTheme.mint)
                .padding(.leading, OpSpace.md)
                .background(OpTheme.mintSoft, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recordingIndicator: some View {
        OpPanel(stroke: OpSignal.blocked.border, specular: false) {
            HStack(spacing: OpSpace.md) {
                Circle().fill(OpTheme.crimson).frame(width: OpSpace.sm, height: OpSpace.sm)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    Text(isVoiceCommandSession ? "Voice Command · Listening…" : "Listening…")
                        .font(OpFont.label)
                        .foregroundStyle(OpTheme.ink)
                    GeometryReader { meter in
                        Capsule().fill(OpTheme.subtleFill)
                            .overlay(alignment: .leading) {
                                Capsule().fill(OpTheme.mint)
                                    .frame(width: meter.size.width * min(1, max(0, CGFloat(speech.audioLevel))))
                            }
                    }
                    .frame(height: OpSpace.xs)
                    .accessibilityHidden(true)
                }
                Button("Done", action: finishSpeechRecording)
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
            }
            .opInsetRow(horizontal: OpSpace.md, vertical: OpSpace.xs)
        }
    }

    private var composerActions: some View {
        HStack(spacing: OpSpace.xs) {
            Button(action: pasteClipboard) {
                Image(systemName: "doc.on.clipboard")
                    .font(Self.toolFont)
            }
            .buttonStyle(OpGhostButtonStyle())
            .accessibilityLabel("Paste clipboard")

            if store.mode == .brain {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Image(systemName: "photo")
                        .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                        .foregroundStyle(OpTheme.inkSecondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OpPressStyle())
                .accessibilityLabel("Attach image read-only")
            }

            Spacer(minLength: 0)

            Button {
                if speech.isRecording {
                    finishSpeechRecording()
                } else {
                    isVoiceCommandSession = false
                    speech.toggle { text in
                        store.draftText = text
                    }
                }
            } label: {
                Image(systemName: speech.isRecording ? "stop.fill" : "mic.fill")
                    .opPulse(active: speech.isRecording)
                    .font(Self.toolFont)
            }
            .buttonStyle(OpGhostButtonStyle(tint: speech.isRecording ? OpTheme.crimson : OpTheme.ink))
            .background(speech.isRecording ? OpTheme.crimsonSoft : OpTheme.subtleFill, in: Circle())
            .accessibilityLabel(speech.isRecording ? "Stop recording" : "Voice input")

            if store.isStreaming {
                Button {
                    store.stopStreaming()
                    Haptics.tap()
                } label: {
                    Image(systemName: "stop.fill")
                        .foregroundStyle(OpTheme.canvas)
                        .frame(width: OpSpace.hit, height: OpSpace.hit)
                        .background(OpTheme.crimson, in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(OpPressStyle())
                .accessibilityLabel("Stop streaming")
            } else {
                let canSend = !store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.attachedImageBase64 != nil
                Button {
                    if speech.isRecording { speech.stop() }
                    composerFocused = false
                    Task { await store.send() }
                } label: {
                    Image(systemName: store.mode == .agent ? "bolt.fill" : "arrow.up")
                        .foregroundStyle(canSend ? OpTheme.canvas : OpTheme.inkSecondary)
                        .frame(width: OpSpace.hit, height: OpSpace.hit)
                        .background(canSend ? (store.mode == .agent ? OpTheme.amber : OpTheme.mint) : OpTheme.surfaceHover,
                                    in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(store.mode == .agent ? "Send to agent" : "Send message")
            }
        }
        .font(Self.toolFont)
    }

    private func pasteClipboard() {
        if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                store.attachedURL = trimmed
                if store.playbook == .general { store.playbook = .distillURL }
            } else {
                store.draftText = store.draftText.isEmpty ? trimmed : store.draftText + "\n" + trimmed
            }
            Haptics.tap()
        }
    }

    // MARK: - Voice commands

    @ViewBuilder private var voiceIntentOverlay: some View {
        if voiceRouter.isRouting {
            OpPanel(fill: OpTheme.elevated, stroke: OpSignal.active.border, specular: false) {
                HStack(spacing: OpSpace.md) {
                    ProgressView().controlSize(.small).tint(OpTheme.sky)
                    Text("Routing voice command…").opTelemetry().foregroundStyle(OpTheme.inkSecondary)
                }
                .opInsetRow()
            }
        } else if let staged = voiceRouter.stagedCommand, voiceRouter.lastReply?.intent == "stage_exec" {
            stagedCommand(staged)
        } else if let reply = voiceRouter.lastReply {
            voiceReply(reply)
        }
    }

    private func stagedCommand(_ staged: StagedExecSpec) -> some View {
        let workspace = staged.workspace.components(separatedBy: "/").last ?? staged.workspace
        return OpPanel(fill: OpTheme.elevated, stroke: OpSignal.pending.border, specular: false) {
            HStack(spacing: OpSpace.sm) {
                voiceHeading("Staged execute", signal: .pending, detail: "\(staged.agent.uppercased()) · \(workspace)")
                Button(action: cancelStagedCommand) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(OpGhostButtonStyle())
                .accessibilityLabel("Dismiss staged command")
            }
            .padding(.leading, OpSpace.md)
            .padding(.trailing, OpSpace.xs)
            .padding(.top, OpSpace.xs)

            Text(staged.prompt)
                .font(OpFont.body)
                .foregroundStyle(OpTheme.ink)
                .padding(.horizontal, OpSpace.md)
                .padding(.vertical, OpSpace.sm)

            let confirm = Button {
                Task { await store.confirmStagedVoiceRun(staged) }
            } label: {
                Label("Confirm & Run EXEC", systemImage: "bolt.fill")
                    .font(OpFont.label)
                    .foregroundStyle(OpTheme.canvas)
                    .padding(.horizontal, OpSpace.md)
                    .padding(.vertical, OpSpace.sm)
                    .frame(maxWidth: .infinity, minHeight: OpSpace.hit)
                    .background(OpTheme.amber, in: RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(OpPressStyle())

            let edit = Button("Edit") {
                store.mode = .agent
                store.agentExecutionMode = "execute"
                store.selectedAgent = staged.agent
                store.selectWorkspace(path: staged.workspace, label: workspace)
                store.draftText = staged.prompt
                voiceRouter.clearResult()
                composerFocused = true
            }
            .buttonStyle(OpHairlineButtonStyle())

            let cancel = Button("Cancel", action: cancelStagedCommand)
                .buttonStyle(OpGhostButtonStyle())

            ViewThatFits(in: .horizontal) {
                HStack(spacing: OpSpace.sm) {
                    confirm
                    edit
                    cancel
                }
                VStack(spacing: OpSpace.sm) {
                    confirm
                    HStack(spacing: OpSpace.md) {
                        edit
                        cancel
                    }
                }
            }
            .padding(OpSpace.md)
        }
    }

    private func cancelStagedCommand() {
        voiceRouter.clearResult()
        Haptics.tap()
    }

    private func voiceHeading(_ title: String, signal: OpSignal, detail: String) -> some View {
        let status = OpStatusPill(title, signal: signal)
        let info = Text(detail).opTelemetry().foregroundStyle(OpTheme.muted)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.sm) {
                status
                info
            }
            VStack(alignment: .leading, spacing: OpSpace.xs) {
                status
                info
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func voiceReply(_ reply: VoiceRouteResponse) -> some View {
        OpPanel(fill: OpTheme.elevated, stroke: OpSignal.ready.border, specular: false) {
            voiceHeading(voiceIntentBadgeLabel(reply.intent), signal: .ready,
                         detail: "\(reply.provider) · \(reply.latency_ms) ms")
                .padding(.horizontal, OpSpace.md)
                .padding(.top, OpSpace.md)

            Text(reply.reply)
                .font(OpFont.body)
                .foregroundStyle(OpTheme.ink)
                .textSelection(.enabled)
                .padding(OpSpace.md)
            OpDivider()

            let playback = HStack(spacing: OpSpace.xs) {
                Button {
                    if voiceRouter.isSpeaking {
                        voiceRouter.stopSpeaking()
                    } else {
                        let spoken = reply.spoken_summary.trimmingCharacters(in: .whitespacesAndNewlines)
                        voiceRouter.speak(spoken.isEmpty ? reply.reply : spoken)
                    }
                    Haptics.tap()
                } label: {
                    Label(voiceRouter.isSpeaking ? "Stop" : "Speak",
                          systemImage: voiceRouter.isSpeaking ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(OpGhostButtonStyle(tint: voiceRouter.isSpeaking ? OpTheme.amber : OpTheme.mint))

                Button {
                    autoSpeakVoiceReplies.toggle()
                    Haptics.selection()
                } label: {
                    Image(systemName: autoSpeakVoiceReplies ? "waveform.badge.mic" : "speaker.slash")
                }
                .buttonStyle(OpGhostButtonStyle(tint: autoSpeakVoiceReplies ? OpTheme.sky : OpTheme.muted))
                .accessibilityLabel("Auto-readout")
                .accessibilityValue(autoSpeakVoiceReplies ? "On" : "Off")
                .accessibilityAddTraits(autoSpeakVoiceReplies ? .isSelected : [])
            }

            let actions = HStack(spacing: OpSpace.xs) {
                Button {
                    UIPasteboard.general.string = reply.reply
                    store.showToast("Copied")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("Copy voice reply")
                Button {
                    voiceRouter.stopSpeaking()
                    voiceRouter.clearResult()
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Dismiss voice reply")
            }
            .buttonStyle(OpGhostButtonStyle())

            ViewThatFits(in: .horizontal) {
                HStack(spacing: OpSpace.xs) {
                    playback
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    playback
                    actions
                }
            }
            .padding(.horizontal, OpSpace.sm)
            .padding(.vertical, OpSpace.xs)
        }
    }

    private func voiceIntentBadgeLabel(_ intent: String) -> String {
        switch intent {
        case "summarize_url": return "Summary"
        case "capture_note": return "Note saved"
        case "status_query": return "Status"
        case "stage_exec": return "Staged execute"
        default: return "Voice reply"
        }
    }

    private func startActionButtonVoiceSession() {
        guard !speech.isRecording else { return }
        voiceRouter.stopSpeaking()
        voiceRouter.clearResult()
        isVoiceCommandSession = true
        Task {
            await speech.start(
                autoEndpointDelay: 1.4,
                onUpdate: { text in
                    store.draftText = text
                },
                onAutoEndpoint: { finalText in
                    Task {
                        await routeVoiceTranscript(finalText)
                    }
                }
            )
        }
    }

    private func finishSpeechRecording() {
        let wasVoiceCommand = isVoiceCommandSession
        let captured = store.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        speech.stop()
        if wasVoiceCommand {
            isVoiceCommandSession = false
            if !captured.isEmpty {
                Task { await routeVoiceTranscript(captured) }
            }
        }
    }

    private func routeVoiceTranscript(_ transcript: String) async {
        isVoiceCommandSession = false
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        store.draftText = ""
        let resp = await store.routeVoiceCommand(transcript: clean)
        if resp.intent != "stage_exec" && autoSpeakVoiceReplies {
            let spoken = resp.spoken_summary.trimmingCharacters(in: .whitespacesAndNewlines)
            voiceRouter.speak(spoken.isEmpty ? resp.reply : spoken)
        }
    }
}

private struct MessageBubbleView: View {
    @EnvironmentObject private var store: OperatorStore
    let bubble: ChatBubble
    let isStreaming: Bool

    var body: some View {
        if bubble.role == "user" {
            userMessage
        } else {
            assistantMessage
        }
    }

    private var userMessage: some View {
        VStack(alignment: .trailing, spacing: OpSpace.sm) {
            if bubble.hasImage || bubble.attachedURL != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OpSpace.sm) { attachmentLabels }
                    VStack(alignment: .trailing, spacing: OpSpace.xs) { attachmentLabels }
                }
                .font(OpFont.caption)
            }
            if !bubble.content.isEmpty {
                Text(bubble.content)
                    .font(OpFont.body)
                    .foregroundStyle(OpTheme.ink)
                    .textSelection(.enabled)
                    .padding(.horizontal, OpSpace.lg)
                    .padding(.vertical, OpSpace.md)
                    .opCard(radius: OpRadius.panel, stroke: OpSignal.ready.border, fill: OpTheme.elevated)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, OpSpace.xxl)
    }

    @ViewBuilder private var attachmentLabels: some View {
        if bubble.hasImage {
            Label("Screenshot", systemImage: "photo")
                .foregroundStyle(OpTheme.mint)
                .padding(.horizontal, OpSpace.sm)
                .padding(.vertical, OpSpace.xs)
                .background(OpTheme.mintSoft, in: Capsule())
        }
        if let url = bubble.attachedURL {
            Label(URL(string: url)?.host ?? "URL", systemImage: "link")
                .foregroundStyle(OpTheme.sky)
                .padding(.horizontal, OpSpace.sm)
                .padding(.vertical, OpSpace.xs)
                .background(OpTheme.skySoft, in: Capsule())
        }
    }

    private var assistantMessage: some View {
        OpPanel(specular: false) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OpSpace.sm) { provenance }
                VStack(alignment: .leading, spacing: OpSpace.xs) { provenance }
            }
            .padding(.horizontal, OpSpace.lg)
            .padding(.top, OpSpace.md)

            if bubble.content.isEmpty && isStreaming {
                Text("▍").opTelemetry().foregroundStyle(OpTheme.mint).opInsetRow()
                    .accessibilityLabel("Generating response")
            } else {
                let blocks = ReplyBlock.parse(bubble.content)
                VStack(alignment: .leading, spacing: OpSpace.md) {
                    ForEach(blocks.indices, id: \.self) { index in
                        switch blocks[index] {
                        case .prose(let text):
                            if isStreaming {
                                Text(verbatim: text)
                                    .font(OpFont.body)
                                    .lineSpacing(OpSpace.xs)
                                    .padding(.horizontal, OpSpace.lg)
                            } else {
                                let markdown = try? AttributedString(markdown: text,
                                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
                                Text(markdown ?? AttributedString(text))
                                    .font(OpFont.body)
                                    .lineSpacing(OpSpace.xs)
                                    .padding(.horizontal, OpSpace.lg)
                            }
                        case .code(let code):
                            ScrollView(.horizontal) {
                                Text(verbatim: code)
                                    .opTelemetry()
                                    .fixedSize(horizontal: true, vertical: true)
                                    .padding(.horizontal, OpSpace.lg)
                                    .padding(.vertical, OpSpace.md)
                            }
                            .background(OpTheme.recessed)
                        }
                    }
                }
                .textSelection(.enabled)
                .foregroundStyle(OpTheme.ink)
                .padding(.vertical, OpSpace.md)
            }

            if !isStreaming && !bubble.content.isEmpty {
                OpDivider(inset: OpSpace.lg)
                messageActions
            }
        }
    }

    @ViewBuilder private var provenance: some View {
        Text(bubble.model ?? "OP")
            .opTelemetry()
            .foregroundStyle(OpTheme.mint)
        if !bubble.vaultSources.isEmpty {
            Text("\(bubble.vaultSources.count) vault note\(bubble.vaultSources.count == 1 ? "" : "s")")
                .font(OpFont.caption)
                .foregroundStyle(OpTheme.muted)
        }
    }

    private var messageActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: OpSpace.xs) { actions }
            HStack(spacing: OpSpace.xs) { actions }.labelStyle(.titleOnly)
            VStack(alignment: .leading, spacing: 0) { actions }
        }
        .padding(.horizontal, OpSpace.sm)
        .padding(.vertical, OpSpace.xs)
    }

    @ViewBuilder private var actions: some View {
        messageAction(icon: "doc.on.doc", label: "Copy") {
            UIPasteboard.general.string = bubble.content
            store.showToast("Copied")
        }
        messageAction(icon: "tray.and.arrow.down", label: "Vault") {
            let title = bubble.content.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "Operator Note"
            Task { await store.saveToObsidian(title: String(title.prefix(60)), body: bubble.content) }
        }
        messageAction(icon: "terminal", label: "Run Agent") {
            store.escalateToAgent(from: bubble.content)
        }
    }

    private func messageAction(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
        }
        .buttonStyle(OpGhostButtonStyle())
    }
}

// Parse only line fences. Ordinary inline markdown stays together, and an open
// fence keeps its entire body visible while the next chunk is arriving.
private enum ReplyBlock: Equatable {
    case prose(String)
    case code(String)

    static func parse(_ text: String) -> [ReplyBlock] {
        guard text.contains("```") else { return [.prose(text)] }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var blocks: [ReplyBlock] = []
        var start = 0
        var inCode = false

        func append(upTo end: Int) {
            guard start < end else { return }
            let body = lines[start..<end].joined(separator: "\n")
            if inCode {
                blocks.append(.code(body))
            } else if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(body))
            }
        }

        for (index, line) in lines.enumerated() {
            let fence = line.drop(while: { $0 == " " || $0 == "\t" })
            guard fence.hasPrefix("```") else { continue }
            let suffix = fence.dropFirst(3)
            if inCode {
                guard suffix.allSatisfy(\.isWhitespace) else { continue }
            } else {
                guard index + 1 < lines.count, !suffix.contains("`") else { continue }
            }
            append(upTo: index)
            start = index + 1
            inCode.toggle()
        }
        append(upTo: lines.count)
        return blocks.isEmpty ? [.prose(text)] : blocks
    }
}
