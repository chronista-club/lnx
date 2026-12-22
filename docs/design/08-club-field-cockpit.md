# 08. `club-field` 自動追従 Slave 中継と直交ハーネス Node Flow の設計

> **Status**: Active
> **Related**: spec 06 (`docs/spec/06-club-field-cockpit.md`), design 01 (`docs/design/01-lnx-server-link.md`), `mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiGQ2N7oEWaxU7eZrnL54`
> **対象**: `crates/lnx-server/src/field_hub.rs`, `crates/lnx-server/schemas/lnx.kdl`, `crates/lnx-server/src/serve.rs`, `apps/ios/LnxCreare/Field/`, `apps/ios/LnxCreare/Screens/RemoteServerView.swift`

## Abstract

spec 06 を実装する。`lnx-server` の **`FieldHub`** は `[::1]:7879` の `club-field` に対し `presence.List` を問い合わせて現在ホスト中のローカル Field（例 `#hq`）を自動検出し、`unison::sync::ConnectedSlave` として入場するとともに `Registry` の `club.field` エントリ名を `#hq` に動的更新する。`Lnx Create`（Mac / iPad / iPhone）は `:12730` の `field` channel（`GetState` / `SetSlot` / `ControlDaemon` + `FieldEvent`）を通じて **Sound 4 パート × Vision 2 要素 ──▶ `club-field` SSOT** の直交ハーネス Node Flow を描画・操作する。

## Architecture

```mermaid
flowchart LR
    subgraph Devices["Lnx Create (Mac / iPad / iPhone)"]
        UI["FieldCockpitView\n(Pure Orthogonal Node Flow)"]
        Model["FieldSessionModel\n(UnisonFieldBridge)"]
        UI --> Model
    end

    subgraph LnxServer["lnx-server (:12730 QUIC)"]
        Reg["Registry\n(club.field -> #hq dynamic sync)"]
        Ch["channel 'field'\n(GetState / SetSlot / ControlDaemon)"]
        Hub["FieldHub\n(presence.List auto-discovery + ConnectedSlave)"]
        Ch --> Hub
        Hub -->|"sync_registry(#hq)"| Reg
    end

    subgraph LocalOrigin["club-field ([::1]:7879) — Field Name SSOT"]
        Origin["Origin (#hq)\nfield up -d --field '#hq'"]
    end

    Model <-->|"Paired QUIC :12730"| Ch
    Hub <-->|"Loopback QUIC [::1]:7879\nList -> Join(#hq) + feed"| Origin
```

## Pure Orthogonal Node Flow Layout (`FieldFlowLayoutMath`)

手動ドラッグ座標を持たない純関数 `FieldFlowLayoutMath.compute(availableWidth:)` で全ノード矩形・入出力ポート・直交ケーブル座標を決定論的に計算する：

1. **左列（6 ソースノード）**: Sound (`sound.guitar`, `sound.bass`, `sound.drums`, `sound.kbd`) + Vision (`vision.camera`, `vision.light`)
2. **右列（1 合流先 SSOT ノード）**: 自動検出された `club-field`（例 `club-field #hq`）ノード。左端に上流 Y 昇順の 6 入力ポートを配置。
3. **中央ダクト（直交ハーネス配線）**: 水平引き出し → `6pt` 円弧ベンド → `8pt` ピッチ（`lanePitch = 8.0`）の平行垂直レーン → `6pt` 円弧ベンド → 水平挿入。下り（`outY <= inY`）と上り（`outY > inY`）を入れ子順序で配置し、H-V 交差ゼロ・カード非重複を `FieldCockpitTests` で機械検証する。

## Implementation Notes & やってはいけない

- **やってはいけない 1: `Lnx` 内に Field 名のハードコードやミニ Hub（アドレス台帳・独自招待）を作らない**
  - ローカル Field 名の正本は `club-field`（`presence.List` & LaunchAgent plist）、共有・招待ロビーは `Chronista Hub` が担う。`LocalFieldDaemonController` が `up -d` を呼ぶ際も plist 内の `--field` 引数（例 `#hq`）をそのまま引き継ぐ。
- **やってはいけない 2: `ProtocolClient` / `UnisonFieldBridge` を切断せずに破棄しない**
  - Rust の `connect_upstream_slave` 途中失敗時は必ず `client.disconnect().await` を呼び、Swift の `UnisonFieldBridge` は世代トークンと `onDisconnected` コールバックで `linkConnected` を即時同期する。
- **やってはいけない 3: テストで実マシンの `[::1]:7879` や `launchd` に触れない**
  - `FieldHub::in_memory()` は `[::1]:9` + `NoopFieldDaemonController` を使い、統合テストはエフェメラルポート上の `MiniFieldOrigin`（`#hq` をホスト）で自動検出を検証する。
- **やってはいけない 4: `.cue` 送出時に固定 `seq` や範囲検査なし `Int(d)` / `UInt64(d)` を使わない**
  - `.cue.seq` は常に `max(latestCueSeq, localFloor) + 1` で単調増加させ、JSON 数値変換は `Int64(exactly:)` / `Int(exactly:)` / `UInt64(exactly:)` を使う。

## Status log

- 2026-12-20: SSOT 8 slot スキーマと `FieldFlowLayoutMath` 直交ハーネス Node Flow 設計を作成（`mem_1CiBoJfWAz2HpqqSsT4zsL`）。
- 2026-12-22: `presence.List` 自動検出・`Registry` 動的更新・plist `--field` 引数継承へ更新し、`SwitchTarget` 等のミニ Hub 要素を撤去（`mem_1CiGQ2N7oEWaxU7eZrnL54`）。
