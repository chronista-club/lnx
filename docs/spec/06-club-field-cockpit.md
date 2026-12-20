# 06. `club-field` SSOT コックピット統合 — 4 段階アドレス・Sound 4 ステム × Vision 直交合流

> **Status**: Active
> **Related**: spec 01 (`docs/spec/01-core-concept.md`), spec 02 (`docs/spec/02-creare.md`), design 08 (`docs/design/08-club-field-cockpit.md`), `mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`
> **対象**: `crates/lnx-server/src/field_hub.rs`, `crates/lnx-server/schemas/lnx.kdl`, `apps/ios/LnxCreare/Field/`, `apps/ios/LnxCreare/Screens/RemoteServerView.swift`

## Abstract

`club-field`（`unison::sync`）を場（Field）の唯一の SSOT（正本）と定め、`Ladyland` からの **Sound 4 パート（`Guitar / Bass / Drums / Kbd`）＋ `.pulse`** と、`DarkNight` からの **Vision（`Camera / Light`）** が同じ Field に合流するメンタルモデルへと直行統合する（旧 `ladyland.tracks` 等の互換層は置かない）。`Lnx`（`lnx-server` + Mac / iPad / iPhone の `Lnx Create`）は 4 段階アドレス境界（`#studio` / `@<host>.local#studio` / `@<owner>#<name>` / `@world#field`）、`:12730` QUIC 越しの `unison::sync` Slave 中継、および直交ハーネス配線による Field 合流コックピット（`watch` + `Set` + 常駐起動制御）を担う。

## Motivation

- 個別トラック（36〜64 本）をそのまま Field や配線図に流すと配線が飽和し、バンド全体の呼吸が見えなくなる。Field（SSOT）が共有すべき音の粒度を **`Guitar / Bass / Drums / Kbd` の 4 パート**、空間の粒度を **`Camera / Light` の 2 要素** に絞ることで、`Ladyland` Compose と `Lnx Create` の両方で 6 本だけの明快な直交ハーネス合流図が成立する。
- `club-field` 正本は `[::1]:7879`（loopback）で待ち受けるため、ペアリング済みの `lnx-server`（`:12730`）が `unison::sync` Slave を中継することで、iPad / iPhone からも追加ペアリング無しに同じ SSOT を覗き・介入（`.cue` / `vision.*` / `sound.*` の `Set`）できる。
- `@<owner>#<name>` のまま手元練習 Field を扱うと `Chronista Hub` へ誤公開される恐れがあるため、アドレス文法自体で 4 段階の公開境界を構造的に分離する。

## Scope

### In（Step 1）

- 4 段階 Field アドレス（`#studio` / `@<host>.local#studio` / `@<owner>#<name>` / `@world#field`）と Hub 漏洩防止ガード
- 旧 `"Ladyland Field"` / `ladyland.tracks` 等のレガシー表記・フォールバックの完全撤去（deprecate 期間なし）
- `club-field` SSOT スキーマ（`sound.{guitar,bass,drums,kbd}`, `.pulse`, `vision.{camera,light}`, `.cue`）の投影と `Set` 送出
- `lnx-server` の `field` QUIC channel（`GetState` / `SwitchTarget` / `SetSlot` / `ControlDaemon` + `FieldEvent`）とローカル `club-field` 常駐制御
- `Lnx Create`（Mac / iPad / iPhone 共通）の直交ハーネス Node Flow `FieldCockpitView`（左列: Sound 4 ノード + Vision 2 ノード ──中央ダクト 6pt 円弧ベンド直交配線──▶ 右列: `club-field` SSOT 合流ノード）

### Out（Step 2 / 別コンポーネント）

- `@<host>.local#studio` ゲスト QR トークン発行と Gear Rack 隔離認可（Step 2 で Quint 形式検証とともに実装）
- PCM 音声ストリーム配信および 3D / VJ 映像描画（`Ladyland` / `DarkNight` / `floor-burst` の責務）
- `Chronista Hub` 上のクラウド Field ロビー管理

## Requirements

### REQ-FIELD-001: 4 段階 Field アドレスと Hub 漏洩防止境界

| スコープ | アドレス形式 | 例 | Hub 公開可否 | 用途 |
|---|---|---|---|---|
| `loopback` | `#<name>` | `#studio` | 不可（`owner == ""`） | Mac 手元の loopback（`[::1]:7879`）専用 |
| `lan` | `@<host>.local#<name>` | `@mito-mba.local#studio` | 不可（`.` は Hub ハンドル正規表現 `^[a-z0-9][a-z0-9-]{0,30}$` 外） | スタジオ同一 LAN / Wi-Fi 招待専用 |
| `hub_shared` | `@<owner>#<name>` | `@mako#studio` | 可（`visibility = shared`） | Chronista Hub 経由の招待制共有 |
| `hub_public` | `@world#<name>` | `@world#field` | 可（予約ハンドル `world`、`visibility = public`） | Hub 公開ワールド Field |

### REQ-FIELD-002: `club-field` SSOT スキーマ（互換層なし）

| 系統 | Slot 名 | JSON 形 |
|---|---|---|
| Sound（4 パート） | `sound.guitar`, `sound.bass`, `sound.drums`, `sound.kbd` | `{"level": 0.0..1.0, "peak": 0.0..1.0, "muted": false, "voices": 4, "active": "Dublin"}` |
| Pulse | `.pulse` | `{"bpm": 124.0, "playing": true, "story_beat": 16.0}` |
| Vision | `vision.camera` | `{"rig": "wide" \| "stage" \| "crowd" \| "orbit"}` |
| Vision | `vision.light` | `{"ceiling": 2.2, "floor": 0.5, "blackout": false, "released": false}` |
| Cue | `.cue` | `{"seq": <単調増加 u64>, "kind": "drop" \| "build" \| "break" \| "pulse", "label": "lnx"}` |

### REQ-FIELD-003: `lnx-server` Slave 中継と直交ハーネス Node Flow UI

- `lnx-server` は `[::1]:7879` の `club-field` へ `unison::sync` Slave として自動入場し、`:12730` の `field` channel でスナップショット・差分イベント・`SetSlot`・`ControlDaemon` を提供する。
- `Lnx Create` の `FieldCockpitView` は左列の **Sound（`Guitar / Bass / Drums / Kbd`）** と **Vision（`Camera / Light`）** の 6 ノードから、中央ダクトの直交ハーネス配線（水平引き出し → 6pt 円弧ベンド → 平行垂直レーン → 円弧 → 水平挿入）を経て右列の **`club-field` SSOT ノード** へ信号が集まる構造を描画し、Quick Cue・Camera リグ切替・照明 Blackout/Release・ターゲット切替をその場で操作できる。

## Status log

- 2026-12-20: 初版作成。`club-field` SSOT スキーマ（`sound.{guitar,bass,drums,kbd}` + `vision.{camera,light}`）と直交ハーネス Node Flow UI へ直行（`mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`）。
