import AVFoundation
import Foundation
import Observation
import UnisonClient

enum ConsoleTransportMode: Equatable, Sendable {
    case quic
    case ble(serverName: String)
    case localPreview
}

struct ConsoleChatEntry: Identifiable, Equatable, Sendable {
    enum Role: Sendable, Equatable {
        case user
        case agent
    }
    var id = UUID()
    var role: Role
    var text: String
    var summary: String?
}

/// `.luau` × `KDL` Gear Surface の双方向セッション管理（QUIC 優先 → BLE 自動フォールバック → スタンドアロンプレビュー）
@MainActor
@Observable
final class ConsoleSessionModel {
    private(set) var snapshot: ConsoleSnapshot = ConsoleSessionModel.makeFallbackL6maxSnapshot()
    private(set) var transportMode: ConsoleTransportMode = .localPreview
    private(set) var isBusy = false
    private(set) var lastSummary: String?
    private(set) var messages: [ConsoleChatEntry] = []
    var voiceReplyEnabled = false

    private let bridge = UnisonConsoleBridge()
    private let synthesizer = AVSpeechSynthesizer()
    private var watchTask: Task<Void, Never>?
    private var throttleTasks: [String: Task<Void, Never>] = [:]
    private var pendingValues: [String: Double] = [:]
    private let pins: any PinStore

    init(pins: any PinStore = CachedPinStore.shared) {
        self.pins = pins
    }

    func start(target: LinkTarget?) {
        stop()
        #if !os(macOS)
        BleConsoleCentralClient.shared.startScanning()
        BleConsoleCentralClient.shared.onSnapshot = { [weak self] snap, summary in
            guard let self else { return }
            if case .ble = self.transportMode {
                self.acceptRemoteSnapshot(snap, summary: summary)
            } else if case .localPreview = self.transportMode,
                      let name = BleConsoleCentralClient.shared.matchedServerName
            {
                self.transportMode = .ble(serverName: name)
                self.acceptRemoteSnapshot(snap, summary: summary)
            }
        }
        #endif

        watchTask = Task { [weak self] in
            await self?.connectionLoop(target: target)
        }
    }

    func stop() {
        watchTask?.cancel()
        watchTask = nil
        for (_, t) in throttleTasks { t.cancel() }
        throttleTasks.removeAll()
        pendingValues.removeAll()
        Task { await bridge.disconnect() }
    }

    private func connectionLoop(target: LinkTarget?) async {
        while !Task.isCancelled {
            if !(await bridge.isConnected), let resolvedTarget = resolveQuicTarget(target) {
                if case .connect(let access) = LinkTrust.decide(for: resolvedTarget, pins: pins) {
                    do {
                        try await bridge.connect(target: resolvedTarget, access: access) { [weak self] envelope in
                            Task { @MainActor in
                                self?.handleQuicEvent(envelope)
                            }
                        }
                        let snap = try await bridge.getSurface(gearId: "l6max")
                        transportMode = .quic
                        acceptRemoteSnapshot(snap, summary: nil)
                    } catch {
                        await bridge.disconnect()
                    }
                }
            }

            if !(await bridge.isConnected) {
                #if !os(macOS)
                let ble = BleConsoleCentralClient.shared
                if ble.isConnected, let name = ble.matchedServerName {
                    transportMode = .ble(serverName: name)
                    if let bleSnap = ble.latestSnapshot {
                        acceptRemoteSnapshot(bleSnap, summary: nil)
                    }
                } else {
                    transportMode = .localPreview
                }
                #else
                transportMode = .localPreview
                #endif
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func resolveQuicTarget(_ target: LinkTarget?) -> LinkTarget? {
        #if os(macOS) || targetEnvironment(simulator)
        return target ?? .localDaemon(port: LnxDefaults.port)
        #else
        return target
        #endif
    }

    private func handleQuicEvent(_ envelope: ConsoleWireEventEnvelope) {
        if envelope.kind == "surface_changed", let snap = envelope.payload.snapshot {
            transportMode = .quic
            acceptRemoteSnapshot(snap, summary: envelope.payload.summary)
        }
    }

    private func acceptRemoteSnapshot(_ incoming: ConsoleSnapshot, summary: String?) {
        var merged = incoming
        // ユーザーが今ドラッグ中のフェーダーだけは指の下の値を優先する
        for (cid, val) in pendingValues {
            merged.values[cid] = val
        }
        self.snapshot = merged
        if let summary, !summary.isEmpty {
            self.lastSummary = summary
        }
    }

    // MARK: - Touch Surface Controls (60fps Optimistic + 60ms Coalesced Hardware Sync)

    func setControlLive(id: String, value: Double, commitImmediately: Bool = false) {
        snapshot.values[id] = value
        pendingValues[id] = value

        if commitImmediately {
            throttleTasks[id]?.cancel()
            throttleTasks.removeValue(forKey: id)
            let finalVal = value
            Task { [weak self] in
                await self?.flushEdit(controlId: id, value: finalVal)
            }
            return
        }

        guard throttleTasks[id] == nil else { return }
        throttleTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            self.throttleTasks.removeValue(forKey: id)
            if let latest = self.pendingValues[id] {
                await self.flushEdit(controlId: id, value: latest)
            }
        }
    }

    private func flushEdit(controlId: String, value: Double) async {
        let edit = ControlEdit(controlId: controlId, mode: .set, value: value)
        defer {
            if pendingValues[controlId] == value {
                pendingValues.removeValue(forKey: controlId)
            }
        }
        await sendEdits([edit], source: "surface_ui")
    }

    func sendEdits(_ edits: [ControlEdit], source: String) async {
        guard !edits.isEmpty else { return }
        if case .quic = transportMode {
            if let res = try? await bridge.applyEdits(gearId: snapshot.gearId, edits: edits, source: source),
               let snap = res.snapshot
            {
                acceptRemoteSnapshot(snap, summary: res.summary)
                return
            }
            refreshFallbackTransportAfterQuicDrop()
        }
        if case .ble = transportMode {
            #if !os(macOS)
            let req = BleRpcRequest(
                requestId: UUID().uuidString,
                kind: "apply_edits",
                gearId: snapshot.gearId,
                edits: edits,
                prompt: nil,
                locale: nil
            )
            if let res = try? await BleConsoleCentralClient.shared.send(req),
               let snap = res.snapshot
            {
                acceptRemoteSnapshot(snap, summary: res.summary)
                return
            }
            #endif
        }
        applyEditsLocally(edits)
    }

    private func refreshFallbackTransportAfterQuicDrop() {
        #if !os(macOS)
        let ble = BleConsoleCentralClient.shared
        if ble.isConnected, let name = ble.matchedServerName {
            transportMode = .ble(serverName: name)
        } else {
            transportMode = .localPreview
        }
        #else
        transportMode = .localPreview
        #endif
    }

    private func applyEditsLocally(_ edits: [ControlEdit]) {
        var summaries: [String] = []
        for edit in edits {
            guard let ctrl = snapshot.spec.control(id: edit.controlId) else { continue }
            let prev = snapshot.value(for: ctrl)
            let rawTarget: Double = switch edit.mode {
            case .set: edit.value
            case .delta: (ctrl.taper == .l6Audio && prev <= -65.0 && edit.value > 0 ? ctrl.min : prev) + edit.value
            }
            let next: Double
            if ctrl.taper == .l6Audio && rawTarget <= -65.0 {
                next = -90.0
            } else {
                next = min(max(rawTarget, ctrl.min), ctrl.max)
            }
            snapshot.values[ctrl.id] = next
            summaries.append("\(ctrl.label): \(ctrl.formattedValue(prev)) → \(ctrl.formattedValue(next))")
        }
        if !summaries.isEmpty {
            lastSummary = summaries.joined(separator: " / ")
        }
    }

    // MARK: - 100% @Generable Voice & Natural Chat Prompt

    func sendPrompt(_ rawPrompt: String, language: AppLanguage) async {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        messages.append(ConsoleChatEntry(role: .user, text: prompt, summary: nil))
        let locale = language.rawValue

        switch transportMode {
        case .quic:
            do {
                let res = try await bridge.askAgent(gearId: snapshot.gearId, prompt: prompt, locale: locale)
                if res.ok {
                    if let snap = res.snapshot {
                        acceptRemoteSnapshot(snap, summary: res.summary)
                    }
                    appendAgentReply(res.reply, summary: res.summary, language: language)
                    return
                }
                // Mac 側 Lnx Create.app が閉じていてヘッドレス lnx-server 単体稼働中の場合は、この端末自身の @Generable で生成して ApplyEdits する
                if res.error == "agent_unavailable" {
                    await runLocalGenerableAndApply(prompt: prompt, locale: locale, language: language)
                    return
                }
                appendAgentReply(res.reply.isEmpty ? (res.error ?? "Error") : res.reply, summary: nil, language: language)
                return
            } catch {
                refreshFallbackTransportAfterQuicDrop()
                if case .ble = transportMode {
                    #if !os(macOS)
                    if let res = try? await BleConsoleCentralClient.shared.send(
                        BleRpcRequest(
                            requestId: UUID().uuidString,
                            kind: "ask_agent",
                            gearId: snapshot.gearId,
                            edits: nil,
                            prompt: prompt,
                            locale: locale
                        )
                    ) {
                        if let snap = res.snapshot {
                            acceptRemoteSnapshot(snap, summary: res.summary)
                        }
                        appendAgentReply((res.reply?.isEmpty == false ? res.reply : res.error) ?? "OK", summary: res.summary, language: language)
                        return
                    }
                    #endif
                }
                await runLocalGenerableAndApply(prompt: prompt, locale: locale, language: language)
                return
            }

        case .ble:
            #if !os(macOS)
            do {
                let req = BleRpcRequest(
                    requestId: UUID().uuidString,
                    kind: "ask_agent",
                    gearId: snapshot.gearId,
                    edits: nil,
                    prompt: prompt,
                    locale: locale
                )
                let res = try await BleConsoleCentralClient.shared.send(req)
                if let snap = res.snapshot {
                    acceptRemoteSnapshot(snap, summary: res.summary)
                }
                let text = (res.reply?.isEmpty == false ? res.reply : res.error) ?? "OK"
                appendAgentReply(text, summary: res.summary, language: language)
                return
            } catch {
                appendAgentReply(error.localizedDescription, summary: nil, language: language)
                return
            }
            #else
            break
            #endif

        case .localPreview:
            await runLocalGenerableAndApply(prompt: prompt, locale: locale, language: language)
        }
    }

    var isSpeakingTTS: Bool { synthesizer.isSpeaking }

    /// System 1（2値ゲート）: 文頭断片 `prefix` がエージェント「リンク (Link)」への呼びかけかを Mac サーバ（または BLE / ローカル）で判定
    func checkWakeCall(prefix: String, language: AppLanguage) async -> LinkCallDecision {
        let locale = language.rawValue
        switch transportMode {
        case .quic:
            do {
                let res = try await bridge.checkCall(prefix: prefix, locale: locale)
                if res.ok {
                    return LinkCallDecision(
                        addressed: res.addressed,
                        probability: res.probability,
                        provider: res.provider
                    )
                }
            } catch {
                refreshFallbackTransportAfterQuicDrop()
            }
            return await LinkCallGate.judge(prefix: prefix, locale: locale)

        case .ble:
            #if !os(macOS)
            let req = BleRpcRequest(
                requestId: UUID().uuidString,
                kind: "check_call",
                gearId: snapshot.gearId,
                edits: nil,
                prompt: prefix,
                locale: locale
            )
            if let res = try? await BleConsoleCentralClient.shared.send(req), res.ok {
                return LinkCallDecision(
                    addressed: res.addressed ?? false,
                    probability: res.probability,
                    provider: res.provider ?? "ble"
                )
            }
            #endif
            return await LinkCallGate.judge(prefix: prefix, locale: locale)

        case .localPreview:
            return await LinkCallGate.judge(prefix: prefix, locale: locale)
        }
    }

    private func runLocalGenerableAndApply(prompt: String, locale: String, language: AppLanguage) async {
        do {
            let (edits, reply) = try await GenerableSurfaceAgent.plan(
                prompt: prompt,
                snapshot: snapshot,
                locale: locale
            )
            if !edits.isEmpty {
                await sendEdits(edits, source: "local_generable")
            }
            appendAgentReply(reply, summary: lastSummary, language: language)
        } catch {
            appendAgentReply(error.localizedDescription, summary: nil, language: language)
        }
    }

    private func appendAgentReply(_ text: String, summary: String?, language: AppLanguage) {
        let cleanSummary = (summary?.isEmpty == false) ? summary : nil
        messages.append(ConsoleChatEntry(role: .agent, text: text, summary: cleanSummary))
        if voiceReplyEnabled, !text.isEmpty {
            let utterance = AVSpeechUtterance(string: text)
            let voiceLang: String = switch language {
            case .en: "en-US"
            case .ja: "ja-JP"
            case .de: "de-DE"
            }
            utterance.voice = AVSpeechSynthesisVoice(language: voiceLang)
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer.speak(utterance)
        }
    }

    // MARK: - Standalone Preview Default L6max Surface (mirrors builtin/l6max.kdl)

    static func makeFallbackL6maxSnapshot() -> ConsoleSnapshot {
        let labels = ["Ch 1", "Ch 2", "Ch 3", "Ch 4", "St 5", "St 6"]
        var strips: [SurfaceStripSpec] = []
        var values: [String: Double] = [:]

        for idx in 1...6 {
            let accent = idx <= 4 ? "#FF6E08" : "#3B82F6"
            let controls: [SurfaceControlSpec] = [
                SurfaceControlSpec(id: "track.\(idx).volume", kind: .fader, section: "faders", label: "Volume", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -6.0, cc: UInt8(6 + idx), note: nil, programChange: false, taper: .l6Audio),
                SurfaceControlSpec(id: "track.\(idx).mute", kind: .toggle, section: "faders", label: "Mute", unit: nil, min: 0, max: 1, step: 1, defaultValue: 0, cc: UInt8(19 + idx), note: nil, programChange: false, taper: .linear),
                SurfaceControlSpec(id: "track.\(idx).pan", kind: .knob, section: "eq_pan", label: "Pan", unit: nil, min: -64, max: 63, step: 1, defaultValue: 0, cc: UInt8(27 + idx), note: nil, programChange: false, taper: .centerPan),
                SurfaceControlSpec(id: "track.\(idx).eq_high", kind: .knob, section: "eq_pan", label: "High", unit: "dB", min: -12, max: 12, step: 0.5, defaultValue: 0, cc: UInt8(39 + idx), note: nil, programChange: false, taper: .centerEq),
                SurfaceControlSpec(id: "track.\(idx).eq_mid", kind: .knob, section: "eq_pan", label: "Mid", unit: "dB", min: -12, max: 12, step: 0.5, defaultValue: 0, cc: UInt8(47 + idx), note: nil, programChange: false, taper: .centerEq),
                SurfaceControlSpec(id: "track.\(idx).eq_low", kind: .knob, section: "eq_pan", label: "Low", unit: "dB", min: -12, max: 12, step: 0.5, defaultValue: 0, cc: UInt8(55 + idx), note: nil, programChange: false, taper: .centerEq),
                SurfaceControlSpec(id: "track.\(idx).aux1", kind: .knob, section: "sends", label: "AUX 1", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -90, cc: UInt8(69 + idx), note: nil, programChange: false, taper: .l6Audio),
                SurfaceControlSpec(id: "track.\(idx).aux2", kind: .knob, section: "sends", label: "AUX 2", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -90, cc: UInt8(75 + idx), note: nil, programChange: false, taper: .l6Audio),
                SurfaceControlSpec(id: "track.\(idx).efx", kind: .knob, section: "sends", label: "EFX", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -90, cc: UInt8(83 + idx), note: nil, programChange: false, taper: .l6Audio),
            ]
            for c in controls { values[c.id] = c.defaultValue }
            strips.append(SurfaceStripSpec(index: UInt8(idx), label: labels[idx - 1], accent: accent, controls: controls))
        }

        let masterControls: [SurfaceControlSpec] = [
            SurfaceControlSpec(id: "master.volume", kind: .fader, section: "faders", label: "MASTER", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: 0.0, cc: 14, note: nil, programChange: false, taper: .l6Audio, accent: "#F43F5E"),
            SurfaceControlSpec(id: "monitor.volume", kind: .fader, section: "faders", label: "MONITOR", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -6.0, cc: 15, note: nil, programChange: false, taper: .l6Audio, accent: "#06B6D4"),
            SurfaceControlSpec(id: "sub_out.volume", kind: .fader, section: "faders", label: "SUB-OUT", unit: "dB", min: -60, max: 10, step: 0.5, defaultValue: -6.0, cc: 16, note: nil, programChange: false, taper: .l6Audio, accent: "#10B981"),
            SurfaceControlSpec(id: "scene", kind: .selector, section: "scenes", label: "Scene", unit: nil, min: 1, max: 8, step: 1, defaultValue: 1, cc: nil, note: nil, programChange: true, taper: .linear),
            SurfaceControlSpec(id: "pad.1", kind: .trigger, section: "scenes", label: "Pad 1", unit: nil, min: 0, max: 1, step: 1, defaultValue: 0, cc: nil, note: 60, programChange: false, taper: .linear),
            SurfaceControlSpec(id: "pad.2", kind: .trigger, section: "scenes", label: "Pad 2", unit: nil, min: 0, max: 1, step: 1, defaultValue: 0, cc: nil, note: 61, programChange: false, taper: .linear),
            SurfaceControlSpec(id: "pad.3", kind: .trigger, section: "scenes", label: "Pad 3", unit: nil, min: 0, max: 1, step: 1, defaultValue: 0, cc: nil, note: 62, programChange: false, taper: .linear),
            SurfaceControlSpec(id: "pad.4", kind: .trigger, section: "scenes", label: "Pad 4", unit: nil, min: 0, max: 1, step: 1, defaultValue: 0, cc: nil, note: 63, programChange: false, taper: .linear),
        ]
        for c in masterControls { values[c.id] = c.defaultValue }

        let spec = SurfaceSpec(
            id: "l6max",
            title: "ZOOM LiveTrak L6max",
            midiChannel: 1,
            strips: strips,
            master: SurfaceMasterSpec(label: "Master & Scene", controls: masterControls)
        )
        return ConsoleSnapshot(
            gearId: "l6max",
            spec: spec,
            values: values,
            hardwarePresent: false,
            leasedByOther: nil,
            agentAvailable: GenerableSurfaceAgent.isAvailable,
            revision: 1,
            scriptError: nil
        )
    }
}
