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

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasTapInstalled = false
    private var isStarting = false
    private var lastLevelDispatch: CFAbsoluteTime = 0
    private var onTranscriptUpdate: ((String) -> Void)?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    func toggle(onUpdate: @escaping (String) -> Void) {
        if isRecording {
            stop()
        } else {
            Task { await start(onUpdate: onUpdate) }
        }
    }

    func start(onUpdate: @escaping (String) -> Void) async {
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

        stop()
        onTranscriptUpdate = onUpdate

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
            isRecording = true
            Haptics.firm()

            recognitionTask = SpeechBridge.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errText in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let text, self.isRecording {
                        self.transcript = text
                        self.onTranscriptUpdate?(text)
                    }
                    if isFinal || errText != nil {
                        if self.isRecording {
                            self.stop()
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

    func stop() {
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
