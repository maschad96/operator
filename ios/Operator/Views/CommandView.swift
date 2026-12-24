import PhotosUI
import SwiftUI
import UIKit

struct CommandView: View {
    @EnvironmentObject private var store: OperatorStore
    @StateObject private var speech = SpeechDictation()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @FocusState private var composerFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                modeAndContextBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)

                if store.mode == .brain {
                    playbookStrip
                        .padding(.bottom, 8)
                } else {
                    agentContextStrip
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }

                Divider().overlay(OpTheme.hairline)

                // Conversation / Empty State Canvas
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if store.mode == .agent && store.messages.isEmpty {
                                agentHeroCard
                            } else if store.messages.isEmpty {
                                brainHeroCard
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
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(OpTheme.mint)
                                    Text(status)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .foregroundStyle(OpTheme.muted)
                                }
                                .padding(.horizontal, 16)
                                .id("streaming-status")
                            }
                            Color.clear.frame(height: 8).id("bottom-anchor")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: store.messages.last?.content) { _, _ in
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                    }
                }

                if let micErr = speech.errorMessage {
                    Text(micErr)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OpTheme.crimson)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }

                composerBar
            }
            .background(OpTheme.canvas)
            .toolbar(.hidden, for: .navigationBar)
        }
        .onChange(of: store.shouldStartVoice, initial: true) { _, trigger in
            if trigger {
                store.shouldStartVoice = false
                if !speech.isRecording {
                    speech.toggle { text in
                        store.draftText = text
                    }
                }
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

    // MARK: - Top Status Header
    private var topBar: some View {
        HStack(spacing: 10) {
            Text("OP")
                .font(.system(size: 15, weight: .black, design: .monospaced))
                .foregroundStyle(OpTheme.canvas)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(OpTheme.mint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if store.isConnected {
                Menu {
                    Section("Brain Model") {
                        Button {
                            store.selectedModel = "auto"
                            store.savePreferences()
                            Haptics.tap()
                        } label: {
                            HStack {
                                Text("Auto (TensorFold + Vision)")
                                if store.selectedModel == "auto" { Image(systemName: "checkmark") }
                            }
                        }
                        ForEach(store.models.filter { $0.id != "auto" }) { m in
                            Button {
                                store.selectedModel = m.id
                                store.savePreferences()
                                Haptics.tap()
                            } label: {
                                HStack {
                                    Text(m.vision ? "\(m.label) · Vision" : m.label)
                                    if store.selectedModel == m.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        Task {
                            await store.refreshPulse()
                            await store.refreshModels()
                        }
                    } label: {
                        Label("Refresh Mac Status", systemImage: "arrow.clockwise")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(OpTheme.mint)
                            .frame(width: 7, height: 7)
                        Text(statusPillText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(OpTheme.muted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OpTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
                }
            } else {
                Button {
                    if store.isTailscaleError {
                        store.openTailscaleApp()
                    } else {
                        Task {
                            await store.refreshPulse()
                            await store.refreshModels()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isTailscaleError ? OpTheme.amber : OpTheme.crimson)
                            .frame(width: 7, height: 7)
                        Text(statusPillText)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OpTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
                }
            }

            Spacer()

            if !store.messages.isEmpty {
                Button {
                    store.newChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(OpTheme.muted)
                        .frame(width: 34, height: 34)
                        .background(OpTheme.surface, in: Circle())
                        .overlay(Circle().strokeBorder(OpTheme.hairline, lineWidth: 1))
                }
                .accessibilityLabel("New thread")
            }

            Button {
                store.showPairing = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OpTheme.muted)
                    .frame(width: 34, height: 34)
                    .background(OpTheme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(OpTheme.hairline, lineWidth: 1))
            }
            .accessibilityLabel("Connection settings")
        }
    }

    private var statusPillText: String {
        if store.isConnected {
            return "Mac · \(store.activeModelShortLabel)"
        }
        if store.isTailscaleError {
            return "Tailscale Off — Tap"
        }
        if !OperatorConfig.isConfigured {
            return "Pair Mac Hub"
        }
        return "Reconnecting…"
    }

    // MARK: - Mode Switch & Context Controls
    private var modeAndContextBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(CommandMode.allCases) { m in
                    Button {
                        store.mode = m
                        Haptics.tap()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: m == .brain ? "cpu" : "terminal")
                                .font(.system(size: 11, weight: .bold))
                            Text(m.rawValue)
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(store.mode == m ? OpTheme.canvas : OpTheme.muted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            store.mode == m
                                ? (m == .brain ? OpTheme.mint : OpTheme.amber)
                                : Color.clear,
                            in: Capsule()
                        )
                    }
                }
            }
            .padding(3)
            .background(OpTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))

            Spacer()

            if store.mode == .brain {
                HStack(spacing: 6) {
                    effortMenuPill
                    Button {
                        store.useVault.toggle()
                        store.savePreferences()
                        Haptics.tap()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Vault")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(store.useVault ? OpTheme.mint : OpTheme.muted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(store.useVault ? OpTheme.mint.opacity(0.14) : OpTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(store.useVault ? OpTheme.mint.opacity(0.4) : OpTheme.hairline, lineWidth: 1))
                    }
                }
            } else {
                HStack(spacing: 6) {
                    effortMenuPill
                    Menu {
                        Picker("Agent", selection: $store.selectedAgent) {
                            ForEach(store.availableAgents, id: \.self) { a in
                                Text(a.uppercased()).tag(a)
                            }
                        }
                        Divider()
                        Picker("Mode", selection: $store.agentExecutionMode) {
                            Label("Plan (Read-Only)", systemImage: "eye").tag("plan")
                            Label("Execute (Edit & Run)", systemImage: "bolt.fill").tag("execute")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(store.selectedAgent.uppercased())
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(OpTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(OpTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
                    }
                }
            }
        }
    }

    private var agentContextStrip: some View {
        Button {
            store.showProjectExplorer = true
            Haptics.tap()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(OpTheme.amber)
                Text(store.selectedWorkspaceLabel)
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(OpTheme.ink)
                    .lineLimit(1)
                Spacer()
                Text(store.agentExecutionMode == "execute" ? "EXEC" : "PLAN")
                    .font(.system(size: 9.5, weight: .black, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        (store.agentExecutionMode == "execute" ? OpTheme.amber : OpTheme.sky).opacity(0.22),
                        in: Capsule()
                    )
                    .foregroundStyle(store.agentExecutionMode == "execute" ? OpTheme.amber : OpTheme.sky)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(OpTheme.muted.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(OpTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
        }
    }

    private var effortMenuPill: some View {
        let lvl = EffortLevel(rawValue: store.selectedEffort) ?? .medium
        let tint: Color = (lvl == .persistent || lvl == .xhigh || lvl == .high) ? OpTheme.amber : (lvl == .low ? OpTheme.sky : OpTheme.muted)
        return Menu {
            Section("Reasoning Effort") {
                ForEach(EffortLevel.allCases) { item in
                    Button {
                        store.selectedEffort = item.rawValue
                        store.savePreferences()
                        Haptics.tap()
                    } label: {
                        HStack {
                            Text(item.label)
                            if store.selectedEffort == item.rawValue { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
        } label: {
            Text(lvl.shortLabel)
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(OpTheme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(tint.opacity(lvl == .medium ? 0.25 : 0.45), lineWidth: 1))
        }
        .accessibilityLabel("Reasoning effort")
    }

    // MARK: - 6-Chip Playbook Strip
    private var playbookStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Playbook.allCases) { pb in
                    let active = store.playbook == pb
                    Button {
                        store.playbook = pb
                        Haptics.tap()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: pb.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(pb.label)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(active ? OpTheme.mint : OpTheme.muted)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(active ? OpTheme.mint.opacity(0.14) : OpTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(active ? OpTheme.mint.opacity(0.45) : OpTheme.hairline, lineWidth: 1))
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Empty States
    private var brainHeroCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Operator Command")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                Text("Local Mac models, optional Markdown vault, and live coding agents — one thumb away.")
                    .font(.system(size: 14))
                    .foregroundStyle(OpTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)

            VStack(spacing: 10) {
                starterRow(icon: "sparkles", title: "Analyze a business or technical problem", subtitle: "Fast local reasoning with adjustable effort") {
                    store.playbook = .general
                    composerFocused = true
                }
                starterRow(icon: "link", title: "Distill a SaaS landing page or X link", subtitle: "Paste URL — pull signal & SaaS pitch angle") {
                    store.playbook = .distillURL
                    composerFocused = true
                }
                starterRow(icon: "waveform", title: "Voice dump → structured action plan", subtitle: "Tap mic, ramble 30s, save straight to vault") {
                    store.playbook = .voiceDocket
                    speech.toggle { store.draftText = $0 }
                }
                starterRow(icon: "terminal", title: "Dispatch Claude or Codex to a repo", subtitle: "Runs live on your Mac with streaming logs") {
                    store.mode = .agent
                    composerFocused = true
                }
            }
        }
    }

    private var agentHeroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Dispatch Agent")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(OpTheme.ink)
                    Text(store.agentExecutionMode == "execute" ? "EXECUTE" : "PLAN")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((store.agentExecutionMode == "execute" ? OpTheme.amber : OpTheme.sky).opacity(0.2), in: Capsule())
                        .foregroundStyle(store.agentExecutionMode == "execute" ? OpTheme.amber : OpTheme.sky)
                }
                Text("Runs headless \(store.selectedAgent.uppercased()) inside \(store.selectedWorkspaceLabel) on your Mac. Lock your phone anytime — stream stays saved in Runs.")
                    .font(.system(size: 14))
                    .foregroundStyle(OpTheme.muted)
            }
            .padding(.top, 10)

            VStack(spacing: 10) {
                starterRow(icon: "magnifyingglass", title: "Audit dirty changes & summarize risk", subtitle: "Read-only plan mode") {
                    store.agentExecutionMode = "plan"
                    store.draftText = "Check git status and recent diffs. Summarize what changed, any bugs/risks, and exact next step."
                }
                starterRow(icon: "checkmark.seal", title: "Run tests & report failures", subtitle: "Verify build health from your pocket") {
                    store.agentExecutionMode = "plan"
                    store.draftText = "Inspect the test suite and CI setup, run checks if safe, and give me a tight summary of status."
                }
                starterRow(icon: "hammer.fill", title: "Ship a small focused fix", subtitle: "Switch to Execute mode before sending") {
                    store.agentExecutionMode = "execute"
                    composerFocused = true
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "shield.checkmark.fill")
                    .foregroundStyle(OpTheme.mint)
                Text("Hard guardrail active: agents cannot delete photos/videos or run destructive wipes.")
                    .font(.system(size: 12))
                    .foregroundStyle(OpTheme.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opCard(radius: 14)
        }
    }

    private func starterRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(store.mode == .agent ? OpTheme.amber : OpTheme.mint)
                    .frame(width: 34, height: 34)
                    .background(OpTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OpTheme.ink)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(OpTheme.muted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OpTheme.muted.opacity(0.6))
            }
            .padding(12)
            .opCard(radius: 16)
        }
    }

    // MARK: - Bottom Composer
    private var composerBar: some View {
        VStack(spacing: 8) {
            if store.attachedImage != nil || store.attachedURL != nil {
                HStack(spacing: 8) {
                    if let img = store.attachedImage {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Button {
                                store.attachedImage = nil
                                store.attachedImageBase64 = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white, .black.opacity(0.75))
                            }
                            .offset(x: 5, y: -5)
                        }
                    }
                    if let u = store.attachedURL {
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                                .font(.system(size: 11))
                            Text(u)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Button { store.attachedURL = nil } label: {
                                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                            }
                        }
                        .foregroundStyle(OpTheme.mint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(OpTheme.mint.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
            }

            if speech.isRecording {
                HStack(spacing: 10) {
                    Circle().fill(OpTheme.crimson).frame(width: 8, height: 8)
                    Text("Listening…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(OpTheme.ink)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(OpTheme.mint)
                            .frame(width: max(8, geo.size.width * CGFloat(speech.audioLevel)), height: 5)
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 12)
                    Button("Done") {
                        speech.stop()
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(OpTheme.mint)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(OpTheme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(OpTheme.crimson.opacity(0.45), lineWidth: 1))
                .padding(.horizontal, 12)
            }

            VStack(spacing: 8) {
                TextField(
                    store.mode == .agent ? "Tell \(store.selectedAgent.uppercased()) what to do in \(store.selectedWorkspaceLabel)…" : store.playbook.placeholder,
                    text: $store.draftText,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .focused($composerFocused)
                .font(.system(size: 15))
                .foregroundStyle(OpTheme.ink)
                .padding(.horizontal, 14)
                .padding(.top, 12)

                HStack(spacing: 10) {
                    Button {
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
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(OpTheme.muted)
                            .frame(width: 34, height: 34)
                            .background(OpTheme.elevated, in: Circle())
                    }
                    .accessibilityLabel("Paste clipboard")

                    if store.mode == .brain {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Image(systemName: "photo")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(OpTheme.muted)
                                .frame(width: 34, height: 34)
                                .background(OpTheme.elevated, in: Circle())
                        }
                        .accessibilityLabel("Attach image read-only")
                    }

                    Spacer()

                    Button {
                        speech.toggle { text in
                            store.draftText = text
                        }
                    } label: {
                        Image(systemName: speech.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(speech.isRecording ? OpTheme.crimson : OpTheme.ink)
                            .frame(width: 38, height: 38)
                            .background(speech.isRecording ? OpTheme.crimson.opacity(0.18) : OpTheme.elevated, in: Circle())
                            .overlay(Circle().strokeBorder(speech.isRecording ? OpTheme.crimson.opacity(0.6) : OpTheme.hairline, lineWidth: 1))
                    }
                    .accessibilityLabel(speech.isRecording ? "Stop recording" : "Voice input")

                    if store.isStreaming {
                        Button {
                            store.stopStreaming()
                            Haptics.tap()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(OpTheme.crimson, in: Circle())
                        }
                    } else {
                        let canSend = !store.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.attachedImageBase64 != nil
                        Button {
                            if speech.isRecording { speech.stop() }
                            composerFocused = false
                            Task { await store.send() }
                        } label: {
                            Image(systemName: store.mode == .agent ? "bolt.fill" : "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(canSend ? OpTheme.canvas : OpTheme.muted)
                                .frame(width: 38, height: 38)
                                .background(
                                    canSend ? (store.mode == .agent ? OpTheme.amber : OpTheme.mint) : OpTheme.elevated,
                                    in: Circle()
                                )
                        }
                        .disabled(!canSend)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(OpTheme.hairline, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .background(OpTheme.canvas)
    }
}

private struct MessageBubbleView: View {
    @EnvironmentObject private var store: OperatorStore
    let bubble: ChatBubble
    let isStreaming: Bool

    var body: some View {
        if bubble.role == "user" {
            VStack(alignment: .trailing, spacing: 4) {
                if bubble.hasImage || bubble.attachedURL != nil {
                    HStack(spacing: 6) {
                        if bubble.hasImage {
                            Label("Screenshot", systemImage: "photo")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(OpTheme.mint)
                        }
                        if let u = bubble.attachedURL {
                            Label(URL(string: u)?.host ?? "URL", systemImage: "link")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(OpTheme.sky)
                        }
                    }
                }
                Text(bubble.content)
                    .font(.system(size: 15))
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(OpTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OpTheme.mint.opacity(0.28), lineWidth: 1))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 40)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(bubble.model ?? "OP")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(OpTheme.mint)
                    if !bubble.vaultSources.isEmpty {
                        Text("· \(bubble.vaultSources.count) vault note\(bubble.vaultSources.count == 1 ? "" : "s")")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(OpTheme.muted)
                    }
                }

                if bubble.content.isEmpty && isStreaming {
                    Text("▍")
                        .font(.system(size: 15, design: .monospaced))
                        .foregroundStyle(OpTheme.mint)
                } else {
                    Text((try? AttributedString(markdown: bubble.content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(bubble.content))
                        .font(.system(size: 15))
                        .foregroundStyle(OpTheme.ink)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }

                if !isStreaming && !bubble.content.isEmpty {
                    HStack(spacing: 10) {
                        actionChip(icon: "doc.on.doc", label: "Copy") {
                            UIPasteboard.general.string = bubble.content
                            store.showToast("Copied")
                        }
                        actionChip(icon: "tray.and.arrow.down", label: "Save Note") {
                            let title = bubble.content.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "Operator Note"
                            Task { await store.saveToObsidian(title: String(title.prefix(60)), body: bubble.content) }
                        }
                        actionChip(icon: "terminal", label: "Run Agent") {
                            store.escalateToAgent(from: bubble.content)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opCard(radius: 18)
        }
    }

    private func actionChip(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(OpTheme.muted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(OpTheme.elevated, in: Capsule())
        }
    }
}
