import AVFoundation
import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

private final class SpeechSynthesizerBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinish: (@Sendable () -> Void)?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?()
    }
}

@MainActor
public final class VoiceIntentRouter: ObservableObject {
    @Published public var isRouting = false
    @Published public var stagedCommand: StagedExecSpec?
    @Published public var lastReply: VoiceRouteResponse?
    @Published public var lastTranscript: String = ""
    @Published public var localPreClassification: String?
    @Published public var errorMessage: String?
    @Published public var isSpeaking = false

    private let synthesizer = AVSpeechSynthesizer()
    private let synthBridge = SpeechSynthesizerBridge()

    public init() {
        synthBridge.onFinish = { [weak self] in
            Task { @MainActor [weak self] in
                self?.isSpeaking = false
            }
        }
        synthesizer.delegate = synthBridge
    }

    // MARK: - Voice Intent Routing

    public func route(
        transcript: String,
        client: HubClient = .shared,
        activeWorkspace: String? = nil,
        activeAgent: String? = nil
    ) async -> VoiceRouteResponse {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        lastTranscript = trimmed
        errorMessage = nil

        guard !trimmed.isEmpty else {
            let emptyResp = VoiceRouteResponse(
                intent: "brain_ask",
                confidence: 0.0,
                requires_confirmation: false,
                staged_run: nil,
                reply: "No voice input detected.",
                spoken_summary: "I didn't catch anything.",
                provider: "local",
                latency_ms: 0
            )
            lastReply = emptyResp
            stagedCommand = nil
            return emptyResp
        }

        isRouting = true
        defer { isRouting = false }

        let localAnalysis = await preclassifyLocally(
            transcript: trimmed,
            activeWorkspace: activeWorkspace,
            activeAgent: activeAgent
        )
        localPreClassification = localAnalysis.intentHint

        var context: [String: Any] = [
            "local_hint": localAnalysis.intentHint,
            "language": localAnalysis.languageCode,
            "noun_keywords": localAnalysis.keywords
        ]
        if let activeWorkspace, !activeWorkspace.isEmpty {
            context["workspace"] = activeWorkspace
            context["active_workspace"] = activeWorkspace
        }
        if let activeAgent, !activeAgent.isEmpty {
            context["agent"] = activeAgent
            context["active_agent"] = activeAgent
        }
        if let url = localAnalysis.detectedURL {
            context["url"] = url
            context["detected_url"] = url
        }

        do {
            let response = try await client.routeVoice(transcript: trimmed, context: context)
            let normalizedReply = response.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedSpoken = response.spoken_summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let surfacedReply: VoiceRouteResponse
            if !normalizedReply.isEmpty && !normalizedSpoken.isEmpty {
                surfacedReply = response
            } else {
                let fallbackText = normalizedReply.isEmpty ? normalizedSpoken : normalizedReply
                surfacedReply = VoiceRouteResponse(
                    intent: response.intent,
                    confidence: response.confidence,
                    requires_confirmation: response.requires_confirmation,
                    staged_run: response.staged_run,
                    reply: fallbackText,
                    spoken_summary: normalizedSpoken.isEmpty ? fallbackText : normalizedSpoken,
                    provider: response.provider,
                    latency_ms: response.latency_ms
                )
            }
            lastReply = surfacedReply
            stagedCommand = (surfacedReply.intent == "stage_exec") ? surfacedReply.staged_run : nil
            return surfacedReply
        } catch {
            errorMessage = error.localizedDescription
            let fallback = buildOfflineFallback(
                transcript: trimmed,
                analysis: localAnalysis,
                activeWorkspace: activeWorkspace,
                activeAgent: activeAgent
            )
            lastReply = fallback
            stagedCommand = (fallback.intent == "stage_exec") ? fallback.staged_run : nil
            return fallback
        }
    }

    public func clearStagedCommand() {
        stagedCommand = nil
    }

    public func clearResult() {
        stagedCommand = nil
        lastReply = nil
        lastTranscript = ""
        localPreClassification = nil
        errorMessage = nil
    }

    // MARK: - Audio Readout (AVSpeechSynthesizer)

    public func speak(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        // CRITICAL: Reconfigure AVAudioSession from .record (used by SpeechDictation)
        // to .playback before speaking, otherwise AVSpeechSynthesizer output is silent.
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            // Best effort; still attempt utterance if route already supports playback.
        }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.03
        utterance.pitchMultiplier = 1.0
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    public func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    // MARK: - Local Fast Pre-Classification (NaturalLanguage + gated FoundationModels)

    private struct LocalVoiceAnalysis {
        let intentHint: String
        let languageCode: String
        let detectedURL: String?
        let keywords: [String]
    }

    private func preclassifyLocally(
        transcript: String,
        activeWorkspace: String?,
        activeAgent: String?
    ) async -> LocalVoiceAnalysis {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(transcript)
        let lang = recognizer.dominantLanguage?.rawValue ?? "en"

        var keywords: [String] = []
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = transcript
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .omitOther]
        tagger.enumerateTags(in: transcript.startIndex..<transcript.endIndex, unit: .word, scheme: .lexicalClass, options: options) { tag, range in
            if tag == .noun || tag == .verb {
                let token = String(transcript[range]).lowercased()
                if token.count >= 3 && !keywords.contains(token) {
                    keywords.append(token)
                }
            }
            return keywords.count < 8
        }

        let detectedURL = extractURL(from: transcript)
        var hint = heuristicIntent(for: transcript, detectedURL: detectedURL)

        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), SystemLanguageModel.default.isAvailable {
            if let fmHint = await classifyWithAppleIntelligence(
                transcript: transcript,
                activeWorkspace: activeWorkspace,
                activeAgent: activeAgent
            ) {
                hint = fmHint
            }
        }
        #endif

        return LocalVoiceAnalysis(
            intentHint: hint,
            languageCode: lang,
            detectedURL: detectedURL,
            keywords: keywords
        )
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func classifyWithAppleIntelligence(
        transcript: String,
        activeWorkspace: String?,
        activeAgent: String?
    ) async -> String? {
        let instructions = """
        Classify the user's voice command into exactly one label:
        stage_exec, summarize_url, capture_note, status_query, or brain_ask.
        Reply with only the single label.
        """
        let contextLine = "workspace=\(activeWorkspace ?? "scratch"), agent=\(activeAgent ?? "codex")"
        let prompt = "\(contextLine)\ncommand: \(transcript)"

        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions)
                guard let response = try? await session.respond(to: prompt) else { return nil }
                let label = response.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let valid: Set<String> = [
                    "stage_exec", "summarize_url", "capture_note", "status_query", "brain_ask"
                ]
                return valid.first(where: { label.contains($0) })
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(450))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
    #endif

    private func heuristicIntent(for transcript: String, detectedURL: String?) -> String {
        let lower = transcript.lowercased()
        if detectedURL != nil || lower.contains("summarize") || lower.contains("distill") {
            if detectedURL != nil || lower.contains("link") || lower.contains("url") || lower.contains("article") || lower.contains("page") {
                return "summarize_url"
            }
        }
        if lower.hasPrefix("note ") || lower.contains("save a note") || lower.contains("capture note")
            || lower.contains("remember that") || lower.contains("to obsidian") || lower.contains("save this") {
            return "capture_note"
        }
        if lower.contains("status") || lower.contains("pulse") || lower.contains("active runs")
            || lower.contains("how is the mac") || lower.contains("quota") || lower.contains("usage") {
            return "status_query"
        }
        let execVerbs = [
            "fix ", "refactor ", "implement ", "build ", "add ", "write ", "update ", "ship ",
            "deploy ", "run tests", "debug ", "create ", "codex ", "claude ", "gemini ", "agy "
        ]
        if execVerbs.contains(where: { lower.contains($0) }) {
            return "stage_exec"
        }
        return "brain_ask"
    }

    private func extractURL(from text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url?.absoluteString
    }

    private func buildOfflineFallback(
        transcript: String,
        analysis: LocalVoiceAnalysis,
        activeWorkspace: String?,
        activeAgent: String?
    ) -> VoiceRouteResponse {
        let workspace = (activeWorkspace?.isEmpty == false) ? activeWorkspace! : OperatorConfig.defaultWorkspace
        let agent = (activeAgent?.isEmpty == false) ? activeAgent! : OperatorConfig.defaultAgent
        if analysis.intentHint == "stage_exec" {
            return VoiceRouteResponse(
                intent: "stage_exec",
                confidence: 0.65,
                requires_confirmation: true,
                staged_run: StagedExecSpec(
                    agent: agent,
                    workspace: workspace,
                    prompt: transcript,
                    mode: "execute"
                ),
                reply: "Hub unreachable — staged locally for confirmation.",
                spoken_summary: "Staged \(agent) task in \(workspace). Tap confirm to run when connected.",
                provider: "local-fallback",
                latency_ms: 5
            )
        }
        return VoiceRouteResponse(
            intent: analysis.intentHint,
            confidence: 0.5,
            requires_confirmation: false,
            staged_run: nil,
            reply: "Could not reach Mac Hub right now. Check Tailscale and try again.",
            spoken_summary: "Could not reach Mac Hub right now.",
            provider: "local-fallback",
            latency_ms: 5
        )
    }
}
