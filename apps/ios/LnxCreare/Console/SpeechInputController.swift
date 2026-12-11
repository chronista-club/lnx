@preconcurrency import AVFoundation
import Foundation
import Observation
@preconcurrency import Speech

/// オンデバイス優先の音声認識コントローラ（Push-to-Talk / Tap-to-Talk）
@MainActor
@Observable
final class SpeechInputController {
    private(set) var isRecording = false
    private(set) var transcript = ""
    private(set) var micLevel: Double = 0
    private(set) var errorMessage: String?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var onFinalTranscript: ((String) -> Void)?

    func toggleRecording(localeIdentifier: String, onComplete: @escaping (String) -> Void) {
        if isRecording {
            finishAndDeliver()
        } else {
            onFinalTranscript = onComplete
            Task { [weak self] in
                await self?.startRecording(localeIdentifier: localeIdentifier)
            }
        }
    }

    func finishAndDeliver() {
        let final = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinalTranscript
        stopInternal()
        if !final.isEmpty {
            callback?(final)
        }
    }

    func cancel() {
        stopInternal()
        transcript = ""
    }

    private func stopInternal() {
        onFinalTranscript = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecording = false
        micLevel = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func requestSpeechAuth() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated private static func makeTapProvider(
        request: SFSpeechAudioBufferRecognitionRequest,
        format: AVAudioFormat,
        controller: SpeechInputController
    ) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
        { [weak controller] roBuf, _ in
            let frames = AVAudioFrameCount(roBuf.frameLength)
            guard frames > 0,
                  format.channelCount > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let dst = pcm.floatChannelData
            else { return }
            pcm.frameLength = frames

            var level: Double = 0
            for ch in 0..<Int(format.channelCount) {
                if case .float(let span) = roBuf.channelData(ch) {
                    if ch == 0 {
                        level = AudioWaveMath.rms(span)
                    }
                    for i in span.indices {
                        dst[ch][i] = span[i]
                    }
                }
            }
            request.append(pcm)
            Task { @MainActor [weak controller] in
                controller?.ingestLevel(level)
            }
        }
    }

    private func ingestLevel(_ level: Double) {
        guard isRecording else { return }
        micLevel = micLevel * 0.58 + level * 0.42
    }

    private func startRecording(localeIdentifier: String) async {
        errorMessage = nil
        transcript = ""

        let micOK = await AVAudioApplication.requestRecordPermission()
        guard micOK else {
            errorMessage = "Microphone permission denied."
            return
        }
        let speechOK = await requestSpeechAuth()
        guard speechOK else {
            errorMessage = "Speech recognition permission denied."
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer()
        else {
            errorMessage = "Speech recognizer unavailable for \(localeIdentifier)."
            return
        }

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        #endif

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            errorMessage = "Audio input unavailable."
            return
        }

        do {
            try input.installAudioTap(
                onBus: 0,
                bufferSize: 1024,
                format: format,
                tapProvider: Self.makeTapProvider(request: req, format: format, controller: self)
            )
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            errorMessage = error.localizedDescription
            return
        }

        self.engine = audioEngine
        self.recognitionRequest = req
        self.isRecording = true

        self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errText = error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text, !text.isEmpty {
                    self.transcript = text
                }
                if isFinal && self.isRecording {
                    self.finishAndDeliver()
                } else if let errText, self.isRecording, self.transcript.isEmpty {
                    self.errorMessage = errText
                }
            }
        }
    }
}
