# 08. `club-field` SSOT コックピット統合と直交ハーネス Node Flow の設計

> **Status**: Active
> **Related**: spec 06 (`docs/spec/06-club-field-cockpit.md`), design 01 (`docs/design/01-lnx-server-link.md`), `mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`
> **対象**: `crates/lnx-server/src/field_hub.rs`, `crates/lnx-server/schemas/lnx.kdl`, `crates/lnx-server/src/serve.rs`, `apps/ios/LnxCreare/Field/`, `apps/ios/LnxCreare/Screens/RemoteServerView.swift`

## Abstract

spec 06 を実装する。`lnx-server` 内の **`FieldHub`** が `[::1]:7879` の `club-field`（SSOT Origin）へ `unison::sync::ConnectedSlave` として接続し、`:12730` の `field` QUIC channel で Mac / iPad / iPhone の `Lnx Create` と同期する。UI 側は純粋レイアウト＆直交配線ルータ **`FieldFlowLayoutMath`** によって、`Ladyland` の **Sound 4 パート（`Guitar / Bass / Drums / Kbd`）** と `DarkNight` の **Vision 2 要素（`Camera / Light`）** が中央ダクト（6 本の直交円弧ハーネス）を通って右列の **`club-field` SSOT ノード** に合流する画面を描く。

## Architecture

```mermaid
flowchart LR
    subgraph Sound["Ladyland · Sound (Left Top)"]
        G["sound.guitar (Guitar)"]
        B["sound.bass (Bass)"]
        D["sound.drums (Drums)"]
        K["sound.kbd (Kbd)"]
    end

    subgraph Vision["DarkNight · Vision (Left Bottom)"]
        C["vision.camera (Camera)"]
        L["vision.light (Light)"]
    end

    subgraph SSOT["club-field SSOT (Right Destination)"]
        F["#studio / @<host>.local#studio / @world#field\n(.pulse + .cue + unison::sync Origin)"]
    end

    G & B & D & K -->|"Orthogonal 6pt-arc duct"| F
    C & L -->|"Orthogonal 6pt-arc duct"| F
```

## Pure Orthogonal Node Flow Layout (`FieldFlowLayoutMath`)

`Ladyland` Compose（`FlowCableRouter`）と視覚規律を揃え、手動ドラッグ座標を持たない決定論的な純関数 `FieldFlowLayoutMath.compute(availableWidth:)` で全ノード矩形・入出力ポート・直交ケーブル座標を計算する：

1. **左列（6 ソースノード）**:
   - Sound セクション: `Guitar` (`sound.guitar`), `Bass` (`sound.bass`), `Drums` (`sound.drums`), `Kbd` (`sound.kbd`)
   - Vision セクション: `Camera` (`vision.camera`), `Light` (`vision.light`)
2. **右列（1 合流先 SSOT ノード）**:
   - `club-field` SSOT ノード（縦方向中央アンカー、左端に上流 Y 順で整列した 6 個の入力ポートを持つ — ねじれ交差ゼロ）
3. **中央ダクト（直交ハーネス配線）**:
   - 斜め線や自由 Bezier は一切使わず、`(outX, outY)` → `(laneX, outY)` → `(laneX, inY)` → `(inX, inY)` の 4 点直交折れ線を半径 `6pt` の円弧ベンドで結ぶ。
   - 下りケーブル（`outY <= inY`）と上りケーブル（`outY > inY`）で垂直レーン X 座標を `8pt` ピッチ（`lanePitch = 8.0`）で分離し、平行線分が重ならない幾何不変条件を単体テストで機械検証する。

## Implementation Notes & やってはいけない

- **やってはいけない 1: 旧 `ladyland.tracks` や旧トップレベル `camera` / `ceiling` / `floor` の互換フォールバックを混ぜない**
  - deprecate 期間なしの直行裁定（`mem_1CiCXQBCda1Bm4EcTt3V2a`）に従い、SSOT は `sound.{guitar,bass,drums,kbd}`, `.pulse`, `vision.{camera,light}`, `.cue` のみを正とする。
- **やってはいけない 2: `ProtocolClient` / `UnisonFieldBridge` を切断せずに破棄しない**
  - Rust の `connect_upstream_slave` 途中失敗時は必ず `client.disconnect().await` を呼び、Swift の `UnisonFieldBridge` は世代トークンと `onDisconnected` コールバックで `stop()` 競合や切断後の陳腐化表示を防ぐ。
- **やってはいけない 3: テストで実マシンの `[::1]:7879` や `launchd`（`club.chronista.field`）に触れない**
  - `FieldHub::in_memory()` は `[::1]:9` + `NoopFieldDaemonController` を使い、統合テストはエフェメラルポート上の `MiniFieldOrigin` で検証する。
- **やってはいけない 4: `.cue` 送出時に固定 `seq` や範囲検査なし `Int(d)` / `UInt64(d)` を使わない**
  - `.cue.seq` は常に `max(latestCueSeq, localFloor) + 1` で単調増加させ、JSON 数値変換は `Int64(exactly:)` / `Int(exactly:)` / `UInt64(exactly:)` を使う。

## Status log

- 2026-12-20: SSOT 8 slot スキーマと `FieldFlowLayoutMath` 直交ハーネス Node Flow 設計へ更新（`mem_1CiBoJfWAz2HpqqSsT4zsL`, `mem_1CiCXQBCda1Bm4EcTt3V2a`）。
