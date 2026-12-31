# 05. Scriptable Gear Surface & Voice Console — `.luau` × `KDL`・実機常時双方向同期・`@Generable`・BLE 現場直結

> **Status**: Active（Status log 参照）
> **Related**: [spec 01](../spec/01-core-concept.md)（道具・楽器との自然な対話）、[spec 02](../spec/02-creare.md)（macOS / iOS 統一コードベース）、[spec 03](../spec/03-gear-surface-kdl.md)（Gear Surface KDL & Luau 仕様）、[design 01](01-lnx-server-link.md)（Unison QUIC 常時接続と QR ペアリング）、[design 02](02-architecture.md)（Signal Hub + Routing）、`mem_1ChvHW1ooNUMqGpvidBHGQ`
> **対象**: `crates/lnx-gear/src/l6max.rs`, `crates/lnx-surface/`, `crates/lnx-server/schemas/lnx.kdl`, `crates/lnx-server/src/{console,serve,main}.rs`, `crates/lnx-server/src/gear/native.rs`, `apps/ios/LnxCreare/Console/`, `apps/ios/LnxCreare/Link/`, `apps/ios/LnxCreare/Screens/`, `apps/ios/LnxCreare/Mac/`

## Abstract

汎用的なショートカットパッドではなく、**`.luau` から spec 付き KDL（`club-kdl`）を呼び出して構築できる機材専用コントロールサーフェス（第一弾: ZOOM LiveTrak L6max 6ch タッチミキサー）** を定義する。

1. **実機・サーバ・全画面の常時双方向同期**: `lnx-server` が実機 L6max の MIDI 入出力を常時ミラーリングし、実機のツマミ操作・iPhone/Mac の専用ミキサー UI 操作・声の指示のすべてが単一の最新状態に収束する。
2. **声・チャットは 100% `@Generable`（Apple `FoundationModels` オンデバイス LLM）**: 暗黙の正規表現分岐を持たず、Surface スクリプトが公開するコントロール仕様と現在値をそのまま `@Generable` に渡して `ControlEdit` 列（例: `track.1.volume` を `delta: +3.0` dB）を生成する。
3. **Unison QUIC ＋ CoreBluetooth BLE デュアル通信**: Wi-Fi / USB-C 有線時は QUIC `:12730`（`console` チャネル）、Wi-Fi ルーターが無いライブ現場では QR ペアリング証明書 DER 由来の `HMAC-SHA256` 認証付き BLE リレーで双方向同期する。

## Architecture

```mermaid
flowchart LR
    subgraph Script["Scriptable Surface (crates/lnx-surface)"]
        KDL["l6max.kdl<br/>(club-kdl Spec Validated)"]
        LUA["l6max.luau<br/>(mlua Luau Sandbox + Hot Reload)"]
        KDL -->|"kdl.surface()"| LUA
    end

    subgraph Mac["Mac (lnx-server + Mac Lnx Create.app)"]
        HUB["lnx-server ConsoleHub<br/>・Live Values SSOT<br/>・Smooth CC Ramp Sender<br/>・Unison console channel"]
        MACAPP["Mac Lnx Create.app<br/>・@Generable SurfaceAgent<br/>・CoreBluetooth Peripheral Relay"]
        LUA --> HUB
        MACAPP <-->|"loopback QUIC"| HUB
    end

    subgraph iPhone["iPhone / iPad (Lnx Create)"]
        SURF["Dynamic GearSurfaceView<br/>(L6max Strips / Faders / EQ / Sends / Scenes)"]
        VOICE["Mic Push-to-Talk (On-Device Speech)<br/>+ Chat & TTS"]
    end

    L6["ZOOM LiveTrak L6max<br/>(USB MIDI Bidirectional)"]

    SURF <==>|"QUIC or Cert-HMAC BLE"| HUB
    VOICE <==>|"QUIC or Token-HKDF BLE"| MACAPP
    HUB <==>|"Always-on MIDI CC / PC / Note"| L6
```

### 分岐の答え

| 分岐 | 答え | 理由 |
|---|---|---|
| 手動 UI の形 | **汎用パッドではなく、`.luau` × `KDL` から描画する機材専用ミキサー操作 UI** | 「ショートカットがパッドだと多分使われない。L6max 向けに作成された操作 UI（スクリプト化できたら横展開できる）があれば使う」（mako 裁定 2026-12-12） |
| スクリプト構成 | **`.luau`（`mlua` Luau サンドボックス）内から spec バリデーション付きの `club-kdl`（`kdl.surface` / `kdl.parse`）を呼べる構成** | 「`.luau`からkdl使えるようにしたら、やりたい放題だね」「kdlはspec付」（mako 裁定 2026-12-12）。レイアウト宣言の美しさと機材固有ロジックの自由度を両立する |
| 実機との状態同期 | **`lnx-server` が非 lease 中の Surface 対応 Gear と常時双方向 MIDI 同期し、`SurfaceChanged` で全クライアントへ即時配信** | 「Lnx側は常に最新のL6maxと値や表示が同期してる」（mako 裁定 2026-12-12）。実機のノブを回してから「+3dB 上げて」と言っても現在値起点で正確に動く |
| 自然言語の解釈 | **100% Apple `FoundationModels` `@Generable`（手書き NLP パーサーなし）** | 「どっちに振り分けられるか考えたくない」（mako 裁定 2026-12-12）。Surface の `controls` 一覧をプロンプトに渡すため、新しい Gear の `.luau`/`.kdl` を足すだけで声の操作も自動で横展開される |
| ハンズフリー呼びかけ（Agent 名: **「リンク (Link)」**） | **常時オンデバイス STT → ローカル音韻候補フィルタ → 文頭適正長での Mac System 1 2値判定（`CheckCall`: 既定オンデバイス `@Generable` 1-Bool、`TYPESAFE_API_KEY` 設定時は `Jev.ai` `noul` ハイブリッド＋自動フォールバック）→ 無音確定後に System 2 `AskAgent`** | 「LNX（Links）＝話しかける Agent の固有名を『リンク』と呼び、アプリはそれを束ねたイメージ」「文頭の適切な長さで2値（話しかけているか）判断し、Mac 側の同じ構造に載せる」（mako 裁定 2026-12-12）。「URL のリンク送った」等の雑談誤爆を防ぎつつ、古い iPhone やオフライン現場でも一貫動作する |
| 現場無線通信 | **Unison QUIC（`:12730`）＋ `CoreBluetooth` BLE（`HKDF-SHA256(ikm: pairing_token, salt: server_cert_der, info: "lnx-ble-console-v2")` 認証 + MTU チャンク分割）** | Wi-Fi ルーターが無いスタジオ・ライブハウスでも追加設定なしで安全に繋がる |

## やってはいけない

- **Spec 未検証の生 KDL をそのまま UI に流さない**: 必ず `SurfaceSpec::from_kdl_checked` で ID 重複・範囲・MIDI Ch/CC 境界を検証し、不正な定義はホットリロード時に旧正常 VM/Spec を維持したままエラー報告する。
- **他アプリ（DAW や Ladyland 等）が `l6max` を `Active` lease している最中に `ConsoleHub` から MIDI を混入させない**: `Runtime` の `Broker` 上で他セッションが `Active` lease を持つ間は Console からの直接送出を抑止して競合を防ぐ。
- **未認証の BLE パケットを実行しない**: `HKDF-SHA256(ikm: pairing_token, salt: server_cert_der, info: "lnx-ble-console-v2")` による `HMAC-SHA256` と timestamp / nonce 検査を通過したフレームのみ受理する。公開情報である TLS 証明書 DER 単体から鍵を導出しない。

## Status log

- 2026-12-31: BLE HMAC 鍵導出を `SHA-256(server_cert_der)` から `HKDF-SHA256(ikm: pairing_token, salt: server_cert_der, info: "lnx-ble-console-v2")` へ移行し、ペアリングトークン未保持時は BLE アドバタイズ・接続・検証を拒否するよう強化。
- 2026-12-12: `.luau` × spec 付き `club-kdl` Surface エンジン（`crates/lnx-surface`）、実機 L6max 常時双方向 MIDI 同期（`ConsoleHub` + `SurfaceMirror`）、100% `@Generable` 音声/チャット Agent（`FoundationModels` + オンデバイス `Speech`）、および証明書由来 HMAC-SHA256 BLE リレー（`CoreBluetooth`）を実装・検証し Active 昇格（`mem_1ChvHW1ooNUMqGpvidBHGQ`）。
- 2026-12-12: L6max `MONITOR` / `SUB-OUT` 出力フェーダー追加、および Agent 固有名 **「リンク (Link)」** のハンズフリー呼びかけ待機モード（文頭適正長 System 1 `CheckCall` 2値判定ゲート：オンデバイス `@Generable` Bool 既定 ＋ `Jev.ai` `noul` オプションハイブリッド）を追加。
