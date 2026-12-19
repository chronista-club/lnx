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

### REQ-RPEEK-003: 宣言的 `PaneSnapshot`（統一 Rack 投影）と双方向 `DispatchAction`

- `Lnx` Pane は [spec 05](05-plug-identify-and-rack.md) の統一 **Rack（`1U → 2U–4U` インライン展開モジュール）** に従い、上から順に以下を 1 ペインで表現する：
  1. **Rack Profile バー（`rack_profiles`）**: プロファイル切替 `Chips`（`default` および保存済みプロファイル）、現在の並び順・アプリ割当一式を名前付き保存する `PromptInput`（`rack.profile.save`）、およびカスタムプロファイル削除ボタン（`rack.profile.delete:<name>`）。
  2. **Main Rack（`gears`）**: 現在接続中の全 Gear（`present == true`）を `rack.order` 順に **2 行構成のコンパクト `1U` Rack Unit `Card`**（1 行目: `▸ / ▾` 展開シェブロン ＋ `PresenceDot` ＋ `Maker Model` 型番プレート ＋ 右端のワンタップ VP Lease `Switch`、2 行目: `種別 · 割当/稼働状態` の 1 行サマリ）として縦積み表示する。折りたたみ時は `pills` 行や展開専用ボタン行を出さず厳密に 2 行（エラー・Takeover 確認・旧 VP 誤割当の解放導線がある緊急時のみ追加行）に収め、カード見出し（`Card.header_action_id = "gear.toggle_expand:<id>"`）をクリックするとカード内部が `2U–4U` 相当へインライン展開して capability / USB `VID:PID` / `MIDI-CI PE` 等の `Pill` と詳細操作が現れる。なお **ROTO / LPD8 は `creo-inspector`（`Inspect` タブ）専用機材** であるため、VP 向け UI 投影（`"vp"` / `"vantage-point"`）では 2 行目に `"Inspect 専用"` を明示して VP Lease `Switch` を抑止し、旧設定で `"vp"` に誤割当されている場合は `"Inspect (creo-inspector) へ解放"` ワンクリック導線を出す（UI 投影上の誤操作防止であり、プロトコル層の明示操作は妨げない。また自クライアント保持中の機材を他アプリへ渡す際は確認バナーなしの 1 クリックで引き渡す）。インライン展開時は以下を操作できる：
     - **全アプリ間の割当切替（`gear.assign:<id>:<client_id|off>`）** と、他アプリ保持中の競合時 `ConfirmBanner`（Takeover 確認）。
     - **過去接続アプリ履歴の個別削除ボタン（`client.forget:<client_id>`）**（オフライン履歴アプリのみ削除可）。
     - **上下スロット並び替え（`rack.move_up:<id>` / `rack.move_down:<id>`）** とカスタム型番上書き（`gear.rename:<id>`）。
     - **インライン Gear Surface 操作卓 & `"リンク"` 指示バー**: 対象 Gear が `ConsoleHub` Surface（例: `l6max`）を持つ場合、`Faders` / `EQ · Pan` / `Sends` / `Master` の `Segmented` 切替、インライン `Mute` 付き `Slider`、Scene / Pad `ButtonRow`、自然言語 `"リンク"` `PromptInput` を当該 Rack モジュール内にインライン展開する。Surface スクリプト未作成の機材を VP に割り当てた場合もライブ MIDI モニタ行を表示する。
  3. **Offline Bay（`offline_bay`、既定折りたたみ）**: 過去に接続された未接続 Gear（`present == false`）を下部に分離し、事前アプリ割当と台帳からの完全削除ボタン（`gear.forget:<id>`）を提供する。
  4. **VP Host Slot（`vp.midi_navigation`）**: `HostSlot` ノードにより、旧 L-Peek `Devices` の MIDI Lane Pins（`#1..#8`）と VP Luau スクリプト状態を同一ペイン末尾の折りたたみセクションとして合流させる。

## Status log

- 2026-12-15: `crates/lnx-vp-plugin`・`lnx-client::RpeekClient`・`lnx-server` `"vp-rpeek"` チャネル実装に伴い Active 昇格（`mem_1Ci22EfJdByiBi5Ybr1Zga`）。
- 2026-12-17: [spec 05](05-plug-identify-and-rack.md) に合わせ Main Rack（`1U → 2U–4U` インライン展開）・クロスアプリ割当・過去アプリ履歴削除・Offline Bay・Rack Profile 対応へ拡張（`mem_1Ci5zR44QVXb8J6hKFCdhD`）。
- 2026-12-19: VP の `Inspect` 専用機材規約に揃え、ROTO / LPD8 での VP 誤奪取抑止（`"Inspect 専用"` ピル・`creo-inspector` 解放導線）および `"vp"` / `"vantage-point"` `client_id` 自動統一を追加。
- 2026-12-20: Rack エントリ（Main Rack / Offline Bay）の折りたたみ時を「1 行目: タイトル＋VP トグル、2 行目: 種別・状態サマリ」の 2 行構成へ圧縮し、`Card.header_action_id` / `Card.expanded` による見出しクリック展開を追加。
