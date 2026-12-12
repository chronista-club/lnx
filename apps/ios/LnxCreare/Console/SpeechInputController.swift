import AVFoundation
import Foundation
import Observation
import Speech

/// Objective-C の `Speech.framework` コールバック（TCC の `com.apple.root.default-qos` 等、任意バックグラウンドキューで発火する）を
/// `@MainActor` クラスの外側（`nonisolated`）で生成し、Swift 6 の動的 MainActor アサーション（SE-0423 `_swift_task_isCurrentExecutor`）が
/// バックグラウンドスレッドで trap するのを根治するブリッジ。
enum SpeechCallbackBridge {
    nonisolated static func requestSpeechAuth(
        using requester: @Sendable (@escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void = { handler in
            SFSpeechRecognizer.requestAuthorization(handler)
        }
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            requester { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errText = error?.localizedDescription
            onUpdate(text, isFinal, errText)
        }
    }
}

/// `SFSpeechAudioBufferRecognitionRequest.append(_:)` は `AVAudioInputNode` のリアルタイム音声タップから呼ぶ Apple 公式 API だが、
/// Obj-C ヘッダに `Sendable` 注釈が無いため、`@preconcurrency import Speech`（動的 MainActor trap の原因）を使わずに型安全に包む。
private final class SpeechAudioBufferSink: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest
    nonisolated init(_ request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }
    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }
}

/// オンデバイス優先の音声認識コントローラ（Push-to-Talk / Tap-to-Talk）
@MainActor
@Observable
final class SpeechInputController {
    private(set) var isRecording = false
    private(set) var transcript = ""
    private(set) var micLevel: Double = 0
    private(set) var errorMessage: String?

    @ObservationIgnored private var wantsRecording = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var onFinalTranscript: ((String) -> Void)?

    func toggleRecording(localeIdentifier: String, onComplete: @escaping (String) -> Void) {
        if isRecording || wantsRecording {
            finishAndDeliver()
        } else {
            guard startTask == nil else { return }
            wantsRecording = true
            onFinalTranscript = onComplete
            startTask = Task { [weak self] in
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
        wantsRecording = false
        startTask?.cancel()
        startTask = nil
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

    nonisolated private static func makeTapProvider(
        sink: SpeechAudioBufferSink,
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
            sink.append(pcm)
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
        defer { startTask = nil }
        errorMessage = nil
        transcript = ""

        let micOK = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled, wantsRecording else { return }
        guard micOK else {
            wantsRecording = false
            errorMessage = "Microphone permission denied."
            return
        }

        let speechOK = await SpeechCallbackBridge.requestSpeechAuth()
        guard !Task.isCancelled, wantsRecording else { return }
        guard speechOK else {
            wantsRecording = false
            errorMessage = "Speech recognition permission denied."
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer()
        else {
            wantsRecording = false
            errorMessage = "Speech recognizer unavailable for \(localeIdentifier)."
            return
        }

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            wantsRecording = false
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
            wantsRecording = false
            errorMessage = "Audio input unavailable."
            return
        }

        let sink = SpeechAudioBufferSink(req)
        do {
            try input.installAudioTap(
                onBus: 0,
                bufferSize: 1024,
                format: format,
                tapProvider: Self.makeTapProvider(sink: sink, format: format, controller: self)
            )
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            wantsRecording = false
            errorMessage = error.localizedDescription
            return
        }

        self.engine = audioEngine
        self.recognitionRequest = req
        self.isRecording = true

        self.recognitionTask = SpeechCallbackBridge.startRecognitionTask(
            recognizer: recognizer,
            request: req
        ) { [weak self] text, isFinal, errText in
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
