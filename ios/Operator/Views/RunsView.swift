import AVKit
import ImageIO
import SwiftUI
import UIKit

// Shared by the run sheets and their media tools.
struct RunChoiceRail<Content: View>: View {
    @Environment(\.pixelLength) private var pixel
    @ViewBuilder let content: () -> Content

    var body: some View {
        let rim = RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous)
        HStack(spacing: OpSpace.xxs, content: content)
            .padding(OpSpace.xxs)
            .background(OpTheme.recessed, in: rim)
            .overlay(rim.strokeBorder(OpTheme.hairline, lineWidth: pixel).allowsHitTesting(false))
    }
}

struct RunChoice: View {
    let title: String
    let selected: Bool
    var tint: Color = OpTheme.ink
    var singleLine = false
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            Text(title)
                .font(OpFont.label).opTabular()
                .foregroundStyle(selected ? tint : OpTheme.muted)
                .padding(.horizontal, OpSpace.sm)
                .padding(.vertical, OpSpace.xs)
                .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                .fixedSize(horizontal: singleLine, vertical: false)
                .frame(maxWidth: .infinity)
                .background(selected ? OpTheme.surfaceHover : .clear,
                            in: RoundedRectangle(cornerRadius: OpRadius.badge, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(OpPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    func runSheetSurface() -> some View {
        presentationBackground(OpTheme.canvas)
            .presentationCornerRadius(OpRadius.sheet)
    }
}

enum RunFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case agents = "Agents"
    case chats = "Chats"
    var id: String { rawValue }
}

struct RunsView: View {
    @EnvironmentObject private var store: OperatorStore
    @State private var filter: RunFilter = .all
    @State private var activeDetailRun: AgentRun?

    var filteredAgentThreads: [AgentThreadSummary] {
        switch filter {
        case .all, .agents: return store.agentThreads
        case .active: return store.agentThreads.filter(\.isActive)
        case .chats: return []
        }
    }

    var filteredBrainThreads: [ThreadSummary] {
        switch filter {
        case .all, .chats: return store.threads
        case .active, .agents: return []
        }
    }

    // Include intermediate turns when the run index already knows their root.
    private var pendingByRoot: [String: Int] {
        let pending = store.pendingApprovals.filter { $0.status == "pending" }
        guard !pending.isEmpty else { return [:] }
        var roots: [String: String] = [:]
        for run in store.runs { roots[run.id] = run.root_run_id ?? run.id }
        for thread in store.agentThreads { roots[thread.latest_run.id] = thread.root_id }
        var counts: [String: Int] = [:]
        for item in pending { counts[roots[item.run_id] ?? item.run_id, default: 0] += 1 }
        return counts
    }

    private var filters: some View {
        RunChoiceRail {
            ForEach(RunFilter.allCases) { choice in
                let count = store.activeRunsCount
                let title = choice == .active && count > 0 ? "Active (\(count))" : choice.rawValue
                RunChoice(title: title, selected: choice == filter, singleLine: true) {
                    guard filter != choice else { return }
                    filter = choice
                    Haptics.selection()
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    filters
                    ScrollView(.horizontal, showsIndicators: false) { filters }
                }
                .padding(.horizontal, OpSpace.lg)
                .padding(.vertical, OpSpace.sm)

                List {
                    if !filteredAgentThreads.isEmpty {
                        let counts = pendingByRoot
                        Section {
                            ForEach(filteredAgentThreads) { thread in
                                Button {
                                    activeDetailRun = thread.latest_run
                                } label: {
                                    AgentThreadRowView(thread: thread, pending: counts[thread.root_id] ?? 0)
                                        .opInsetRow(horizontal: 0)
                                }
                                .buttonStyle(OpPressStyle())
                                .listRowInsets(EdgeInsets(top: 0, leading: OpSpace.lg, bottom: 0, trailing: OpSpace.lg))
                                .listRowBackground(OpTheme.surface)
                                .listRowSeparatorTint(OpTheme.hairline)
                            }
                        } header: {
                            OpSectionHeader("Agent chats").textCase(nil)
                        }
                    }

                    if !filteredBrainThreads.isEmpty {
                        Section {
                            ForEach(filteredBrainThreads) { t in
                                Button {
                                    Task { await store.loadThread(id: t.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: OpSpace.sm) {
                                        HStack(alignment: .firstTextBaseline) {
                                            Text(t.title).font(OpFont.label).foregroundStyle(OpTheme.ink).lineLimit(2)
                                            Spacer(minLength: OpSpace.sm)
                                            Text("\(t.message_count)").opTelemetry()
                                                .foregroundStyle(OpTheme.muted)
                                                .accessibilityLabel("\(t.message_count) messages")
                                        }
                                        if let preview = t.preview, !preview.isEmpty {
                                            Text(preview).font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary).lineLimit(2)
                                        }
                                        let model = t.model.replacingOccurrences(of: "tensorfold:", with: "")
                                            .replacingOccurrences(of: "ollama:", with: "")
                                        Text("\(t.playbook.replacingOccurrences(of: "_", with: " ")) · \(model)")
                                            .opTelemetry().foregroundStyle(OpTheme.muted).lineLimit(2)
                                    }
                                    .opInsetRow(horizontal: 0)
                                    .accessibilityElement(children: .combine)
                                }
                                .buttonStyle(OpPressStyle())
                                .listRowInsets(EdgeInsets(top: 0, leading: OpSpace.lg, bottom: 0, trailing: OpSpace.lg))
                                .listRowBackground(OpTheme.surface)
                                .listRowSeparatorTint(OpTheme.hairline)
                            }
                        } header: {
                            OpSectionHeader("Saved Brain threads").textCase(nil)
                        }
                    }

                    if filteredAgentThreads.isEmpty && filteredBrainThreads.isEmpty {
                        ContentUnavailableView(
                            "No runs yet",
                            systemImage: "bolt.horizontal",
                            description: Text("Send a prompt or dispatch Codex/AGY from Command.")
                        )
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await store.refreshRunsAndThreads()
                }
            }
            .background(OpTheme.canvas)
            .navigationTitle("Runs")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .sheet(item: $activeDetailRun) { run in
                RunDetailView(initialRun: run)
                    .environmentObject(store)
                    .runSheetSurface()
            }
            .onChange(of: store.selectedRunID) { _, rid in
                if let rid {
                    if let match = store.runs.first(where: { $0.id == rid }) {
                        activeDetailRun = match
                    } else if let tmatch = store.agentThreads.first(where: { $0.latest_run.id == rid || $0.root_id == rid }) {
                        activeDetailRun = tmatch.latest_run
                    }
                    store.selectedRunID = nil
                }
            }
            .task {
                await store.refreshRunsAndThreads()
            }
        }
    }
}

private struct AgentThreadRowView: View {
    let thread: AgentThreadSummary

    let pending: Int

    @ViewBuilder private var status: some View {
        if pending > 0 {
            OpStatusPill(pending == 1 ? "1 approval" : "\(pending) approvals", signal: .pending,
                         systemImage: "exclamationmark.shield.fill")
                .accessibilityLabel(pending == 1 ? "1 pending approval" : "\(pending) pending approvals")
        } else if thread.isActive {
            OpStatusPill(thread.status == "queued" ? "Queued" : "Running", signal: .active,
                         systemImage: "waveform", active: true)
        } else if thread.status == "failed" {
            OpStatusPill("Failed", signal: .blocked, systemImage: "exclamationmark.triangle")
        } else {
            Text(thread.status == "completed" ? "Completed" : thread.status)
                .font(OpFont.caption).foregroundStyle(OpTheme.muted)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                Text(thread.title).font(OpFont.label).foregroundStyle(OpTheme.ink).lineLimit(2)
                Spacer(minLength: 0)
                Text(thread.turn_count == 1 ? "1 turn" : "\(thread.turn_count) turns")
                    .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted).layoutPriority(1)
            }
            HStack(spacing: OpSpace.sm) {
                status
                Text("\(thread.agent.uppercased()) · \(thread.mode == "execute" ? "EXEC" : "PLAN")")
                    .opTelemetry().foregroundStyle(OpTheme.inkSecondary)
                if pending > 0 {
                    Text(thread.status.capitalized)
                        .font(OpFont.caption)
                        .foregroundStyle(thread.isActive ? OpTheme.sky : OpTheme.muted)
                }
            }
            Text(thread.repo_name).opTelemetry().foregroundStyle(OpTheme.muted)
            if !thread.latest_run.summary.isEmpty {
                Text(thread.latest_run.summary)
                    .font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary).lineLimit(2)
            }
            let count = thread.latest_run.artifacts.count
            if count > 0 {
                Label(count == 1 ? "1 screenshot" : "\(count) screenshots", systemImage: "photo.stack")
                    .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct RunDetailView: View {
    @EnvironmentObject private var store: OperatorStore
    @EnvironmentObject private var notifications: NotificationManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var speech = SpeechDictation()
    let initialRun: AgentRun

    @State private var turns: [AgentRun] = []
    @State private var latestEvents: [RunEvent] = []
    @State private var followupText = ""
    @State private var nextMode: String = "plan"
    @State private var nextEffort: String = OperatorConfig.defaultEffort
    @State private var codexGlobalEffort: String?
    @State private var referencedTurnNumber: Int?
    @State private var referencedRun: AgentRun?
    @State private var showLogsSheet = false
    @State private var showCommitSheet = false
    @State private var showIOSInstallSheet = false
    private enum RunCommand: String, Identifiable {
        case review, worktree, handoff
        var id: String { rawValue }
    }

    @State private var headerHeight: CGFloat?
    @State private var command: RunCommand?
    @State private var showLivePreview = false
    @State private var liveGitState: RepoGitState?
    @State private var liveIOSState: IOSProjectState?
    @State private var isDispatching = false
    @State private var isReviewBusy = false
    @State private var isWorktreeBusy = false
    @State private var confirmMergeWorktree = false
    @State private var confirmDiscardWorktree = false
    @State private var lastCreatedPRURL: String?
    @State private var streamTask: Task<Void, Never>?
    @FocusState private var inputFocused: Bool

    init(initialRun: AgentRun) {
        self.initialRun = initialRun
        _turns = State(initialValue: [initialRun])
        _nextMode = State(initialValue: initialRun.mode)
        _nextEffort = State(initialValue: initialRun.effort ?? OperatorConfig.defaultEffort)
    }

    private var latestRun: AgentRun {
        turns.last ?? initialRun
    }

    private var latestActivityLine: String? {
        latestEvents.last(where: { $0.kind == "status" || $0.kind == "stderr" })?.text
    }

    private var latestLiveText: String {
        let chunks = latestEvents.filter { $0.kind == "result" || $0.kind == "text" || $0.kind == "stdout" }
        if let res = chunks.last(where: { $0.kind == "result" }) { return res.text }
        return chunks.map(\.text).joined(separator: "\n")
    }

    private var pendingApprovalsForRun: [ApprovalItem] {
        let runIDs = Set(turns.map(\.id) + [initialRun.id])
        return notifications.pendingApprovals.filter { runIDs.contains($0.run_id) && $0.status == "pending" }
    }

    private var lowQuotaProviderForRun: ProviderUsage? {
        guard let providers = store.usage?.providers else { return nil }
        let targetProvider = latestRun.agent == "agy" ? "gemini" : latestRun.agent
        guard let match = providers.first(where: { $0.provider == targetProvider }) else { return nil }
        let isLow = (match.low_quota == true)
            || ((match.min_remaining_percent ?? 100) <= 15)
            || match.buckets.contains(where: { $0.remaining_percent <= 15 })
        return isLow ? match : nil
    }

    private var otherReviewAgents: [String] {
        let others = store.availableAgents.filter { $0 != latestRun.agent }
        return others.isEmpty ? ["claude", "codex", "gemini"].filter { $0 != latestRun.agent } : others
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    VStack(spacing: 0) {
                        // Keep the header intrinsic until long approvals need their own scroll region.
                        ScrollView {
                            runHeader
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: headerHeight.map { min($0, viewport.size.height * 0.64) })
                        OpDivider()
                        transcript
                    }
                }
                OpDivider()
                composerFooter
            }
            .background(OpTheme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    if let ghStr = liveGitState?.github_url, let ghURL = URL(string: ghStr) {
                        Button {
                            UIApplication.shared.open(ghURL)
                            Haptics.tap()
                        } label: {
                            HStack(spacing: 6) {
                                GitHubMarkIcon()
                                    .fill(OpTheme.ink)
                                    .frame(width: OpSpace.lg, height: OpSpace.lg)
                                    .accessibilityHidden(true)
                                Text(latestRun.repo_name)
                                    .font(OpFont.section)
                                    .foregroundStyle(OpTheme.ink)
                                    .lineLimit(1)
                            }
                            .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Open \(latestRun.repo_name) on GitHub")
                    } else {
                        Text(latestRun.repo_name)
                            .font(OpFont.section)
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLogsSheet = true
                    } label: {
                        Label("Logs", systemImage: "terminal")
                            .font(OpFont.label).frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                    }
                }
            }
            .sheet(isPresented: $showLivePreview) {
                LivePreviewSheet(
                    run: latestRun,
                    client: store.client,
                    onSendAnnotation: { prompt, imageBase64, annotations in
                        try await sendAnnotatedFollowup(
                            prompt: prompt,
                            imageBase64: imageBase64,
                            annotations: annotations
                        )
                    }
                )
                .runSheetSurface()
            }
            .sheet(isPresented: $showLogsSheet) {
                RunLogsSheet(run: latestRun, events: latestEvents)
                    .runSheetSurface()
            }
            .sheet(isPresented: $showIOSInstallSheet) {
                IOSInstallSheet(run: latestRun, initialState: liveIOSState) { updatedState in
                    liveIOSState = updatedState
                }
                .environmentObject(store)
                .runSheetSurface()
            }
            .sheet(isPresented: $showCommitSheet) {
                CommitSheet(run: latestRun, gitState: liveGitState) { result in
                    liveGitState = nil
                    if let pr = result.pr_url, !pr.isEmpty {
                        lastCreatedPRURL = pr
                    }
                    Task {
                        if let gs = try? await store.client.fetchRunGit(runID: latestRun.id) {
                            liveGitState = gs
                        }
                        if let resp = try? await store.client.fetchRunThread(id: latestRun.id) {
                            turns = resp.runs
                        }
                        await store.refreshRunsAndThreads()
                        await store.refreshProjects(forceRefresh: true)
                    }
                    if let prURL = result.pr_url, !prURL.isEmpty {
                        store.showToast("Committed & opened PR")
                    } else if let prErr = result.pr_error, !prErr.isEmpty {
                        store.showToast("Committed \(result.hash) (PR failed: \(prErr))", isError: true)
                    } else if let pushErr = result.push_error, !pushErr.isEmpty {
                        store.showToast("Committed \(result.hash) (push failed: \(pushErr))", isError: true)
                    } else if result.pushed {
                        store.showToast("Committed & pushed \(result.hash)")
                    } else {
                        store.showToast("Committed \(result.hash) · \(result.subject)")
                    }
                }
                .environmentObject(store)
                .runSheetSurface()
            }
            .sheet(item: $command) { action in
                commandSheet(action)
                    .presentationDetents([.medium, .large])
                    .runSheetSurface()
            }
            .task {
                notifications.activeRunIdForSuppression = latestRun.id
                await notifications.refreshPendingApprovals(client: store.client)
                await loadThreadAndStream()
            }
            .onChange(of: latestRun.id) { _, newID in
                notifications.activeRunIdForSuppression = newID
            }
            .onDisappear {
                if notifications.activeRunIdForSuppression == latestRun.id {
                    notifications.activeRunIdForSuppression = nil
                }
                streamTask?.cancel()
                if speech.isRecording { speech.stop() }
            }
        }
    }

    private var transcript: some View {
        // Full Multi-Turn Chat History (VStack prevents LazyVStack clipping when keyboard resizes viewport)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.lg) {
                    ForEach(Array(turns.enumerated()), id: \.element.id) { idx, turn in
                        let isLast = idx == turns.count - 1
                        if idx > 0 { OpDivider() }
                        TurnChatView(
                            turn: turn,
                            turnNumber: idx + 1,
                            isLatest: isLast,
                            canExecute: !latestRun.isActive,
                            liveText: isLast && turn.isActive ? latestLiveText : nil,
                            liveActivity: isLast && turn.isActive ? latestActivityLine : nil,
                            onCopy: { text in
                                UIPasteboard.general.string = text
                                store.showToast("Copied")
                            },
                            onSaveObsidian: { text in
                                Task {
                                    await store.saveToObsidian(
                                        title: "\(turn.agent)-\(turn.repo_name)-turn\(idx + 1)",
                                        body: text
                                    )
                                }
                            },
                            onExecutePlan: {
                                nextMode = "execute"
                                referencedTurnNumber = idx + 1
                                referencedRun = turn
                                followupText = isLast
                                    ? "Implement the plan above cleanly in \(turn.repo_name), run checks, and summarize changes."
                                    : "Implement the plan from Turn \(idx + 1) cleanly in \(turn.repo_name), run checks, and summarize changes."
                                Haptics.firm()
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                    proxy.scrollTo(turn.id, anchor: .top)
                                }
                            },
                            onAnnotatedFollowup: { prompt, imageBase64, annotations in
                                try await sendAnnotatedFollowup(
                                    prompt: prompt,
                                    imageBase64: imageBase64,
                                    annotations: annotations
                                )
                            }
                        )
                        .id(turn.id)
                    }
                    Color.clear.frame(height: 16).id("chat-end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OpSpace.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: turns.count) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo("chat-end", anchor: .bottom)
                }
            }
            .onChange(of: latestEvents.count) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                    proxy.scrollTo("chat-end", anchor: .bottom)
                }
            }
            .onChange(of: inputFocused) { _, focused in
                if focused, referencedRun == nil {
                    Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            proxy.scrollTo("chat-end", anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Run controls

    private var showInstall: Bool {
        !latestRun.isActive && (liveIOSState?.is_ios == true || liveIOSState?.is_mobile == true || liveIOSState?.is_android == true)
    }

    private var showCommit: Bool {
        !latestRun.isActive && liveGitState?.is_git == true && (liveGitState?.changed_count ?? 0) > 0
    }

    private var runHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: OpSpace.sm) {
                Text(latestRun.agent.uppercased()).font(OpFont.label).foregroundStyle(OpTheme.ink)
                if latestRun.isActive {
                    OpStatusPill(latestRun.mode == "execute" ? "Executing" : "Planning",
                                 signal: .active, systemImage: "waveform", active: true)
                } else if latestRun.status == "failed" {
                    OpStatusPill("Failed", signal: .blocked, systemImage: "exclamationmark.triangle")
                } else {
                    Text(latestRun.status == "completed" ? "Completed" : latestRun.status)
                        .font(OpFont.caption).foregroundStyle(OpTheme.inkSecondary)
                }
                if !latestRun.isActive && !showInstall && !showCommit && latestRun.session_id != nil {
                    Label("Linked", systemImage: "link").font(OpFont.caption).foregroundStyle(OpTheme.mint)
                }
                Spacer(minLength: 0)
                Text(turns.count == 1 ? "1 turn" : "\(turns.count) turns")
                    .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            }
            .opInsetRow(vertical: OpSpace.sm)
            .accessibilityElement(children: .combine)

            if showInstall || showCommit {
                if typeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: OpSpace.sm) { deliveryActions }
                        VStack(spacing: OpSpace.sm) { deliveryActions }
                    }
                    .padding(.horizontal, OpSpace.lg).padding(.bottom, OpSpace.sm)
                } else {
                    HStack(spacing: OpSpace.sm) { deliveryActions }
                        .padding(.horizontal, OpSpace.lg).padding(.bottom, OpSpace.sm)
                }
            }
            OpDivider(inset: OpSpace.lg)
            runActionsStrip
            if !pendingApprovalsForRun.isEmpty { pendingApprovalsSection }
            if let pr = lastCreatedPRURL, let url = URL(string: pr) {
                HStack(spacing: OpSpace.sm) {
                    Label("PR created", systemImage: "arrow.triangle.pull")
                        .font(OpFont.label).foregroundStyle(OpTheme.ink)
                    Spacer(minLength: 0)
                    Button("Open PR") {
                        UIApplication.shared.open(url)
                        Haptics.tap()
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                    Button { lastCreatedPRURL = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(OpGhostButtonStyle())
                        .accessibilityLabel("Dismiss PR link")
                }
                .padding(.horizontal, OpSpace.lg)
                .background(OpTheme.mintSoft)
            }
        }
        .background(OpTheme.rail)
    }

    @ViewBuilder private var deliveryActions: some View {
        if showInstall {
            let ready = liveIOSState?.device_connected == true || liveIOSState?.ota_capable == true || liveIOSState?.adb_connected == true
            let building = liveIOSState?.latest_build?.isActive == true
            Button {
                showIOSInstallSheet = true
                Haptics.tap()
            } label: {
                HStack(spacing: OpSpace.xs) {
                    if building {
                        ProgressView().controlSize(.small).tint(OpTheme.sky)
                    } else {
                        Image(systemName: "iphone.and.arrow.forward").accessibilityHidden(true)
                    }
                    Text(building ? "Building" : "Install").lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpHairlineButtonStyle(tint: ready || building ? OpTheme.sky : OpTheme.amber))
        }
        if showCommit, let git = liveGitState {
            Button {
                showCommitSheet = true
                Haptics.tap()
            } label: {
                Text("Commit (\(git.changed_count))").opTabular().lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpHairlineButtonStyle(tint: OpTheme.mint))
        }
    }

    private var runActionsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OpSpace.xs) {
                Button {
                    showLivePreview = true
                    Haptics.tap()
                } label: {
                    Label("Preview", systemImage: "safari")
                }
                if !latestRun.isActive && !otherReviewAgents.isEmpty {
                    Button {
                        command = .review
                    } label: {
                        if isReviewBusy {
                            ProgressView().controlSize(.small).accessibilityLabel("Requesting review")
                        } else {
                            Label("Review", systemImage: "checkmark.shield")
                        }
                    }
                    .disabled(isReviewBusy)
                }
                if let provider = lowQuotaProviderForRun, !latestRun.isActive {
                    Button {
                        command = .handoff
                    } label: {
                        Label("Handoff · \(remaining(for: provider))% left", systemImage: "arrow.right.arrow.left")
                            .opTabular()
                    }
                    .buttonStyle(OpGhostButtonStyle(tint: OpTheme.amber))
                }
                if latestRun.is_worktree == true {
                    Button {
                        command = .worktree
                    } label: {
                        Label("Worktree", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(isWorktreeBusy)
                }
            }
            .buttonStyle(OpGhostButtonStyle())
            .padding(.horizontal, OpSpace.sm)
        }
    }

    private var pendingApprovalsSection: some View {
        VStack(spacing: OpSpace.md) {
            ForEach(pendingApprovalsForRun) { approval in
                OpPanel(stroke: OpSignal.pending.border) {
                    VStack(alignment: .leading, spacing: OpSpace.sm) {
                        OpStatusPill("Approval · \(approval.risk_category)", signal: .pending,
                                     systemImage: "exclamationmark.shield")
                        Text(approval.title).font(OpFont.section).foregroundStyle(OpTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .opInsetRow()
                    if !approval.command_preview.isEmpty {
                        Text(approval.command_preview).opTelemetry().foregroundStyle(OpTheme.inkSecondary)
                            .textSelection(.enabled).opInsetRow().background { OpTheme.recessed }
                    }
                    HStack(spacing: OpSpace.md) {
                        Button(role: .destructive) {
                            Task { await store.decideApproval(approvalId: approval.id, decision: "deny") }
                        } label: {
                            Text("Deny").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OpHairlineButtonStyle())
                        OpPrimaryButton("Allow", systemImage: "checkmark") {
                            Task { await store.decideApproval(approvalId: approval.id, decision: "allow") }
                        }
                    }
                    .opInsetRow()
                }
            }
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.bottom, OpSpace.md)
    }

    private func remaining(for provider: ProviderUsage) -> Int {
        Int((provider.min_remaining_percent ?? provider.buckets.map(\.remaining_percent).min() ?? 0).rounded())
    }

    @ViewBuilder private func commandSheet(_ action: RunCommand) -> some View {
        switch action {
        case .review:
            ReviewSheet(run: latestRun, agents: otherReviewAgents, busy: isReviewBusy) { agent in
                command = nil
                Task { await triggerReview(with: agent) }
            }
        case .handoff:
            if let provider = lowQuotaProviderForRun {
                let fallback = provider.recommended_fallback
                    ?? store.usage?.recommended_fallback
                    ?? otherReviewAgents.first
                    ?? "claude"
                HandoffSheet(run: latestRun, provider: provider.label, percent: remaining(for: provider), target: fallback) {
                    command = nil
                    Task { await triggerHandoff(to: fallback) }
                }
            } else {
                CommandSheet(title: "Handoff", run: latestRun) {
                    Text("The low quota alert has cleared.").font(OpFont.body).foregroundStyle(OpTheme.inkSecondary)
                }
            }
        case .worktree:
            WorktreeSheet(run: latestRun, busy: isWorktreeBusy, confirmMerge: $confirmMergeWorktree,
                          confirmDiscard: $confirmDiscardWorktree) { cleanup in
                command = nil
                Task { await performWorktreeMerge(cleanup: cleanup) }
            } discard: {
                command = nil
                Task { await performWorktreeDiscard() }
            }
        }
    }

    private func sendAnnotatedFollowup(
        prompt: String,
        imageBase64: String,
        annotations: [AnnotationPin]
    ) async throws {
        let next = try await store.followupAgentRun(
            runId: latestRun.id,
            prompt: prompt,
            mode: "execute",
            effort: nextEffort,
            imageBase64: imageBase64,
            annotations: annotations
        )
        turns.append(next)
        latestEvents = []
        startStreaming(runID: next.id)
    }

    private func triggerReview(with targetAgent: String) async {
        isReviewBusy = true
        defer { isReviewBusy = false }
        Haptics.firm()
        do {
            let review = try await store.reviewRun(runId: latestRun.id, targetAgent: targetAgent)
            turns = [review]
            latestEvents = []
            startStreaming(runID: review.id)
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func triggerHandoff(to targetAgent: String) async {
        Haptics.firm()
        do {
            let next = try await store.handoffRun(runId: latestRun.id, targetAgent: targetAgent)
            turns = [next]
            latestEvents = []
            startStreaming(runID: next.id)
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func performWorktreeMerge(cleanup: Bool) async {
        isWorktreeBusy = true
        defer { isWorktreeBusy = false }
        do {
            _ = try await store.mergeWorktree(runId: latestRun.id, cleanup: cleanup)
            if let gs = try? await store.client.fetchRunGit(runID: latestRun.id) {
                liveGitState = gs
            }
            if let resp = try? await store.client.fetchRunThread(id: latestRun.id) {
                turns = resp.runs
            }
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func performWorktreeDiscard() async {
        isWorktreeBusy = true
        defer { isWorktreeBusy = false }
        do {
            _ = try await store.deleteWorktree(runId: latestRun.id)
            if let resp = try? await store.client.fetchRunThread(id: latestRun.id) {
                turns = resp.runs
            }
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private var composerFooter: some View {
        VStack(spacing: OpSpace.xs) {
            if latestRun.isActive {
                HStack(spacing: OpSpace.sm) {
                    if let activity = latestActivityLine {
                        Text(activity).opTelemetry().foregroundStyle(OpTheme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button(role: .destructive) {
                        Task {
                            try? await store.client.stopAgentRun(id: latestRun.id)
                            store.showToast("Stop signal sent")
                        }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(OpFont.label).foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, OpSpace.lg)
                            .frame(minHeight: OpSpace.hit)
                            .background(OpTheme.crimson, in: RoundedRectangle(cornerRadius: OpRadius.control))
                    }
                    .buttonStyle(OpPressStyle())
                    .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OpSpace.sm) {
                        modeSelector
                        effortMenu
                        followupScope
                        Spacer(minLength: 0)
                        hideKeyboardButton
                    }
                    VStack(alignment: .leading, spacing: OpSpace.xs) {
                        HStack(spacing: OpSpace.sm) {
                            ViewThatFits(in: .horizontal) {
                                modeAndEffort
                                ScrollView(.horizontal, showsIndicators: false) { modeAndEffort }
                            }
                            Spacer(minLength: 0)
                            hideKeyboardButton
                        }
                        followupScope
                    }
                }

                if let turnNum = referencedTurnNumber, referencedRun != nil {
                    HStack(spacing: OpSpace.sm) {
                        Label("Full plan from Turn \(turnNum) attached", systemImage: "bolt")
                            .font(OpFont.caption).opTabular()
                        Spacer(minLength: 0)
                        Button {
                            referencedTurnNumber = nil
                            referencedRun = nil
                            Haptics.tap()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(OpGhostButtonStyle(tint: OpTheme.amber))
                        .accessibilityLabel("Remove plan reference")
                    }
                    .foregroundStyle(OpTheme.amber)
                    .padding(.leading, OpSpace.sm)
                    .background(OpTheme.amberSoft)
                }
                followupEntry
            }
        }
        .padding(.horizontal, OpSpace.lg)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }

    private var modeSelector: some View {
        RunChoiceRail {
            modeButton(id: "plan", label: "PLAN", color: OpTheme.sky)
            modeButton(id: "execute", label: "EXEC", color: OpTheme.amber)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var modeAndEffort: some View {
        HStack(spacing: OpSpace.sm) {
            modeSelector
            effortMenu
        }
    }

    private var followupScope: some View {
        Text(nextMode == "execute" ? "Edits \(latestRun.repo_name)" : "Read-only")
            .font(OpFont.caption)
            .foregroundStyle(nextMode == "execute" ? OpTheme.amber : OpTheme.muted)
            .lineLimit(2)
    }

    @ViewBuilder private var hideKeyboardButton: some View {
        if inputFocused {
            Button { inputFocused = false } label: {
                Image(systemName: "keyboard.chevron.compact.down")
            }
            .buttonStyle(OpGhostButtonStyle())
            .accessibilityLabel("Hide keyboard")
        }
    }

    private var followupEntry: some View {
        HStack(alignment: .bottom, spacing: OpSpace.xs) {
            TextField(
                nextMode == "execute"
                    ? "Tell \(latestRun.agent.uppercased()) what to build/edit…"
                    : "Follow up with \(latestRun.agent.uppercased())…",
                text: $followupText,
                axis: .vertical
            )
            .lineLimit(1...4)
            .focused($inputFocused)
            .font(OpFont.body)
            .foregroundStyle(OpTheme.ink)
            .padding(.horizontal, OpSpace.md)
            .padding(.vertical, OpSpace.sm)
            .frame(minHeight: OpSpace.hit)
            .background(OpTheme.recessed, in: RoundedRectangle(cornerRadius: OpRadius.control))

            Button {
                speech.toggle { text in followupText = text }
            } label: {
                Image(systemName: speech.isRecording ? "stop.fill" : "mic.fill")
                    .opPulse(active: speech.isRecording)
            }
            .buttonStyle(OpGhostButtonStyle(tint: speech.isRecording ? OpTheme.crimson : OpTheme.ink))
            .accessibilityLabel(speech.isRecording ? "Stop dictation" : "Dictate follow-up")

            let canSend = !followupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isDispatching
            Button {
                Task { await sendFollowup() }
            } label: {
                Image(systemName: nextMode == "execute" ? "bolt.fill" : "arrow.up")
                    .font(OpFont.section)
                    .foregroundStyle(canSend ? OpTheme.canvas : OpTheme.inkSecondary)
                    .frame(width: OpSpace.hit, height: OpSpace.hit)
                    .background(canSend ? (nextMode == "execute" ? OpTheme.amber : OpTheme.mint) : OpTheme.surfaceHover,
                                in: RoundedRectangle(cornerRadius: OpRadius.control))
            }
            .buttonStyle(OpPressStyle())
            .accessibilityLabel(nextMode == "execute" ? "Send and execute" : "Send follow-up")
            .disabled(!canSend)
        }
    }

    private func modeButton(id: String, label: String, color: Color) -> some View {
        RunChoice(title: label, selected: nextMode == id, tint: color) {
            guard nextMode != id else { return }
            nextMode = id
            Haptics.selection()
        }
    }

    private var effortMenu: some View {
        let curEffort = EffortLevel(rawValue: nextEffort) ?? .medium
        return Menu {
            Section("Turn effort") {
                ForEach(EffortLevel.allCases) { item in
                    Button {
                        guard nextEffort != item.rawValue else { return }
                        nextEffort = item.rawValue
                        Haptics.selection()
                    } label: {
                        HStack {
                            Text(item.label)
                            if nextEffort == item.rawValue { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(nextEffort == item.rawValue ? .isSelected : [])
                }
            }
            Section("Save effort") {
                Button {
                    store.selectedEffort = nextEffort
                    store.savePreferences()
                    store.showToast("Default effort pinned: \(curEffort.shortLabel)")
                } label: {
                    Label(
                        store.selectedEffort == nextEffort
                            ? "Operator default · \(curEffort.shortLabel)"
                            : "Pin \(curEffort.shortLabel) as Operator default",
                        systemImage: store.selectedEffort == nextEffort ? "checkmark.circle.fill" : "pin"
                    )
                }
                if latestRun.agent == "codex" {
                    Button {
                        Task { await saveCodexGlobalEffort(curEffort) }
                    } label: {
                        Label(
                            codexGlobalEffort == curEffort.rawValue
                                ? "Codex config · \(curEffort.shortLabel)"
                                : "Set ~/.codex default to \(curEffort.shortLabel)",
                            systemImage: codexGlobalEffort == curEffort.rawValue ? "checkmark.shield.fill" : "externaldrive.badge.checkmark"
                        )
                    }
                }
            }
        } label: {
            HStack(spacing: OpSpace.xs) {
                Text(curEffort.shortLabel).opTelemetry()
                Image(systemName: "chevron.down").font(OpFont.caption)
            }
        }
        .buttonStyle(OpHairlineButtonStyle(tint: curEffort == .high || curEffort == .xhigh || curEffort == .persistent ? OpTheme.amber : OpTheme.ink))
        .accessibilityLabel("Turn effort")
        .accessibilityValue(curEffort.label)
    }

    private func saveCodexGlobalEffort(_ level: EffortLevel) async {
        do {
            let saved = try await store.client.setCodexEffort(level.rawValue)
            codexGlobalEffort = saved
            store.selectedEffort = saved
            store.savePreferences()
            store.showToast("Saved \(level.shortLabel) to ~/.codex/config.toml")
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func sendFollowup() async {
        let p = followupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return }
        if speech.isRecording { speech.stop() }
        inputFocused = false
        isDispatching = true
        defer { isDispatching = false }
        let refID = referencedRun?.id
        followupText = ""
        referencedTurnNumber = nil
        referencedRun = nil
        Haptics.firm()
        do {
            let next = try await store.followupAgentRun(
                runId: latestRun.id,
                prompt: p,
                mode: nextMode,
                effort: nextEffort,
                referenceRunID: refID
            )
            turns.append(next)
            latestEvents = []
            startStreaming(runID: next.id)
        } catch {
            followupText = p
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func loadThreadAndStream() async {
        if latestRun.agent == "codex", let eff = try? await store.client.fetchCodexEffort() {
            codexGlobalEffort = eff
        }
        if let gs = try? await store.client.fetchRunGit(runID: initialRun.id) {
            liveGitState = gs
        }
        if let ios = try? await store.client.fetchRunIOS(runID: initialRun.id) {
            liveIOSState = ios
        }
        do {
            let resp = try await store.client.fetchRunThread(id: initialRun.id)
            if !resp.runs.isEmpty {
                turns = resp.runs
                latestEvents = resp.latest_events
                if let last = resp.runs.last {
                    nextMode = last.mode
                    nextEffort = last.effort ?? OperatorConfig.defaultEffort
                    if last.isActive {
                        startStreaming(runID: last.id)
                    }
                }
                return
            }
        } catch {
            // Fallback to single run detail if older hub
        }
        if let det = try? await store.client.fetchRunDetail(id: initialRun.id) {
            turns = [det.run]
            latestEvents = det.events
            nextMode = det.run.mode
            if det.run.isActive {
                startStreaming(runID: det.run.id)
            }
        }
    }

    private func startStreaming(runID: String) {
        streamTask?.cancel()
        let lastSeq = latestEvents.last?.seq ?? 0
        streamTask = Task {
            do {
                try await store.client.streamRunEvents(runID: runID, afterSeq: lastSeq) { kind, rawJSON in
                    await MainActor.run {
                        guard let jsonData = rawJSON.data(using: .utf8),
                              let data = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { return }
                        if kind == "event",
                           let seq = data["seq"] as? Int,
                           let evKind = data["kind"] as? String,
                           let text = data["text"] as? String,
                           let ts = data["created_at"] as? String {
                            if !self.latestEvents.contains(where: { $0.seq == seq }) {
                                self.latestEvents.append(RunEvent(seq: seq, kind: evKind, text: text, created_at: ts))
                            }
                            let currentRun = self.latestRun
                            NotificationManager.shared.startOrUpdateLiveActivity(
                                for: currentRun,
                                phase: currentRun.mode == "execute" ? "Executing" : "Planning",
                                progress: min(0.92, 0.2 + Double(self.latestEvents.count) * 0.04),
                                elapsedSeconds: OperatorStore.elapsedSeconds(for: currentRun),
                                screenshotCount: currentRun.artifacts.count,
                                dirtyCount: self.liveGitState?.changed_count ?? 0,
                                lastLine: text
                            )
                        } else if kind == "done" {
                            Task {
                                if let resp = try? await store.client.fetchRunThread(id: runID) {
                                    self.turns = resp.runs
                                    self.latestEvents = resp.latest_events
                                }
                                if let gs = try? await store.client.fetchRunGit(runID: runID) {
                                    self.liveGitState = gs
                                }
                                if let ios = try? await store.client.fetchRunIOS(runID: runID) {
                                    self.liveIOSState = ios
                                }
                                let finishedRun = self.turns.last(where: { $0.id == runID }) ?? self.latestRun
                                NotificationManager.shared.endLiveActivity(
                                    runId: runID,
                                    status: finishedRun.status,
                                    screenshotCount: finishedRun.artifacts.count,
                                    dirtyCount: self.liveGitState?.changed_count ?? 0,
                                    summary: finishedRun.summary
                                )
                                await store.refreshRunsAndThreads()
                            }
                        }
                    }
                }
            } catch {
                // Keep visible state
            }
        }
    }
}

private struct CommandSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let run: AgentRun
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.md) {
                    OpSectionHeader("Run")
                    OpPanel {
                        OpKeyValueRow("Repository", value: run.repo_name)
                        OpDivider(inset: OpSpace.lg)
                        OpKeyValueRow("Agent", value: run.agent.uppercased())
                        if run.is_worktree == true {
                            OpDivider(inset: OpSpace.lg)
                            OpKeyValueRow("Branch", value: run.worktree_branch ?? "op/\(run.id.prefix(6))")
                        }
                    }
                    content()
                }
                .padding(OpSpace.lg)
            }
            .background(OpTheme.canvas)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private struct ReviewSheet: View {
    let run: AgentRun
    let agents: [String]
    let busy: Bool
    let review: (String) -> Void

    var body: some View {
        CommandSheet(title: "Review diff", run: run) {
            OpSectionHeader("Choose a reviewer")
            OpPanel {
                ForEach(Array(agents.enumerated()), id: \.element) { idx, agent in
                    if idx > 0 { OpDivider(inset: OpSpace.lg) }
                    Button {
                        review(agent)
                    } label: {
                        HStack {
                            Text("Review with \(agent.uppercased())").font(OpFont.label)
                            Spacer()
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }
                        .foregroundStyle(OpTheme.ink)
                        .opInsetRow()
                    }
                    .buttonStyle(OpPressStyle())
                    .disabled(busy || run.isActive)
                }
            }
        }
    }
}

private struct HandoffSheet: View {
    let run: AgentRun
    let provider: String
    let percent: Int
    let target: String
    let handoff: () -> Void

    var body: some View {
        CommandSheet(title: "Transfer context and diff", run: run) {
            OpSectionHeader("Low quota")
            OpPanel {
                OpKeyValueRow(provider, value: "\(percent)% left", signal: .pending)
                OpDivider(inset: OpSpace.lg)
                OpKeyValueRow("Next agent", value: target.uppercased())
            }
            OpPrimaryButton("Hand off to \(target.uppercased())", systemImage: "arrow.right", action: handoff)
                .disabled(run.isActive)
        }
    }
}

private struct WorktreeSheet: View {
    let run: AgentRun
    let busy: Bool
    @Binding var confirmMerge: Bool
    @Binding var confirmDiscard: Bool
    let merge: (Bool) -> Void
    let discard: () -> Void

    var body: some View {
        CommandSheet(title: "Worktree", run: run) {
            if !run.isActive {
                OpPrimaryButton("Merge", systemImage: "arrow.triangle.merge") {
                    confirmMerge = true
                    Haptics.tap()
                }
                .disabled(busy)
                .confirmationDialog("Merge worktree branch", isPresented: $confirmMerge, titleVisibility: .visible) {
                    Button("Merge and clean up worktree") { merge(true) }
                    Button("Merge only (keep worktree)") { merge(false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Merge \(run.worktree_branch ?? "worktree branch") back into the base repository.")
                }
                Button(role: .destructive) {
                    confirmDiscard = true
                    Haptics.tap()
                } label: {
                    Text("Discard worktree").frame(maxWidth: .infinity)
                }
                .buttonStyle(OpHairlineButtonStyle())
                .disabled(busy)
                .confirmationDialog("Discard worktree", isPresented: $confirmDiscard, titleVisibility: .visible) {
                    Button("Discard worktree", role: .destructive, action: discard)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Remove the isolated worktree for this run? Unmerged worktree changes will be deleted.")
                }
            }
        }
    }
}

private struct TurnChatView: View {
    let turn: AgentRun
    let turnNumber: Int
    let isLatest: Bool
    let canExecute: Bool
    let liveText: String?
    let liveActivity: String?
    let onCopy: (String) -> Void
    let onSaveObsidian: (String) -> Void
    let onExecutePlan: () -> Void
    let onAnnotatedFollowup: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)?

    private var displayedOutput: String {
        if let live = liveText, !live.isEmpty { return live }
        if !turn.output.isEmpty { return turn.output }
        if let err = turn.error, !err.isEmpty { return "Error: \(err)" }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OpSpace.md) {
            VStack(alignment: .leading, spacing: OpSpace.sm) {
                HStack(spacing: OpSpace.sm) {
                    Text("Turn \(turnNumber)").font(OpFont.label).opTabular()
                    Spacer(minLength: 0)
                    Text(turn.mode == "execute" ? "EXEC" : "PLAN")
                        .opTelemetry().foregroundStyle(turn.mode == "execute" ? OpTheme.amber : OpTheme.sky)
                    if let effort = turn.effort, !effort.isEmpty {
                        Text(EffortLevel(rawValue: effort)?.shortLabel ?? effort.uppercased())
                            .opTelemetry().foregroundStyle(OpTheme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                Text(turn.prompt).font(OpFont.body).foregroundStyle(OpTheme.inkSecondary).textSelection(.enabled)
            }
            .opInsetRow()
            .background(OpTheme.rail)

            HStack(spacing: OpSpace.sm) {
                Text(turn.agent.uppercased()).font(OpFont.label)
                if turn.isActive {
                    Label("Working", systemImage: "waveform").font(OpFont.caption).foregroundStyle(OpTheme.sky)
                } else if turn.status != "completed" {
                    Text(turn.status).font(OpFont.caption)
                        .foregroundStyle(turn.status == "failed" ? OpTheme.crimson : OpTheme.muted)
                }
            }
            .accessibilityElement(children: .combine)

            if displayedOutput.isEmpty && turn.isActive {
                Text(liveActivity ?? "Thinking on your Mac…").opTelemetry().foregroundStyle(OpTheme.muted)
            } else if !displayedOutput.isEmpty {
                MarkdownBlockText(raw: displayedOutput).textSelection(.enabled)
            } else {
                Text("No output").font(OpFont.caption).foregroundStyle(OpTheme.muted)
            }

            if !turn.artifacts.isEmpty {
                ArtifactStripView(runID: turn.id, artifacts: turn.artifacts, onSendAnnotation: onAnnotatedFollowup)
            }
            if !turn.git_status.isEmpty {
                DisclosureGroup {
                    Text(turn.git_status).opTelemetry().foregroundStyle(OpTheme.inkSecondary)
                        .textSelection(.enabled).opInsetRow().background { OpTheme.recessed }
                } label: {
                    Text("Changed files").font(OpFont.label).frame(minHeight: OpSpace.hit)
                }
                .tint(OpTheme.amber)
            }
            if !turn.isActive && !displayedOutput.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OpSpace.xs) { turnActions }
                    VStack(alignment: .leading, spacing: 0) { turnActions }
                }
            }
        }
        .foregroundStyle(OpTheme.ink)
    }

    @ViewBuilder private var turnActions: some View {
        Button { onCopy(displayedOutput) } label: {
            Label("Copy", systemImage: "doc.on.doc")
        }
        .buttonStyle(OpGhostButtonStyle())
        Button { onSaveObsidian(displayedOutput) } label: {
            Label("Vault", systemImage: "tray.and.arrow.down")
        }
        .buttonStyle(OpGhostButtonStyle())
        .accessibilityLabel("Save to Vault")
        if turn.mode == "plan" {
            Button(isLatest ? "Execute plan" : "Execute Turn \(turnNumber)", action: onExecutePlan)
                .buttonStyle(OpGhostButtonStyle(tint: OpTheme.amber))
                .disabled(!canExecute)
        }
    }
}

private struct MarkdownBlockText: View {
    let raw: String

    private enum Block {
        case prose(String)
        case code(String, String)
    }

    // Group fenced lines before interpreting inline markdown, including a streaming partial block.
    private var blocks: [Block] {
        var result: [Block] = []
        var fence: String?
        var language = ""
        var code: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if trimmed.hasPrefix(marker) && trimmed.allSatisfy({ $0 == marker.first }) {
                    result.append(.code(language, code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    fence = nil
                } else {
                    code.append(line)
                }
            } else if let first = trimmed.first, first == "~" || first == "`",
                      trimmed.prefix(while: { $0 == first }).count >= 3 {
                let marker = trimmed.prefix(while: { $0 == first })
                fence = String(marker)
                language = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            } else {
                result.append(.prose(line))
            }
        }
        if fence != nil { result.append(.code(language, code.joined(separator: "\n"))) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OpSpace.xs) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let line):
                    if line.hasPrefix("### ") {
                        inlineText(String(line.dropFirst(4))).font(OpFont.label).padding(.top, OpSpace.xs)
                    } else if line.hasPrefix("## ") {
                        inlineText(String(line.dropFirst(3))).font(OpFont.section).padding(.top, OpSpace.sm)
                    } else if line.hasPrefix("# ") {
                        inlineText(String(line.dropFirst(2))).font(.title3.bold()).padding(.top, OpSpace.md)
                    } else if line.isEmpty {
                        Spacer().frame(height: OpSpace.xxs)
                    } else {
                        inlineText(line).font(OpFont.body)
                    }
                case let .code(language, code):
                    VStack(alignment: .leading, spacing: OpSpace.xs) {
                        if !language.isEmpty {
                            Text(language).foregroundStyle(OpTheme.muted).padding(.horizontal, OpSpace.md)
                        }
                        ScrollView(.horizontal) {
                            Text(verbatim: code).fixedSize().padding(.horizontal, OpSpace.md)
                        }
                    }
                    .opTelemetry()
                    .padding(.vertical, OpSpace.md)
                    .background { OpTheme.recessed }
                }
            }
        }
        .foregroundStyle(OpTheme.ink)
    }

    private func inlineText(_ text: String) -> Text {
        let attr = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        return Text(attr)
    }
}

private struct IOSInstallSheet: View {
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    let run: AgentRun
    let initialState: IOSProjectState?
    let onStateUpdated: (IOSProjectState) -> Void

    @State private var iosState: IOSProjectState?
    @State private var activeBuild: IOSBuildStatus?
    @State private var buildHistory: [MobileBuildItem] = []
    @State private var selectedScheme: String = ""
    @State private var configuration: String = "Debug"
    @State private var launchAfterInstall = true
    @State private var isStarting = false
    @State private var isRefreshing = false
    @State private var reinstallingBuildID: String?
    @State private var errorMessage: String?
    @State private var pollTask: Task<Void, Never>?

    init(run: AgentRun, initialState: IOSProjectState?, onStateUpdated: @escaping (IOSProjectState) -> Void) {
        self.run = run
        self.initialState = initialState
        self.onStateUpdated = onStateUpdated
        _iosState = State(initialValue: initialState)
        _activeBuild = State(initialValue: initialState?.latest_build)
        _buildHistory = State(initialValue: initialState?.builds ?? [])
        _selectedScheme = State(initialValue: initialState?.scheme ?? "")
    }

    private var isAndroidProject: Bool {
        (iosState?.is_android == true) && (iosState?.is_ios != true)
    }

    private var deviceConnected: Bool {
        isAndroidProject ? (iosState?.adb_connected == true) : (iosState?.device_connected == true)
    }
    private var otaCapable: Bool { iosState?.ota_capable == true }
    private var hasDistCert: Bool { iosState?.distribution_cert == true }
    private var canStartBuild: Bool {
        let androidCapable = isAndroidProject && (iosState?.is_mobile == true || iosState?.is_android == true)
        return (deviceConnected || otaCapable || androidCapable) && !isStarting && (activeBuild?.isActive != true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.md) {
                    OpSectionHeader(isAndroidProject ? "Android / RN target" : "iOS target")
                    targetSettings
                    OpSectionHeader("Delivery") {
                        Button {
                            Task { await refreshState() }
                        } label: {
                            if isRefreshing {
                                ProgressView().controlSize(.small).accessibilityLabel("Checking device and certificates")
                            } else {
                                Label("Check again", systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(OpGhostButtonStyle())
                        .disabled(isRefreshing)
                    }
                    delivery
                    OpPrimaryButton(activeBuild?.status == "failed" ? "Retry" : "Build & send",
                                    systemImage: "hammer", isLoading: isStarting || activeBuild?.isActive == true) {
                        Task { await startBuild() }
                    }
                    .disabled(!canStartBuild)

                    if let errorMessage {
                        Text(errorMessage).font(OpFont.body).foregroundStyle(OpTheme.crimson)
                    }
                    if let build = activeBuild {
                        OpSectionHeader("Build status") {
                            Text(shortBuildID(build.id)).opTelemetry().lineLimit(1)
                        }
                        buildStatus(build)
                    }
                    if !buildHistory.isEmpty {
                        OpSectionHeader("Build history") { Text("Last 5").opTabular() }
                        OpPanel {
                            ForEach(Array(buildHistory.prefix(5).enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { OpDivider(inset: OpSpace.lg) }
                                historyRow(item)
                            }
                        }
                    }
                }
                .padding(OpSpace.lg)
            }
            .background(OpTheme.canvas)
            .navigationTitle(isAndroidProject ? "Install mobile build" : "Install on iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
            }
            .task {
                await refreshState()
                if let b = activeBuild, b.isActive {
                    startPolling(buildID: b.id)
                }
            }
            .onDisappear {
                pollTask?.cancel()
            }
        }
    }

    private var targetSettings: some View {
        OpPanel {
            OpKeyValueRow("Repository", value: run.repo_name)
            OpDivider(inset: OpSpace.lg)
            OpKeyValueRow("Project", value: iosState?.project_file ?? (isAndroidProject ? "Android / RN project" : "iOS project"))
            if let schemes = iosState?.schemes, schemes.count > 1 {
                OpDivider(inset: OpSpace.lg)
                HStack {
                    Text("Scheme").font(OpFont.caption).foregroundStyle(OpTheme.muted)
                    Spacer()
                    Picker("Scheme", selection: $selectedScheme) {
                        ForEach(schemes, id: \.self) { scheme in Text(scheme).tag(scheme) }
                    }
                    .labelsHidden().pickerStyle(.menu)
                    .frame(minWidth: OpSpace.hit, minHeight: OpSpace.hit)
                }
                .opInsetRow(vertical: 0)
            } else if !selectedScheme.isEmpty || iosState?.project_type == "xcodegen" {
                OpDivider(inset: OpSpace.lg)
                OpKeyValueRow("Scheme", value: selectedScheme.isEmpty ? "Auto (after xcodegen)" : selectedScheme)
            }
            if isAndroidProject {
                OpDivider(inset: OpSpace.lg)
                OpKeyValueRow("Platform", value: iosState?.mobile_platform == "rn" ? "React Native (Android APK)" : "Android (Gradle APK)")
            }
            OpDivider(inset: OpSpace.lg)
            if isAndroidProject || deviceConnected {
                RunChoiceRail {
                    ForEach(["Debug", "Release"], id: \.self) { value in
                        RunChoice(title: value, selected: configuration == value) {
                            guard value != configuration else { return }
                            configuration = value
                            Haptics.selection()
                        }
                    }
                }
                .accessibilityElement(children: .contain).accessibilityLabel("Build configuration")
                .opInsetRow()
                if deviceConnected {
                    OpDivider(inset: OpSpace.lg)
                    Toggle("Launch after install", isOn: $launchAfterInstall)
                        .font(OpFont.label).tint(OpTheme.mint).opInsetRow()
                }
            } else {
                OpKeyValueRow("Build", value: "Release (Ad Hoc OTA)")
            }
        }
    }

    private var delivery: some View {
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            if deviceConnected {
                OpStatusPill(isAndroidProject ? "Direct ADB push ready" : "Direct push ready",
                             signal: .ready, systemImage: "cable.connector")
                Text(isAndroidProject
                     ? "\(iosState?.adb_device ?? "Android device") reachable via ADB."
                     : "\(iosState?.device_name ?? "iPhone") reachable via USB/Wi-Fi (devicectl).")
            } else if isAndroidProject {
                OpStatusPill(otaCapable ? "Android APK + Tailscale OTA ready" : "Android APK build ready",
                             signal: .ready, systemImage: "shippingbox")
                Text(otaCapable
                     ? "No ADB device attached. The hub will archive the APK in build history and issue an expiring tailnet download link."
                     : "No ADB device attached. The hub can archive the APK in build history for direct download or rollback.")
            } else if otaCapable {
                OpStatusPill("Tailscale OTA ready", signal: .ready, systemImage: "antenna.radiowaves.left.and.right")
                Text("The phone is offline over USB/Wi-Fi. The hub will sign an Ad Hoc IPA and issue an expiring tailnet HTTPS link.")
            } else {
                OpStatusPill("No delivery route", signal: .pending, systemImage: "exclamationmark.triangle")
                Text(hasDistCert
                     ? "iPhone is unreachable over USB/Wi-Fi and the Tailscale HTTPS URL is missing."
                     : "Connect over USB/Wi-Fi or add an Apple Distribution certificate for cellular OTA in Xcode → Settings → Accounts → Manage Certificates.")
            }
        }
        .font(OpFont.caption).foregroundStyle(OpTheme.muted)
    }

    private func buildStatus(_ build: IOSBuildStatus) -> some View {
        OpPanel {
            VStack(alignment: .leading, spacing: OpSpace.sm) {
                HStack {
                    buildPill(build)
                    if build.isActive { ProgressView().controlSize(.small).tint(OpTheme.sky) }
                }
                Text(build.step).font(OpFont.label).foregroundStyle(OpTheme.ink)
                if !build.summary.isEmpty {
                    Text(build.summary).font(OpFont.caption).foregroundStyle(OpTheme.muted)
                }
                if build.status == "ota_ready", let raw = build.ota_install_url, let url = URL(string: raw) {
                    OpPrimaryButton(isAndroidProject ? "Download APK" : "Install on iPhone", systemImage: "arrow.down.circle") {
                        UIApplication.shared.open(url)
                        Haptics.firm()
                    }
                    if let exp = build.ota_expires_at {
                        let mins = max(0, Int((exp - Date().timeIntervalSince1970) / 60))
                        Text("Signed link valid for ~\(mins)m · \(build.ota_downloads) download\(build.ota_downloads == 1 ? "" : "s")")
                            .opTelemetry().foregroundStyle(OpTheme.muted)
                    }
                }
                if let err = build.error, !err.isEmpty, build.status == "failed" {
                    Text(err).opTelemetry().foregroundStyle(OpTheme.crimson).textSelection(.enabled)
                }
            }
            .opInsetRow()
            if !build.logs.isEmpty {
                OpDivider(inset: OpSpace.lg)
                DisclosureGroup {
                    ScrollView {
                        VStack(alignment: .leading, spacing: OpSpace.xs) {
                            ForEach(Array(build.logs.enumerated()), id: \.offset) { _, line in
                                let failed = line.localizedCaseInsensitiveContains("error:") || line.contains("FAILED")
                                Text(verbatim: line).opTelemetry()
                                    .foregroundStyle(failed ? OpTheme.crimson : OpTheme.inkSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(OpSpace.md)
                    }
                    .frame(maxHeight: 160)
                    .background { OpTheme.recessed }
                } label: {
                    Text("Build log (\(build.logs.count))").font(OpFont.label).opTabular().frame(minHeight: OpSpace.hit)
                }
                .padding(.horizontal, OpSpace.lg)
                .tint(OpTheme.inkSecondary)
            }
        }
    }

    @ViewBuilder private func buildPill(_ build: IOSBuildStatus) -> some View {
        if build.isActive {
            OpStatusPill(build.status, signal: .active, systemImage: "hammer", active: true)
        } else if build.status == "installed" || build.status == "ota_ready" {
            OpStatusPill(build.status == "installed" ? "Installed" : "OTA ready", signal: .ready, systemImage: "checkmark")
        } else if build.status == "failed" || build.status == "expired" {
            OpStatusPill(build.status == "failed" ? "Failed" : "Expired", signal: .blocked, systemImage: "exclamationmark.triangle")
        } else {
            Text(build.status).font(OpFont.caption).foregroundStyle(OpTheme.muted)
        }
    }

    private func historyRow(_ item: MobileBuildItem) -> some View {
        let date = Date(timeIntervalSince1970: item.created_epoch)
        let platform = switch item.platform ?? "ios" {
        case "android": "Android"
        case "ios": "iOS"
        case let other: other
        }
        return VStack(alignment: .leading, spacing: OpSpace.sm) {
            HStack(alignment: .firstTextBaseline, spacing: OpSpace.sm) {
                Text("\(platform) · \(item.configuration)").font(OpFont.label).opTabular()
                Spacer(minLength: 0)
                Text(date, format: .dateTime.month().day().hour().minute())
                    .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            }
            Text("\(shortBuildID(item.id)) · \(item.summary.isEmpty ? item.app_name : item.summary)")
                .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.inkSecondary)
            HStack {
                buildPill(item)
                Spacer(minLength: 0)
                OpPrimaryButton("Reinstall", isLoading: reinstallingBuildID == item.id) {
                    Task { await reinstallBuild(item) }
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Reinstall build \(shortBuildID(item.id))")
                .disabled(reinstallingBuildID != nil || item.has_artifact == false)
            }
        }
        .opInsetRow()
    }

    private func shortBuildID(_ id: String) -> String {
        id.count <= 12 ? id : String(id.prefix(8))
    }

    private func refreshState() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let st = try await store.client.fetchRunIOS(runID: run.id)
            iosState = st
            onStateUpdated(st)
            if selectedScheme.isEmpty, let s = st.scheme {
                selectedScheme = s
            }
            if activeBuild == nil || st.latest_build?.isActive == true {
                activeBuild = st.latest_build
            }
            if let builds = try? await store.client.listMobileBuilds(workspace: run.base_workspace ?? run.workspace, runId: run.id) {
                buildHistory = builds
            } else if let stBuilds = st.builds {
                buildHistory = stBuilds
            }
            if let b = activeBuild, b.isActive {
                startPolling(buildID: b.id)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reinstallBuild(_ build: MobileBuildItem) async {
        reinstallingBuildID = build.id
        errorMessage = nil
        defer { reinstallingBuildID = nil }
        Haptics.firm()
        do {
            let resp = try await store.reinstallBuild(buildId: build.id, launch: launchAfterInstall)
            activeBuild = resp
            if resp.isActive {
                startPolling(buildID: resp.id)
            } else if resp.status == "ota_ready", let raw = resp.ota_install_url, let url = URL(string: raw) {
                await UIApplication.shared.open(url)
            }
            if let builds = try? await store.client.listMobileBuilds(workspace: run.base_workspace ?? run.workspace, runId: run.id) {
                buildHistory = builds
            }
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }

    private func startBuild() async {
        isStarting = true
        errorMessage = nil
        defer { isStarting = false }
        Haptics.firm()
        do {
            let schemeArg = selectedScheme.isEmpty ? nil : selectedScheme
            let cfg = deviceConnected ? configuration : "Release"
            let job = try await store.client.startIOSInstall(
                runID: run.id,
                scheme: schemeArg,
                configuration: cfg,
                launch: launchAfterInstall,
                platform: iosState?.mobile_platform
            )
            activeBuild = job
            startPolling(buildID: job.id)
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }

    private func startPolling(buildID: String) {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                if Task.isCancelled { break }
                do {
                    let latest = try await store.client.fetchIOSBuild(buildID: buildID)
                    await MainActor.run {
                        activeBuild = latest
                    }
                    if !latest.isActive {
                        if let st = try? await store.client.fetchRunIOS(runID: run.id) {
                            await MainActor.run {
                                iosState = st
                                onStateUpdated(st)
                            }
                        }
                        await MainActor.run {
                            if latest.status == "installed" {
                                store.showToast(latest.summary.isEmpty ? "Installed on iPhone" : latest.summary)
                            } else if latest.status == "ota_ready" {
                                store.showToast("Signed IPA ready — tap Install on iPhone")
                            } else if latest.status == "failed" {
                                Haptics.error()
                            }
                        }
                        break
                    }
                } catch {
                    // Keep polling through brief blips
                }
            }
        }
    }
}

private struct CommitSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: OperatorStore
    @Environment(\.dismiss) private var dismiss

    let run: AgentRun
    let gitState: RepoGitState?
    let onCommitted: (CommitResultResponse) -> Void

    @State private var message = ""
    @State private var pushToOrigin = false
    @State private var createPR = false
    @State private var prTitle = ""
    @State private var baseBranch = ""
    @State private var expandedDiffPaths: Set<String> = []
    @State private var isDrafting = false
    @State private var isCommitting = false
    @State private var draftSource: String?
    @State private var files: [String] = []
    @State private var branch: String = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OpSpace.md) {
                    OpPanel {
                        OpKeyValueRow("Repository", value: run.repo_name)
                        OpDivider(inset: OpSpace.lg)
                        OpKeyValueRow("Branch", value: branch.isEmpty ? (gitState?.branch ?? "main") : branch)
                    }
                    OpSectionHeader("Commit message") {
                        Button("Redraft") { Task { await loadDraft() } }
                            .buttonStyle(OpGhostButtonStyle(tint: OpTheme.mint))
                            .disabled(isDrafting || isCommitting)
                    }
                    OpPanel {
                        TextField("feat: concise description", text: $message, axis: .vertical)
                            .font(OpFont.body).lineLimit(1...3)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .opInsetRow()
                            .accessibilityLabel("Conventional commit message")
                        if isDrafting || draftSource != nil {
                            OpDivider(inset: OpSpace.lg)
                            HStack(spacing: OpSpace.sm) {
                                if isDrafting {
                                    ProgressView().controlSize(.small).tint(OpTheme.sky)
                                    Text("Drafting conventional commit…")
                                } else if let source = draftSource {
                                    Text("Drafted by \(source.replacingOccurrences(of: "tensorfold:", with: "").replacingOccurrences(of: "ollama:", with: ""))")
                                }
                            }
                            .font(OpFont.caption).foregroundStyle(OpTheme.muted).opInsetRow()
                        }
                    }
                    publishOptions
                    if let errorMessage {
                        Text(errorMessage).font(OpFont.body).foregroundStyle(OpTheme.crimson)
                    }
                    changedFiles
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OpSpace.lg)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    OpDivider()
                    OpPrimaryButton(createPR ? "Commit, push & create PR" : pushToOrigin ? "Commit & push" : "Commit",
                                    systemImage: "checkmark", isLoading: isCommitting) {
                        Task { await commit() }
                    }
                    .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCommitting)
                    .padding(.horizontal, OpSpace.lg).padding(.vertical, OpSpace.sm)
                }
                .background(OpTheme.rail)
            }
            .background(OpTheme.canvas)
            .navigationTitle("Commit changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
            }
            .task {
                if let gs = gitState {
                    files = gs.files
                    branch = gs.branch
                    if let diffs = gs.file_diffs {
                        expandedDiffPaths = Set(diffs.prefix(2).map(\.path))
                    }
                }
                await loadDraft()
            }
        }
    }

    private var publishOptions: some View {
        OpPanel {
            Toggle("Push to origin after commit", isOn: $pushToOrigin)
                .tint(OpTheme.mint).opInsetRow()
            OpDivider(inset: OpSpace.lg)
            Toggle(isOn: $createPR) {
                VStack(alignment: .leading, spacing: OpSpace.xs) {
                    Text("Create PR")
                    Text("gh pr create").opTelemetry().foregroundStyle(OpTheme.muted)
                }
            }
            .tint(OpTheme.mint)
            .onChange(of: createPR) { _, enabled in
                if enabled { pushToOrigin = true }
            }
            .opInsetRow()

            if createPR {
                OpDivider(inset: OpSpace.lg)
                TextField("PR title (defaults to commit subject)", text: $prTitle)
                    .font(OpFont.body).opInsetRow()
                OpDivider(inset: OpSpace.lg)
                TextField("Base branch (optional, e.g. main)", text: $baseBranch)
                    .opTelemetry().autocorrectionDisabled().textInputAutocapitalization(.never)
                    .opInsetRow()
            }
        }
        .font(OpFont.label)
    }

    @ViewBuilder private var changedFiles: some View {
        if let diffs = gitState?.file_diffs, !diffs.isEmpty {
            OpSectionHeader("Inline diffs") { Text("\(diffs.count) files").opTabular() }
            let plusWidth = diffs.map { String($0.additions).count }.max() ?? 1
            let minusWidth = diffs.map { String($0.deletions).count }.max() ?? 1
            OpPanel {
                ForEach(Array(diffs.enumerated()), id: \.element.id) { idx, diff in
                    if idx > 0 { OpDivider(inset: OpSpace.lg) }
                    diffRow(diff, plusWidth: plusWidth, minusWidth: minusWidth)
                }
            }
        } else if !files.isEmpty {
            OpSectionHeader("Files to stage and commit") { Text("\(files.count)").opTabular() }
            OpPanel {
                ForEach(Array(files.prefix(25).enumerated()), id: \.offset) { index, file in
                    if index > 0 { OpDivider(inset: OpSpace.lg) }
                    Text(file).opTelemetry().foregroundStyle(OpTheme.inkSecondary).opInsetRow()
                }
                if files.count > 25 {
                    OpDivider(inset: OpSpace.lg)
                    Text("+ \(files.count - 25) more files").font(OpFont.caption).opTabular()
                        .foregroundStyle(OpTheme.muted).opInsetRow()
                }
            }
        }
    }

    @ViewBuilder private func diffRow(_ diff: GitFileDiff, plusWidth: Int, minusWidth: Int) -> some View {
        let expanded = expandedDiffPaths.contains(diff.path)
        Button {
            withAnimation(reduceMotion ? nil : OpMotion.transition) {
                if expanded {
                    expandedDiffPaths.remove(diff.path)
                } else {
                    expandedDiffPaths.insert(diff.path)
                }
            }
            Haptics.tap()
        } label: {
            HStack(spacing: OpSpace.sm) {
                Text(diff.status)
                    .foregroundStyle(diff.status == "D" ? OpTheme.crimson : (diff.status == "A" || diff.status == "??" ? OpTheme.mint : OpTheme.amber))
                Text(diff.path).foregroundStyle(OpTheme.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                HStack(spacing: OpSpace.sm) {
                    Text(String(repeating: " ", count: plusWidth - String(diff.additions).count) + "+\(diff.additions)")
                        .foregroundStyle(OpTheme.mint)
                    Text(String(repeating: " ", count: minusWidth - String(diff.deletions).count) + "-\(diff.deletions)")
                        .foregroundStyle(OpTheme.crimson)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").foregroundStyle(OpTheme.muted)
                }
                .fixedSize()
            }
            .opTelemetry().opTabular().opInsetRow()
        }
        .buttonStyle(OpPressStyle())
        .accessibilityLabel("\(diff.status) \(diff.path)")
        .accessibilityValue("\(diff.additions) additions, \(diff.deletions) deletions, \(expanded ? "expanded" : "collapsed")")

        if expanded {
            if diff.is_binary {
                Text("Binary file changed").opTelemetry().foregroundStyle(OpTheme.muted)
                    .opInsetRow().background { OpTheme.recessed }
            } else {
                UnifiedDiffBlock(unifiedDiff: diff.unified_diff)
            }
        }
    }

    private func loadDraft() async {
        isDrafting = true
        errorMessage = nil
        defer { isDrafting = false }
        do {
            let draft = try await store.client.draftCommit(runID: run.id)
            if !draft.message.isEmpty {
                message = draft.message
            }
            files = draft.files
            branch = draft.branch
            draftSource = draft.source
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commit() async {
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        isCommitting = true
        errorMessage = nil
        defer { isCommitting = false }
        do {
            let cleanPRTitle = prTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanBase = baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            let res = try await store.commitRun(
                runId: run.id,
                message: msg,
                push: pushToOrigin || createPR,
                createPR: createPR,
                prTitle: cleanPRTitle.isEmpty ? nil : cleanPRTitle,
                prBody: nil,
                baseBranch: cleanBase.isEmpty ? nil : cleanBase
            )
            onCommitted(res)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }
}

private struct UnifiedDiffBlock: View {
    let unifiedDiff: String

    private var lines: [String] {
        Array(unifiedDiff.components(separatedBy: .newlines).prefix(220))
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    // Unified diff content already carries its literal + / - prefixes.
                    Text(verbatim: line.isEmpty ? " " : line)
                        .opTelemetry()
                        .foregroundStyle(lineColor(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, OpSpace.md)
                        .padding(.vertical, OpSpace.xxs)
                        .background(lineBackground(line))
                        .accessibilityLabel(spokenLine(line))
                }
            }
            .padding(.vertical, OpSpace.sm)
        }
        .background { OpTheme.recessed }
    }

    private func spokenLine(_ line: String) -> String {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return "Added \(line.dropFirst())" }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return "Removed \(line.dropFirst())" }
        return line
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return OpTheme.mint }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return OpTheme.crimson }
        if line.hasPrefix("@@") { return OpTheme.sky }
        return OpTheme.muted
    }

    private func lineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return OpTheme.mintSoft }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return OpTheme.crimsonSoft }
        if line.hasPrefix("@@") { return OpTheme.skySoft }
        return Color.clear
    }
}

private struct GitHubMarkIcon: Shape {
    // Clean 24x24 GitHub Octocat mark path scaled to rect
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        let ox = (rect.width - 24.0 * s) / 2.0
        let oy = (rect.height - 24.0 * s) / 2.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var p = Path()
        p.move(to: pt(12, 0.5))
        p.addCurve(to: pt(0, 12.7), control1: pt(5.37, 0.5), control2: pt(0, 5.95))
        p.addCurve(to: pt(8.2, 24.0), control1: pt(0, 18.0), control2: pt(3.44, 22.4))
        p.addCurve(to: pt(9.02, 23.4), control1: pt(8.8, 24.1), control2: pt(9.02, 23.75))
        p.addLine(to: pt(9.02, 21.15))
        p.addCurve(to: pt(5.0, 19.6), control1: pt(5.67, 21.9), control2: pt(5.0, 19.6))
        p.addCurve(to: pt(3.65, 17.85), control1: pt(4.46, 18.2), control2: pt(3.65, 17.85))
        p.addCurve(to: pt(4.6, 17.45), control1: pt(2.55, 17.1), control2: pt(3.75, 17.1))
        p.addCurve(to: pt(6.45, 18.7), control1: pt(5.8, 17.55), control2: pt(6.45, 18.7))
        p.addCurve(to: pt(9.05, 19.55), control1: pt(7.5, 20.55), control2: pt(9.2, 20.0))
        p.addCurve(to: pt(9.8, 17.9), control1: pt(9.15, 18.75), control2: pt(9.45, 18.25))
        p.addCurve(to: pt(4.35, 11.9), control1: pt(7.13, 17.6), control2: pt(4.35, 16.55))
        p.addCurve(to: pt(5.6, 8.6), control1: pt(4.35, 10.6), control2: pt(4.8, 9.5))
        p.addCurve(to: pt(5.7, 5.4), control1: pt(5.45, 8.3), control2: pt(5.05, 7.05))
        p.addCurve(to: pt(9.0, 6.65), control1: pt(5.7, 5.4), control2: pt(6.75, 5.05))
        p.addCurve(to: pt(15.0, 6.65), control1: pt(10.0, 6.35), control2: pt(14.0, 6.35))
        p.addCurve(to: pt(18.3, 5.4), control1: pt(17.25, 5.05), control2: pt(18.3, 5.4))
        p.addCurve(to: pt(18.4, 8.6), control1: pt(18.95, 7.05), control2: pt(18.55, 8.3))
        p.addCurve(to: pt(19.65, 11.9), control1: pt(19.2, 9.5), control2: pt(19.65, 10.6))
        p.addCurve(to: pt(14.2, 17.9), control1: pt(19.65, 16.55), control2: pt(16.85, 17.6))
        p.addCurve(to: pt(15.0, 20.1), control1: pt(14.65, 18.3), control2: pt(15.0, 19.05))
        p.addLine(to: pt(15.0, 23.4))
        p.addCurve(to: pt(15.82, 24.0), control1: pt(15.0, 23.75), control2: pt(15.22, 24.1))
        p.addCurve(to: pt(24.0, 12.7), control1: pt(20.56, 22.4), control2: pt(24.0, 18.0))
        p.addCurve(to: pt(12.0, 0.5), control1: pt(24.0, 5.95), control2: pt(18.63, 0.5))
        p.closeSubpath()
        return p
    }
}

private struct RunLogsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: AgentRun
    let events: [RunEvent]

    @State private var kind: String?

    private var visibleEvents: [RunEvent] {
        guard let kind else { return events }
        return events.filter { $0.kind == kind }
    }

    var body: some View {
        let lines = visibleEvents
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Menu {
                        Picker("Event type", selection: $kind) {
                            Text("All events").tag(String?.none)
                            ForEach(Set(events.map(\.kind)).sorted(), id: \.self) { item in
                                Text(item).tag(Optional(item))
                            }
                        }
                    } label: {
                        Label(kind ?? "All events", systemImage: "line.3.horizontal.decrease")
                    }
                    .buttonStyle(OpGhostButtonStyle())
                    .accessibilityValue(kind ?? "All events")
                    Spacer(minLength: 0)
                    Text("\(lines.count) / \(events.count)").opTelemetry().foregroundStyle(OpTheme.muted)
                        .accessibilityLabel("\(lines.count) of \(events.count) events")
                    Button {
                        UIPasteboard.general.string = lines.map(\.text).joined(separator: "\n")
                        Haptics.tap()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(OpGhostButtonStyle())
                    .accessibilityLabel("Copy visible logs")
                    .disabled(lines.isEmpty)
                }
                .padding(.horizontal, OpSpace.sm)
                .background(OpTheme.rail)
                OpDivider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: OpSpace.md) {
                        ForEach(lines) { event in
                            VStack(alignment: .leading, spacing: OpSpace.xs) {
                                HStack {
                                    Text(event.kind)
                                    Spacer(minLength: 0)
                                    Text(event.created_at).opTabular()
                                }
                                .foregroundStyle(OpTheme.muted)
                                Text(verbatim: event.text)
                                    .foregroundStyle(event.kind == "stderr" ? OpTheme.crimson : (event.kind == "status" ? OpTheme.mint : OpTheme.ink))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .opTelemetry()
                            .accessibilityElement(children: .combine)
                        }
                        if lines.isEmpty {
                            Text(events.isEmpty ? "No events recorded for this turn." : "No matching events.")
                                .font(OpFont.body).foregroundStyle(OpTheme.muted)
                        }
                    }
                    .padding(OpSpace.lg)
                }
                .background { OpTheme.recessed }
            }
            .background(OpTheme.canvasDeep)
            .navigationTitle("Logs · \(run.id.prefix(6))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: - Authenticated Screenshot Thumbnails & Zoom/Pan Lightbox

@MainActor
final class ArtifactImageCache {
    static let shared = ArtifactImageCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ img: UIImage, for key: String) {
        cache.setObject(img, forKey: key as NSString)
    }
}

private struct LightboxSelection: Identifiable {
    let id: Int
}

private struct ArtifactStripView: View {
    let runID: String
    let artifacts: [RunArtifact]
    var onSendAnnotation: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)? = nil
    @State private var selectedIndex: LightboxSelection?
    @State private var scrollEdges = ScrollEdges(left: false, right: false)

    private struct ScrollEdges: Equatable {
        var left: Bool
        var right: Bool
    }

    private var stripLabel: String {
        let videos = artifacts.filter(\.isVideo).count
        let gifs = artifacts.filter(\.isGIF).count
        let images = artifacts.count - videos - gifs
        var parts: [String] = []
        if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        if gifs > 0 { parts.append("\(gifs) GIF\(gifs == 1 ? "" : "s")") }
        if images > 0 { parts.append("\(images) screenshot\(images == 1 ? "" : "s")") }
        let summary = parts.isEmpty ? "\(artifacts.count) asset\(artifacts.count == 1 ? "" : "s")" : parts.joined(separator: " · ")
        let action = (videos > 0 || gifs > 0) ? "Tap to preview" : "Tap to zoom"
        return "\(summary) · \(action)"
    }

    var body: some View {
        let hasAnyBefore = artifacts.contains { $0.has_before == true }
        let hasAnyBadgeRow = hasAnyBefore || artifacts.contains { $0.isPlayableMedia }
        VStack(alignment: .leading, spacing: OpSpace.sm) {
            Label(stripLabel, systemImage: artifacts.contains(where: \.isVideo) ? "film.stack" : "photo.stack")
                .font(OpFont.caption).opTabular().foregroundStyle(OpTheme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: OpSpace.md) {
                    ForEach(artifacts) { art in
                        Button {
                            selectedIndex = LightboxSelection(id: art.index)
                            Haptics.tap()
                        } label: {
                            ArtifactThumbnailView(
                                runID: runID,
                                artifact: art,
                                reserveBadgeRow: hasAnyBadgeRow
                            )
                        }
                        .buttonStyle(OpPressStyle())
                        .accessibilityLabel(art.isVideo ? "Play video \(art.name)" : (art.isGIF ? "View GIF \(art.name)" : "Open screenshot \(art.name)"))
                        .accessibilityValue(art.has_before == true ? "Comparison available" : (art.isPlayableMedia ? art.formattedSize : ""))
                    }
                }
            }
            .onScrollGeometryChange(for: ScrollEdges.self) { geo in
                let left = geo.contentOffset.x + geo.contentInsets.leading > 2
                let right = geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width + geo.contentInsets.trailing - 2
                return ScrollEdges(left: left, right: right)
            } action: { _, next in
                if scrollEdges != next {
                    scrollEdges = next
                }
            }
            .overlay(alignment: .leading) {
                if scrollEdges.left {
                    LinearGradient(colors: [OpTheme.canvas, OpTheme.canvas.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .trailing) {
                if scrollEdges.right {
                    LinearGradient(colors: [OpTheme.canvas.opacity(0), OpTheme.canvas],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 32)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .fullScreenCover(item: $selectedIndex) { sel in
            ArtifactLightboxView(
                runID: runID,
                artifacts: artifacts,
                initialIndex: sel.id,
                onSendAnnotation: onSendAnnotation
            )
            .runSheetSurface()
        }
    }
}

private struct ArtifactThumbnailView: View {
    @Environment(\.pixelLength) private var pixel
    let runID: String
    let artifact: RunArtifact
    let reserveBadgeRow: Bool
    @State private var image: UIImage?
    @State private var failed = false

    // Exact 3:2 viewport so two cards fit side-by-side uncropped on 440pt iPhone Pro Max (195 + 12 + 195 = 402 <= 408).
    private static let cardWidth: CGFloat = 195
    private static let imageHeight: CGFloat = 130

    private var cacheKey: String { "\(runID):\(artifact.index):thumb" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                OpTheme.canvasDeep
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.cardWidth, height: Self.imageHeight)
                } else if failed {
                    Image(systemName: artifact.isVideo ? "film" : "photo.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(OpTheme.muted)
                } else {
                    ProgressView().tint(OpTheme.mint)
                }
                if artifact.isVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(OpTheme.ink)
                        .frame(width: 42, height: 42)
                        .background(OpTheme.canvasDeep.opacity(0.76), in: Circle())
                        .overlay(Circle().strokeBorder(OpTheme.ink.opacity(0.28), lineWidth: pixel))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: Self.cardWidth, height: Self.imageHeight)
            .clipped()

            OpDivider()

            VStack(alignment: .leading, spacing: OpSpace.xs) {
                HStack(spacing: OpSpace.xs) {
                    Text(artifact.name)
                        .opTelemetry()
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(OpTheme.ink)
                    Spacer(minLength: OpSpace.xs)
                    Image(systemName: artifact.isVideo ? "play.rectangle" : "arrow.up.left.and.arrow.down.right")
                        .font(OpFont.caption)
                        .foregroundStyle(OpTheme.muted)
                        .accessibilityHidden(true)
                }

                if reserveBadgeRow {
                    if artifact.isVideo {
                        HStack(spacing: OpSpace.xs) {
                            Image(systemName: "film.fill").accessibilityHidden(true)
                            Text("Video · \(artifact.formattedSize)").opTabular()
                        }
                        .font(OpFont.caption.weight(.medium))
                        .foregroundStyle(OpTheme.sky)
                        .padding(.horizontal, OpSpace.sm)
                        .padding(.vertical, OpSpace.xxs)
                        .background(OpSignal.active.soft, in: Capsule())
                        .overlay(Capsule().strokeBorder(OpSignal.active.border, lineWidth: pixel).allowsHitTesting(false))
                    } else if artifact.isGIF {
                        HStack(spacing: OpSpace.xs) {
                            Image(systemName: "sparkles.rectangle.stack").accessibilityHidden(true)
                            Text("GIF · \(artifact.formattedSize)").opTabular()
                        }
                        .font(OpFont.caption.weight(.medium))
                        .foregroundStyle(OpTheme.amber)
                        .padding(.horizontal, OpSpace.sm)
                        .padding(.vertical, OpSpace.xxs)
                        .background(OpSignal.pending.soft, in: Capsule())
                        .overlay(Capsule().strokeBorder(OpSignal.pending.border, lineWidth: pixel).allowsHitTesting(false))
                    } else {
                        HStack(spacing: OpSpace.xs) {
                            Image(systemName: "rectangle.split.2x1")
                                .accessibilityHidden(true)
                            Text("Before / After")
                        }
                        .font(OpFont.caption.weight(.medium))
                        .foregroundStyle(OpTheme.mint)
                        .padding(.horizontal, OpSpace.sm)
                        .padding(.vertical, OpSpace.xxs)
                        .background(OpSignal.ready.soft, in: Capsule())
                        .overlay(Capsule().strokeBorder(OpSignal.ready.border, lineWidth: pixel).allowsHitTesting(false))
                        .opacity(artifact.has_before == true ? 1 : 0)
                        .accessibilityHidden(artifact.has_before != true)
                    }
                }
            }
            .padding(.horizontal, OpSpace.sm)
            .padding(.vertical, OpSpace.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OpTheme.rail)
        }
        .frame(width: Self.cardWidth)
        .clipShape(RoundedRectangle(cornerRadius: OpRadius.control, style: .continuous))
        .opCard(radius: OpRadius.control, stroke: OpTheme.hairline, fill: OpTheme.rail)
        .task(id: cacheKey) {
            if let cached = ArtifactImageCache.shared.image(for: cacheKey) {
                image = cached
                return
            }
            do {
                let data: Data
                if artifact.isVideo {
                    data = try await HubClient.shared.fetchArtifactThumbnailData(runID: runID, index: artifact.index)
                } else {
                    data = try await HubClient.shared.fetchArtifactData(runID: runID, index: artifact.index)
                }
                if let ui = UIImage(data: data) {
                    ArtifactImageCache.shared.store(ui, for: cacheKey)
                    image = ui
                } else {
                    failed = true
                }
            } catch {
                failed = true
            }
        }
    }
}

private struct ArtifactLightboxView: View {
    @Environment(\.dismiss) private var dismiss
    let runID: String
    let artifacts: [RunArtifact]
    let onSendAnnotation: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)?
    @State private var currentIndex: Int
    @State private var images: [Int: UIImage] = [:]
    @State private var fileURLs: [Int: URL] = [:]
    @State private var zoomedPage: Int?
    @State private var showAnnotate = false
    @State private var showBeforeAfter = false

    init(
        runID: String,
        artifacts: [RunArtifact],
        initialIndex: Int,
        onSendAnnotation: ((_ prompt: String, _ imageBase64: String, _ annotations: [AnnotationPin]) async throws -> Void)? = nil
    ) {
        self.runID = runID
        self.artifacts = artifacts
        self.onSendAnnotation = onSendAnnotation
        _currentIndex = State(initialValue: initialIndex)
    }

    private var activeArtifact: RunArtifact? {
        artifacts.first(where: { $0.index == currentIndex }) ?? artifacts.first
    }

    var body: some View {
        VStack(spacing: 0) {
            mediaControls
            OpDivider(color: OpTheme.hairlineStrong)

            if showBeforeAfter, activeArtifact?.has_before == true, activeArtifact?.isPlayableMedia != true {
                BeforeAfterCompareView(
                    runId: runID,
                    artifactIndex: currentIndex,
                    afterImage: images[currentIndex],
                    client: HubClient.shared
                )
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(artifacts) { art in
                        Group {
                            if art.isVideo {
                                VideoArtifactPage(
                                    runID: runID,
                                    artifact: art,
                                    onLoaded: { url in fileURLs[art.index] = url }
                                )
                            } else if art.isGIF {
                                AnimatedGIFArtifactPage(
                                    runID: runID,
                                    artifact: art,
                                    onLoaded: { url in fileURLs[art.index] = url }
                                )
                            } else {
                                ZoomableArtifactPage(
                                    runID: runID,
                                    artifact: art,
                                    loadedImage: images[art.index],
                                    onLoaded: { img in images[art.index] = img },
                                    onZoomChanged: { isZoomed in
                                        if isZoomed {
                                            zoomedPage = art.index
                                        } else if zoomedPage == art.index {
                                            zoomedPage = nil
                                        }
                                    }
                                )
                            }
                        }
                        .tag(art.index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: artifacts.count > 1 ? .automatic : .never))
                .scrollDisabled(zoomedPage == currentIndex)
            }
        }
        .background(OpTheme.canvasDeep.ignoresSafeArea())
        .onChange(of: currentIndex) { _, _ in
            if activeArtifact?.has_before != true || activeArtifact?.isPlayableMedia == true {
                showBeforeAfter = false
            }
        }
        .fullScreenCover(isPresented: $showAnnotate) {
            if let img = images[currentIndex] {
                AnnotationCanvasView(baseImage: img, title: "Circle & send back") { prompt, b64, pins in
                    try await onSendAnnotation?(prompt, b64, pins)
                    dismiss()
                }
                .runSheetSurface()
            }
        }
    }

    private var mediaControls: some View {
        let active = activeArtifact
        let playable = active?.isPlayableMedia == true
        return HStack(spacing: OpSpace.xs) {
            VStack(alignment: .leading, spacing: OpSpace.xxs) {
                Text(active?.name ?? "Media").opTelemetry().foregroundStyle(OpTheme.ink).lineLimit(1)
                if showBeforeAfter {
                    Text("Drag to compare")
                } else if let active, active.isVideo {
                    Text("Video · \(active.formattedSize)").opTabular()
                } else if let active, active.isGIF {
                    Text("Animated GIF · \(active.formattedSize)").opTabular()
                } else if artifacts.count > 1 {
                    let position = (artifacts.firstIndex(where: { $0.index == currentIndex }) ?? 0) + 1
                    Text("\(position) of \(artifacts.count) · Pinch or double-tap to zoom").opTabular()
                } else {
                    Text("Pinch or double-tap to zoom · Drag to pan")
                }
            }
            .font(OpFont.caption).foregroundStyle(OpTheme.muted)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if !playable && active?.has_before == true {
                Button {
                    showBeforeAfter.toggle()
                    Haptics.selection()
                } label: {
                    Image(systemName: showBeforeAfter ? "plus.magnifyingglass" : "rectangle.split.2x1")
                }
                .accessibilityLabel(showBeforeAfter ? "Return to zoom" : "Compare before and after")
            }
            if !playable, images[currentIndex] != nil, onSendAnnotation != nil {
                Button {
                    showAnnotate = true
                    Haptics.tap()
                } label: {
                    Image(systemName: "pencil.tip.crop.circle")
                }
                .accessibilityLabel("Annotate screenshot")
            }
            if playable, let url = fileURLs[currentIndex] {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share \(active?.isVideo == true ? "video" : "GIF")")
            } else if !playable, let img = images[currentIndex] {
                ShareLink(item: Image(uiImage: img), preview: SharePreview(active?.name ?? "Screenshot", image: Image(uiImage: img))) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share screenshot")
            }
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close preview")
        }
        .buttonStyle(OpHairlineButtonStyle())
        .padding(.horizontal, OpSpace.md)
        .padding(.vertical, OpSpace.sm)
        .background(OpTheme.rail)
    }
}

private struct VideoArtifactPage: View {
    let runID: String
    let artifact: RunArtifact
    let onLoaded: (URL) -> Void

    @State private var localURL: URL?
    @State private var player: AVPlayer?
    @State private var failedMessage: String?
    @State private var loopObserver: NSObjectProtocol?

    private var isWebM: Bool { artifact.ext.lowercased() == "webm" }

    var body: some View {
        ZStack {
            if let player, !isWebM {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let localURL, isWebM {
                VStack(spacing: OpSpace.md) {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(OpTheme.sky)
                    Text("WebM preview isn't natively supported on iOS.")
                        .font(OpFont.body)
                        .foregroundStyle(OpTheme.ink)
                    ShareLink(item: localURL) {
                        Label("Save or open video", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(OpPrimaryButtonStyle())
                }
                .padding(OpSpace.xl)
            } else if let failedMessage {
                Text(failedMessage)
                    .opTelemetry()
                    .foregroundStyle(OpTheme.crimson)
                    .padding(OpSpace.xl)
            } else {
                VStack(spacing: OpSpace.sm) {
                    ProgressView().tint(OpTheme.sky)
                    Text("Loading \(artifact.formattedSize)…")
                        .opTelemetry()
                        .foregroundStyle(OpTheme.muted)
                }
            }
        }
        .task(id: "\(runID):\(artifact.index):video") {
            do {
                let url = try await HubClient.shared.downloadArtifactFile(runID: runID, index: artifact.index, ext: artifact.ext)
                localURL = url
                onLoaded(url)
                guard !isWebM else { return }
                let item = AVPlayerItem(url: url)
                let av = AVPlayer(playerItem: item)
                if let existing = loopObserver {
                    NotificationCenter.default.removeObserver(existing)
                }
                loopObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { _ in
                    av.seek(to: .zero)
                    av.play()
                }
                player = av
                av.play()
            } catch {
                failedMessage = "Failed to load \(artifact.name): \(error.localizedDescription)"
            }
        }
        .onDisappear {
            player?.pause()
            if let obs = loopObserver {
                NotificationCenter.default.removeObserver(obs)
                loopObserver = nil
            }
        }
    }
}

private struct AnimatedGIFArtifactPage: View {
    let runID: String
    let artifact: RunArtifact
    let onLoaded: (URL) -> Void

    @State private var animatedImage: UIImage?
    @State private var failedMessage: String?

    var body: some View {
        ZStack {
            if let animatedImage {
                AnimatedGIFImageView(image: animatedImage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(OpSpace.md)
            } else if let failedMessage {
                Text(failedMessage)
                    .opTelemetry()
                    .foregroundStyle(OpTheme.crimson)
                    .padding(OpSpace.xl)
            } else {
                VStack(spacing: OpSpace.sm) {
                    ProgressView().tint(OpTheme.amber)
                    Text("Loading GIF (\(artifact.formattedSize))…")
                        .opTelemetry()
                        .foregroundStyle(OpTheme.muted)
                }
            }
        }
        .task(id: "\(runID):\(artifact.index):gif") {
            do {
                let url = try await HubClient.shared.downloadArtifactFile(runID: runID, index: artifact.index, ext: "gif")
                onLoaded(url)
                let data = try Data(contentsOf: url)
                if let gif = Self.decodeAnimatedGIF(data: data) ?? UIImage(data: data) {
                    animatedImage = gif
                } else {
                    failedMessage = "Could not decode GIF \(artifact.name)"
                }
            } catch {
                failedMessage = "Failed to load \(artifact.name): \(error.localizedDescription)"
            }
        }
    }

    private static func decodeAnimatedGIF(data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }
        var frames: [UIImage] = []
        var totalDuration: Double = 0
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let gifProps = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gifProps?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gifProps?[kCGImagePropertyGIFDelayTime] as? Double)
                ?? 0.08
            totalDuration += max(0.02, delay)
            frames.append(UIImage(cgImage: cg))
        }
        guard !frames.isEmpty else { return nil }
        return UIImage.animatedImage(with: frames, duration: max(0.1, totalDuration))
    }
}

private struct AnimatedGIFImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        if uiView.image !== image {
            uiView.image = image
        }
    }
}

private struct ZoomableArtifactPage: View {
    let runID: String
    let artifact: RunArtifact
    let loadedImage: UIImage?
    let onLoaded: (UIImage) -> Void
    let onZoomChanged: (Bool) -> Void

    @State private var failed = false

    private var cacheKey: String { "\(runID):\(artifact.index)" }

    var body: some View {
        ZStack {
            if let img = loadedImage {
                ZoomableScrollImage(image: img, onZoomChanged: onZoomChanged)
            } else if failed {
                Text("Failed to load \(artifact.name)")
                    .opTelemetry()
                    .foregroundStyle(OpTheme.crimson)
            } else {
                ProgressView().tint(OpTheme.mint)
            }
        }
        .task(id: cacheKey) {
            if let existing = ArtifactImageCache.shared.image(for: cacheKey) {
                onLoaded(existing)
                return
            }
            do {
                let data = try await HubClient.shared.fetchArtifactData(runID: runID, index: artifact.index)
                if let ui = UIImage(data: data) {
                    ArtifactImageCache.shared.store(ui, for: cacheKey)
                    onLoaded(ui)
                } else {
                    failed = true
                }
            } catch {
                failed = true
            }
        }
    }
}

private struct ZoomableScrollImage: UIViewRepresentable {
    let image: UIImage
    let onZoomChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoomChanged: onZoomChanged)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 6.0
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = UIColor(OpTheme.canvasDeep)

        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(iv)
        NSLayoutConstraint.activate([
            iv.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            iv.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            iv.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            iv.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            iv.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            iv.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        context.coordinator.imageView = iv

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        let onZoomChanged: (Bool) -> Void

        init(onZoomChanged: @escaping (Bool) -> Void) {
            self.onZoomChanged = onZoomChanged
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomChanged(scrollView.zoomScale > 1.02)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, let iv = imageView else { return }
            if scroll.zoomScale > 1.15 {
                scroll.setZoomScale(1.0, animated: !UIAccessibility.isReduceMotionEnabled)
            } else {
                let point = gesture.location(in: iv)
                let targetScale: CGFloat = 2.8
                let w = scroll.bounds.width / targetScale
                let h = scroll.bounds.height / targetScale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scroll.zoom(to: rect, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }
}
