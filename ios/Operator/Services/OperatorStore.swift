import Combine
import Foundation
import SwiftUI
import UIKit
import WidgetKit

enum OperatorTab: Hashable {
    case command
    case runs
    case pulse
}

enum CommandMode: String, CaseIterable, Identifiable {
    case brain = "Brain"
    case agent = "Agent"
    var id: String { rawValue }
}

@MainActor
final class OperatorStore: ObservableObject {
    @Published var selectedTab: OperatorTab = .command
    @Published var shouldStartVoice = false
    @Published var showPairing = false

    // Connection & Pulse
    @Published var isConnected = false
    @Published var isTailscaleError = false
    @Published var connectionError: String?
    @Published var pulse: PulseResponse?
    @Published var models: [ModelInfo] = []
    @Published var projectGroups: [ProjectGroup] = []
    @Published var allProjects: [RepoInfo] = []
    @Published var githubOwners: [String] = []
    @Published var parentRoots: [String] = ["dev", "saas", "repos"]
    @Published var includeAllFolders = false
    @Published var isLoadingProjects = false
    @Published var showProjectExplorer = false
    @Published var isRefreshingPulse = false

    // Command Composer
    @Published var mode: CommandMode = .brain
    @Published var playbook: Playbook = .general
    @Published var selectedModel: String = OperatorConfig.defaultModel
    @Published var selectedAgent: String = OperatorConfig.defaultAgent
    @Published var selectedEffort: String = OperatorConfig.defaultEffort
    @Published var selectedWorkspace: String = OperatorConfig.defaultWorkspace
    @Published var selectedWorkspaceLabel: String = OperatorConfig.defaultWorkspace.components(separatedBy: "/").last ?? OperatorConfig.defaultWorkspace
    @Published var agentExecutionMode: String = "plan" // "plan" | "execute"
    @Published var autoDeployMobile: Bool = false
    @Published var useVault: Bool = OperatorConfig.useVault
    @Published var draftText = ""
    @Published var attachedURL: String?
    @Published var attachedImage: UIImage?
    @Published var attachedImageBase64: String?

    // R2: Approvals
    @Published var pendingApprovals: [ApprovalItem] = []

    // R4: Mobile Builds
    @Published var mobileBuilds: [MobileBuildItem] = []

    // R5: Declarative Hub Modules
    @Published var modules: [ModuleMeta] = []
    @Published var isLoadingModules = false

    // R6: Voice OS Router
    let voiceRouter = VoiceIntentRouter()

    // Brain Conversation
    @Published var messages: [ChatBubble] = []
    @Published var currentThreadID: String?
    @Published var isStreaming = false
    @Published var streamingStatus: String?
    private var activeStreamTask: Task<Void, Never>?
    private var pendingBrainDelta = ""
    private var brainFlushTask: Task<Void, Never>?
    private var streamingAssistantID: UUID?

    // Runs & Threads
    @Published var runs: [AgentRun] = []
    @Published var agentThreads: [AgentThreadSummary] = []
    @Published var threads: [ThreadSummary] = []
    @Published var selectedRunID: String?
    @Published var isLoadingRuns = false

    // Usage Limits (Gemini & Codex)
    @Published var usage: UsageResponse?

    // Toast
    @Published var toastMessage: String?
    @Published var toastIsError = false
    private var toastTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    let client = HubClient.shared

    init() {
        NotificationManager.shared.$pendingApprovals
            .receive(on: RunLoop.main)
            .sink { [weak self] items in
                self?.pendingApprovals = items
            }
            .store(in: &cancellables)
        configureNotificationHooks()
    }

    private func configureNotificationHooks() {
        NotificationManager.shared.onRunLifecycleEvent = { [weak self] event in
            guard let self else { return }
            Task {
                await self.refreshRunsAndThreads()
                if event.type == "run_completed" {
                    await self.refreshPulse()
                }
            }
        }
        NotificationManager.shared.onApprovalResolvedEvent = { [weak self] _, decision in
            guard let self else { return }
            self.showToast("Approval \(decision)")
            Task { await self.refreshRunsAndThreads() }
        }
        NotificationManager.shared.onBuildUpdateEvent = { [weak self] event in
            guard let self else { return }
            if let status = event.payload.status, ["installed", "ota_ready", "failed"].contains(status) {
                let app = event.payload.app_name ?? "Mobile build"
                self.showToast("\(app): \(status)", isError: status == "failed")
            }
            Task { await self.listMobileBuilds() }
        }
    }

    var selectedProject: RepoInfo? {
        allProjects.first { $0.path == selectedWorkspace || $0.name == selectedWorkspace }
    }

    var selectedProjectIsMobile: Bool {
        if let p = selectedProject {
            if p.is_mobile == true || p.mobile_platform != nil { return true }
            if let markers = p.markers,
               markers.contains(where: { ["iOS", "XcodeGen", "Android", "React Native"].contains($0) }) {
                return true
            }
        }
        let lower = selectedWorkspaceLabel.lowercased()
        return lower.contains("ios") || lower.contains("android")
    }

    var selectedProjectMobilePlatform: String? {
        selectedProject?.mobile_platform
    }

    var activeRunsCount: Int {
        if !agentThreads.isEmpty {
            return agentThreads.filter(\.isActive).count
        }
        return runs.filter(\.isActive).count
    }

    var availableWorkspaces: [String] {
        var names = ["scratch"]
        if let repos = pulse?.repos {
            names.append(contentsOf: repos.map(\.name))
        }
        return Array(NSOrderedSet(array: names)) as? [String] ?? names
    }

    var availableAgents: [String] {
        let ready = pulse?.agents.filter(\.available).map(\.id) ?? []
        return ready.isEmpty ? ["claude", "codex", "agy", "gemini"] : ready
    }

    var activeModelShortLabel: String {
        if selectedModel == "auto" {
            if let tf = models.first(where: { $0.provider == "tensorfold" }) {
                return tf.id.replacingOccurrences(of: "tensorfold:", with: "")
            }
            return "Auto Local"
        }
        return selectedModel
            .replacingOccurrences(of: "tensorfold:", with: "")
            .replacingOccurrences(of: "ollama:", with: "")
    }

    func bootstrap() async {
        if !OperatorConfig.isConfigured {
            showPairing = true
            return
        }
        NotificationManager.shared.connectStream(client: client)
        async let p: Void = refreshPulse()
        async let m: Void = refreshModels()
        async let pr: Void = refreshProjects()
        async let r: Void = refreshRunsAndThreads()
        async let u: Void = refreshUsage()
        async let mod: Void = refreshModules()
        async let app: Void = refreshPendingApprovals()
        _ = await (p, m, pr, r, u, mod, app)
    }

    func refreshModules() async {
        guard OperatorConfig.isConfigured else { return }
        isLoadingModules = true
        defer { isLoadingModules = false }
        if let list = try? await client.listModules() {
            modules = list
        }
    }

    func refreshPendingApprovals() async {
        await NotificationManager.shared.refreshPendingApprovals(client: client)
        pendingApprovals = NotificationManager.shared.pendingApprovals
    }

    func decideApproval(approvalId: String, decision: String) async {
        await NotificationManager.shared.decideApproval(approvalId: approvalId, decision: decision, client: client)
        pendingApprovals = NotificationManager.shared.pendingApprovals
        await refreshRunsAndThreads()
    }

    func refreshUsage(force: Bool = false) async {
        guard OperatorConfig.isConfigured else { return }
        if let resp = try? await client.fetchUsage(refresh: force) {
            usage = resp
        }
    }

    func refreshProjects(forceRefresh: Bool = false) async {
        guard OperatorConfig.isConfigured else { return }
        isLoadingProjects = true
        defer { isLoadingProjects = false }
        do {
            let resp = try await client.fetchProjects(includeAll: includeAllFolders, refresh: forceRefresh)
            projectGroups = resp.groups
            allProjects = resp.projects
            if !resp.github_owners.isEmpty { githubOwners = resp.github_owners }
            if !resp.parent_roots.isEmpty { parentRoots = resp.parent_roots }
        } catch {
            // Keep cached groups visible
        }
    }

    func selectWorkspace(path: String, label: String) {
        selectedWorkspace = path
        selectedWorkspaceLabel = label
        savePreferences()
        Haptics.tap()
    }

    func handleDeepLink(_ url: URL) async {
        guard url.scheme?.lowercased() == "operator" else { return }
        let host = url.host?.lowercased() ?? ""
        switch host {
        case "pair":
            guard let parsed = QRScannerView.parsePairingPayload(url.absoluteString) else {
                showToast("Invalid pairing link", isError: true)
                showPairing = true
                return
            }
            do {
                _ = try await client.checkDevice(baseURL: parsed.url, token: parsed.token)
                OperatorConfig.hubURL = parsed.url
                OperatorConfig.bearerToken = parsed.token
                showPairing = false
                showToast("Paired with Mac Operator Hub")
                await bootstrap()
            } catch {
                showToast("Pairing check failed: \(error.localizedDescription)", isError: true)
                showPairing = true
            }
        case "voice":
            selectedTab = .command
            shouldStartVoice = true
        case "command":
            selectedTab = .command
        case "run":
            let runID = url.pathComponents.first(where: { $0 != "/" }) ?? ""
            if !runID.isEmpty {
                selectedRunID = runID
            }
            selectedTab = .runs
            await refreshRunsAndThreads()
        case "runs":
            let runID = url.pathComponents.first(where: { $0 != "/" }) ?? ""
            if !runID.isEmpty {
                selectedRunID = runID
            }
            selectedTab = .runs
            await refreshRunsAndThreads()
        case "pulse":
            selectedTab = .pulse
            await refreshPulse()
        default:
            break
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        if isError { Haptics.error() } else { Haptics.success() }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    func refreshPulse() async {
        guard OperatorConfig.isConfigured else { return }
        isRefreshingPulse = true
        defer { isRefreshingPulse = false }
        do {
            let p = try await client.fetchPulse()
            pulse = p
            isConnected = true
            isTailscaleError = false
            connectionError = nil
            let leadsVal = p.services.first(where: { $0.id == "pipeline" })?.detail
                .components(separatedBy: CharacterSet.decimalDigits.inverted).joined() ?? "0"
            WidgetSnapshot.save(
                WidgetSnapshot(
                    online: true,
                    activeRuns: p.active_runs,
                    ramPercent: p.host.memory.percent,
                    leadsCount: Int(leadsVal) ?? 0,
                    modelLabel: activeModelShortLabel,
                    updatedAt: Date()
                )
            )
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            isConnected = false
            isTailscaleError = (error as? HubError).map {
                if case .tailscaleOffline = $0 { return true }
                return false
            } ?? false
            connectionError = error.localizedDescription
            WidgetSnapshot.save(
                WidgetSnapshot(
                    online: false,
                    activeRuns: activeRunsCount,
                    ramPercent: pulse?.host.memory.percent ?? 0,
                    leadsCount: 0,
                    modelLabel: "Offline",
                    updatedAt: Date()
                )
            )
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func refreshModels() async {
        guard OperatorConfig.isConfigured else { return }
        if let list = try? await client.fetchModels(), !list.isEmpty {
            models = list
        }
    }

    func refreshRunsAndThreads() async {
        guard OperatorConfig.isConfigured else { return }
        isLoadingRuns = true
        defer { isLoadingRuns = false }
        let previouslyActiveIDs = Set(runs.filter(\.isActive).map(\.id))
        async let r = try? client.fetchRuns()
        async let at = try? client.fetchAgentThreads()
        async let t = try? client.fetchThreads()
        let (runsRes, agentThreadsRes, threadsRes) = await (r, at, t)
        if let runsRes {
            runs = runsRes
            for run in runsRes where run.isActive {
                NotificationManager.shared.startOrUpdateLiveActivity(
                    for: run,
                    phase: run.mode == "execute" ? "Executing" : "Planning",
                    progress: run.status == "queued" ? 0.15 : 0.45,
                    elapsedSeconds: Self.elapsedSeconds(for: run),
                    screenshotCount: run.artifacts.count,
                    dirtyCount: 0,
                    lastLine: run.summary.isEmpty ? run.prompt : run.summary
                )
            }
            for oldID in previouslyActiveIDs {
                if let finished = runsRes.first(where: { $0.id == oldID && !$0.isActive }) {
                    NotificationManager.shared.endLiveActivity(
                        runId: finished.id,
                        status: finished.status,
                        screenshotCount: finished.artifacts.count,
                        dirtyCount: 0,
                        summary: finished.summary
                    )
                }
            }
        }
        if let agentThreadsRes { agentThreads = agentThreadsRes }
        if let threadsRes { threads = threadsRes }
    }

    static func elapsedSeconds(for run: AgentRun) -> Int {
        let formatter = ISO8601DateFormatter()
        let dateStr = run.started_at ?? run.created_at
        if let start = formatter.date(from: dateStr) {
            return max(0, Int(Date().timeIntervalSince(start)))
        }
        let fracFormatter = ISO8601DateFormatter()
        fracFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let start = fracFormatter.date(from: dateStr) {
            return max(0, Int(Date().timeIntervalSince(start)))
        }
        return 0
    }

    func attachImage(_ image: UIImage) {
        let maxSide: CGFloat = 1280
        let scale = min(1.0, maxSide / max(image.size.width, image.size.height))
        let newSize = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: newSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        guard let jpeg = resized.jpegData(compressionQuality: 0.78) else { return }
        attachedImage = resized
        attachedImageBase64 = jpeg.base64EncodedString()
        if playbook == .general {
            playbook = .auditShot
        }
        Haptics.tap()
    }

    func clearAttachments() {
        attachedImage = nil
        attachedImageBase64 = nil
        attachedURL = nil
    }

    func newChat() {
        stopStreaming()
        messages.removeAll()
        currentThreadID = nil
        clearAttachments()
        streamingStatus = nil
        Haptics.tap()
    }

    func stopStreaming() {
        flushPendingBrainDelta()
        activeStreamTask?.cancel()
        activeStreamTask = nil
        isStreaming = false
        streamingStatus = nil
    }

    private func flushPendingBrainDelta() {
        brainFlushTask?.cancel()
        brainFlushTask = nil
        guard !pendingBrainDelta.isEmpty, let assistantID = streamingAssistantID else {
            pendingBrainDelta = ""
            return
        }
        let chunk = pendingBrainDelta
        pendingBrainDelta = ""
        if let idx = messages.firstIndex(where: { $0.id == assistantID }) {
            messages[idx].content += chunk
            streamingStatus = nil
        }
    }

    func extractInlineURL(from text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url?.absoluteString
    }

    func send() async {
        let rawPrompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPrompt.isEmpty || attachedImageBase64 != nil else { return }
        guard OperatorConfig.isConfigured else {
            showPairing = true
            return
        }

        if mode == .agent {
            await dispatchAgent(prompt: rawPrompt)
            return
        }

        let prompt = rawPrompt.isEmpty ? "Audit this screenshot and tell me the top 3 highest-leverage improvements." : rawPrompt
        let autoURL = attachedURL ?? extractInlineURL(from: prompt)
        let imgB64 = attachedImageBase64
        let hadImage = imgB64 != nil

        draftText = ""
        clearAttachments()
        Haptics.firm()

        let userBubble = ChatBubble(role: "user", content: prompt, hasImage: hadImage, attachedURL: autoURL)
        let assistantBubble = ChatBubble(role: "assistant", content: "")
        messages.append(userBubble)
        messages.append(assistantBubble)
        let assistantID = assistantBubble.id

        let apiMessages = messages
            .filter { $0.id != assistantID && !$0.content.isEmpty }
            .suffix(16)
            .map { ["role": $0.role, "content": $0.content] }

        isStreaming = true
        streamingStatus = hadImage ? "Routing vision model…" : "Thinking on your Mac…"

        activeStreamTask?.cancel()
        pendingBrainDelta = ""
        brainFlushTask?.cancel()
        brainFlushTask = nil
        streamingAssistantID = assistantID
        activeStreamTask = Task {
            do {
                try await client.streamBrain(
                    messages: Array(apiMessages),
                    model: selectedModel,
                    playbook: playbook.rawValue,
                    useVault: useVault,
                    url: autoURL,
                    imageBase64: imgB64,
                    threadID: currentThreadID,
                    effort: selectedEffort
                ) { [weak self] event, rawJSON in
                    await MainActor.run {
                        guard let self,
                              let jsonData = rawJSON.data(using: .utf8),
                              let data = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { return }
                        switch event {
                        case "thread":
                            if let tid = data["thread_id"] as? String {
                                self.currentThreadID = tid
                            }
                        case "meta":
                            if let m = data["model"] as? String {
                                let short = m.replacingOccurrences(of: "tensorfold:", with: "").replacingOccurrences(of: "ollama:", with: "")
                                self.streamingStatus = short
                                if let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                                    self.messages[idx].model = short
                                }
                            }
                            if let vs = data["vault_sources"] as? [String], !vs.isEmpty,
                               let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                                self.messages[idx].vaultSources = vs
                            }
                            if let fb = data["fallback"] as? String {
                                self.streamingStatus = fb
                            }
                        case "delta":
                            if let chunk = data["text"] as? String, !chunk.isEmpty {
                                self.pendingBrainDelta += chunk
                                if self.brainFlushTask == nil {
                                    self.brainFlushTask = Task { @MainActor [weak self] in
                                        try? await Task.sleep(for: .milliseconds(65))
                                        self?.flushPendingBrainDelta()
                                    }
                                }
                            }
                        case "done":
                            self.flushPendingBrainDelta()
                            if let final = data["text"] as? String, !final.isEmpty,
                               let idx = self.messages.firstIndex(where: { $0.id == assistantID }),
                               self.messages[idx].content.isEmpty {
                                self.messages[idx].content = final
                            }
                            self.isStreaming = false
                            self.streamingStatus = nil
                            Haptics.success()
                            Task { await self.refreshRunsAndThreads() }
                        case "error":
                            self.flushPendingBrainDelta()
                            let msg = (data["message"] as? String) ?? "Stream error"
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantID }), self.messages[idx].content.isEmpty {
                                self.messages[idx].content = "Error: \(msg)"
                            }
                            self.isStreaming = false
                            self.streamingStatus = nil
                            self.showToast(msg, isError: true)
                        default:
                            break
                        }
                    }
                }
                flushPendingBrainDelta()
                if isStreaming {
                    isStreaming = false
                    streamingStatus = nil
                }
            } catch {
                flushPendingBrainDelta()
                isStreaming = false
                streamingStatus = nil
                if let idx = messages.firstIndex(where: { $0.id == assistantID }), messages[idx].content.isEmpty {
                    messages[idx].content = "Connection error: \(error.localizedDescription)"
                }
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func dispatchAgent(
        prompt: String,
        workspaceOverride: String? = nil,
        modeOverride: String? = nil,
        autoDeploy: Bool? = nil
    ) async {
        await startRun(
            agent: selectedAgent,
            prompt: prompt,
            workspace: workspaceOverride ?? selectedWorkspace,
            mode: modeOverride ?? agentExecutionMode,
            autoDeploy: autoDeploy ?? (autoDeployMobile && (modeOverride ?? agentExecutionMode) == "execute" && selectedProjectIsMobile)
        )
    }

    func startRun(
        agent: String,
        prompt: String,
        workspace: String,
        mode: String,
        effort: String? = nil,
        autoDeploy: Bool = false
    ) async {
        guard !prompt.isEmpty else { return }
        Haptics.firm()
        do {
            let run = try await client.startAgentRun(
                agent: agent,
                prompt: prompt,
                workspace: workspace,
                mode: mode,
                effort: effort ?? selectedEffort,
                autoDeploy: autoDeploy,
                requireApprovalForRisky: mode == "execute"
            )
            draftText = ""
            runs.insert(run, at: 0)
            selectedRunID = run.id
            selectedTab = .runs
            NotificationManager.shared.startOrUpdateLiveActivity(
                for: run,
                phase: mode == "execute" ? "Executing" : "Planning",
                progress: 0.12,
                elapsedSeconds: 0,
                screenshotCount: 0,
                dirtyCount: 0,
                lastLine: prompt
            )
            Task { await refreshRunsAndThreads() }
            showToast("Dispatched \(run.agent.uppercased()) in \(run.repo_name)")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - R1 / R3 / R4 / R6 / R7 Operations

    @discardableResult
    func followupAgentRun(
        runId: String,
        prompt: String,
        mode: String? = nil,
        effort: String? = nil,
        referenceRunID: String? = nil,
        imageBase64: String? = nil,
        annotations: [AnnotationPin]? = nil,
        autoDeploy: Bool? = nil
    ) async throws -> AgentRun {
        let effectiveMode = mode ?? runs.first(where: { $0.id == runId })?.mode ?? "plan"
        let next = try await client.followupAgentRun(
            id: runId,
            prompt: prompt,
            mode: mode,
            effort: effort ?? selectedEffort,
            referenceRunID: referenceRunID,
            imageBase64: imageBase64,
            annotations: annotations,
            autoDeploy: autoDeploy ?? false,
            requireApprovalForRisky: effectiveMode == "execute"
        )
        runs.insert(next, at: 0)
        NotificationManager.shared.startOrUpdateLiveActivity(
            for: next,
            phase: (next.mode == "execute") ? "Executing" : "Planning",
            progress: 0.12,
            elapsedSeconds: 0,
            screenshotCount: 0,
            dirtyCount: 0,
            lastLine: prompt
        )
        Task { await refreshRunsAndThreads() }
        return next
    }

    @discardableResult
    func followupWithAnnotation(
        runId: String,
        prompt: String,
        imageBase64: String,
        annotations: [AnnotationPin],
        autoDeploy: Bool? = nil
    ) async throws -> AgentRun {
        let next = try await followupAgentRun(
            runId: runId,
            prompt: prompt,
            mode: "execute",
            imageBase64: imageBase64,
            annotations: annotations,
            autoDeploy: autoDeploy
        )
        showToast("Sent annotation to \(next.agent.uppercased())")
        return next
    }

    func commitRun(
        runId: String,
        message: String,
        push: Bool,
        createPR: Bool = false,
        prTitle: String? = nil,
        prBody: String? = nil,
        baseBranch: String? = nil
    ) async throws -> CommitResultResponse {
        try await commitWorkspace(
            runId: runId,
            message: message,
            push: push,
            createPR: createPR,
            prTitle: prTitle,
            prBody: prBody,
            baseBranch: baseBranch
        )
    }

    func commitWorkspace(
        runId: String,
        message: String,
        push: Bool,
        createPR: Bool = false,
        prTitle: String? = nil,
        prBody: String? = nil,
        baseBranch: String? = nil
    ) async throws -> CommitResultResponse {
        let res = try await client.commitWorkspace(
            runId: runId,
            message: message,
            push: push,
            createPR: createPR,
            prTitle: prTitle,
            prBody: prBody,
            baseBranch: baseBranch
        )
        Task {
            await refreshRunsAndThreads()
            await refreshProjects(forceRefresh: true)
        }
        return res
    }

    func listMobileBuilds(workspace: String? = nil, runId: String? = nil) async {
        guard OperatorConfig.isConfigured else { return }
        if let list = try? await client.listMobileBuilds(workspace: workspace, runId: runId) {
            mobileBuilds = list
        }
    }

    func reinstallBuild(buildId: String, launch: Bool = true) async throws -> MobileBuildReinstallResponse {
        let resp = try await client.reinstallMobileBuild(buildId: buildId, launch: launch)
        await listMobileBuilds(workspace: resp.workspace, runId: resp.run_id)
        if resp.status == "installed" {
            showToast(resp.summary.isEmpty ? "Reinstalled build \(resp.id.prefix(6))" : resp.summary)
        } else if resp.status == "ota_ready" {
            showToast("OTA link ready for build \(resp.id.prefix(6))")
        }
        return resp
    }

    @discardableResult
    func routeVoiceCommand(transcript: String) async -> VoiceRouteResponse {
        let resp = await voiceRouter.route(
            transcript: transcript,
            client: client,
            activeWorkspace: selectedWorkspace,
            activeAgent: selectedAgent
        )
        voiceRouter.lastReply = resp
        if resp.intent == "capture_note" {
            Task { await refreshRunsAndThreads() }
        } else if resp.intent == "status_query" {
            Task { await refreshPulse() }
        }
        return resp
    }

    func confirmStagedVoiceRun(_ spec: StagedExecSpec) async {
        voiceRouter.clearStagedCommand()
        await startRun(
            agent: spec.agent,
            prompt: spec.prompt,
            workspace: spec.workspace,
            mode: "execute",
            effort: selectedEffort,
            autoDeploy: autoDeployMobile
        )
    }

    @discardableResult
    func reviewRun(runId: String, targetAgent: String? = nil) async throws -> AgentRun {
        let review = try await client.reviewRun(runId: runId, targetAgent: targetAgent, effort: selectedEffort)
        runs.insert(review, at: 0)
        selectedRunID = review.id
        Task { await refreshRunsAndThreads() }
        showToast("Started \(review.agent.uppercased()) diff audit")
        return review
    }

    @discardableResult
    func handoffRun(runId: String, targetAgent: String, prompt: String? = nil) async throws -> AgentRun {
        let next = try await client.handoffRun(
            runId: runId,
            targetAgent: targetAgent,
            prompt: prompt,
            effort: selectedEffort
        )
        runs.insert(next, at: 0)
        selectedRunID = next.id
        Task { await refreshRunsAndThreads() }
        showToast("Handed off to \(next.agent.uppercased())")
        return next
    }

    @discardableResult
    func mergeWorktree(runId: String, cleanup: Bool = true) async throws -> WorktreeMergeResponse {
        let res = try await client.mergeWorktree(runId: runId, cleanup: cleanup)
        Task {
            await refreshRunsAndThreads()
            await refreshProjects(forceRefresh: true)
        }
        showToast("Merged \(res.source_branch) → \(res.target_branch)")
        return res
    }

    @discardableResult
    func deleteWorktree(runId: String) async throws -> WorktreeDeleteResponse {
        let res = try await client.deleteWorktree(runId: runId)
        Task {
            await refreshRunsAndThreads()
            await refreshProjects(forceRefresh: true)
        }
        showToast("Discarded worktree")
        return res
    }

    func escalateToAgent(from text: String) {
        mode = .agent
        draftText = "Execute based on this plan/context:\n\n" + String(text.prefix(1800))
        selectedTab = .command
        Haptics.tap()
    }

    func loadThread(id: String) async {
        do {
            let detail = try await client.fetchThread(id: id)
            currentThreadID = detail.id
            if let pb = Playbook(rawValue: detail.playbook) {
                playbook = pb
            }
            messages = detail.messages.map {
                ChatBubble(role: $0.role, content: $0.content, model: $0.model?.replacingOccurrences(of: "tensorfold:", with: "").replacingOccurrences(of: "ollama:", with: ""))
            }
            mode = .brain
            selectedTab = .command
            Haptics.tap()
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveToObsidian(title: String, body: String, sourceURL: String? = nil) async {
        do {
            let resp = try await client.captureVault(title: title, body: body, sourceURL: sourceURL, tags: [playbook.rawValue])
            showToast("Saved: \(resp.path)")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func openTailscaleApp() {
        if let url = URL(string: "tailscale://") {
            UIApplication.shared.open(url)
        }
    }

    func savePreferences() {
        OperatorConfig.defaultModel = selectedModel
        OperatorConfig.defaultAgent = selectedAgent
        OperatorConfig.defaultEffort = selectedEffort
        OperatorConfig.defaultWorkspace = selectedWorkspace
        OperatorConfig.useVault = useVault
    }
}
