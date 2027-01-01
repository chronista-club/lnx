# 07. Plug & Identify・KDL Gear カタログ・統一 Rack・`app:swap` Chain 実装設計

> **Status**: Active（Status log 参照）
> **Supersedes**: [design 03](03-gear-and-desk.md)（旧 `desk.kdl` 机配置）
> **Related**: [spec 05](../spec/05-plug-identify-and-rack.md)、[spec 04](../spec/04-vp-rpeek-plugin.md)、[design 02](02-architecture.md)、[design 06](06-vp-rpeek-plugin.md)、`mem_1Ci5zR44QVXb8J6hKFCdhD`
> **対象**: `crates/lnx-gear/src/catalog.rs`, `crates/lnx-gear/src/midi_identify.rs`, `crates/lnx-gear/builtin/catalog.kdl`, `crates/lnx-protocol/`, `crates/lnx-server/src/gear/`, `crates/lnx-vp-plugin/`, `clients/swift/`, `apps/ios/LnxCreare/`, `.vp.kdl`, `scripts/chains/`, `tasks/app/swap`

## Abstract

[spec 05](../spec/05-plug-identify-and-rack.md) を実装するため、`lnx-gear` の KDL 単一正本カタログ＆MIDI-CI/Identity 純粋識別層、`lnx-protocol` / `lnx-server` の Plug & Entry 台帳・全アプリ横断ルーティング・`rack.kdl` プロファイル管理、`lnx-vp-plugin` と `Lnx Create`（Mac / iOS）の統一 1U/展開 Rack UI、および VP R-Peek Chains 用の `app:swap` パイプラインを定義する。

## Architecture

```mermaid
flowchart TD
    CM["CoreMIDI MIDIDevice & Endpoints<br/>(USBVendorProduct / mfg / model / serial / loc)"]
    PROBE["Idle One-Shot Probe<br/>(Identity SysEx + MIDI-CI Discovery & DeviceInfo)"]
    CAT["lnx-gear::catalog (catalog.kdl)<br/>+ midi_identify (pure calculations)"]
    RT["lnx-server::gear::Runtime & RackStore<br/>(settings.json + rack.kdl, multi-unit #2, client history)"]
    RPEEK["Unison vp-rpeek & gear channels<br/>(1U/2U-4U Rack Snapshot + Routing RPCs)"]
    CREARE["Lnx Create (Mac / iOS)<br/>Unified GearRackView"]
    VP["Vantage Point R-Peek<br/>Lnx Rack Pane + HostSlot"]

    CM --> CAT
    PROBE --> CAT
    CAT --> RT
    RT <--> RPEEK
    RPEEK <--> CREARE
    RPEEK <--> VP
```

## Data Model

### 1. `crates/lnx-gear/builtin/catalog.kdl` & `midi_identify.rs`（純粋層）
- `GearKind`: `Keyboard | PadController | Mixer | KnobController | FaderController | AudioInterface | Custom`
- `GearCapability`: `Keys | Pads | Faders | Knobs | Buttons | Display | Motorized | Audio`
- `HardwareFingerprint`:
  - `usb_vid_pid: Option<(u16, u16)>`（例: `Some((0x0499, 0x175d))`）
  - `manufacturer: Option<String>`
  - `device_model: Option<String>`
  - `device_name: Option<String>`
  - `serial_number: Option<String>`
  - `usb_location_id: u32`
  - `port_names: Vec<String>`
- `ProbedIdentity`:
  - `sysex_manufacturer_id: Vec<u8>` / `family: Option<u16>` / `member: Option<u16>` / `firmware: Option<String>`
  - `midi_ci_muid: Option<u32>` / `device_info_maker: Option<String>` / `device_info_model: Option<String>` / `property_exchange: bool`

### 2. `GearState` / `GearMeta` と `Snapshot` 拡張（`crates/lnx-protocol`）
- `GearMeta`（`GearState` に保持、保存＆ユーザー上書き可）:
  - `maker: String`（例: `"Yamaha"`）
  - `model: String`（例: `"FGDP-50"`）
  - `kind: String`（例: `"pad_controller"`）
  - `capabilities: Vec<String>`（例: `["pads", "audio"]`）
  - `usb_id: Option<String>`（例: `Some("0499:175d")`）
  - `serial: Option<String>`
  - `firmware: Option<String>`
  - `asset_id: Option<String>`（例: `Some("fgdp")`）
  - `midi_ci_pe: bool`
  - `custom_override: bool`（ユーザーが型番・種別を手動編集した場合 `true` とし、再接続時もユーザー設定を優先する）
- `ClientRecord`（接続アプリ台帳）:
  - `client_id: String`
  - `display_name: String`
  - `connected: bool`
- `RackProfileSummary` & `rack.kdl`:
  - `active_profile: String`（既定 `"default"`）
  - `profiles: Vec<String>`
  - `order: Vec<String>`（`gear_id` の並び順）

### 3. 全アプリ横断ルーティング & 台帳操作 RPC（`gear` / `vp-rpeek` / `LnxClient`）
- `AssignGear { gear_id, target_client_id: Option<String>, expected_revision, takeover }`:
  - 任意の接続クライアント（`Lnx Create` や `VP R-Peek`）から、任意の `target_client_id`（`None` = `Off`、`Some("ladyland")`、`Some("vp")` 等）へ割り当てを変更できる（`Broker::assign_to_client`）。
- `ForgetGear { gear_id }`: 未接続の登録済み機材を台帳と Rack から削除する（接続中または Active Lease 中は拒否）。
- `ForgetClient { client_id }`: 未接続の過去アプリ履歴を台帳から削除する（現在接続中のアプリは拒否。割り当て中だった Gear は `Off` に戻す）。
- `UpdateGearMeta { gear_id, maker, model, kind, capabilities }`: 型番・種別・機能タグを上書き保存する。
- `ReorderRack { gear_ids }` / `SaveRackProfile { name }` / `SelectRackProfile { name }` / `DeleteRackProfile { name }`: `rack.kdl` プロファイルの並び替え・保存・一括適用（保存された割り当てセットも復元）・削除を行う。

### 4. `app:swap` Chain（`.vp.kdl` + `scripts/chains/app-swap.luau` + `tasks/app/swap`）
- R-Peek Chains 規約（VP design 98 / 83）に合わせ、`detached = true`・`slot = "app-swap"` の 4 フェーズで構成する：
  1. `preflight`: XcodeGen (`ios:gen`)・署名証明書・ビルド前提検査
  2. `build`: `xcodebuild` Release ビルド ＋ Developer ID / Hardened Runtime 署名 ＋ `verify-macos-rpaths.sh` 検査
  3. `swap`: 稼働中の `~/Applications/LnxCreare.app` 停止 → `.new` アトミック置換 → `SMAppService` 常駐 `tech.anycreative.lnx-server` が稼働中なら `launchctl kickstart -k` で新バイナリへ即座に入れ替え
  4. `launch`: `open ~/Applications/LnxCreare.app` 起動生存確認 ＋ `endpoint.json` および `~/.config/vp/rpeek-plugins/lnx.kdl` 更新確認

## Implementation

1. **既存 `settings.json` からの透過マイグレーション**:
   - 旧固定 11 機種のうち「一度も割り当てられておらず（`revision == 0 && client_id.is_none()`）現在物理接続もされていないダミーエントリ」は起動時に整理し、実際に使われていたエントリと物理接続中のエントリのみを残す。
   - `generic:finger drum pad` のような旧汎用エントリは `catalog.kdl` の新識別規則（`superseded_generic`）で `fgdp`（`Yamaha FGDP-50`）へ自動統合する。
   - `initialized_clients` に混入していた一時プローブ名（`service-probe`, `claude-inspect`, `vp-monitor` 等）は初回移行時に掃除しつつ、残った履歴も UI の削除アイコン（`ForgetClient`）でいつでも消せるようにする。
2. **Swift / Apple 側の同期更新**:
   - `clients/swift/Sources/LnxClient` に新 Wire フィールド（`maker`, `model`, `kind`, `capabilities`, `usb_id`, `clients`, `rack`）と新 RPC メソッドを追加する。
   - `apps/ios/LnxCreare` の `GearDeskModel.swift` / `GearDeskView.swift` / `config/examples/desk-*.kdl` を廃止・置換し、`GearRackModel.swift` / `GearRackView.swift` および `MacCockpitView.swift` の統合 Rack ビューへ一本化する。
   - Mac 1stView（`MacCockpitView`）の Top Bar 右上に 1 クリック `QR 連携` ボタン（`cockpit.qrPairing`）を置き、`MacSettingsOverlay` を `.pairing` セクションで直接開く。
   - iOS / iPadOS 接続後 1stView（`LnxHomeView`）も旧 `Pulse` 装飾を廃止し、`:12730` の認証済み `"rack"` チャネル（`RackSessionModel`）と共通投影層（`GearSnapshotProjector`）を使って Mac 統一 Main Rack（iPad 2 ペイン / iPhone 2 段コンパクト行）・接続アプリ履歴・フィールドサーバ・控えめな下部 `heartbeat` バーを描画する。

## やってはいけない

- **排他 Lease 中（`Phase::Active` / `Phase::Releasing`）の機材に Identity / MIDI-CI プローブ SysEx を送らない**: 演奏や DAW/SysEx 転送と競合するため、プローブは必ず `Phase::Off` の初回物理検出時 1 回だけに限定する。
- **スキーマ（`gear.kdl` / `wire.rs`）変更時に Swift SDK（`clients/swift`）と `apps/ios` の追従を別 PR に分けない**: [design 02](02-architecture.md) の規約どおり同一 PR で揃える。
- **未知機材の種別キーワード推定にメーカー名（`maker`）をそのまま混ぜない**: `"Faderfox"`（`fader` を含む）のロータリーエンコーダ機や `"M-Audio"`（`audio` を含む）の鍵盤/コントローラがメーカー文字列に引きずられて誤分類されるため、種別推定は先頭のメーカー重複を剥がした `model` + `port_names` に対して行う。

## Status log

- 2026-12-17: 実装・統合テスト・`app:swap` Chain 構築に伴い Active 昇格（`mem_1Ci5zR44QVXb8J6hKFCdhD`）。[design 03](03-gear-and-desk.md) を Supersedes。
- 2026-12-31: 未知機材の種別推定（`infer_kind_and_capabilities`）に `KnobController`（`knob` / `encoder` / `rotary` / `twister`、`slider` は `FaderController` 優先）を追加し、旧 3D Desk 由来の `"模型なし"` 備考表示を廃止。
- 2027-01-01: Mac 1stView に 1 クリック `QR 連携` ボタンを追加し、iOS / iPadOS 接続後 `LnxHomeView` を `:12730` `rack` チャネル駆動の統一 Rack コックピットへ刷新。
