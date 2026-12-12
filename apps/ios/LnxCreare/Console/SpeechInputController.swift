import AVFoundation
import Foundation
import Observation
import Speech
import Synchronization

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

/// `AVAudioEngine` を止めずに `SFSpeechAudioBufferRecognitionRequest` をシームレスにローテーションできるスレッドセーフ Sink。
private final class SpeechAudioBufferSink: Sendable {
    private nonisolated(unsafe) var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private let lock = Mutex(())

    nonisolated init(_ initial: SFSpeechAudioBufferRecognitionRequest?) {
        self.currentRequest = initial
    }

    nonisolated func swap(_ next: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
        lock.withLock { _ in
            let old = currentRequest
            currentRequest = next
            return old
        }
    }

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { _ in
            currentRequest?.append(buffer)
        }
    }
}

enum LinkStandbyPhase: Equatable, Sendable {
    case off
    /// 常時呼びかけ待機中（「リンク、…」を待っている状態）
    case listeningForWake
    /// 文頭断片を System 1（2値ゲート）で判定中
    case checkingWake(prefix: String)
    /// 「リンク」への呼びかけと確定し、コマンド全文の話し終わりを聞き取り中
    case capturingCommand(liveCommand: String, provider: String)
}

/// オンデバイス優先の音声認識コントローラ（Push-to-Talk ＆ ハンズフリー「リンク」呼びかけ待機モード両対応）
@MainActor
@Observable
final class SpeechInputController {
    private(set) var isRecording = false
    private(set) var isStandbyEnabled = false
    private(set) var standbyPhase: LinkStandbyPhase = .off
    private(set) var transcript = ""
    private(set) var micLevel: Double = 0
    private(set) var errorMessage: String?

    @ObservationIgnored private var wantsRecording = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var activeRecognizer: SFSpeechRecognizer?
    @ObservationIgnored private var bufferSink: SpeechAudioBufferSink?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var recognitionGeneration: UInt64 = 0
    @ObservationIgnored private var onFinalTranscript: ((String) -> Void)?

    // Standby ("リンク" 呼びかけ待機) 状態管理
    @ObservationIgnored private var standbyLocale = "ja-JP"
    @ObservationIgnored private var standbyCheckWake: ((String) async -> LinkCallDecision)?
    @ObservationIgnored private var standbyOnCommand: ((String) -> Void)?
    @ObservationIgnored private var standbyShouldSuppress: (() -> Bool)?
    @ObservationIgnored private var standbySearchOffset = 0
    @ObservationIgnored private var activeWakeAnchor = 0
    @ObservationIgnored private var activeWakeProvider = "generable"
    @ObservationIgnored private var standbyReceivedFinal = false
    @ObservationIgnored private var pauseJudgeTask: Task<Void, Never>?
    @ObservationIgnored private var silenceCommitTask: Task<Void, Never>?
    @ObservationIgnored private var rotationWatchTask: Task<Void, Never>?
    @ObservationIgnored private var sessionStartedAt: ContinuousClock.Instant = .now

    // MARK: - Manual Push-to-Talk

    func toggleRecording(localeIdentifier: String, onComplete: @escaping (String) -> Void) {
        if isStandbyEnabled {
            stopStandby()
        }
        if isRecording || wantsRecording {
            finishAndDeliver()
        } else {
            guard startTask == nil else { return }
            wantsRecording = true
            onFinalTranscript = onComplete
            startTask = Task { [weak self] in
                await self?.startManualRecording(localeIdentifier: localeIdentifier)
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

    // MARK: - Hands-Free "リンク (Link)" Standby Mode

    func toggleStandby(
        localeIdentifier: String,
        shouldSuppress: @escaping () -> Bool,
        checkWake: @escaping (String) async -> LinkCallDecision,
        onCommand: @escaping (String) -> Void
    ) {
        if isStandbyEnabled {
            stopStandby()
        } else {
            if isRecording || wantsRecording {
                stopInternal()
            }
            guard startTask == nil else { return }
            isStandbyEnabled = true
            standbyPhase = .listeningForWake
            standbyLocale = localeIdentifier
            standbyShouldSuppress = shouldSuppress
            standbyCheckWake = checkWake
            standbyOnCommand = onCommand
            startTask = Task { [weak self] in
                await self?.startStandbyEngine(localeIdentifier: localeIdentifier)
            }
        }
    }

    func stopStandby() {
        isStandbyEnabled = false
        standbyPhase = .off
        pauseJudgeTask?.cancel()
        pauseJudgeTask = nil
        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        rotationWatchTask?.cancel()
        rotationWatchTask = nil
        standbyCheckWake = nil
        standbyOnCommand = nil
        standbyShouldSuppress = nil
        stopInternal()
    }

    func cancel() {
        stopStandby()
        transcript = ""
    }

    private func stopInternal() {
        wantsRecording = false
        startTask?.cancel()
        startTask = nil
        onFinalTranscript = nil
        recognitionGeneration &+= 1
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        activeRecognizer = nil
        let oldReq = bufferSink?.swap(nil)
        oldReq?.endAudio()
        bufferSink = nil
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
        guard isRecording || isStandbyEnabled else { return }
        micLevel = micLevel * 0.58 + level * 0.42
    }

    // MARK: - Shared Audio Engine Setup

    private func prepareAuthorizedEngine(localeIdentifier: String) async -> (AVAudioEngine, SFSpeechRecognizer, SpeechAudioBufferSink)? {
        errorMessage = nil
        transcript = ""

        let micOK = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled else { return nil }
        guard micOK else {
            errorMessage = "Microphone permission denied."
            return nil
        }

        let speechOK = await SpeechCallbackBridge.requestSpeechAuth()
        guard !Task.isCancelled else { return nil }
        guard speechOK else {
            errorMessage = "Speech recognition permission denied."
            return nil
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer()
        else {
            errorMessage = "Speech recognizer unavailable for \(localeIdentifier)."
            return nil
        }

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
        #endif

        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            errorMessage = "Audio input unavailable."
            return nil
        }

        let sink = SpeechAudioBufferSink(nil)
        do {
            try input.installAudioTap(
                onBus: 0,
                bufferSize: 1024,
                format: format,
                tapProvider: Self.makeTapProvider(sink: sink, format: format, controller: self)
            )
            audioEngine.prepare()
            try audioEngine.start()
            return (audioEngine, recognizer, sink)
        } catch {
            input.removeTap(onBus: 0)
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func startManualRecording(localeIdentifier: String) async {
        defer { startTask = nil }
        guard let (audioEngine, recognizer, sink) = await prepareAuthorizedEngine(localeIdentifier: localeIdentifier),
              wantsRecording
        else {
            wantsRecording = false
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        _ = sink.swap(req)

        self.engine = audioEngine
        self.activeRecognizer = recognizer
        self.bufferSink = sink
        self.isRecording = true
        self.recognitionGeneration &+= 1
        let gen = self.recognitionGeneration

        self.recognitionTask = SpeechCallbackBridge.startRecognitionTask(
            recognizer: recognizer,
            request: req
        ) { [weak self] text, isFinal, errText in
            Task { @MainActor [weak self] in
                guard let self, self.recognitionGeneration == gen else { return }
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

    // MARK: - Continuous Standby Recognition & Prefix Gate Loop

    private func startStandbyEngine(localeIdentifier: String) async {
        defer { startTask = nil }
        guard let (audioEngine, recognizer, sink) = await prepareAuthorizedEngine(localeIdentifier: localeIdentifier),
              isStandbyEnabled
        else {
            stopStandby()
            return
        }

        self.engine = audioEngine
        self.activeRecognizer = recognizer
        self.bufferSink = sink
        rotateStandbySession()

        rotationWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.isStandbyEnabled else { return }
                // SFSpeechRecognizer の約1分上限に達する前に、待機中の静かなタイミングでストリームを張り替える
                if case .listeningForWake = self.standbyPhase,
                   self.sessionStartedAt.duration(to: .now) > .seconds(42)
                {
                    self.rotateStandbySession()
                }
            }
        }
    }

    private func rotateStandbySession() {
        guard isStandbyEnabled,
              let recognizer = activeRecognizer,
              let sink = bufferSink
        else { return }

        pauseJudgeTask?.cancel()
        pauseJudgeTask = nil
        silenceCommitTask?.cancel()
        silenceCommitTask = nil

        recognitionGeneration &+= 1
        let gen = recognitionGeneration
        transcript = ""
        standbySearchOffset = 0
        standbyReceivedFinal = false
        standbyPhase = .listeningForWake
        sessionStartedAt = .now

        let nextReq = SFSpeechAudioBufferRecognitionRequest()
        nextReq.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            nextReq.requiresOnDeviceRecognition = true
        }
        let prevReq = sink.swap(nextReq)
        prevReq?.endAudio()
        recognitionTask?.cancel()

        recognitionTask = SpeechCallbackBridge.startRecognitionTask(
            recognizer: recognizer,
            request: nextReq
        ) { [weak self] text, isFinal, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStandbyEnabled, self.recognitionGeneration == gen else { return }
                self.handleStandbyUpdate(text: text, isFinal: isFinal, generation: gen)
            }
        }
    }

    private func handleStandbyUpdate(text: String?, isFinal: Bool, generation gen: UInt64) {
        if let text, !text.isEmpty {
            transcript = text
        }
        let currentText = transcript

        // TTS 読み上げ中やコマンド実行中は自分の声を拾わないよう読み飛ばす
        if standbyShouldSuppress?() == true {
            standbySearchOffset = Array(currentText).count
            return
        }

        switch standbyPhase {
        case .off:
            return

        case .listeningForWake:
            evaluateWakeCandidate(in: currentText, isPausedOrFinal: isFinal, generation: gen)
            if isFinal, case .listeningForWake = standbyPhase {
                rotateStandbySession()
            }

        case .checkingWake:
            // System 1 の応答待ち中も transcript と isFinal を記録しておく
            if isFinal {
                standbyReceivedFinal = true
            }

        case .capturingCommand(_, let provider):
            let cmd = LinkPrefixAnalyzer.extractCommand(from: currentText, anchorCharOffset: activeWakeAnchor)
            standbyPhase = .capturingCommand(liveCommand: cmd, provider: provider)
            if isFinal {
                commitCapturedStandbyCommand()
            } else {
                armSilenceCommitTimer(hasCommandBody: !cmd.isEmpty, generation: gen)
            }
        }
    }

    private func evaluateWakeCandidate(in text: String, isPausedOrFinal: Bool, generation gen: UInt64) {
        pauseJudgeTask?.cancel()
        pauseJudgeTask = nil

        switch LinkPrefixAnalyzer.evaluate(
            transcript: text,
            searchFromCharOffset: standbySearchOffset,
            isPausedOrFinal: isPausedOrFinal
        ) {
        case .noCandidate:
            let count = Array(text).count
            if count - standbySearchOffset > 80 {
                standbySearchOffset = max(0, count - 12)
            }

        case .waitingForMoreContext:
            // 「リンク」と呼びかけたあとに一息置いた場合も 0.65秒後に System 1 判定へ進める
            pauseJudgeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(650))
                guard let self,
                      !Task.isCancelled,
                      self.isStandbyEnabled,
                      self.recognitionGeneration == gen,
                      case .listeningForWake = self.standbyPhase
                else { return }
                self.evaluateWakeCandidate(in: self.transcript, isPausedOrFinal: true, generation: gen)
            }

        case .readyToJudge(let anchor, let prefixWindow):
            guard let checkWake = standbyCheckWake else { return }
            activeWakeAnchor = anchor
            standbyPhase = .checkingWake(prefix: prefixWindow)

            Task { @MainActor [weak self] in
                let decision = await checkWake(prefixWindow)
                guard let self,
                      self.isStandbyEnabled,
                      self.recognitionGeneration == gen,
                      case .checkingWake = self.standbyPhase
                else { return }

                if decision.addressed {
                    self.activeWakeProvider = decision.provider
                    let cmd = LinkPrefixAnalyzer.extractCommand(
                        from: self.transcript,
                        anchorCharOffset: anchor
                    )
                    self.standbyPhase = .capturingCommand(liveCommand: cmd, provider: decision.provider)
                    if self.standbyReceivedFinal && !cmd.isEmpty {
                        self.commitCapturedStandbyCommand()
                    } else {
                        self.armSilenceCommitTimer(hasCommandBody: !cmd.isEmpty, generation: gen)
                    }
                } else {
                    // URL の「リンク」等だった場合はこの出現箇所を読み飛ばして待機に戻る
                    self.standbySearchOffset = max(self.standbySearchOffset, anchor + 2)
                    self.standbyPhase = .listeningForWake
                }
            }
        }
    }

    private func armSilenceCommitTimer(hasCommandBody: Bool, generation gen: UInt64) {
        silenceCommitTask?.cancel()
        let waitMs = hasCommandBody ? 1150 : 3200
        silenceCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(waitMs))
            guard let self,
                  !Task.isCancelled,
                  self.isStandbyEnabled,
                  self.recognitionGeneration == gen,
                  case .capturingCommand = self.standbyPhase
            else { return }
            self.commitCapturedStandbyCommand()
        }
    }

    private func commitCapturedStandbyCommand() {
        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        let cmd = LinkPrefixAnalyzer.extractCommand(from: transcript, anchorCharOffset: activeWakeAnchor)
        let deliver = standbyOnCommand
        rotateStandbySession()
        if !cmd.isEmpty {
            deliver?(cmd)
        }
    }
}
