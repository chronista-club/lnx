import AVFoundation
import Foundation
import Observation
import SwiftUI

/// 音声入力とタッチ波紋の純粋計算（[calculations]）
enum AudioWaveMath {
    nonisolated static func rms(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum: Double = 0
        for s in samples {
            let d = Double(s)
            sum += d * d
        }
        return (sum / Double(samples.count)).squareRoot()
    }

    nonisolated static func rms(_ samples: Span<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum: Double = 0
        for i in samples.indices {
            let d = Double(samples[i])
            sum += d * d
        }
        return (sum / Double(samples.count)).squareRoot()
    }

    nonisolated static func barLevel(
        index: Int,
        count: Int,
        time: Double,
        micLevel: Double,
        touchPulse: Double,
        focusNormalizedX: Double = 0.5
    ) -> Double {
        let safeCount = max(1, count)
        let normX = Double(index) / Double(max(1, safeCount - 1))
        let centerDist = abs(normX - 0.5) * 2.0
        let envelope = max(0.22, 1.0 - centerDist * 0.62)

        let ambient = (sin(time * 2.4 + Double(index) * 0.55) * 0.5 + 0.5) * 0.24
            + (cos(time * 1.3 - Double(index) * 0.35) * 0.5 + 0.5) * 0.12

        let micGain = min(1.0, max(0.0, micLevel * 4.2))
        let harmonic = (sin(time * 7.5 + Double(index) * 0.9) * 0.35 + 0.65) * micGain

        let touchDist = abs(normX - focusNormalizedX)
        let ripple = max(0.0, 1.0 - touchDist * 2.6) * min(1.0, max(0.0, touchPulse))

        let combined = (0.10 + ambient + harmonic * 0.78 + ripple * 0.72) * envelope
        return min(1.0, max(0.06, combined))
    }
}

/// マイク入力（任意オン）＋タッチ波紋で動くリアルタイム波形コントローラ
@MainActor
@Observable
final class AudioWaveController {
    private(set) var micEnabled = false
    private(set) var micDenied = false
    private(set) var micLevel: Double = 0
    private(set) var touchPulse: Double = 0
    private(set) var touchFocusX: Double = 0.5

    @ObservationIgnored private var wantsMic = false
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var decayTask: Task<Void, Never>?

    func triggerTouch(normalizedX: Double) {
        touchFocusX = min(1.0, max(0.0, normalizedX))
        touchPulse = 0.95
        startDecayIfNeeded()
    }

    func toggleMicrophone() {
        if micEnabled || wantsMic {
            stopMicrophone()
        } else {
            guard startTask == nil else { return }
            wantsMic = true
            startTask = Task { [weak self] in
                await self?.startMicrophone()
            }
        }
    }

    func stopMicrophone() {
        wantsMic = false
        startTask?.cancel()
        startTask = nil
        decayTask?.cancel()
        decayTask = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        micEnabled = false
        micLevel = 0
        touchPulse = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func ingestMicLevel(_ level: Double) {
        guard micEnabled, wantsMic else { return }
        micLevel = micLevel * 0.62 + level * 0.38
    }

    nonisolated private static func makeTapProvider(
        for controller: AudioWaveController
    ) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
        { [weak controller] buffer, _ in
            guard buffer.format.channelCount > 0 else { return }
            let level: Double
            switch buffer.channelData(0) {
            case .float(let samples):
                level = AudioWaveMath.rms(samples)
            default:
                return
            }
            Task { @MainActor [weak controller] in
                controller?.ingestMicLevel(level)
            }
        }
    }

    private func startMicrophone() async {
        defer { startTask = nil }
        let granted = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled, wantsMic else { return }
        guard granted else {
            wantsMic = false
            micDenied = true
            micEnabled = false
            return
        }
        micDenied = false

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
        } catch {
            wantsMic = false
            micEnabled = false
            return
        }
        #endif

        let newEngine = AVAudioEngine()
        let input = newEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            wantsMic = false
            micEnabled = false
            return
        }

        do {
            try input.installAudioTap(
                onBus: 0,
                bufferSize: 1024,
                format: format,
                tapProvider: Self.makeTapProvider(for: self)
            )
            try newEngine.start()
            self.engine = newEngine
            self.micEnabled = true
        } catch {
            input.removeTap(onBus: 0)
            wantsMic = false
            self.micEnabled = false
        }
    }

    private func startDecayIfNeeded() {
        guard decayTask == nil else { return }
        decayTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.touchPulse > 0.01 {
                try? await Task.sleep(for: .milliseconds(32))
                self.touchPulse *= 0.86
            }
            self?.touchPulse = 0
            self?.decayTask = nil
        }
    }
}

/// サーバ未接続時でもすぐ触って反応を楽しめるサウンドウェーブ・カード（Open and Create）
struct AudioWaveCard: View {
    @Bindable var wave: AudioWaveController
    let lang: AppLanguage
    private let barCount = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 7) {
                    Icon.view(.waveform, size: 16)
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.audioWaveTitle(lang))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Button {
                    wave.toggleMicrophone()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(wave.micEnabled ? Color.green : Color.white.opacity(0.45))
                            .frame(width: 7, height: 7)
                        Text(L10n.micToggleLabel(isOn: wave.micEnabled, in: lang))
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        (wave.micEnabled ? Color.green.opacity(0.24) : Color.white.opacity(0.10)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityIdentifier("standalone.micToggle")
            }

            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                GeometryReader { geo in
                    HStack(alignment: .center, spacing: 4) {
                        ForEach(0..<barCount, id: \.self) { idx in
                            let level = AudioWaveMath.barLevel(
                                index: idx,
                                count: barCount,
                                time: t,
                                micLevel: wave.micLevel,
                                touchPulse: wave.touchPulse,
                                focusNormalizedX: wave.touchFocusX
                            )
                            RoundedRectangle(cornerRadius: 3)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.accentColor,
                                            Color(red: 0.58, green: 0.38, blue: 0.96),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(height: max(6, geo.size.height * level))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let normX = value.location.x / max(1, geo.size.width)
                                wave.triggerTouch(normalizedX: normX)
                            }
                    )
                }
            }
            .frame(height: 96)

            Text(wave.micDenied ? L10n.micDeniedNotice(lang) : L10n.audioWaveHint(micOn: wave.micEnabled, in: lang))
                .font(.caption)
                .foregroundStyle(wave.micDenied ? Color.orange : Color.white.opacity(0.60))
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        )
        .onDisappear {
            wave.stopMicrophone()
        }
    }
}

#if os(macOS)
/// 実機 MIDI コントローラ未接続の環境（初回起動や App Review 審査機）でルーティング動作を確認できるデモサンプル
enum DemoGearPreview {
    static var rows: [GearRow] {
        gearStatusRows([
            GearFacts(
                id: "roto",
                name: "ROTO-CONTROL",
                present: true,
                assignedTo: "ladyland",
                revision: 3,
                held: true,
                phase: "active",
                maker: "Melbourne Instruments",
                model: "ROTO-CONTROL",
                currentSetup: 1
            ),
            GearFacts(
                id: "keystage",
                name: "Keystage 61",
                present: true,
                assignedTo: "darknight",
                revision: 2,
                held: true,
                phase: "active",
                maker: "KORG",
                model: "Keystage 61"
            ),
            GearFacts(
                id: "lpd8",
                name: "LPD8 mk2",
                present: true,
                assignedTo: "ladyland",
                revision: 1,
                held: false,
                phase: "waiting",
                maker: "AKAI",
                model: "LPD8 mk2"
            ),
            GearFacts(
                id: "maru",
                name: "MARU01",
                present: false,
                assignedTo: nil,
                revision: 0,
                held: false,
                phase: "off",
                hasGearAsset: false,
                maker: "Chronista",
                model: "MARU01"
            ),
        ])
    }
}
#endif
