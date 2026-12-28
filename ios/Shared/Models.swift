import Foundation

public enum Playbook: String, CaseIterable, Identifiable, Codable {
    case general = "general"
    case leadDossier = "lead_dossier"
    case coldReply = "cold_reply"
    case distillURL = "distill_url"
    case voiceDocket = "voice_docket"
    case auditShot = "audit_shot"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .general: return "Ask"
        case .leadDossier: return "Lead Dossier"
        case .coldReply: return "Cold Reply"
        case .distillURL: return "Distill URL"
        case .voiceDocket: return "Voice → Note"
        case .auditShot: return "Audit Shot"
        }
    }

    public var icon: String {
        switch self {
        case .general: return "sparkles"
        case .leadDossier: return "building.2.crop.circle"
        case .coldReply: return "paperplane.fill"
        case .distillURL: return "link"
        case .voiceDocket: return "waveform"
        case .auditShot: return "viewfinder"
        }
    }

    public var placeholder: String {
        switch self {
        case .general: return "Ask anything, paste notes, or run a task…"
        case .leadDossier: return "Paste company domain, LinkedIn text, or name…"
        case .coldReply: return "Paste their email/DM or describe the pitch…"
        case .distillURL: return "Paste a URL to pull signal and SaaS takeaways…"
        case .voiceDocket: return "Hold mic and dump thoughts — I'll structure it…"
        case .auditShot: return "Attach a screenshot and ask what to fix…"
        }
    }
}

public struct PulseResponse: Codable, Sendable {
    public let status: String
    public let version: String
    public let timestamp: String
    public let tailscale_url: String
    public let active_runs: Int
    public let host: HostMetrics
    public let services: [ServiceStatus]
    public let agents: [AgentInfo]
    public let repos: [RepoInfo]
    public let safety: SafetyInfo?
}

public struct HostMetrics: Codable, Sendable {
    public let hostname: String
    public let chip: String
    public let memory: MemoryMetrics
    public let disk: DiskMetrics
    public let load: [Double]
    public let uptime_seconds: Int
}

public struct MemoryMetrics: Codable, Sendable {
    public let used_gb: Double
    public let total_gb: Double
    public let percent: Int
}

public struct DiskMetrics: Codable, Sendable {
    public let free_gb: Double
    public let total_gb: Double
}

public struct ServiceStatus: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let online: Bool
    public let detail: String
    public let latency_ms: Int?
}

public struct AgentInfo: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let available: Bool
    public let path: String
    public let version: String
}

public struct RepoInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let relative_path: String?
    public let group: String?
    public let is_git: Bool
    public let is_project: Bool?
    public let is_mobile: Bool?
    public let mobile_platform: String?
    public let markers: [String]?
    public let branch: String
    public let dirty: Int
    public let last_commit: String
    public let favorite: Bool
    public let deprecated: Bool?
}

public typealias ProjectInfo = RepoInfo

public struct ProjectGroup: Codable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let path: String
    public let collapsed_by_default: Bool
    public let deprecated: Bool
    public let count: Int
    public let projects: [RepoInfo]
}

public struct ProjectsResponse: Codable, Sendable {
    public let total: Int
    public let include_all: Bool
    public let github_owners: [String]
    public let parent_roots: [String]
    public let groups: [ProjectGroup]
    public let projects: [RepoInfo]
}

public struct CreateProjectResponse: Codable, Sendable {
    public let created: Bool
    public let project: RepoInfo
    public let github_url: String?
    public let github_error: String?
    public let visibility: String
    public let owner: String
}

public struct GitFileDiff: Codable, Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let status: String
    public let additions: Int
    public let deletions: Int
    public let is_binary: Bool
    public let unified_diff: String
}

public struct RepoGitState: Codable, Sendable {
    public let is_git: Bool
    public let branch: String
    public let status: String
    public let files: [String]
    public let changed_count: Int
    public let diff_excerpt: String?
    public let github_url: String?
    public let file_diffs: [GitFileDiff]?
}

public struct CommitDraftResponse: Codable, Sendable {
    public let message: String
    public let changed_count: Int
    public let branch: String
    public let files: [String]
    public let source: String
}

public struct CommitResultResponse: Codable, Sendable {
    public let committed: Bool
    public let hash: String
    public let subject: String
    public let branch: String
    public let pushed: Bool
    public let push_error: String?
    public let pr_url: String?
    public let pr_error: String?
}

public struct UsageResponse: Codable, Sendable {
    public let updated_at: String
    public let providers: [ProviderUsage]
    public let low_quota_threshold: Double?
    public let low_quota_providers: [String]?
    public let recommended_fallback: String?
}

public struct ProviderUsage: Codable, Identifiable, Sendable {
    public var id: String { provider }
    public let available: Bool
    public let provider: String
    public let label: String
    public let plan: String
    public let updated_at: String?
    public let buckets: [QuotaBucket]
    public let extra_groups: [UsageSubGroup]?
    public let error: String?
    public let min_remaining_percent: Double?
    public let low_quota: Bool?
    public let low_quota_threshold: Double?
    public let recommended_fallback: String?
}

public typealias UsageLimitProvider = ProviderUsage

public struct UsageSubGroup: Codable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let buckets: [QuotaBucket]
}

public struct QuotaBucket: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let remaining_percent: Double
    public let used_percent: Double
    public let reset_time: String?
}

public struct SafetyInfo: Codable, Sendable {
    public let photos_access: String
    public let media_deletion: String
    public let auth: String
}

public struct ModelsResponse: Codable, Sendable {
    public let models: [ModelInfo]
}

public struct ModelInfo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let provider: String
    public let vision: Bool
    public let available: Bool
}

public struct BrainSyncResponse: Codable, Sendable {
    public let text: String
    public let model: String
    public let vault_sources: [String]?
    public let thread_id: String?
}

public struct ChatBubble: Identifiable, Equatable {
    public let id: UUID
    public let role: String // "user" | "assistant"
    public var content: String
    public var model: String?
    public var vaultSources: [String]
    public var hasImage: Bool
    public var attachedURL: String?

    public init(
        id: UUID = UUID(),
        role: String,
        content: String,
        model: String? = nil,
        vaultSources: [String] = [],
        hasImage: Bool = false,
        attachedURL: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.model = model
        self.vaultSources = vaultSources
        self.hasImage = hasImage
        self.attachedURL = attachedURL
    }
}

public struct ThreadListResponse: Codable, Sendable {
    public let threads: [ThreadSummary]
}

public struct ThreadSummary: Codable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let playbook: String
    public let model: String
    public let created_at: String
    public let updated_at: String
    public let preview: String?
    public let message_count: Int
}

public struct ThreadDetail: Codable, Sendable {
    public let id: String
    public let title: String
    public let playbook: String
    public let model: String
    public let messages: [ThreadMessageDTO]
}

public struct ThreadMessageDTO: Codable, Identifiable, Sendable {
    public let id: String
    public let role: String
    public let content: String
    public let model: String?
    public let created_at: String
}

public struct AgentRunsResponse: Codable, Sendable {
    public let runs: [AgentRun]
}

public struct AgentRunDetailResponse: Codable, Sendable {
    public let run: AgentRun
    public let events: [RunEvent]
}

public struct AgentThreadsResponse: Codable, Sendable {
    public let threads: [AgentThreadSummary]
}

public struct AgentThreadSummary: Codable, Identifiable, Hashable, Sendable {
    public var id: String { root_id }
    public let root_id: String
    public let title: String
    public let agent: String
    public let repo_name: String
    public let workspace: String
    public let mode: String
    public let effort: String?
    public let status: String
    public let turn_count: Int
    public let latest_run: AgentRun
    public let created_at: String
    public let updated_at: String

    public var isActive: Bool {
        status == "running" || status == "queued"
    }
}

public struct AgentRunThreadResponse: Codable, Sendable {
    public let root_id: String
    public let runs: [AgentRun]
    public let latest_events: [RunEvent]
}

public struct RunArtifact: Codable, Identifiable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let path: String
    public let size_bytes: Int
    public let ext: String
    public let kind: String?
    public let has_before: Bool?
    public let before_run_id: String?
    public let before_index: Int?

    public var isVideo: Bool {
        kind == "video" || ["mp4", "mov", "m4v", "webm"].contains(ext.lowercased())
    }

    public var isGIF: Bool {
        kind == "gif" || ext.lowercased() == "gif"
    }

    public var isPlayableMedia: Bool { isVideo || isGIF }

    public var formattedSize: String {
        if size_bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(size_bytes) / 1_048_576.0)
        }
        if size_bytes >= 1024 {
            return "\(size_bytes / 1024) KB"
        }
        return "\(size_bytes) B"
    }
}

private extension KeyedDecodingContainer {
    func decodeFlexBoolIfPresent(forKey key: Key) -> Bool? {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) {
            return b
        }
        if let i = try? decodeIfPresent(Int.self, forKey: key) {
            return i != 0
        }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "true" || trimmed == "1" { return true }
            if trimmed == "false" || trimmed == "0" { return false }
        }
        return nil
    }
}

public struct AgentRun: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let agent: String
    public let mode: String
    public let effort: String?
    public let workspace: String
    public let repo_name: String
    public let prompt: String
    public let status: String
    public let summary: String
    public let output: String
    public let git_status: String
    public let exit_code: Int?
    public let parent_run_id: String?
    public let root_run_id: String?
    public let session_id: String?
    public let error: String?
    public let artifacts_json: String?
    public let base_workspace: String?
    public let worktree_path: String?
    public let worktree_branch: String?
    public let is_worktree: Bool?
    public let auto_deploy: Bool?
    public let deploy_build_id: String?
    public let review_of_run_id: String?
    public let handoff_from_run_id: String?
    public let created_at: String
    public let started_at: String?
    public let finished_at: String?

    enum CodingKeys: String, CodingKey {
        case id, agent, mode, effort, workspace, repo_name, prompt, status, summary, output
        case git_status, exit_code, parent_run_id, root_run_id, session_id, error, artifacts_json
        case base_workspace, worktree_path, worktree_branch, is_worktree
        case auto_deploy, deploy_build_id, review_of_run_id, handoff_from_run_id
        case created_at, started_at, finished_at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        agent = try c.decode(String.self, forKey: .agent)
        mode = try c.decode(String.self, forKey: .mode)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        workspace = try c.decode(String.self, forKey: .workspace)
        repo_name = try c.decode(String.self, forKey: .repo_name)
        prompt = try c.decode(String.self, forKey: .prompt)
        status = try c.decode(String.self, forKey: .status)
        summary = try c.decode(String.self, forKey: .summary)
        output = try c.decode(String.self, forKey: .output)
        git_status = try c.decode(String.self, forKey: .git_status)
        exit_code = try c.decodeIfPresent(Int.self, forKey: .exit_code)
        parent_run_id = try c.decodeIfPresent(String.self, forKey: .parent_run_id)
        root_run_id = try c.decodeIfPresent(String.self, forKey: .root_run_id)
        session_id = try c.decodeIfPresent(String.self, forKey: .session_id)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        artifacts_json = try c.decodeIfPresent(String.self, forKey: .artifacts_json)
        base_workspace = try c.decodeIfPresent(String.self, forKey: .base_workspace)
        worktree_path = try c.decodeIfPresent(String.self, forKey: .worktree_path)
        worktree_branch = try c.decodeIfPresent(String.self, forKey: .worktree_branch)
        is_worktree = c.decodeFlexBoolIfPresent(forKey: .is_worktree)
        auto_deploy = c.decodeFlexBoolIfPresent(forKey: .auto_deploy)
        deploy_build_id = try c.decodeIfPresent(String.self, forKey: .deploy_build_id)
        review_of_run_id = try c.decodeIfPresent(String.self, forKey: .review_of_run_id)
        handoff_from_run_id = try c.decodeIfPresent(String.self, forKey: .handoff_from_run_id)
        created_at = try c.decode(String.self, forKey: .created_at)
        started_at = try c.decodeIfPresent(String.self, forKey: .started_at)
        finished_at = try c.decodeIfPresent(String.self, forKey: .finished_at)
    }

    public var isActive: Bool {
        status == "running" || status == "queued"
    }

    public var artifacts: [RunArtifact] {
        guard let raw = artifacts_json,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONDecoder().decode([RunArtifact].self, from: data) else {
            return []
        }
        return parsed
    }
}

public struct RunEvent: Codable, Identifiable, Hashable, Sendable {
    public var id: Int { seq }
    public let seq: Int
    public let kind: String
    public let text: String
    public let created_at: String
}

public struct VaultCaptureResponse: Codable, Sendable {
    public let saved: Bool
    public let path: String
    public let title: String
    public let saved_at: String
}

public enum EffortLevel: String, CaseIterable, Identifiable, Sendable {
    case low = "low"
    case medium = "medium"
    case high = "high"
    case xhigh = "xhigh"
    case persistent = "persistent"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .low: return "LOW"
        case .medium: return "MED"
        case .high: return "HIGH"
        case .xhigh: return "XHIGH"
        case .persistent: return "PERSIST"
        }
    }

    public var label: String {
        switch self {
        case .low: return "Low (Fast)"
        case .medium: return "Medium (Balanced)"
        case .high: return "High (Deep)"
        case .xhigh: return "XHigh (Intense)"
        case .persistent: return "Persistent (Codex Max)"
        }
    }
}

public struct DeviceCheckResponse: Codable, Sendable {
    public let ok: Bool
    public let version: String
    public let tailscale_url: String
}

public struct IOSProjectState: Codable, Sendable {
    public let is_ios: Bool
    public let is_android: Bool?
    public let is_mobile: Bool?
    public let mobile_platform: String?
    public let project_dir: String?
    public let project_file: String?
    public let project_type: String?
    public let has_project_yml: Bool?
    public let android_dir: String?
    public let scheme: String?
    public let schemes: [String]?
    public let device_connected: Bool?
    public let device_name: String?
    public let device_udid: String?
    public let adb_connected: Bool?
    public let adb_device: String?
    public let distribution_cert: Bool?
    public let ota_capable: Bool?
    public let latest_build: IOSBuildStatus?
    public let builds: [IOSBuildStatus]?
}

public struct IOSBuildStatus: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let run_id: String
    public let workspace: String?
    public let platform: String?
    public let project_dir: String?
    public let project_name: String
    public let scheme: String
    public let configuration: String
    public let status: String
    public let method: String
    public let step: String
    public let app_name: String
    public let bundle_id: String
    public let version: String
    public let device_name: String
    public let ota_install_url: String?
    public let ota_expires_at: Double?
    public let ota_downloads: Int
    public let summary: String
    public let error: String?
    public let logs: [String]
    public let created_epoch: Double
    public let finished_epoch: Double?
    public let has_artifact: Bool?

    public var isActive: Bool {
        switch status {
        case "queued", "preparing", "generating", "building", "archiving", "installing":
            return true
        default:
            return false
        }
    }
}

public typealias MobileBuildItem = IOSBuildStatus
public typealias MobileBuildReinstallResponse = IOSBuildStatus

public struct MobileBuildsResponse: Codable, Sendable {
    public let builds: [MobileBuildItem]
}

// MARK: - R1: Visual Annotation & Live Preview

public struct AnnotationPin: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let x: Double
    public let y: Double
    public let label: String?
    public let note: String?

    public init(id: String = UUID().uuidString, x: Double, y: Double, label: String? = nil, note: String? = nil) {
        self.id = id
        self.x = x
        self.y = y
        self.label = label
        self.note = note
    }

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = ["id": id, "x": x, "y": y]
        if let label { dict["label"] = label }
        if let note { dict["note"] = note }
        return dict
    }
}

public struct PreviewPortInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: Int { port }
    public let port: Int
    public let framework: String
    public let listening: Bool
}

public struct PreviewSessionInfo: Codable, Hashable, Sendable {
    public let preview_url: String
    public let port: Int
    public let expires_at: Double
    public let token_id: String?
}

public struct PreviewStateResponse: Codable, Sendable {
    public let available: Bool
    public let ports: [PreviewPortInfo]
    public let active_session: PreviewSessionInfo?
}

public struct PreviewRevokeResponse: Codable, Sendable {
    public let revoked: Bool
    public let count: Int
    public let run_id: String
}

// MARK: - R2: Approvals & Push Notifications

public struct ApprovalItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let run_id: String
    public let risk_category: String
    public let title: String
    public let command_preview: String
    public let status: String
    public let decided_at: String?
    public let created_at: String
}

public struct ApprovalsListResponse: Codable, Sendable {
    public let approvals: [ApprovalItem]
}

public struct ApprovalDecisionResponse: Codable, Sendable {
    public let decided: Bool
    public let id: String
    public let run_id: String
    public let risk_category: String
    public let title: String
    public let command_preview: String
    public let status: String
    public let decided_at: String?
    public let created_at: String
}

public struct PushTokenRegistrationResponse: Codable, Sendable {
    public let registered: Bool
    public let id: String?
    public let kind: String
    public let run_id: String?
    public let bundle_id: String
    public let sandbox: Bool
    public let updated_at: String

    enum CodingKeys: String, CodingKey {
        case registered, id, kind, run_id, bundle_id, sandbox, updated_at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        registered = try c.decode(Bool.self, forKey: .registered)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        run_id = try c.decodeIfPresent(String.self, forKey: .run_id)
        bundle_id = try c.decode(String.self, forKey: .bundle_id)
        sandbox = c.decodeFlexBoolIfPresent(forKey: .sandbox) ?? true
        updated_at = try c.decode(String.self, forKey: .updated_at)
    }
}

public struct HubNotificationPayload: Codable, Hashable, Sendable {
    public let run_id: String?
    public let agent: String?
    public let repo_name: String?
    public let mode: String?
    public let status: String?
    public let step_text: String?
    public let summary: String?
    public let screenshot_count: Int?
    public let dirty_count: Int?
    public let deploy_build_id: String?
    public let approval_id: String?
    public let risk_category: String?
    public let title: String?
    public let command_preview: String?
    public let decision: String?
    public let id: String?
    public let step: String?
    public let app_name: String?
    public let platform: String?
    public let ota_install_url: String?
    public let error: String?
}

public struct HubNotificationEvent: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let payload: HubNotificationPayload
    public let timestamp: String
}

// MARK: - R5: Declarative Hub Modules

public struct ModuleMeta: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let icon: String
    public let accent: String
    public let facets: [String]
}

public typealias ModuleSummary = ModuleMeta

public struct ModulesListResponse: Codable, Sendable {
    public let modules: [ModuleMeta]
}

public struct ModuleFacetOption: Codable, Identifiable, Hashable, Sendable {
    public var id: String { value }
    public let value: String
    public let label: String

    public init(value: String, label: String? = nil) {
        self.value = value
        self.label = label ?? value
    }
}

public struct ModuleFacet: Codable, Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let options: [ModuleFacetOption]

    public init(key: String, label: String? = nil, options: [ModuleFacetOption]) {
        self.key = key
        self.label = label ?? key.replacingOccurrences(of: "_", with: " ").capitalized
        self.options = options
    }
}

public struct ModuleCard: Codable, Identifiable, Hashable, Sendable {
    public var id: String { label }
    public let label: String
    public let value: String
    public let tone: String
}

public struct ModuleAction: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let style: String
    public let confirm_text: String?
}

public struct ModuleItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let badge: String
    public let tone: String
    public let facets: [String: String]
    public let detail_markdown: String
    public let actions: [ModuleAction]
}

public struct ModuleDetailResponse: Codable, Sendable {
    public let meta: ModuleMeta
    public let cards: [ModuleCard]
    public let items: [ModuleItem]
    public let facet_values: [String: [String]]

    public var facetGroups: [ModuleFacet] {
        meta.facets.map { key in
            let opts = (facet_values[key] ?? []).map { ModuleFacetOption(value: $0) }
            return ModuleFacet(key: key, options: opts)
        }
    }
}

public struct ModuleActionResult: Codable, Sendable {
    public let ok: Bool
    public let message: String?
    public let detail_markdown: String?
}

// MARK: - R6: Voice OS Router

public struct StagedExecSpec: Codable, Hashable, Sendable {
    public let agent: String
    public let workspace: String
    public let prompt: String
    public let mode: String
}

public struct VoiceRouteResponse: Codable, Sendable {
    public let intent: String
    public let confidence: Double
    public let requires_confirmation: Bool
    public let staged_run: StagedExecSpec?
    public let reply: String
    public let spoken_summary: String
    public let provider: String
    public let latency_ms: Int
}

// MARK: - R7: Worktrees

public struct WorktreeInfo: Codable, Hashable, Sendable {
    public let exists: Bool
    public let is_worktree: Bool
    public let worktree_path: String?
    public let base_workspace: String?
    public let worktree_branch: String
    public let branch: String
    public let dirty_count: Int
    public let files: [String]
    public let ahead_commits: Int
    public let diff_stat: String
}

public struct WorktreeMergeResponse: Codable, Sendable {
    public let merged: Bool
    public let target_branch: String
    public let source_branch: String
    public let commits_merged: Int
    public let commit_hash: String
    public let cleaned_up: Bool
}

public struct WorktreeDeleteResponse: Codable, Sendable {
    public let removed: Bool
    public let worktree_path: String
    public let branch: String?
}
