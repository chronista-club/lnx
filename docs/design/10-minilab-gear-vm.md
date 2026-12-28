# 10. Arturia MiniLab mkII Gear VM (`crates/lnx-gear/src/minilab.rs`) の設計

> **Status**: Active
> **Related**: spec 08 (`docs/spec/08-minilab-gear-vm.md`), design 03 (`docs/design/03-gear-and-desk.md`), `mem_1CiU2EBX8fuNAidHsNn31x`
> **対象**: `crates/lnx-gear/src/{lib,gear_profile,minilab}.rs`, `formal/lean/{MiniLabCore.lean,check.ts}`, `formal/quint/{minilab_vm.qnt,check.ts}`

## Abstract

spec 08 を `crates/lnx-gear` の純粋計算層として実装する。`crates/lnx-gear/Cargo.toml` の依存を一切増やさず（`club-kdl`, `serde`, `serde_json`, `sha1`, `thiserror` のみ）、`aarch64-apple-visionos` `-Z build-std` を含む任意ターゲットから直接リンク可能な純粋境界を維持する。

## Architecture

- **`Rgb` / `Rgb8` 統一**:
  - `crates/lnx-gear/src/gear_profile.rs` の `Rgb` に `Default, Hash, Serialize, Deserialize` と `Rgb::OFF` を追加し、`minilab.rs` で `pub type Rgb8 = crate::Rgb;` として再公開する。これにより下流クレート（`dark-night/crates/night-core` 等）は `pub use lnx_gear::minilab::*;` で型変換ラッパ無しに差し替えできる。
- **状態機械（`MiniLabVm`）**:
  - Factory Memory 8 既定（FW `2.1.1` 実機プローブ確定値: Enc 1 / 9 = Relative #1、Bank 1 = ch 10 Note 36..43、Bank 2 = Switched CC 22..29）で初期化。
  - `active_notes: [[bool; 128]; 16]` と `pitch_bend_active: bool` を保持し、`quiesce()` / `reset_session()` / `CMD_MEMORY_RECALL (0x05)` で `drain_active_notes` が `KeyOff` と `PitchBend { bipolar: 0.0 }` を確実に排出する。
  - `active_notes_bitmap()` は全 16 チャンネルを OR 集約した 128-bit ビットマップ（16 bytes）を返す。
- **形式検証（Lean 4 + Quint）**:
  - `formal/lean/check.ts`: `LnxCore.lean`（27 定理）＋ `MiniLabCore.lean`（17 定理）の計 44 定理を 18 禁止構文 default-deny プリフライト + `lean -DwarningAsError=true` + 全定理空公理で検証。
  - `formal/quint/check.ts`: `gear_handoff.qnt` ＋ `minilab_vm.qnt` を `@informalsystems/quint@0.33.1` で検証。

## Implementation Notes & やってはいけない

- **やってはいけない 1: `crates/lnx-gear/Cargo.toml` に OS / Tokio / ネットワーク / CoreMIDI 依存を足さない**
  - `visionOS` `-Z build-std` の純粋境界を破壊する。
- **やってはいけない 2: MiniLab の不揮発メモリ（`0x01..=0x08` / SAVE `0x06`）へ書き込む SysEx を生成しない**
  - Working Memory (`0x00`) の非破壊 GET (`0x01`) と揮発 LED SET (`0x02`, `param = 0x10`) のみに限定する。

## Status log

- 2026-12-28: `dark-night` からの昇格に伴い作成・Active 化（`mem_1CiU2EBX8fuNAidHsNn31x`）。
