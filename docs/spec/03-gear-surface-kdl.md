# 03. Gear Surface KDL & Luau スクリプト仕様 — 機材操作 UI と双方向同期の横展開フォーマット

> **Status**: Active（Status log 参照）
> **Related**: [spec 01](01-core-concept.md)（道具・楽器との自然な対話）、[spec 02](02-creare.md)（macOS / iOS 統一 UI）、[design 02](../design/02-architecture.md)（Signal Hub + Routing）、[design 05](../design/05-voice-ble-gear-console.md)（Voice & Surface Console 実装設計）、`mem_1ChvHW1ooNUMqGpvidBHGQ`
> **対象**: `crates/lnx-surface/`, `crates/lnx-server/src/console.rs`, `apps/ios/LnxCreare/Console/`

## Abstract

ZOOM LiveTrak L6max をはじめとする各種 Gear 専用のタッチ操作 UI・MIDI 双方向マッピング・および `@Generable` 音声 Agent 向けパラメータ意味情報を、アプリのネイティブ再ビルドなしに定義・横展開するための **KDL v2 Surface 仕様（`*.kdl`）** と **Luau スクリプト連携契約（`*.luau`）** を定める。

## Motivation

- 汎用的な「ショートカットパッド」は実際の演奏・ミキシング現場では使われにくい。実機のチャンネルストリップやセクション構造に即した**機材専用の操作 UI**があり、かつ **`lnx-server` を介して実機の現在値と画面表示が常時双方向に同期**して初めて日常の道具になる。
- 一方で機材ごとに SwiftUI 画面と Rust パーサーを個別実装すると横展開できない。
- そこで **宣言的な構造と制約は spec 付きの KDL（`club-kdl`）** で記述し、**非線形オーディオテーパーや複合 MIDI 変換などの動的振る舞いはサンドボックス化された Luau（`mlua`）から `kdl` モジュールを呼び出して合成**できるようにする。

## Scope

### In
- `surface` ルートノード・`strip`・`master`・`control` 各要素の KDL v2 文法と検証規則
- Luau サンドボックス内で利用できる `kdl.surface(text)` / `kdl.parse(text)` / `taper.*` API と、`encode` / `on_midi` フック契約
- 1 つの Surface 定義から **① タッチ操作 UI 描画**、**② 実機 MIDI との常時双方向同期**、**③ `@Generable` 音声 Agent の操作対象スキーマ** の 3 つを同時導出する契約

### Out
- 3D 筐体ジオメトリ定義（既存の `gear/<id>/gear.json` および `desk.kdl` [design 03] が担う）
- 任意のファイルシステム・ネットワーク I/O を Luau スクリプトへ開放すること（セキュリティ境界のため禁止）

## Requirements

### 1. KDL v2 Surface 文法（`club-kdl` 準拠）

```kdl
surface "l6max" title="ZOOM LiveTrak L6max" midi-channel=1 {
    strip 1 label="Ch 1" accent="#FF6E08" {
        control "track.1.volume" kind="fader" section="faders" label="Volume" unit="dB" min=-60.0 max=10.0 step=0.5 default=-6.0 cc=7 taper="l6_audio"
        control "track.1.mute" kind="toggle" section="faders" label="Mute" min=0.0 max=1.0 step=1.0 default=0.0 cc=20
        control "track.1.pan" kind="knob" section="eq_pan" label="Pan" min=-64.0 max=63.0 step=1.0 default=0.0 cc=28 taper="center_pan"
        control "track.1.eq_high" kind="knob" section="eq_pan" label="High" unit="dB" min=-12.0 max=12.0 step=0.5 default=0.0 cc=40 taper="center_eq"
        control "track.1.eq_mid" kind="knob" section="eq_pan" label="Mid" unit="dB" min=-12.0 max=12.0 step=0.5 default=0.0 cc=48 taper="center_eq"
        control "track.1.eq_low" kind="knob" section="eq_pan" label="Low" unit="dB" min=-12.0 max=12.0 step=0.5 default=0.0 cc=56 taper="center_eq"
        control "track.1.aux1" kind="knob" section="sends" label="AUX 1" unit="dB" min=-60.0 max=10.0 step=0.5 default=-60.0 cc=70 taper="l6_audio"
        control "track.1.aux2" kind="knob" section="sends" label="AUX 2" unit="dB" min=-60.0 max=10.0 step=0.5 default=-60.0 cc=76 taper="l6_audio"
        control "track.1.efx" kind="knob" section="sends" label="EFX" unit="dB" min=-60.0 max=10.0 step=0.5 default=-60.0 cc=84 taper="l6_audio"
    }
    master label="Master & Scene" {
        control "master.volume" kind="fader" section="faders" label="MASTER" unit="dB" min=-60.0 max=10.0 step=0.5 default=0.0 cc=14 taper="l6_audio" accent="#F43F5E"
        control "monitor.volume" kind="fader" section="faders" label="MONITOR" unit="dB" min=-60.0 max=10.0 step=0.5 default=-6.0 cc=15 taper="l6_audio" accent="#06B6D4"
        control "sub_out.volume" kind="fader" section="faders" label="SUB-OUT" unit="dB" min=-60.0 max=10.0 step=0.5 default=-6.0 cc=16 taper="l6_audio" accent="#10B981"
        control "scene" kind="selector" section="scenes" label="Scene" min=1.0 max=8.0 step=1.0 default=1.0 program-change=#true
        control "pad.1" kind="trigger" section="scenes" label="Pad 1" min=0.0 max=1.0 step=1.0 default=0.0 note=60
    }
}
```

### 2. Spec バリデーション不変条件（違反時はロード失敗として拒否）
1. `surface` の第1引数（`gear_id`）および `title` は非空文字列、`midi-channel` は `1..=16`。
2. 全 `control` の第1引数（`id`）は Surface 内で**一意**かつ非空文字列。
3. `kind` は `"fader" | "toggle" | "knob" | "selector" | "trigger"` のいずれか。
4. `min < max`、`step > 0.0`、かつ `default` は `[min, max]` の範囲内（`l6_audio` の完全絞り `-90.0 dB` は `CC 0` として許容）。
5. `cc` 指定時は `0..=127`、`note` 指定時は `0..=127`。
6. `taper` 指定時は `"linear" | "l6_audio" | "center_eq" | "center_pan"`（または Luau `encode` / `on_midi` によるカスタム処理）。

### 3. Luau × KDL 連携契約（`crates/lnx-surface`）

- **サンドボックス制限**: `lua.sandbox(true)`、メモリ上限 `4 MiB`、1 呼び出しあたり命令上限 `100,000`。
- **公開グローバルモジュール**:
  - `kdl.surface(kdl_text)` — 上記 Spec バリデーションを通して `SurfaceSpec` を検証し、Luau テーブルとして返す。違反時は行番号または項目名つきの Luau エラーを投げる。
  - `kdl.parse(kdl_text)` — 任意の KDL v2 文書を `{ { name, args = {...}, props = {...}, children = {...} }, ... }` の読み取り専用ツリーへ変換する。
  - `taper.l6_db_to_cc(db)` / `taper.l6_cc_to_db(cc)` / `taper.ramp_ccs(from_cc, to_cc, max_steps)` — `lnx-gear::l6max` の純粋計算を公開。
- **スクリプト戻り値**:
  - `surface`（必須）: `SurfaceSpec` テーブル（`kdl.surface(...)` の戻り値をそのまま、または Luau でチャンネル名やエイリアスを加工して返せる）。
  - `encode(control_id, next_value, prev_value, all_values)`（任意）: カスタム MIDI フレーム配列 `{{status, d1, d2}, ...}` を返す。`nil` を返した場合は Spec の `cc` / `program-change` / `note` と `taper` に従い標準エンコード（フェーダーはなめらかランプ付き）を行う。
  - `on_midi(bytes, all_values)`（任意）: 実機から受信した MIDI バイト列から `{ [control_id] = updated_value }` を返す。`nil` を返した場合は Spec の標準デコードで実機値を逆算して同期する。

## Status log

- 2026-12-12: `crates/lnx-surface`（`club-kdl` 0.17 + `mlua` 0.12 Luau サンドボックス + ホットリロード）と `builtin/l6max.{kdl,luau}`・`lnx-server` `console` チャネル・`GearSurfaceConsoleView` を実装し Active 昇格（`mem_1ChvHW1ooNUMqGpvidBHGQ`）。
