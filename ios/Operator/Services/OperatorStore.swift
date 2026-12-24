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
    @Published var useVault: Bool = OperatorConfig.useVault
    @Published var draftText = ""
    @Published var attachedURL: String?
    @Published var attachedImage: UIImage?
    @Published var attachedImageBase64: String?

    // Brain Conversation
    @Published var messages: [ChatBubble] = []
    @Published var currentThreadID: String?
    @Published var isStreaming = false
    @Published var streamingStatus: String?
    private var activeStreamTask: Task<Void, Never>?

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

    let client = HubClient.shared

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
        async let p: Void = refreshPulse()
        async let m: Void = refreshModels()
        async let pr: Void = refreshProjects()
        async let r: Void = refreshRunsAndThreads()
        async let u: Void = refreshUsage()
        _ = await (p, m, pr, r, u)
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

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "operator" else { return }
        switch url.host {
        case "voice":
            selectedTab = .command
            shouldStartVoice = true
        case "command":
            selectedTab = .command
        case "runs":
            selectedTab = .runs
            Task { await refreshRunsAndThreads() }
        case "pulse":
            selectedTab = .pulse
            Task { await refreshPulse() }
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
            WidgetSnapshot.save(
                WidgetSnapshot(
                    online: true,
                    activeRuns: p.active_runs,
                    ramPercent: p.host.memory.percent,
                    projectsCount: p.repos.count,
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
                    projectsCount: allProjects.count,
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
        async let r = try? client.fetchRuns()
        async let at = try? client.fetchAgentThreads()
        async let t = try? client.fetchThreads()
        let (runsRes, agentThreadsRes, threadsRes) = await (r, at, t)
        if let runsRes { runs = runsRes }
        if let agentThreadsRes { agentThreads = agentThreadsRes }
        if let threadsRes { threads = threadsRes }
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
        activeStreamTask?.cancel()
        activeStreamTask = nil
        isStreaming = false
        streamingStatus = nil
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
        streamingStatus = hadImage ? "Routing vision model…" : "Thinking locally…"

        activeStreamTask?.cancel()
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
                            if let chunk = data["text"] as? String,
                               let idx = self.messages.firstIndex(where: { $0.id == assistantID }) {
                                self.messages[idx].content += chunk
                                self.streamingStatus = nil
                            }
                        case "done":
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
                if isStreaming {
                    isStreaming = false
                    streamingStatus = nil
                }
            } catch {
                isStreaming = false
                streamingStatus = nil
                if let idx = messages.firstIndex(where: { $0.id == assistantID }), messages[idx].content.isEmpty {
                    messages[idx].content = "Connection error: \(error.localizedDescription)"
                }
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func dispatchAgent(prompt: String, workspaceOverride: String? = nil, modeOverride: String? = nil) async {
        let ws = workspaceOverride ?? selectedWorkspace
        let runMode = modeOverride ?? agentExecutionMode
        guard !prompt.isEmpty else { return }
        Haptics.firm()
        do {
            let run = try await client.startAgentRun(
                agent: selectedAgent,
                prompt: prompt,
                workspace: ws,
                mode: runMode,
                effort: selectedEffort
            )
            draftText = ""
            runs.insert(run, at: 0)
            selectedRunID = run.id
            selectedTab = .runs
            Task { await refreshRunsAndThreads() }
            showToast("Dispatched \(run.agent.uppercased()) in \(run.repo_name)")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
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
