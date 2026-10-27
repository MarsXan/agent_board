import AVFoundation
import Speech

/// Push-to-talk dictation for the command bar, recognized on the Mac itself when it supports that.
@MainActor
final class VoiceInput: ObservableObject {
    @Published private(set) var isListening = false
    var onTranscript: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Cleared by `stop()`, so releasing the key before permission arrives cancels the recording.
    private var wantsToListen = false

    func toggle() {
        if isListening { stop() } else { start() }
    }

    func start() {
        guard !isListening else { return }
        wantsToListen = true
        requestPermissions { [weak self] granted in
            guard let self, self.wantsToListen else { return }
            if granted {
                self.begin()
            } else {
                self.onError?("Dictation needs microphone and speech recognition access: System Settings → Privacy & Security.")
            }
        }
    }

    func stop() {
        wantsToListen = false
        guard isListening else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        isListening = false
    }

    private func requestPermissions(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { speech in
            AVCaptureDevice.requestAccess(for: .audio) { microphone in
                DispatchQueue.main.async { completion(speech == .authorized && microphone) }
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            onError?("Speech recognition isn't available right now")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            onError?("Couldn't start the microphone: \(error.localizedDescription)")
            return
        }
        self.request = request
        isListening = true
        // Results keep arriving briefly after the key is released, until the final transcript.
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = error != nil || (result?.isFinal ?? false)
            DispatchQueue.main.async {
                guard let self else { return }
                if let text, !text.isEmpty { self.onTranscript?(text) }
                if finished {
                    self.task = nil
                    self.request = nil
                }
            }
        }
    }
}
