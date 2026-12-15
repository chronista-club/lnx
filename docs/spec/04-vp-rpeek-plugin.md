# 04. Vantage Point 汎用 R-Peek Plugin 契約と Lnx-VP-plugin 仕様

> **Status**: Active（Status log 参照）
> **Related**: [spec 01](01-core-concept.md)（道具・楽器との自然な対話）、[spec 03](03-gear-surface-kdl.md)（Gear Surface KDL & Luau）、[design 04](../design/04-app-store-sandbox.md)（MAS App Sandbox・App Group 共有）、[design 06](../design/06-vp-rpeek-plugin.md)（実装設計）、`mem_1Ci22EfJdByiBi5Ybr1Zga`、`mem_1ChzracGhq5csdPGmbwWdw`
> **対象**: `crates/lnx-vp-plugin/`, `crates/lnx-server/schemas/gear.kdl`, `crates/lnx-server/src/gear/vp_rpeek.rs`, `crates/lnx-server/src/gear/service.rs`, `crates/lnx-server/src/main.rs`

## Abstract

Vantage Point（VP）の右端ドロワー（`R-Peek`）に外部ツールがネイティブ GPUI（`creo-ui-gpui`）製の操作ペインを動的追加できる **汎用 R-Peek Plugin 契約（`vp-rpeek` v1）** を定め、その第 1 弾プラグインとして `lnx-server` の Gear Lease 管理・`.luau` × `KDL` Gear Surface 操作卓・自然言語 `"リンク"` 指示・および旧 L-Peek `Devices`（MIDI Lane Pins & Scripts）を 1 ペインに集約する **`lnx-vp-plugin`** を規定する。

## Motivation

- コーディングやエージェント運用中に L6max の音量・ミュート・シーンや ROTO / MIDI 機材の使用権（Lease）を触るたび、別アプリへ切り替えたり左サイドバーの深い設定階層へ潜ったりすると思考が途切れる。`Cmd+]` / `⇧⌘D` で右端からシュッと引き出せる `R-Peek` ペインで即座に完結させたい。
- 一方で `vp-app` 内に Lnx 専用の UI と機材ロジックを直書きすると、新しい機材 Surface を足すたび、あるいは将来別ツールが `R-Peek` ペインを提供したくなったときに `vp-app` 本体の改修と再ビルドが必要になる。
- そこで **KDL マニフェストによる自動発見** と **Unison `"vp-rpeek"` チャネル上の宣言的 `creo-ui` ツリー（`PaneSnapshot` / `DispatchAction`）** を汎用契約として切り出し、WebView を使わずネイティブ GPUI の軽快さとゼロ再ビルド拡張を両立する。

## Scope

### In
- R-Peek Plugin ディスカバリ用 KDL v2 マニフェスト（`plugin "<id>" ...`）の文法・検証規則・配置パス（XDG `~/.config/vp/rpeek-plugins/*.kdl` および macOS App Group `vp-rpeek/*.kdl`）
- Unison `"vp-rpeek"` チャネルの認証（`Hello`）・スナップショット取得（`GetPane`）・操作ディスパッチ（`DispatchAction`）・差分プッシュ（`PaneChanged`）契約
- `creo-ui` コンポーネントに 1:1 対応する宣言的 UI ノード語彙（`Chips`, `Card`, `ConfirmBanner`, `Segmented`, `Slider`, `Toggle`, `ButtonRow`, `PromptInput`, `HostSlot`, `KeyValue`）
- `Lnx` R-Peek Pane における Gear Lease / Takeover・Gear Surface 操作卓・`"リンク"` 指示入力・`host-slot "vp.midi_navigation"`（旧 L-Peek `Devices` 統合）の振る舞い

### Out
- WebView（HTML / JS）によるプラグイン描画（メモリ消費・テーマ乖離・スライダー遅延を避けるため対象外）
- ループバック以外の外部ホストへのプラグイン接続（セキュリティ境界として `endpoint.json` の loopback QUIC ＋ DER 証明書ピン留め ＋ `auth_token` 検証に限定する）
- VP 側の `RrailTab::Inspector`（開発中アプリの `/link` パラメータ調整、`mem_1ChzracGhq5csdPGmbwWdw`）自体の仕様（`Lnx` タブとは別タブとして並立する）

## Requirements

### REQ-RPEEK-001: KDL v2 プラグインマニフェストと MAS Sandbox 共存ディスカバリ

```kdl
plugin "lnx" title="Lnx" icon="plugs-connected" shortcut="cmd-shift-d" protocol-version=1 {
    endpoint-file "/Users/alice/Library/Application Support/tech.anycreative.lnx-server/endpoint.json"
    channel "vp-rpeek"
    host-slot "vp.midi_navigation"
}
```

- **必須属性**: 第 1 引数 `plugin_id`（`[a-z0-9-]+` 非空）、`title`（非空）、`icon`（Phosphor アイコン名）、`protocol-version=1`、子ノード `endpoint-file`（絶対パス）および `channel`（既定 `"vp-rpeek"`）。
- **任意属性**: `shortcut`（例: `"cmd-shift-d"`）、0 個以上の `host-slot` 子ノード。
- **配置パスと優先順位**:
  1. ユーザー設定ディレクトリ: `$XDG_CONFIG_HOME/<vp-dir>/rpeek-plugins/<id>.kdl`（`XDG_CONFIG_HOME` 未設定時は `~/.config`、`<vp-dir>` は既定 `"vp"`・`VP_PROFILE=<p>` 設定時は `"vp-<p>"`）。非 Sandbox 既定起動時の `lnx-server` はここへベストエフォート出力する。
  2. macOS App Group 共有ディレクトリ: `~/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/vp-rpeek/<id>.kdl`。MAS App Sandbox 稼働時の `lnx-server` でも書き込み可能であり、`vp-app` は両方（同一 `plugin_id` は更新時刻 `mtime` が新しい方、または実在する `endpoint-file` を指す方）を自動認識する。
  3. 隔離実行モード（`--state-dir <dir>` 明示指定時）: テストや一時実行でユーザー環境を汚さないよう、`<dir>/vp-rpeek/<id>.kdl` のみに書き出す。

### REQ-RPEEK-002: Unison `"vp-rpeek"` チャネルと認証

- `lnx-server` の loopback Gear Hub（`endpoint.json` と同一ポート・同一自己署名証明書・同一 `auth_token`）上に `"vp-rpeek"` チャネルを公開する。
- クライアント（`vp-app`）は最初に `Hello { protocol_version: 1, client_id, display_name, auth_token }` を送り、`auth_token` 不一致または `protocol_version != 1` の場合は接続を拒否する。
- `Hello` 成功後は初期 `PaneSnapshot` を返し、以降 `GearRuntime`（接続・Lease・ROTO Setup）または `ConsoleHub`（実機 MIDI 受信・他端末操作・KDL/Luau ホットリロード）に変化があるたび `PaneChanged` イベントをプッシュする。`PaneSnapshot.revision` は各 `vp-rpeek` 接続ストリーム内で `1` から始まる単調増加カウンタである。

### REQ-RPEEK-003: 宣言的 `PaneSnapshot` と双方向 `DispatchAction`

- `Lnx` Pane は上から順に以下を 1 ペインで表現する：
  1. **Gear 選択 & Lease カード**: 認識中 Gear の切替 `Chips`、選択中 Gear の `PresenceDot`・状態 `Pill`・ワンタップ Lease `Switch`（他アプリ保持中の ON 操作時は即座に奪わず `ConfirmBanner` で Takeover 確認を出す）。
  2. **Gear Surface 操作卓**: 選択中 Gear が `ConsoleHub` Surface（例: `l6max`）を持つ場合、`Faders` / `EQ · Pan` / `Sends` / `Master · Scene` の `Segmented` 切替と、テーパー計算済み表示値（`-6.0 dB` / `-∞ dB` / `C` 等）およびインライン `Mute` トグル付きの `Slider`・`ButtonRow`（Scene / Pad）を並べる。
  3. **Quick `"リンク"` 指示バー**: `PromptInput` から自然言語テキストを `ConsoleHub::ask_agent` へ中継し、応答サマリを表示する。
  4. **VP Host Slot（`vp.midi_navigation`）**: `HostSlot` ノードにより、旧 L-Peek `Devices` の MIDI Lane Pins（`#1..#8`）と VP Luau スクリプト状態を同一ペイン末尾の折りたたみセクションとして合流させる。

## Status log

- 2026-12-15: `crates/lnx-vp-plugin`・`lnx-client::RpeekClient`・`lnx-server` `"vp-rpeek"` チャネル実装に伴い Active 昇格（`mem_1Ci22EfJdByiBi5Ybr1Zga`）。
