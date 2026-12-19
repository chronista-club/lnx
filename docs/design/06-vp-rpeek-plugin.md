# 06. Vantage Point 汎用 R-Peek Plugin（`lnx-vp-plugin` & `vp-rpeek` チャネル）実装設計

> **Status**: Active（Status log 参照）
> **Related**: [spec 04](../spec/04-vp-rpeek-plugin.md)（汎用 R-Peek Plugin 契約）、[spec 03](../spec/03-gear-surface-kdl.md)（Gear Surface KDL）、[design 04](04-app-store-sandbox.md)（MAS App Sandbox・App Group）、[design 05](05-voice-ble-gear-console.md)（ConsoleHub）、`mem_1Ci22EfJdByiBi5Ybr1Zga`
> **対象**: `crates/lnx-vp-plugin/src/lib.rs`, `crates/lnx-server/schemas/gear.kdl`, `crates/lnx-server/src/gear/vp_rpeek.rs`, `crates/lnx-server/src/gear/service.rs`, `crates/lnx-server/src/main.rs`

## Abstract

[spec 04](../spec/04-vp-rpeek-plugin.md) を満たすため、I/O を持たない純粋なデータ構造・マニフェスト KDL シリアライザ・UI 投影計算を担う `crates/lnx-vp-plugin` クレートと、`lnx-server` の loopback QUIC サーバ上で `GearRuntime` と `ConsoleHub` を束ねて `"vp-rpeek"` チャネルを提供する `crates/lnx-server/src/gear/vp_rpeek.rs` の構成を定義する。

## Architecture

Simplicity 原則（data / calculations / actions の分離）に従い、UI ツリー組み立てとアクション解釈を 100% 純粋関数（`lnx-vp-plugin`）に閉じ込め、`lnx-server` 側はロック取得と Unison 送受信の薄い接着剤にする。

```mermaid
flowchart LR
    subgraph VP["Vantage Point (vp-app)"]
        HOST["R-Peek Plugin Host<br/>creo-ui-gpui Renderer"]
        SLOT["HostSlot: vp.midi_navigation<br/>(Lane Pins #1..#8 & Scripts)"]
    end

    subgraph FS["Local Filesystem"]
        MAN1["~/.config/vp/rpeek-plugins/lnx.kdl"]
        MAN2["~/Library/Group Containers/.../vp-rpeek/lnx.kdl"]
        EP["endpoint.json (port, cert_der, auth_token)"]
    end

    subgraph LNX["lnx-server (loopback QUIC)"]
        RPEEK["vp_rpeek::serve_vp_rpeek<br/>(channel: vp-rpeek)"]
        PURE["lnx-vp-plugin<br/>build_lnx_pane / LnxAction::parse"]
        BROKER["GearRuntime (Broker)<br/>Lease / Takeover / Presence"]
        CONSOLE["ConsoleHub<br/>KDL×Luau Surface / MIDI / Link Agent"]
    end

    MAN1 -.discovery.-> HOST
    MAN2 -.discovery.-> HOST
    EP -.QUIC TLS + token.-> HOST
    HOST <-->|Hello / GetPane / DispatchAction / PaneChanged| RPEEK
    HOST --- SLOT
    RPEEK --> PURE
    RPEEK <--> BROKER
    RPEEK <--> CONSOLE
```

## Data Model

### 1. `PluginManifest`（KDL v2、`crates/lnx-vp-plugin`）
- `plugin_id: String`（`"lnx"`）
- `title: String`（`"Lnx"`）
- `icon: String`（`"plugs-connected"`）
- `shortcut: Option<String>`（`Some("cmd-shift-d")`）
- `protocol_version: u32`（`1`）
- `endpoint_file: PathBuf`
- `channel: String`（`"vp-rpeek"`）
- `host_slots: Vec<String>`（`vec!["vp.midi_navigation"]`）

### 2. セッション局所状態 `RpeekSessionState`（`data`）
VP 側ホストを完全汎用（ステートレス描画器）に保つため、現在どの Rack モジュールを展開しているか・どの Surface セクションを開いているか・および Takeover 確認待ちバナーの状態は接続セッションごとの `RpeekSessionState` が保持する：
- `client_id: String`（`Hello` で名乗ったクライアント識別子。`vp-daemon` の実 `gear` セッション識別子 `"vp"` が存在する場合は `"vantage-point"` も自動で `"vp"` に統一する）
- `gear_session_id: String`（`GearRuntime` 内の論理セッション ID）
- `selected_gear_id: Option<String>` / `expanded_gears: BTreeSet<String>` / `toggled_gears: BTreeSet<String>`（`1U → 2U–4U` インライン展開中の Gear 集合。初回は Surface 保有かつ接続中の先頭 Gear を自動展開可能）
- `selected_section: SurfaceSectionTab`（`Faders | EqPan | Sends | MasterScenes`）
- `pending_takeover: Option<PendingTakeover>`（`gear_id`, `gear_name`, `owner`, `target_client_id`, `expected_revision`）
- `last_agent_reply: Option<String>`
- `last_notice: Option<PaneNotice>`

### 3. アクション ID 規約（`calculations`: `LnxAction::parse`）
文字列パースの散乱を防ぐため、`lnx-vp-plugin` 内で型付き `LnxAction` enum と可逆エンコード/デコード関数を提供する：
- `gear.select:<gear_id>` / `gear.toggle_expand:<gear_id>` → 対象 Rack モジュールのフォーカス・`1U ↔ 2U–4U` インライン展開トグル
- `gear.lease:<gear_id>`（`ActionValue::Bool(enabled)`）→ VP 自身の Lease ON/OFF（`Runtime::set_enabled_for_client`）。`AccessError::Conflict` 時は `pending_takeover` を立てて `ConfirmBanner` を返す
- `gear.assign:<gear_id>:<client_id|off>`（または `gear.assign:<gear_id>` + `ActionValue::Select`）→ 任意アプリへのクロスアプリ割当（`Runtime::assign_gear`）。競合時は同様に `pending_takeover`（`target_client_id` 保持）を立てる
- `gear.takeover.confirm:<gear_id>` / `gear.takeover.cancel` → `takeover: true` 付き割当実行、または確認バナー解除
- `client.forget:<client_id>` → 未接続の過去アプリ履歴削除（`Runtime::forget_client`）
- `gear.forget:<gear_id>` → Offline Bay の未接続機材を台帳から完全削除（`Runtime::forget_gear`）
- `gear.rename:<gear_id>`（`ActionValue::Text("Maker | Model")` または `"Model"`）→ `Runtime::update_gear_meta`
- `rack.move_up:<gear_id>` / `rack.move_down:<gear_id>` → `Runtime::reorder_rack`
- `rack.profile.select` / `rack.profile.save` / `rack.profile.delete:<name>` → `RackStore`（`rack.kdl`）プロファイル切替・保存・削除
- `surface.section:<tab_id>` → `Faders` / `EqPan` / `Sends` / `MasterScenes` 切替
- `surface.set:<gear_id>:<control_id>`（`ActionValue::Number(v)` または `ActionValue::Bool(b)`）→ `ConsoleHub::apply_edits`（`EditMode::Set`）
- `surface.trigger:<gear_id>:<control_id>` → Pad / Scene 等のワンショットまたは選択値送信
- `agent.ask:<gear_id>`（`ActionValue::Text(prompt)`）→ `ConsoleHub::ask_agent` 呼び出し、`last_agent_reply` 更新

## Implementation

1. **`crates/lnx-vp-plugin`**:
   - I/O クレート（`tokio`, `unison`, `coremidi`）に一切依存せず、`lnx-protocol`・`lnx-surface`・`club-kdl`・`serde` のみで構築する。これにより `vp-app` 側からも型定義クレートとして軽量に共有・再利用でき、Windows / Linux CI を一切汚染しない。
   - マニフェスト出力先を計算する純粋関数 `manifest_output_paths(home, xdg_config_home, vp_profile, state_dir, sandboxed, default_state_mode)` を提供する。`default_state_mode == false`（`--state-dir` 明示時）は `state_dir/vp-rpeek/lnx.kdl` のみ、`sandboxed == true` 時は App Group `vp-rpeek/lnx.kdl` のみ、非 Sandbox 既定起動時は `$XDG_CONFIG_HOME/vp[-<profile>]/rpeek-plugins/lnx.kdl` と App Group `vp-rpeek/lnx.kdl` の双方を返す。
2. **`crates/lnx-server/src/gear/vp_rpeek.rs` & `service.rs` & `runtime.rs`**:
   - `GearService::start_with_console(runtime, Option<Arc<ConsoleHub>>)` を追加（既存の `GearService::start(runtime)` は互換ラッパーとして維持）。
   - Lease の ON/OFF と Takeover は `Broker::enable_for_client` / `disable_for_client`（`Runtime::set_enabled_for_client`）を介して `client_id` の使用意思（`assignment`）のみを更新し、`vp-rpeek` 自身は `Broker` の `gear` セッション枠を占有しない。
   - `"vp-rpeek"` チャネルは `ConsoleHub::subscribe()` の `broadcast::Receiver` と 200ms の `GearRuntime` 状態監視 `interval` を `tokio::select!` で待ち受け、内容フィンガープリント（`GearView` 配列・各 Surface の `revision` / `agent_available` / `script_error`・セッション局所状態）が変化したときのみ単調増加の `pane.revision` を振って `PaneChanged` イベントを送出する。

## やってはいけない

- **`vp-rpeek` チャネルから `Broker::register_session` で偽の `gear` セッションを登録しない**: `Broker` は 1 `client_id` につき 1 つの `gear` セッションしか許さないため、`vp-daemon` 本体より先に R-Peek が Lease を操作してセッション枠を掴むと、後から繋ぐ `vp-daemon` の `Hello` が `AlreadyConnected` で拒否されてしまう。必ず `Runtime::set_enabled_for_client` で使用意思（`assignment`）のみを更新し、実 I/O `Lease` は `vp-daemon` の `gear` セッション側に持たせる。
- **MAS App Sandbox（`APP_SANDBOX_CONTAINER_ID` 設定時）で `~/.config/vp/` への書き込み失敗を起動エラーにしない**: Sandbox 内からはユーザーの `~/.config/` への書き込みが `EPERM` で拒否される。必ず `manifest_output_paths` で Sandbox 時は App Group 配下のみを対象とし、ミラー書き込み失敗時も `warn!` ログにとどめて `lnx-server` 本体の起動を止めない。
- **`lnx-vp-plugin` に OS 固有依存（`coremidi`, `libc`, `tokio` 等）を持ち込まない**: `vp-app` の Windows クロスチェック（`check-windows` CI）からそのまま参照できるよう、純粋 Rust データ＋計算クレートに保つ。

## Status log

- 2026-12-15: 実装・統合テスト（`vp_rpeek_channel` 5件）・Moody Blues レビュー通過に伴い Active 昇格（`mem_1Ci22EfJdByiBi5Ybr1Zga`）。
- 2026-12-19: Inspect 専用機材（ROTO / LPD8）の `"vp"` Lease スイッチ抑止・`creo-inspector` 解放導線、および `"vantage-point"` → `"vp"` `client_id` 自動解決（`Runtime::resolve_rpeek_client_id`）を追加。
- 2026-12-20: `PaneNode::Card` に `header_action_id` / `expanded`（`#[serde(default)]`）を追加し、未展開の Rack モジュールから `pills` と展開専用ボタン行を省いて 2 行（タイトル＋トグル / サブタイトル）に圧縮。
