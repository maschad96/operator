import AVFoundation
import Foundation
import Speech

private enum SpeechBridge {
    static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }

    static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat?,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        // Lives outside @MainActor so CoreAudio's realtime IO thread never triggers
        // Swift 6's _dispatch_assert_queue isolation trap.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let channel = buffer.floatChannelData?[0] else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            var sum: Float = 0
            for i in 0..<frames {
                let s = channel[i]
                sum += s * s
            }
            let rms = sqrt(sum / Float(frames))
            let normalized = min(max(rms * 14.0, 0.05), 1.0)
            onLevel(normalized)
        }
    }

    static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let errText = error?.localizedDescription
            onEvent(text, isFinal, errText)
        }
    }
}

@MainActor
final class SpeechDictation: ObservableObject {
    @Published var isRecording = false
    @Published var transcript = ""
    @Published var audioLevel: Float = 0.0
    @Published var errorMessage: String?

    var onAutoEndpoint: (@MainActor (String) -> Void)?

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasTapInstalled = false
    private var isStarting = false
    private var lastLevelDispatch: CFAbsoluteTime = 0
    private var onTranscriptUpdate: ((String) -> Void)?
    private var activeAutoEndpointDelay: TimeInterval?
    private var silenceTask: Task<Void, Never>?
    private var lastSilenceTranscript = ""
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    func toggle(onUpdate: @escaping (String) -> Void) {
        if isRecording {
            stop()
        } else {
            Task { await start(onUpdate: onUpdate) }
        }
    }

    func toggle(
        autoEndpointDelay: TimeInterval?,
        onUpdate: @escaping (String) -> Void,
        onAutoEndpoint: (@MainActor (String) -> Void)? = nil
    ) {
        if isRecording {
            stop()
        } else {
            Task {
                await start(
                    autoEndpointDelay: autoEndpointDelay,
                    onUpdate: onUpdate,
                    onAutoEndpoint: onAutoEndpoint
                )
            }
        }
    }

    func start(onUpdate: @escaping (String) -> Void) async {
        await start(
            autoEndpointDelay: nil,
            onUpdate: onUpdate,
            onAutoEndpoint: nil
        )
    }

    func start(
        autoEndpointDelay: TimeInterval?,
        onUpdate: @escaping (String) -> Void,
        onAutoEndpoint: (@MainActor (String) -> Void)? = nil
    ) async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        errorMessage = nil
        let speechStatus = await SpeechBridge.requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            errorMessage = "Enable Speech Recognition in Settings to use voice."
            return
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            errorMessage = "Enable Microphone access in Settings to use voice."
            return
        }

        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition unavailable right now."
            return
        }

        let callback = onAutoEndpoint ?? self.onAutoEndpoint
        stop()
        onTranscriptUpdate = onUpdate
        activeAutoEndpointDelay = autoEndpointDelay
        self.onAutoEndpoint = (autoEndpointDelay != nil) ? callback : nil

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let outputFormat = inputNode.outputFormat(forBus: 0)
            let inputFormat = inputNode.inputFormat(forBus: 0)
            let chosenFormat: AVAudioFormat?
            if outputFormat.sampleRate > 0 && outputFormat.channelCount > 0 {
                chosenFormat = outputFormat
            } else if inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 {
                chosenFormat = inputFormat
            } else {
                throw NSError(
                    domain: "OperatorSpeech",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Microphone input format not ready. Try again."]
                )
            }

            if hasTapInstalled {
                inputNode.removeTap(onBus: 0)
                hasTapInstalled = false
            }

            SpeechBridge.installAudioTap(on: inputNode, format: chosenFormat, request: request) { [weak self] level in
                let now = CFAbsoluteTimeGetCurrent()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRecording else { return }
                    if now - self.lastLevelDispatch >= 0.05 {
                        self.lastLevelDispatch = now
                        self.audioLevel = level
                    }
                }
            }
            hasTapInstalled = true

            audioEngine.prepare()
            try audioEngine.start()
            transcript = ""
            lastSilenceTranscript = ""
            isRecording = true
            Haptics.firm()

            recognitionTask = SpeechBridge.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errText in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let text, self.isRecording {
                        self.transcript = text
                        self.onTranscriptUpdate?(text)
                        self.scheduleSilenceEndpointIfNeeded(for: text)
                    }
                    if isFinal || errText != nil {
                        if self.isRecording {
                            let finalText = self.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                            let shouldAutoEndpoint = isFinal && self.activeAutoEndpointDelay != nil && !finalText.isEmpty
                            let callback = self.onAutoEndpoint
                            self.stop()
                            if shouldAutoEndpoint {
                                callback?(finalText)
                            }
                        }
                    }
                }
            }
        } catch {
            stop()
            audioEngine.reset()
            errorMessage = "Mic error: \(error.localizedDescription)"
        }
    }

    private func scheduleSilenceEndpointIfNeeded(for text: String) {
        guard let delay = activeAutoEndpointDelay, delay > 0 else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Require at least 1 spoken word before arming the silence timer.
        guard !trimmed.isEmpty, trimmed.split(whereSeparator: \.isWhitespace).count >= 1 else { return }
        guard trimmed != lastSilenceTranscript else { return }
        lastSilenceTranscript = trimmed

        silenceTask?.cancel()
        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isRecording else { return }
            let finalText = self.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalText.isEmpty else { return }
            let callback = self.onAutoEndpoint
            self.stop()
            callback?(finalText)
        }
    }

    func stop() {
        silenceTask?.cancel()
        silenceTask = nil
        activeAutoEndpointDelay = nil
        lastSilenceTranscript = ""
        onAutoEndpoint = nil

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasTapInstalled = false
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        onTranscriptUpdate = nil
        if isRecording {
            Haptics.tap()
        }
        isRecording = false
        audioLevel = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
