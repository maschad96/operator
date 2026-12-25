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
    public let markers: [String]?
    public let branch: String
    public let dirty: Int
    public let last_commit: String
    public let favorite: Bool
    public let deprecated: Bool?
}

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

public struct RepoGitState: Codable, Sendable {
    public let is_git: Bool
    public let branch: String
    public let status: String
    public let files: [String]
    public let changed_count: Int
    public let github_url: String?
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
}

public struct UsageResponse: Codable, Sendable {
    public let updated_at: String
    public let providers: [ProviderUsage]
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
}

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
    public let created_at: String
    public let started_at: String?
    public let finished_at: String?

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
    public let project_dir: String?
    public let project_file: String?
    public let project_type: String?
    public let has_project_yml: Bool?
    public let scheme: String?
    public let schemes: [String]?
    public let device_connected: Bool?
    public let device_name: String?
    public let device_udid: String?
    public let distribution_cert: Bool?
    public let ota_capable: Bool?
    public let latest_build: IOSBuildStatus?
}

public struct IOSBuildStatus: Codable, Identifiable, Sendable {
    public let id: String
    public let run_id: String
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

    public var isActive: Bool {
        switch status {
        case "queued", "preparing", "generating", "building", "archiving", "installing":
            return true
        default:
            return false
        }
    }
}
