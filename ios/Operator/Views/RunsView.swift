import SwiftUI
import UIKit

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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(RunFilter.allCases) { f in
                            let on = filter == f
                            Button {
                                filter = f
                                Haptics.tap()
                            } label: {
                                Text(f == .active && store.activeRunsCount > 0 ? "Active (\(store.activeRunsCount))" : f.rawValue)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(on ? OpTheme.canvas : OpTheme.muted)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(on ? OpTheme.mint : OpTheme.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(on ? OpTheme.mint : OpTheme.hairline, lineWidth: 1))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                List {
                    if !filteredAgentThreads.isEmpty {
                        Section {
                            ForEach(filteredAgentThreads) { thread in
                                Button {
                                    activeDetailRun = thread.latest_run
                                } label: {
                                    AgentThreadRowView(thread: thread)
                                }
                                .listRowBackground(OpTheme.surface)
                                .listRowSeparatorTint(OpTheme.hairline)
                            }
                        } header: {
                            Text("Agent Chats").foregroundStyle(OpTheme.muted)
                        }
                    }

                    if !filteredBrainThreads.isEmpty {
                        Section {
                            ForEach(filteredBrainThreads) { t in
                                Button {
                                    Task { await store.loadThread(id: t.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(t.title)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(OpTheme.ink)
                                                .lineLimit(1)
                                            Spacer()
                                            Text("\(t.message_count)")
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(OpTheme.muted)
                                        }
                                        if let preview = t.preview, !preview.isEmpty {
                                            Text(preview)
                                                .font(.system(size: 13))
                                                .foregroundStyle(OpTheme.muted)
                                                .lineLimit(2)
                                        }
                                        HStack(spacing: 6) {
                                            Text(t.playbook.replacingOccurrences(of: "_", with: " ").uppercased())
                                                .font(.system(size: 9, weight: .black, design: .monospaced))
                                                .foregroundStyle(OpTheme.mint)
                                            Text("· \(t.model.replacingOccurrences(of: "tensorfold:", with: "").replacingOccurrences(of: "ollama:", with: ""))")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(OpTheme.muted)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .listRowBackground(OpTheme.surface)
                                .listRowSeparatorTint(OpTheme.hairline)
                            }
                        } header: {
                            Text("Saved Brain Threads").foregroundStyle(OpTheme.muted)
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

    var statusColor: Color {
        switch thread.status {
        case "running", "queued": return OpTheme.amber
        case "completed": return OpTheme.mint
        case "stopped": return OpTheme.muted
        default: return OpTheme.crimson
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(thread.agent.uppercased())
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundStyle(statusColor)
                Text(thread.repo_name)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(OpTheme.elevated, in: Capsule())
                Text(thread.mode == "execute" ? "EXEC" : "PLAN")
                    .font(.system(size: 9, weight: .black, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background((thread.mode == "execute" ? OpTheme.amber : OpTheme.sky).opacity(0.18), in: Capsule())
                    .foregroundStyle(thread.mode == "execute" ? OpTheme.amber : OpTheme.sky)
                Spacer()
                Text(thread.turn_count == 1 ? "1 turn" : "\(thread.turn_count) turns")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(OpTheme.muted)
            }
            Text(thread.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(OpTheme.ink)
                .lineLimit(2)
            if !thread.latest_run.summary.isEmpty {
                Text(thread.latest_run.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(OpTheme.muted)
                    .lineLimit(2)
            }
            if !thread.latest_run.artifacts.isEmpty {
                Label("\(thread.latest_run.artifacts.count) screenshot\(thread.latest_run.artifacts.count == 1 ? "" : "s")", systemImage: "photo.stack")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(OpTheme.mint)
            }
        }
        .padding(.vertical, 4)
    }
}

struct RunDetailView: View {
    @EnvironmentObject private var store: OperatorStore
    @EnvironmentObject private var notifications: NotificationManager
    @Environment(\.dismiss) private var dismiss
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
                // Compact Agent/Turn + Action header strip (navbar already shows repo_name)
                let showInstallPill = !latestRun.isActive && (liveIOSState?.is_ios == true || liveIOSState?.is_mobile == true || liveIOSState?.is_android == true)
                let showCommitPill = !latestRun.isActive && (liveGitState?.is_git == true) && ((liveGitState?.changed_count ?? 0) > 0)
                let iosReady = (liveIOSState?.device_connected == true) || (liveIOSState?.ota_capable == true) || (liveIOSState?.adb_connected == true)
                let iosActive = liveIOSState?.latest_build?.isActive == true
                HStack(spacing: 7) {
                    Text(latestRun.agent.uppercased())
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(OpTheme.canvas)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(latestRun.isActive ? OpTheme.amber : OpTheme.mint, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    if !(showInstallPill && showCommitPill) {
                        Text(latestRun.repo_name)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                    }
                    Text("· \(turns.count) \(turns.count == 1 ? "turn" : "turns")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    if showInstallPill {
                        Button {
                            showIOSInstallSheet = true
                            Haptics.tap()
                        } label: {
                            HStack(spacing: 4) {
                                if iosActive {
                                    ProgressView().controlSize(.mini).tint(OpTheme.canvas)
                                } else {
                                    Image(systemName: "iphone.and.arrow.forward")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                Text(iosActive ? "Building" : "Install")
                                    .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(iosReady || iosActive ? OpTheme.canvas : OpTheme.amber)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                iosReady || iosActive ? OpTheme.sky : OpTheme.amber.opacity(0.14),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(iosReady || iosActive ? Color.clear : OpTheme.amber.opacity(0.5), lineWidth: 1)
                            )
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    if showCommitPill, let gs = liveGitState {
                        Button {
                            showCommitSheet = true
                            Haptics.tap()
                        } label: {
                            Label("Commit (\(gs.changed_count))", systemImage: "checkmark.seal.fill")
                                .font(.system(size: 10.5, weight: .black, design: .monospaced))
                                .lineLimit(1)
                                .foregroundStyle(OpTheme.canvas)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(OpTheme.mint, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    if latestRun.isActive {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).tint(OpTheme.amber)
                            Text("LIVE")
                                .font(.system(size: 10, weight: .black, design: .monospaced))
                                .foregroundStyle(OpTheme.amber)
                        }
                    } else if !showInstallPill && !showCommitPill && latestRun.session_id != nil {
                        Label("Linked", systemImage: "link")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.mint)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(OpTheme.surface)

                runActionsStrip

                if !pendingApprovalsForRun.isEmpty {
                    pendingApprovalsSection
                }

                if let lowProv = lowQuotaProviderForRun, !latestRun.isActive {
                    lowQuotaHandoffBanner(for: lowProv)
                }

                if let prURLStr = lastCreatedPRURL, let prURL = URL(string: prURLStr) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.pull")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(OpTheme.mint)
                        Text("PR created")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(OpTheme.ink)
                        Spacer()
                        Button {
                            UIApplication.shared.open(prURL)
                            Haptics.tap()
                        } label: {
                            Label("Open PR", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(OpTheme.canvas)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(OpTheme.mint, in: Capsule())
                        }
                        Button {
                            lastCreatedPRURL = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OpTheme.muted)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(OpTheme.mint.opacity(0.1))
                }

                Divider().overlay(OpTheme.hairline)

                // Full Multi-Turn Chat History (VStack prevents LazyVStack clipping when keyboard resizes viewport)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(Array(turns.enumerated()), id: \.element.id) { idx, turn in
                                let isLast = idx == turns.count - 1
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
                                        withAnimation(.easeOut(duration: 0.2)) {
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
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: turns.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo("chat-end", anchor: .bottom)
                        }
                    }
                    .onChange(of: latestEvents.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("chat-end", anchor: .bottom)
                        }
                    }
                    .onChange(of: inputFocused) { _, focused in
                        if focused, referencedRun == nil {
                            Task {
                                try? await Task.sleep(for: .milliseconds(120))
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo("chat-end", anchor: .bottom)
                                }
                            }
                        }
                    }
                }

                Divider().overlay(OpTheme.hairline)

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
                                    .frame(width: 16, height: 16)
                                Text(latestRun.repo_name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(OpTheme.ink)
                                    .lineLimit(1)
                            }
                        }
                        .accessibilityLabel("Open \(latestRun.repo_name) on GitHub")
                    } else {
                        Text(latestRun.repo_name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLogsSheet = true
                    } label: {
                        Label("Logs", systemImage: "terminal")
                            .font(.system(size: 13, weight: .semibold))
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
            }
            .sheet(isPresented: $showLogsSheet) {
                RunLogsSheet(run: latestRun, events: latestEvents)
            }
            .sheet(isPresented: $showIOSInstallSheet) {
                IOSInstallSheet(run: latestRun, initialState: liveIOSState) { updatedState in
                    liveIOSState = updatedState
                }
                .environmentObject(store)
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
            }
            .confirmationDialog("Merge Worktree Branch", isPresented: $confirmMergeWorktree, titleVisibility: .visible) {
                Button("Merge & Clean Up Worktree") {
                    Task { await performWorktreeMerge(cleanup: true) }
                }
                Button("Merge Only (Keep Worktree)") {
                    Task { await performWorktreeMerge(cleanup: false) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Merge \(latestRun.worktree_branch ?? "worktree branch") back into the base repository.")
            }
            .confirmationDialog("Discard Worktree", isPresented: $confirmDiscardWorktree, titleVisibility: .visible) {
                Button("Discard Worktree", role: .destructive) {
                    Task { await performWorktreeDiscard() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Remove the isolated worktree for this run? Unmerged worktree changes will be deleted.")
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

    // MARK: - R1/R2/R7 Subviews & Helpers

    private var runActionsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    showLivePreview = true
                    Haptics.tap()
                } label: {
                    Label("Live Preview", systemImage: "safari.fill")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(OpTheme.sky)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(OpTheme.sky.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(OpTheme.sky.opacity(0.35), lineWidth: 1))
                }

                if !latestRun.isActive && !otherReviewAgents.isEmpty {
                    Menu {
                        ForEach(otherReviewAgents, id: \.self) { agent in
                            Button {
                                Task { await triggerReview(with: agent) }
                            } label: {
                                Label("Review diff with \(agent.uppercased())", systemImage: "checkmark.shield")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isReviewBusy {
                                ProgressView().controlSize(.mini).tint(OpTheme.mint)
                            } else {
                                Image(systemName: "magnifyingglass.circle.fill")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            Text("Review diff")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(OpTheme.mint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(OpTheme.mint.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(OpTheme.mint.opacity(0.32), lineWidth: 1))
                    }
                    .disabled(isReviewBusy)
                }

                if latestRun.is_worktree == true {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OpTheme.amber)
                        Text("Worktree: \(latestRun.worktree_branch ?? "op/\(latestRun.id.prefix(6))")")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.amber)
                            .lineLimit(1)

                        if !latestRun.isActive {
                            Button("Merge") {
                                confirmMergeWorktree = true
                                Haptics.tap()
                            }
                            .font(.system(size: 10.5, weight: .black, design: .monospaced))
                            .foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(OpTheme.mint, in: Capsule())
                            .disabled(isWorktreeBusy)

                            Button("Discard") {
                                confirmDiscardWorktree = true
                                Haptics.tap()
                            }
                            .font(.system(size: 10.5, weight: .black, design: .monospaced))
                            .foregroundStyle(OpTheme.crimson)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(OpTheme.crimson.opacity(0.16), in: Capsule())
                            .disabled(isWorktreeBusy)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(OpTheme.amber.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(OpTheme.amber.opacity(0.32), lineWidth: 1))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
        }
        .background(OpTheme.canvas)
    }

    private var pendingApprovalsSection: some View {
        VStack(spacing: 8) {
            ForEach(pendingApprovalsForRun) { approval in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(OpTheme.amber)
                        Text(approval.risk_category.uppercased())
                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                            .foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OpTheme.amber, in: Capsule())
                        Text(approval.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(OpTheme.ink)
                            .lineLimit(1)
                        Spacer()
                    }

                    if !approval.command_preview.isEmpty {
                        Text(approval.command_preview)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(OpTheme.amber)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(OpTheme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    HStack(spacing: 8) {
                        Button {
                            Task { await store.decideApproval(approvalId: approval.id, decision: "allow") }
                        } label: {
                            Label("Allow", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(OpTheme.canvas)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(OpTheme.mint, in: Capsule())
                        }

                        Button {
                            Task { await store.decideApproval(approvalId: approval.id, decision: "deny") }
                        } label: {
                            Label("Deny", systemImage: "xmark.circle.fill")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(OpTheme.crimson, in: Capsule())
                        }
                    }
                }
                .padding(12)
                .opCard(radius: 14, stroke: OpTheme.amber.opacity(0.45))
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
        .padding(.vertical, 4)
        .background(OpTheme.surface.opacity(0.65))
    }

    private func lowQuotaHandoffBanner(for provider: ProviderUsage) -> some View {
        let fallback = provider.recommended_fallback
            ?? store.usage?.recommended_fallback
            ?? otherReviewAgents.first
            ?? "claude"
        let pct = Int((provider.min_remaining_percent ?? provider.buckets.map(\.remaining_percent).min() ?? 0).rounded())

        return HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.0percent")
                .foregroundStyle(OpTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(provider.label) quota low (\(pct)% left)")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(OpTheme.ink)
                Text("Transfer context & diff to \(fallback.uppercased())")
                    .font(.system(size: 11))
                    .foregroundStyle(OpTheme.muted)
            }
            Spacer()
            Button {
                Task { await triggerHandoff(to: fallback) }
            } label: {
                Text("Handoff → \(fallback.uppercased())")
                    .font(.system(size: 11.5, weight: .black, design: .monospaced))
                    .foregroundStyle(OpTheme.canvas)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OpTheme.amber, in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(OpTheme.amber.opacity(0.12))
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
        VStack(spacing: 8) {
            if latestRun.isActive {
                HStack(spacing: 10) {
                    if let act = latestActivityLine {
                        Text(act)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        Task {
                            try? await store.client.stopAgentRun(id: latestRun.id)
                            store.showToast("Stop signal sent")
                        }
                    } label: {
                        Label("Stop", systemImage: "stop.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OpTheme.crimson)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            } else {
                // 1-Tap PLAN <-> EXECUTE Mode Toggle right inside the follow-up bar
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        modeButton(id: "plan", label: "PLAN", icon: "eye", color: OpTheme.sky)
                        modeButton(id: "execute", label: "EXEC", icon: "bolt.fill", color: OpTheme.amber)
                    }
                    .padding(2)
                    .background(OpTheme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))

                    let curEffort = EffortLevel(rawValue: nextEffort) ?? .medium
                    Menu {
                        Section("Turn Effort") {
                            ForEach(EffortLevel.allCases) { item in
                                Button {
                                    nextEffort = item.rawValue
                                    Haptics.tap()
                                } label: {
                                    HStack {
                                        Text(item.label)
                                        if nextEffort == item.rawValue { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                        Section("Persist Effort") {
                            Button {
                                store.selectedEffort = nextEffort
                                store.savePreferences()
                                store.showToast("Default effort pinned: \(curEffort.shortLabel)")
                            } label: {
                                Label(
                                    store.selectedEffort == nextEffort
                                        ? "Operator Default: \(curEffort.shortLabel)"
                                        : "Pin \(curEffort.shortLabel) as Operator Default",
                                    systemImage: store.selectedEffort == nextEffort ? "checkmark.circle.fill" : "pin"
                                )
                            }
                            if latestRun.agent == "codex" {
                                Button {
                                    Task { await saveCodexGlobalEffort(curEffort) }
                                } label: {
                                    Label(
                                        codexGlobalEffort == curEffort.rawValue
                                            ? "Codex Config: \(curEffort.shortLabel)"
                                            : "Set ~/.codex Default: \(curEffort.shortLabel)",
                                        systemImage: codexGlobalEffort == curEffort.rawValue ? "checkmark.shield.fill" : "externaldrive.badge.checkmark"
                                    )
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(curEffort.shortLabel)
                                .font(.system(size: 10, weight: .black, design: .monospaced))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(curEffort == .high || curEffort == .xhigh || curEffort == .persistent ? OpTheme.amber : OpTheme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(OpTheme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(OpTheme.hairline, lineWidth: 1))
                    }

                    Text(nextMode == "execute" ? "Edits \(latestRun.repo_name)" : "Read-only")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(nextMode == "execute" ? OpTheme.amber : OpTheme.muted)
                        .lineLimit(1)
                    Spacer()
                    if inputFocused {
                        Button {
                            inputFocused = false
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .font(.system(size: 14))
                                .foregroundStyle(OpTheme.muted)
                        }
                    }
                }
                .padding(.horizontal, 14)

                if let turnNum = referencedTurnNumber, referencedRun != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Full plan from Turn \(turnNum) attached")
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Button {
                            referencedTurnNumber = nil
                            referencedRun = nil
                            Haptics.tap()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                        }
                    }
                    .foregroundStyle(OpTheme.amber)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(OpTheme.amber.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(OpTheme.amber.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 12)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    TextField(
                        nextMode == "execute"
                            ? "Tell \(latestRun.agent.uppercased()) what to build/edit…"
                            : "Follow up with \(latestRun.agent.uppercased())…",
                        text: $followupText,
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .font(.system(size: 14.5))
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(OpTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(nextMode == "execute" ? OpTheme.amber.opacity(0.45) : OpTheme.hairline, lineWidth: 1)
                    )

                    Button {
                        speech.toggle { text in
                            followupText = text
                        }
                    } label: {
                        Image(systemName: speech.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(speech.isRecording ? OpTheme.crimson : OpTheme.ink)
                            .frame(width: 36, height: 36)
                            .background(speech.isRecording ? OpTheme.crimson.opacity(0.2) : OpTheme.surface, in: Circle())
                            .overlay(Circle().strokeBorder(OpTheme.hairline, lineWidth: 1))
                    }

                    let canSend = !followupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isDispatching
                    Button {
                        Task { await sendFollowup() }
                    } label: {
                        Image(systemName: nextMode == "execute" ? "bolt.fill" : "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(canSend ? OpTheme.canvas : OpTheme.muted)
                            .frame(width: 36, height: 36)
                            .background(
                                canSend ? (nextMode == "execute" ? OpTheme.amber : OpTheme.mint) : OpTheme.elevated,
                                in: Circle()
                            )
                    }
                    .disabled(!canSend)
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 10)
        .background(OpTheme.canvas)
    }

    private func modeButton(id: String, label: String, icon: String, color: Color) -> some View {
        let active = nextMode == id
        return Button {
            nextMode = id
            Haptics.tap()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 9, weight: .bold))
                Text(label).font(.system(size: 10, weight: .black, design: .monospaced))
            }
            .foregroundStyle(active ? OpTheme.canvas : OpTheme.muted)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(active ? color : Color.clear, in: Capsule())
        }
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
                                Haptics.success()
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
        VStack(alignment: .leading, spacing: 10) {
            // User Turn Bubble
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    Text("TURN \(turnNumber)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                    Text(turn.mode == "execute" ? "EXEC" : "PLAN")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((turn.mode == "execute" ? OpTheme.amber : OpTheme.sky).opacity(0.18), in: Capsule())
                        .foregroundStyle(turn.mode == "execute" ? OpTheme.amber : OpTheme.sky)
                    if let eff = turn.effort, !eff.isEmpty {
                        Text(EffortLevel(rawValue: eff)?.shortLabel ?? eff.uppercased())
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                    }
                }
                Text(turn.prompt)
                    .font(.system(size: 14.5))
                    .foregroundStyle(OpTheme.ink)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(OpTheme.elevated, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .strokeBorder((turn.mode == "execute" ? OpTheme.amber : OpTheme.mint).opacity(0.28), lineWidth: 1)
                    )
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 36)

            // Assistant Turn Bubble
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(turn.agent.uppercased())
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(turn.status == "failed" ? OpTheme.crimson : OpTheme.mint)
                    if turn.isActive {
                        Text("· working…")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(OpTheme.amber)
                    } else if turn.status != "completed" {
                        Text("· \(turn.status)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(turn.status == "failed" ? OpTheme.crimson : OpTheme.muted)
                    }
                }

                if displayedOutput.isEmpty && turn.isActive {
                    Text(liveActivity ?? "Thinking on your Mac…")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                } else if !displayedOutput.isEmpty {
                    MarkdownBlockText(raw: displayedOutput)
                        .textSelection(.enabled)
                } else {
                    Text("(no output)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                }

                if !turn.artifacts.isEmpty {
                    ArtifactStripView(
                        runID: turn.id,
                        artifacts: turn.artifacts,
                        onSendAnnotation: onAnnotatedFollowup
                    )
                    .padding(.top, 4)
                }

                if !turn.git_status.isEmpty {
                    DisclosureGroup("Changed files") {
                        Text(turn.git_status)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OpTheme.amber)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .tint(OpTheme.amber)
                }

                if !turn.isActive && !displayedOutput.isEmpty {
                    HStack(spacing: 8) {
                        Button { onCopy(displayedOutput) } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(OpTheme.muted)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(OpTheme.elevated, in: Capsule())
                        }
                        Button { onSaveObsidian(displayedOutput) } label: {
                            Label("Save Note", systemImage: "tray.and.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(OpTheme.muted)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(OpTheme.elevated, in: Capsule())
                        }
                        if turn.mode == "plan" {
                            Button(action: onExecutePlan) {
                                Label(isLatest ? "Execute Plan" : "Execute Turn \(turnNumber)", systemImage: "bolt.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(canExecute ? OpTheme.canvas : OpTheme.muted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(canExecute ? OpTheme.amber : OpTheme.elevated, in: Capsule())
                            }
                            .disabled(!canExecute)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opCard(radius: 17)
        }
    }
}

private struct MarkdownBlockText: View {
    let raw: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("### ") {
                    inlineText(String(line.dropFirst(4)), size: 15, weight: .bold, color: OpTheme.ink)
                        .padding(.top, 4)
                } else if line.hasPrefix("## ") {
                    inlineText(String(line.dropFirst(3)), size: 16, weight: .bold, color: OpTheme.ink)
                        .padding(.top, 5)
                } else if line.hasPrefix("# ") {
                    inlineText(String(line.dropFirst(2)), size: 17, weight: .bold, color: OpTheme.ink)
                        .padding(.top, 6)
                } else if line.isEmpty {
                    Spacer().frame(height: 2)
                } else {
                    inlineText(line, size: 14.5, weight: .regular, color: OpTheme.ink)
                }
            }
        }
    }

    private var lines: [String] {
        raw.components(separatedBy: .newlines)
    }

    private func inlineText(_ text: String, size: CGFloat, weight: Font.Weight, color: Color) -> Text {
        let attr = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        return Text(attr)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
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
            Form {
                Section {
                    HStack {
                        Text(run.repo_name)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                        Spacer()
                        Text(iosState?.project_file ?? (isAndroidProject ? "Android / RN Project" : "iOS Project"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(OpTheme.mint)
                        .lineLimit(1)
                    }

                    if let schemes = iosState?.schemes, schemes.count > 1 {
                        Picker("Scheme", selection: $selectedScheme) {
                            ForEach(schemes, id: \.self) { s in
                                Text(s).tag(s)
                            }
                        }
                        .tint(OpTheme.mint)
                    } else if !selectedScheme.isEmpty {
                        HStack {
                            Text("Scheme").foregroundStyle(OpTheme.muted)
                            Spacer()
                            Text(selectedScheme)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OpTheme.ink)
                        }
                    } else if iosState?.project_type == "xcodegen" {
                        HStack {
                            Text("Scheme").foregroundStyle(OpTheme.muted)
                            Spacer()
                            Text("Auto (after xcodegen)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(OpTheme.muted)
                        }
                    }

                    if isAndroidProject {
                        HStack {
                            Text("Platform").foregroundStyle(OpTheme.muted)
                            Spacer()
                            Text(iosState?.mobile_platform == "rn" ? "React Native (Android APK)" : "Android (Gradle APK)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OpTheme.mint)
                        }
                        Picker("Build", selection: $configuration) {
                            Text("Debug").tag("Debug")
                            Text("Release").tag("Release")
                        }
                        .pickerStyle(.segmented)
                        if deviceConnected {
                            Toggle("Launch after install", isOn: $launchAfterInstall)
                                .tint(OpTheme.mint)
                        }
                    } else if deviceConnected {
                        Picker("Build", selection: $configuration) {
                            Text("Debug").tag("Debug")
                            Text("Release").tag("Release")
                        }
                        .pickerStyle(.segmented)
                        Toggle("Launch after install", isOn: $launchAfterInstall)
                            .tint(OpTheme.mint)
                    } else {
                        HStack {
                            Text("Build").foregroundStyle(OpTheme.muted)
                            Spacer()
                            Text("Release (Ad-Hoc OTA)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(OpTheme.muted)
                        }
                    }
                } header: {
                    Text(isAndroidProject ? "Android / RN Target" : "iOS Target")
                }

                Section {
                    if deviceConnected {
                        HStack(spacing: 10) {
                            Image(systemName: "cable.connector")
                                .foregroundStyle(OpTheme.mint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isAndroidProject ? "Direct ADB push ready" : "Direct push ready")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(OpTheme.mint)
                                Text(
                                    isAndroidProject
                                        ? "\(iosState?.adb_device ?? "Android device") reachable via ADB."
                                        : "\(iosState?.device_name ?? "iPhone") reachable via USB/Wi-Fi (devicectl)."
                                )
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }
                    } else if isAndroidProject {
                        HStack(spacing: 10) {
                            Image(systemName: otaCapable ? "antenna.radiowaves.left.and.right" : "shippingbox.fill")
                                .foregroundStyle(OpTheme.sky)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(otaCapable ? "Android APK + Tailscale OTA ready" : "Android APK build ready")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(OpTheme.sky)
                                Text(
                                    otaCapable
                                        ? "No ADB device attached. Hub will assemble the .apk, archive it in Build History, and serve an expiring tailnet OTA download link."
                                        : "No ADB device attached right now. Hub can still assemble and archive the .apk in Build History for direct download or rollback."
                                )
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }
                    } else if otaCapable {
                        HStack(spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .foregroundStyle(OpTheme.sky)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Tailscale OTA ready")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(OpTheme.sky)
                                Text("Phone isn't on USB/Wi-Fi. Hub will archive & sign an Ad-Hoc IPA served over expiring tailnet HTTPS.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(OpTheme.amber)
                                Text("No delivery route right now")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(OpTheme.amber)
                            }
                            Text(
                                hasDistCert
                                    ? "iPhone isn't reachable over USB/Wi-Fi and Tailscale HTTPS URL is missing."
                                    : "iPhone isn't on USB/Wi-Fi right now, and no Apple Distribution certificate was found in Keychain for cellular OTA. Add one once in Xcode → Settings → Accounts → Manage Certificates, or connect over USB/Wi-Fi."
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(OpTheme.muted)
                        }
                        .padding(.vertical, 2)
                    }

                    Button {
                        Task { await refreshState() }
                    } label: {
                        HStack {
                            Label("Re-check device & certs", systemImage: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            if isRefreshing { ProgressView().controlSize(.mini).tint(OpTheme.mint) }
                        }
                    }
                    .disabled(isRefreshing)
                } header: {
                    Text("Delivery Path")
                }

                if let build = activeBuild {
                    Section {
                        HStack(spacing: 9) {
                            if build.isActive {
                                ProgressView().controlSize(.small).tint(OpTheme.amber)
                            } else if build.status == "installed" {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(OpTheme.mint)
                            } else if build.status == "ota_ready" {
                                Image(systemName: "arrow.down.app.fill").foregroundStyle(OpTheme.sky)
                            } else {
                                Image(systemName: "xmark.octagon.fill").foregroundStyle(OpTheme.crimson)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(build.step)
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(
                                        build.status == "installed" ? OpTheme.mint :
                                            build.status == "ota_ready" ? OpTheme.sky :
                                            build.status == "failed" || build.status == "expired" ? OpTheme.crimson : OpTheme.ink
                                    )
                                if !build.summary.isEmpty {
                                    Text(build.summary)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(OpTheme.muted)
                                }
                            }
                        }

                        if build.status == "ota_ready",
                           let raw = build.ota_install_url,
                           let url = URL(string: raw) {
                            Button {
                                UIApplication.shared.open(url)
                                Haptics.firm()
                            } label: {
                                Label(isAndroidProject ? "Download APK" : "Install on iPhone", systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OpTheme.sky)

                            if let exp = build.ota_expires_at {
                                let mins = max(0, Int((exp - Date().timeIntervalSince1970) / 60))
                                Text("Signed link valid for ~\(mins)m · \(build.ota_downloads) download\(build.ota_downloads == 1 ? "" : "s")")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OpTheme.muted)
                            }
                        }

                        if let err = build.error, !err.isEmpty, build.status == "failed" {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(OpTheme.crimson)
                                .textSelection(.enabled)
                        }

                        if !build.logs.isEmpty {
                            DisclosureGroup("Build log (\(build.logs.count))") {
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(Array(build.logs.enumerated()), id: \.offset) { _, line in
                                            Text(line)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(line.localizedCaseInsensitiveContains("error:") || line.contains("FAILED") ? OpTheme.crimson : OpTheme.ink.opacity(0.85))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                                .frame(maxHeight: 160)
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .tint(OpTheme.muted)
                        }
                    } header: {
                        Text("Build Status · \(build.id.prefix(6))")
                    }
                }

                if !buildHistory.isEmpty {
                    Section {
                        ForEach(buildHistory.prefix(5)) { item in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text((item.platform ?? "ios").uppercased())
                                            .font(.system(size: 9.5, weight: .black, design: .monospaced))
                                            .foregroundStyle(OpTheme.canvas)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(item.platform == "android" ? OpTheme.mint : OpTheme.sky, in: Capsule())
                                        Text(item.configuration)
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundStyle(OpTheme.ink)
                                        Text("· \(item.status)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(item.status == "failed" ? OpTheme.crimson : OpTheme.muted)
                                    }
                                    Text(item.summary.isEmpty ? "\(item.app_name) (\(item.id.prefix(6)))" : item.summary)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(OpTheme.muted)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button {
                                    Task { await reinstallBuild(item) }
                                } label: {
                                    if reinstallingBuildID == item.id {
                                        ProgressView().controlSize(.mini).tint(OpTheme.mint)
                                    } else {
                                        Text("Reinstall")
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundStyle(OpTheme.canvas)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(OpTheme.mint, in: Capsule())
                                    }
                                }
                                .disabled(reinstallingBuildID != nil || item.has_artifact == false)
                            }
                            .padding(.vertical, 3)
                        }
                    } header: {
                        Text("Build History (Last 5)")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.system(size: 12.5))
                            .foregroundStyle(OpTheme.crimson)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle(isAndroidProject ? "Install Mobile Build" : "Install on iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await startBuild() }
                    } label: {
                        if isStarting || activeBuild?.isActive == true {
                            ProgressView().tint(OpTheme.sky)
                        } else {
                            Text(activeBuild?.status == "failed" ? "Retry" : "Build & Send")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(canStartBuild ? OpTheme.sky : OpTheme.muted)
                        }
                    }
                    .disabled(!canStartBuild)
                }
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
                                Haptics.success()
                            } else if latest.status == "ota_ready" {
                                store.showToast("Signed IPA ready — tap Install on iPhone")
                                Haptics.success()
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
            Form {
                Section {
                    HStack {
                        Text(run.repo_name)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(OpTheme.ink)
                        Spacer()
                        Text(branch.isEmpty ? (gitState?.branch ?? "main") : branch)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(OpTheme.mint)
                    }

                    TextField("feat: concise description", text: $message, axis: .vertical)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .lineLimit(1...3)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    HStack {
                        if isDrafting {
                            ProgressView().controlSize(.mini).tint(OpTheme.mint)
                            Text("Auto-drafting conventional commit…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(OpTheme.muted)
                        } else if let src = draftSource {
                            Text("Drafted by \(src.replacingOccurrences(of: "tensorfold:", with: "").replacingOccurrences(of: "ollama:", with: ""))")
                                .font(.system(size: 11))
                                .foregroundStyle(OpTheme.muted)
                        }
                        Spacer()
                        Button("Redraft") {
                            Task { await loadDraft() }
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(OpTheme.mint)
                        .disabled(isDrafting || isCommitting)
                    }
                } header: {
                    Text("Commit Message (Conventional)")
                }

                Section {
                    Toggle("Push to origin after commit", isOn: $pushToOrigin)
                        .tint(OpTheme.mint)

                    Toggle("Create PR (gh pr create)", isOn: $createPR)
                        .tint(OpTheme.sky)
                        .onChange(of: createPR) { _, enabled in
                            if enabled { pushToOrigin = true }
                        }

                    if createPR {
                        TextField("PR title (optional — defaults to commit subject)", text: $prTitle)
                            .font(.system(size: 13.5))
                        TextField("Base branch (optional — e.g. main)", text: $baseBranch)
                            .font(.system(size: 13.5, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }

                if let fileDiffs = gitState?.file_diffs, !fileDiffs.isEmpty {
                    Section {
                        ForEach(fileDiffs) { diff in
                            let isExpanded = expandedDiffPaths.contains(diff.path)
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        if isExpanded {
                                            expandedDiffPaths.remove(diff.path)
                                        } else {
                                            expandedDiffPaths.insert(diff.path)
                                        }
                                    }
                                    Haptics.tap()
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(diff.status)
                                            .font(.system(size: 10, weight: .black, design: .monospaced))
                                            .foregroundStyle(diff.status == "D" ? OpTheme.crimson : (diff.status == "A" || diff.status == "??" ? OpTheme.mint : OpTheme.amber))
                                            .frame(width: 20)
                                        Text(diff.path)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(OpTheme.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Text("+\(diff.additions)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(OpTheme.mint)
                                        Text("-\(diff.deletions)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(OpTheme.crimson)
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(OpTheme.muted)
                                    }
                                }

                                if isExpanded {
                                    if diff.is_binary {
                                        Text("Binary file changed")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(OpTheme.muted)
                                    } else {
                                        UnifiedDiffBlock(unifiedDiff: diff.unified_diff)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    } header: {
                        Text("Inline Diffs (\(fileDiffs.count))")
                    }
                } else if !files.isEmpty {
                    Section {
                        ForEach(files.prefix(25), id: \.self) { f in
                            Text(f)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(OpTheme.amber)
                                .lineLimit(1)
                        }
                        if files.count > 25 {
                            Text("+ \(files.count - 25) more files")
                                .font(.system(size: 11))
                                .foregroundStyle(OpTheme.muted)
                        }
                    } header: {
                        Text("Files to Stage & Commit (\(files.count))")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.system(size: 12.5))
                            .foregroundStyle(OpTheme.crimson)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(OpTheme.canvas)
            .navigationTitle("Commit Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await commit() }
                    } label: {
                        if isCommitting {
                            ProgressView().tint(OpTheme.mint)
                        } else {
                            Text("Commit")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(OpTheme.mint)
                        }
                    }
                    .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCommitting)
                }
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
            Haptics.success()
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
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(lineColor(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(lineBackground(line))
                }
            }
            .padding(.vertical, 6)
        }
        .background(OpTheme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OpTheme.hairline, lineWidth: 1))
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return OpTheme.mint }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return OpTheme.crimson }
        if line.hasPrefix("@@") { return OpTheme.sky }
        return OpTheme.muted
    }

    private func lineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return OpTheme.mint.opacity(0.09) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return OpTheme.crimson.opacity(0.09) }
        if line.hasPrefix("@@") { return OpTheme.sky.opacity(0.08) }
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

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(events) { ev in
                        Text(ev.text)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(ev.kind == "stderr" ? OpTheme.crimson : (ev.kind == "status" ? OpTheme.mint : OpTheme.ink.opacity(0.9)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    if events.isEmpty {
                        Text("No events recorded for this turn.")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(OpTheme.muted)
                    }
                }
                .padding(14)
            }
            .background(OpTheme.canvas)
            .navigationTitle("Logs · \(run.id.prefix(6))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(artifacts.count) screenshot\(artifacts.count == 1 ? "" : "s") · tap to zoom", systemImage: "photo.stack.fill")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(OpTheme.mint)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(artifacts) { art in
                        Button {
                            selectedIndex = LightboxSelection(id: art.index)
                            Haptics.tap()
                        } label: {
                            ArtifactThumbnailView(runID: runID, artifact: art)
                        }
                    }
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
        }
    }
}

private struct ArtifactThumbnailView: View {
    let runID: String
    let artifact: RunArtifact
    @State private var image: UIImage?
    @State private var failed = false

    private var cacheKey: String { "\(runID):\(artifact.index)" }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 210, height: 140)
                    .clipped()
            } else if failed {
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .foregroundStyle(OpTheme.muted)
                    Text(artifact.name)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(OpTheme.muted)
                        .lineLimit(1)
                }
                .frame(width: 210, height: 140)
                .background(OpTheme.elevated)
            } else {
                ProgressView()
                    .tint(OpTheme.mint)
                    .frame(width: 210, height: 140)
                    .background(OpTheme.elevated)
            }

            VStack {
                if artifact.has_before == true {
                    HStack {
                        Text("BEFORE / AFTER")
                            .font(.system(size: 9, weight: .black, design: .monospaced))
                            .foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(OpTheme.sky.opacity(0.92), in: Capsule())
                        Spacer()
                    }
                    .padding(7)
                }
                Spacer()
                HStack {
                    Text(artifact.name)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.68), in: Capsule())
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.68), in: Circle())
                }
                .padding(7)
            }
        }
        .frame(width: 210, height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(OpTheme.mint.opacity(0.28), lineWidth: 1)
        )
        .task(id: cacheKey) {
            if let cached = ArtifactImageCache.shared.image(for: cacheKey) {
                image = cached
                return
            }
            do {
                let data = try await HubClient.shared.fetchArtifactData(runID: runID, index: artifact.index)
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
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if showBeforeAfter, activeArtifact?.has_before == true {
                BeforeAfterCompareView(
                    runId: runID,
                    artifactIndex: currentIndex,
                    afterImage: images[currentIndex],
                    client: HubClient.shared
                )
                .padding(.top, 64)
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(artifacts) { art in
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
                        .tag(art.index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: artifacts.count > 1 ? .automatic : .never))
                .scrollDisabled(zoomedPage == currentIndex)
                .ignoresSafeArea()
            }

            // Minimalist top HUD bar
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(activeArtifact?.name ?? "Screenshot")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if showBeforeAfter {
                        Text("Drag slider to compare Before / After")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.7))
                    } else if artifacts.count > 1 {
                        let pos = (artifacts.firstIndex(where: { $0.index == currentIndex }) ?? 0) + 1
                        Text("\(pos) of \(artifacts.count) · pinch or double-tap to zoom")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.65))
                    } else {
                        Text("Pinch or double-tap to zoom · drag to pan")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                Spacer()
                if activeArtifact?.has_before == true {
                    Button {
                        showBeforeAfter.toggle()
                        Haptics.tap()
                    } label: {
                        Label(showBeforeAfter ? "Zoom" : "Before / After", systemImage: "slider.horizontal.below.rectangle")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(showBeforeAfter ? OpTheme.canvas : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(showBeforeAfter ? OpTheme.sky : .white.opacity(0.18), in: Capsule())
                    }
                }
                if images[currentIndex] != nil, onSendAnnotation != nil {
                    Button {
                        showAnnotate = true
                        Haptics.tap()
                    } label: {
                        Label("Annotate", systemImage: "pencil.tip.crop.circle")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(OpTheme.canvas)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(OpTheme.mint, in: Capsule())
                    }
                }
                if let img = images[currentIndex] {
                    ShareLink(item: Image(uiImage: img), preview: SharePreview(activeArtifact?.name ?? "Screenshot", image: Image(uiImage: img))) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                }
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.16), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .background(
                LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
            )
        }
        .onChange(of: currentIndex) { _, _ in
            if activeArtifact?.has_before != true {
                showBeforeAfter = false
            }
        }
        .fullScreenCover(isPresented: $showAnnotate) {
            if let img = images[currentIndex] {
                AnnotationCanvasView(baseImage: img, title: "Circle & Send Back") { prompt, b64, pins in
                    try await onSendAnnotation?(prompt, b64, pins)
                    dismiss()
                }
            }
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
                    .ignoresSafeArea()
            } else if failed {
                Text("Failed to load \(artifact.name)")
                    .font(.system(size: 13, design: .monospaced))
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
        scroll.backgroundColor = .black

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
                scroll.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: iv)
                let targetScale: CGFloat = 2.8
                let w = scroll.bounds.width / targetScale
                let h = scroll.bounds.height / targetScale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scroll.zoom(to: rect, animated: true)
            }
        }
    }
}
