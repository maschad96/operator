import AppIntents
import Foundation

struct OpenOperatorVoiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Operator (Voice)"
    static let description = IntentDescription("Opens Operator right into live voice command mode. Ideal for the Action Button.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .operatorTriggerVoice, object: nil)
        return .result()
    }
}

struct AskOperatorBrainIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Operator Brain"
    static let description = IntentDescription("Sends a prompt directly to your Mac's local AI brain and returns the reply.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Prompt")
    var prompt: String

    @Parameter(title: "URL", default: nil)
    var url: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let resp = try await HubClient.shared.brainSync(
            prompt: prompt,
            model: OperatorConfig.defaultModel,
            playbook: (url?.isEmpty == false) ? "distill_url" : "general",
            useVault: true,
            url: url
        )
        return .result(value: resp.text, dialog: IntentDialog(stringLiteral: resp.text))
    }
}

struct DispatchOperatorAgentIntent: AppIntent {
    static let title: LocalizedStringResource = "Dispatch Mac Agent"
    static let description = IntentDescription("Starts a Claude, Codex, Antigravity, or Gemini run on your Mac.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Task")
    var task: String

    @Parameter(title: "Repo", default: "scratch")
    var repo: String

    @Parameter(title: "Agent", default: "codex")
    var agent: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let run = try await HubClient.shared.startAgentRun(
            agent: agent.lowercased(),
            prompt: task,
            workspace: repo,
            mode: "plan"
        )
        let msg = "Started \(run.agent) in \(run.repo_name) (plan mode). Run ID: \(run.id)."
        return .result(value: run.id, dialog: IntentDialog(stringLiteral: msg))
    }
}

struct CaptureToObsidianIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Note to Operator Vault"
    static let description = IntentDescription("Saves a thought, snippet, or URL straight into your configured Mac notes vault Inbox.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Title")
    var title: String

    @Parameter(title: "Note")
    var note: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let saved = try await HubClient.shared.captureVault(title: title, body: note, tags: ["shortcut"])
        return .result(dialog: IntentDialog(stringLiteral: "Saved to \(saved.path)."))
    }
}

struct CheckMacPulseIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Mac Operator Status"
    static let description = IntentDescription("Checks whether your Mac AI hub, local models, and agents are online.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let pulse = try await HubClient.shared.fetchPulse()
        let upCount = pulse.services.filter(\.online).count
        let summary = "Mac online. \(upCount) of \(pulse.services.count) services up. RAM \(pulse.host.memory.percent)%. \(pulse.active_runs) active agent runs."
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

struct OperatorShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenOperatorVoiceIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Talk to \(.applicationName)",
                "Voice command in \(.applicationName)"
            ],
            shortTitle: "Ask Operator",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: CheckMacPulseIntent(),
            phrases: [
                "Check \(.applicationName) status",
                "Check my Mac in \(.applicationName)"
            ],
            shortTitle: "Mac Pulse",
            systemImageName: "bolt.horizontal.circle"
        )
    }
}
