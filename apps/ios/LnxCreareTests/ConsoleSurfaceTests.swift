import Foundation
import Speech
import Testing
@testable import LnxCreare

// Action: mem_1ChvHW1ooNUMqGpvidBHGQ

@Suite("Gear Surface モデル・BLE HMAC フレーミング・@Generable 検証")
struct ConsoleSurfaceTests {
    static let sampleSnapshotJSON = #"""
    {
      "gear_id": "l6max",
      "spec": {
        "id": "l6max",
        "title": "ZOOM LiveTrak L6max",
        "midi_channel": 1,
        "strips": [
          {
            "index": 1,
            "label": "Ch 1",
            "accent": "#FF6E08",
            "controls": [
              {
                "id": "track.1.volume",
                "kind": "fader",
                "section": "faders",
                "label": "Volume",
                "unit": "dB",
                "min": -60.0,
                "max": 10.0,
                "step": 0.5,
                "default_value": -6.0,
                "cc": 7,
                "note": null,
                "program_change": false,
                "taper": "l6_audio"
              },
              {
                "id": "track.1.mute",
                "kind": "toggle",
                "section": "faders",
                "label": "Mute",
                "unit": null,
                "min": 0.0,
                "max": 1.0,
                "step": 1.0,
                "default_value": 0.0,
                "cc": 20,
                "note": null,
                "program_change": false,
                "taper": "linear"
              }
            ]
          }
        ],
        "master": {
          "label": "Master",
          "controls": [
            {
              "id": "scene",
              "kind": "selector",
              "section": "scenes",
              "label": "Scene",
              "unit": null,
              "min": 1.0,
              "max": 8.0,
              "step": 1.0,
              "default_value": 1.0,
              "cc": null,
              "note": null,
              "program_change": true,
              "taper": "linear"
            }
          ]
        }
      },
      "values": {
        "track.1.volume": -6.0,
        "track.1.mute": 0.0,
        "scene": 1.0
      },
      "hardware_present": true,
      "leased_by_other": null,
      "agent_available": true,
      "revision": 3,
      "script_error": null
    }
    """#

    @Test("Rust 側 ConsoleSnapshot JSON のデコードと表示フォーマットが一致する")
    func decodesConsoleSnapshotAndFormatsValues() throws {
        let snap = try JSONDecoder().decode(ConsoleSnapshot.self, from: Data(Self.sampleSnapshotJSON.utf8))
        #expect(snap.gearId == "l6max")
        #expect(snap.spec.strips.count == 1)
        let vol = try #require(snap.spec.control(id: "track.1.volume"))
        #expect(vol.formattedValue(-6.0) == "-6.0 dB")
        #expect(vol.formattedValue(3.0) == "+3.0 dB")
        #expect(vol.formattedValue(-90.0) == "-∞ dB")
    }

    @Test("BLE チャンク分割と再構成が狭い MTU (20 bytes) でも完全一致し、不正ヘッダを拒否する")
    func bleFrameCodecSplitsAndReassemblesAcrossNarrowMtu() throws {
        let original = Data(repeating: 0xAB, count: 350) + Data("Lnx Create BLE".utf8)
        let chunks = try BleFrameCodec.split(original, messageId: 7, mtuPayload: 20)
        #expect(chunks.count > 10)
        #expect(chunks.allSatisfy { $0.count <= 20 })

        var reassembler = BleFrameReassembler()
        var recovered: Data?
        for chunk in chunks {
            recovered = try reassembler.push(chunk)
        }
        #expect(recovered == original)

        #expect(throws: BleSecurityError.invalidHeader) {
            _ = try reassembler.push(Data([0x00, 1, 0, 1, 0xFF]))
        }
    }

    @Test("BLE ペアリングトークン由来 HKDF HMAC-SHA256 が正当な署名を検証し、別トークン・空トークン・別証明書・期限切れ・リプレイを拒否する")
    func bleHmacVerifierEnforcesCertKeySkewAndReplayGuard() throws {
        let certA = Data("server-leaf-cert-der-A".utf8)
        let certB = Data("server-leaf-cert-der-B".utf8)
        let tokenA = "pair-secret-A"
        let body = Data(#"{"prompt":"track 1 +3dB"}"#.utf8)
        let now: Int64 = 1_797_000_000_000

        let env = BleReplayVerifier.sign(
            payload: body,
            serverName: "lnx-mac",
            pairingToken: tokenA,
            certificateDER: certA,
            timestampMs: now,
            nonce: "nonce-1"
        )

        var verifier = BleReplayVerifier(maxSkewMs: 60_000)
        let verified = try verifier.verify(
            env,
            expectedServerName: "lnx-mac",
            pairingToken: tokenA,
            certificateDER: certA,
            nowMs: now + 500
        )
        #expect(verified == body)

        // 同じ nonce の再送（リプレイ攻撃）を拒否
        #expect(throws: BleSecurityError.replayDetected) {
            _ = try verifier.verify(
                env,
                expectedServerName: "lnx-mac",
                pairingToken: tokenA,
                certificateDER: certA,
                nowMs: now + 600
            )
        }

        // 同じ公開証明書 DER でも別トークン（未ペアリング第三者）は拒否
        let wrongToken = BleReplayVerifier.sign(
            payload: body,
            serverName: "lnx-mac",
            pairingToken: "wrong-token",
            certificateDER: certA,
            timestampMs: now,
            nonce: "nonce-wrong-token"
        )
        #expect(throws: BleSecurityError.invalidSignature) {
            _ = try verifier.verify(
                wrongToken,
                expectedServerName: "lnx-mac",
                pairingToken: tokenA,
                certificateDER: certA,
                nowMs: now
            )
        }

        // 空トークンでの署名・検証を拒否
        let emptyToken = BleReplayVerifier.sign(
            payload: body,
            serverName: "lnx-mac",
            pairingToken: "",
            certificateDER: certA,
            timestampMs: now,
            nonce: "nonce-empty-token"
        )
        #expect(throws: BleSecurityError.invalidSignature) {
            _ = try verifier.verify(
                emptyToken,
                expectedServerName: "lnx-mac",
                pairingToken: "",
                certificateDER: certA,
                nowMs: now
            )
        }

        // 別の証明書（別サーバ）を拒否
        let rogue = BleReplayVerifier.sign(
            payload: body,
            serverName: "lnx-mac",
            pairingToken: tokenA,
            certificateDER: certB,
            timestampMs: now,
            nonce: "nonce-2"
        )
        #expect(throws: BleSecurityError.invalidSignature) {
            _ = try verifier.verify(
                rogue,
                expectedServerName: "lnx-mac",
                pairingToken: tokenA,
                certificateDER: certA,
                nowMs: now
            )
        }

        // 時刻窓外の古いパケットを拒否
        let stale = BleReplayVerifier.sign(
            payload: body,
            serverName: "lnx-mac",
            pairingToken: tokenA,
            certificateDER: certA,
            timestampMs: now - 120_000,
            nonce: "nonce-3"
        )
        #expect(throws: BleSecurityError.expiredTimestamp) {
            _ = try verifier.verify(
                stale,
                expectedServerName: "lnx-mac",
                pairingToken: tokenA,
                certificateDER: certA,
                nowMs: now
            )
        }
    }

    @Test("@Generable プランナーのシステムプロンプト生成と出力サニタイズが未知 control_id を除外する")
    func generablePlanInstructionsAndSanitizer() throws {
        let snap = try JSONDecoder().decode(ConsoleSnapshot.self, from: Data(Self.sampleSnapshotJSON.utf8))
        let instructions = SurfacePlanSanitizer.instructions(for: snap, locale: "ja")
        #expect(instructions.contains("track.1.volume"))
        #expect(instructions.contains("-6.0"))

        let plan = GenerableSurfacePlan(
            edits: [
                GenerableControlEdit(controlId: "track.1.volume", mode: "delta", value: 3.0),
                GenerableControlEdit(controlId: "unknown.hallucinated", mode: "set", value: 99.0),
                GenerableControlEdit(controlId: "scene", mode: "set", value: 2.0),
            ],
            reply: "Track 1 を +3 dB 上げ、Scene 2 に切り替えました"
        )
        let sanitized = SurfacePlanSanitizer.sanitize(plan, against: snap.spec)
        #expect(sanitized == [
            ControlEdit(controlId: "track.1.volume", mode: .delta, value: 3.0),
            ControlEdit(controlId: "scene", mode: .set, value: 2.0),
        ])
    }

    @MainActor
    @Test("スタンドアロン L6max Surface プレビューの 6 ストリップ構成と delta +3 dB 操作が機能する")
    func standaloneConsoleSessionAppliesDeltaAndClamps() async throws {
        let model = ConsoleSessionModel()
        #expect(model.transportMode == .localPreview)
        #expect(model.snapshot.spec.strips.count == 6)
        #expect(model.snapshot.spec.allControls.count == 6 * 9 + 8)
        #expect(model.snapshot.spec.control(id: "monitor.volume")?.label == "MONITOR")
        #expect(model.snapshot.spec.control(id: "sub_out.volume")?.label == "SUB-OUT")

        await model.sendEdits([
            ControlEdit(controlId: "track.1.volume", mode: .delta, value: 3.0),
            ControlEdit(controlId: "monitor.volume", mode: .delta, value: 3.0),
            ControlEdit(controlId: "sub_out.volume", mode: .set, value: 0.0),
            ControlEdit(controlId: "track.2.mute", mode: .set, value: 1.0),
        ], source: "test")

        #expect(model.snapshot.values["track.1.volume"] == -3.0)
        #expect(model.snapshot.values["monitor.volume"] == -3.0)
        #expect(model.snapshot.values["sub_out.volume"] == 0.0)
        #expect(model.snapshot.values["track.2.mute"] == 1.0)
        #expect(model.lastSummary?.contains("-3.0 dB") == true)

        for lang in AppLanguage.allCases {
            #expect(!L10n.surfaceConsoleButton(lang).isEmpty)
            #expect(!L10n.cockpitConsoleButton(lang).isEmpty)
        }
    }

    @MainActor
    @Test("Speech 認可コールバックが TCC のバックグラウンドキュー (default-qos) から返っても MainActor 隔離クラッシュしない")
    func speechAuthAndResultCallbacksSurviveBackgroundDispatchQueue() async {
        let authorized = await SpeechCallbackBridge.requestSpeechAuth { completion in
            DispatchQueue.global(qos: .default).async {
                completion(.authorized)
            }
        }
        #expect(authorized == true)
    }

    @Test("「リンク」呼びかけ文頭アナライザが雑談・短すぎる断片・適正長プレフィックス・URL雑談除外・コマンド抽出を正しく判定する")
    func linkPrefixAnalyzerHandlesWakeAliasesWindowAndUrlRejection() {
        // 1. 雑談のみ -> noCandidate (通信ゼロ)
        #expect(
            LinkPrefixAnalyzer.evaluate(transcript: "次のサビもう一回合わせてみようか") == .noCandidate
        )
        // 英単語の中の "link" ("blinking") には誤反応しない
        #expect(
            LinkPrefixAnalyzer.evaluate(transcript: "the LED is blinking fast") == .noCandidate
        )

        // 2. 「リンク」直後で後続がまだ4文字未満 -> waitingForMoreContext
        #expect(
            LinkPrefixAnalyzer.evaluate(transcript: "ねえリンク、1ト", isPausedOrFinal: false)
                == .waitingForMoreContext(anchorCharOffset: 2)
        )
        // ただし一息ついた（isPausedOrFinal = true）ならその時点で System 1 判定へ進める
        if case .readyToJudge(let anchor, let win) = LinkPrefixAnalyzer.evaluate(
            transcript: "ねえリンク",
            isPausedOrFinal: true
        ) {
            #expect(anchor == 2)
            #expect(win.contains("リンク"))
        } else {
            Issue.record("Expected readyToJudge on pause after wake word")
        }

        // 3. 後続が4文字以上に達した瞬間 -> readyToJudge (先行文脈も最大8文字保持)
        if case .readyToJudge(let anchor, let win) = LinkPrefixAnalyzer.evaluate(
            transcript: "リンク、1トラックのボリューム3dB上げて"
        ) {
            #expect(anchor == 0)
            #expect(win.hasPrefix("リンク、1トラック"))
            let cmd = LinkPrefixAnalyzer.extractCommand(
                from: "リンク、1トラックのボリューム3dB上げて",
                anchorCharOffset: anchor
            )
            #expect(cmd == "1トラックのボリューム3dB上げて")
        } else {
            Issue.record("Expected readyToJudge for valid Link call")
        }

        // 4. STT 表記揺れ（「りんく」「リング」「Link」）の吸収と URL 雑談ヒューリスティック除外
        #expect(LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: "リンク、モニター少し下げて") == true)
        #expect(LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: "リング、1トラ上げて") == true)
        #expect(LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: "Link, mute track 2") == true)
        #expect(LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: "さっきのリンク送ったよ") == false)
        #expect(LinkPrefixAnalyzer.heuristicIsAddressed(prefixWindow: "LINEにリンク貼っといた") == false)
    }
}
