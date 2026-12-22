# 06. `club-field` SSOT コックピット統合 — `club-field` 自動追従 × Sound 4 ステム & Vision 直交合流

> **Status**: Active
> **Related**: spec 01 (`docs/spec/01-core-concept.md`), spec 02 (`docs/spec/02-creare.md`), design 08 (`docs/design/08-club-field-cockpit.md`), `mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`, `mem_1CiGQ2N7oEWaxU7eZrnL54`
> **対象**: `crates/lnx-server/src/field_hub.rs`, `crates/lnx-server/schemas/lnx.kdl`, `apps/ios/LnxCreare/Field/`, `apps/ios/LnxCreare/Screens/RemoteServerView.swift`

## Abstract

エコシステム全体の責務分離を明確にし、**「どのローカル Field を開くかの正本＝`club-field`」「公開・招待・ロビー＝`Chronista Hub`」「物理機材と手元リモコン窓＝`Lnx`」** に一本化する。`Lnx` はミニ Hub（アドレス台帳・独自 QR 招待）を持たず、`[::1]:7879` の `club-field` がホストしている現在の Field（例 `#hq`）を `presence.List` で自動検出して `:12730` QUIC 越しに `unison::sync` Slave 中継し、Mac / iPad / iPhone の `Lnx Create` で **Sound 4 パート（`Guitar / Bass / Drums / Kbd`）× Vision（`Camera / Light`）** の直交ハーネス合流と手元介入（Quick Cue / Camera / Light `Set`）を提供する。

## Motivation

- Field 名（例 `#studio` → `#hq`）を変えるたびに複数アプリの設定ファイルを書き換えるのは脆く、かといって `Lnx` に Field 名管理や招待ロビーを持たせると `Chronista Hub` の再発明になる。
- 手元で開く Field 名の正本を `club-field`（`field up -d --field '#hq'`）1 か所に置き、`Lnx` / `Ladyland` / `DarkNight` が `presence.List` で自動入場することで、1 コマンドだけでマシン全体が `#hq` に揃う。
- Field（SSOT）が共有する粒度を **Sound 4 パート（`Guitar / Bass / Drums / Kbd`）＋ `.pulse`** と **Vision 2 要素（`Camera / Light`）＋ `.cue`** に統一することで、6 本だけの明快な直交ハーネス合流図が成立する。

## Scope

### In

- `club-field` の `presence.List`（および LaunchAgent plist の `--field` 引数）からのローカル Field 名（例 `#hq`）自動検出と、`lnx-server` `Registry` 表示名の動的同期
- 4 段階 Field アドレススコープ（`#hq` Loopback / `@<host>.local#hq` LAN / `@<owner>#<name>` Hub shared / `@world#field` Hub public）の純粋分類と Hub 漏洩防止表示
- `club-field` SSOT スキーマ（`sound.{guitar,bass,drums,kbd}`, `.pulse`, `vision.{camera,light}`, `.cue`）のリアルタイム投影と `Set` 送出
- `lnx-server` の `field` QUIC channel（`GetState` / `SetSlot` / `ControlDaemon` + `FieldEvent`）とローカル `club-field` 常駐起動・停止（既存 `--field` 引数保持）
- `Lnx Create`（Mac / iPad / iPhone 共通）の直交ハーネス Node Flow `FieldCockpitView`

### Out（別コンポーネントの責務）

- 公開・共有ロビーおよび招待 Audience 管理（`Chronista Hub` の `presence (kind = "club-field")` の責務。`Lnx` 側にはミニ Hub や独自ゲスト QR 招待を作らない）
- ローカル Field の新規命名・ホスト定義（`club-field` の `field up -d --field '#hq'` の責務）
- PCM 音声ストリーム配信および 3D / VJ 映像描画（`Ladyland` / `DarkNight` / `floor-burst` の責務）

## Requirements

### REQ-FIELD-001: `club-field` 正本への自動追従と 4 段階スコープ境界

- `lnx-server` はターゲット名をハードコードせず、`[::1]:7879` の `presence.List` から現在ホストされている Field（手元 `owner == ""` 優先、例 `#hq`）を自動解決して `Join` し、`registry` 上の `club.field` エントリ名も `#hq` に動的更新する。
- `ControlDaemon(up)` でローカル常駐を再起動する際は、`~/Library/LaunchAgents/club.chronista.field.plist` に記録された `--field` 引数（例 `#hq`）をそのまま維持して起動する。
- `FieldAddress` は `Loopback` / `Lan` / `HubShared` / `HubPublic` を決定的に判定し、`Loopback` と `Lan` に対して `is_hub_publishable == false` を保証する。

### REQ-FIELD-002: `club-field` SSOT スキーマ（互換層なし）

| 系統 | Slot 名 | JSON 形 |
|---|---|---|
| Sound（4 パート） | `sound.guitar`, `sound.bass`, `sound.drums`, `sound.kbd` | `{"level": 0.0..1.0, "peak": 0.0..1.0, "muted": false, "voices": 4, "active": "Dublin"}` |
| Pulse | `.pulse` | `{"bpm": 124.0, "playing": true, "story_beat": 16.0}` |
| Vision | `vision.camera` | `{"rig": "wide" \| "stage" \| "crowd" \| "orbit"}` |
| Vision | `vision.light` | `{"ceiling": 2.2, "floor": 0.5, "blackout": false, "released": false}` |
| Cue | `.cue` | `{"seq": <単調増加 u64>, "kind": "drop" \| "build" \| "break" \| "pulse", "label": "lnx"}` |

### REQ-FIELD-003: 直交ハーネス Node Flow リモコン窓

- `Lnx Create` の `FieldCockpitView` は左列の **Sound 4 ノード** と **Vision 2 ノード** から中央ダクトの 6 本の直交円弧ハーネスを経て右列の **`club-field` SSOT ノード** へ合流する構造を描き、Quick Cue・パート Mute・Camera リグ切替・照明 Blackout/Auto をワンタップで `Set` できる。

## Status log

- 2026-12-20: 初版作成（`mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`）。
- 2026-12-22: Field 名の正本を `club-field`（`presence.List` 自動追従、例 `#hq`）、ロビー・招待を `Chronista Hub` に一本化し、`Lnx` からミニ Hub 的なターゲットスイッチャー/独自招待計画を撤去（`mem_1CiGQ2N7oEWaxU7eZrnL54`）。
