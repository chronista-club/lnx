# 08. Arturia MiniLab mkII 純粋 Gear VM（クッション①）

> **Status**: Active
> **Related**: spec 01 (`docs/spec/01-core-concept.md`), design 10 (`docs/design/10-minilab-gear-vm.md`), `mem_1CiU2EBX8fuNAidHsNn31x`（派生元: `mem_1CiTQercLpu5Vex4Qt4WcC`, `mem_1CiTW5x8kkWUp2iakRwvLG`, `mem_1CiTf3rTgYN4iLy6BPbxYm`）
> **対象**: `crates/lnx-gear/src/minilab.rs`, `crates/lnx-gear/src/gear_profile.rs`, `formal/lean/MiniLabCore.lean`, `formal/quint/minilab_vm.qnt`

## Abstract

Arturia MiniLab mkII（実機 FW `2.1.1` 検証済み）の MIDI 1.0 入力正規化・Working Memory 学習・16 パッド差分 LED 投影を、I/O ゼロの純粋状態機械（**クッション①: Gear VM**）として `crates/lnx-gear` に昇格・公開する。下流アプリ（`DarkNight` / `Ladyland` / visionOS `-Z build-std` ビルド含む）は OS・ネットワーク・CoreMIDI 依存を持ち込むことなく `lnx_gear::minilab` を直接利用できる。

## Scope

### In

- `lnx_gear::minilab` 公開 API:
  - 型: `GearControlEvent`, `MiniLabLedColor`, `MiniLabEncoderMode`, `MiniLabVm`, `Rgb8`（`= crate::Rgb`）
  - 純粋関数: `quantize_rgb_to_minilab`, `pad_control_id`, `encode_minilab_pad_led_sysex`, `encode_minilab_param_get_sysex`
  - 状態機械: `MiniLabVm::{new, build_working_memory_probe_sysex, reset_session, invalidate_led_shadow, take_reprobe_needed, sync_pad_leds, quiesce, active_notes_bitmap, decode_packet}`
- `lnx_gear::Rgb` への `Default`, `Hash`, `Serialize`, `Deserialize` と `Rgb::OFF` の追加
- Lean 4 空公理証明（`formal/lean/MiniLabCore.lean`, 17 定理）および Quint 状態機械モデル検査（`formal/quint/minilab_vm.qnt`, 6 モード × 7 シナリオ / 5 不変条件）

### Out

- アプリ固有の空間マッピング（クッション②: `SpaceControlPatch` 等）は各下流アプリ側の責務とする。
- OS MIDI I/O・ポート管理（`lnx-server` 側の責務）。

## Requirements

### REQ-MLAB-001: 不揮発 Flash 書き込み禁止 & 非破壊 Working Memory 学習

- `build_working_memory_probe_sysex` が生成するフレームはすべて Working Memory (`0x00`) への非破壊 GET (`cmd = 0x01`) のみであり、不揮発メモリ（`0x01..=0x08`）や SAVE (`cmd = 0x06`) を決して生成しない。
- `decode_packet` は Arturia Working Memory 応答（Split SysEx・MIDI リアルタイムバイト混入を含む）を解釈して Encoder CC / モード（Absolute / Relative #1〜#3）・Shift Encoder・Push・Mod・Pad（Note / Switched CC）を動的に学習する。

### REQ-MLAB-002: 7-bit SysEx 安全性・離散 8 色量子化・チャンネル厳密分離

- 16 パッド LED 投影は論理 `Rgb8` を暗転閾値 (`peak < 24` → `Off`) 付き整数演算で離散 8 色へ量子化し、12 バイトの有効な MIDI 1.0 SysEx（先頭 `0xF0`・末尾 `0xF7`・内部全バイト `< 128`）を差分のみ生成する。
- Bank 1 パッド（ch 10 Note 36..43）と 25 鍵盤（ch 1 低オクターブ Note 36..43）はチャンネルで厳密分離し、鍵盤演奏がパッドを誤発火しない。

### REQ-MLAB-003: メモリリコール・`Quiesce`・セッション再初期化時のクリーン解放

- 本体 `CMD_MEMORY_RECALL (0x05)`・`quiesce()`・`reset_session()` のいずれでも、保持中の全チャンネルノートに対する `KeyOff` と、非ゼロ `PitchBend` 保持中の `PitchBend { bipolar: 0.0 }` 復帰イベントを漏れなく排出し、ラッチ・LED shadow をクリーンに初期化する。

## Status log

- 2026-12-28: `dark-night` から `lnx-gear` へ昇格・Active 化（`mem_1CiU2EBX8fuNAidHsNn31x`）。
