# Gear Broker と 7bit/14bit 正規化・SysEx 安全性の構造法則（Lean 4）

`LnxCore.lean` は `crates/lnx-protocol`（`Broker` の排他 lease・リビジョン先行検査・二段階 handoff・Releasing 中の引き継ぎキャンセル・挿抜/切断時の Releasing 遷移・出力フェンス）および `crates/lnx-gear`（`maru` / ROTO の 14bit CC 結合・`maru::split14` の SysEx 7bit データバイト安全性・`keystage::disconnect_after` 13 バイト切断フレーム変換）を手書きでモデル化し、任意の入力について構造法則を証明します。

## 実行

Lean は `lean-toolchain` で **4.36.0** に固定しています。elan が利用可能な環境で実行します。外部 Lake パッケージは不要です。

```sh
bun formal/lean/check.ts
```

`check.ts` は `LnxCore.lean`（27 定理）と `MiniLabCore.lean`（17 定理）の計 **44 定理** に対し、18 禁止構文 default-deny プリフライト・`lean -DwarningAsError=true`・全 `#print axioms` 空公理（`does not depend on any axioms`）を一括検査します。`sorry`、追加の `axiom`、`Classical.choice`、`propext`、`Quot.sound` は証明に使いません。

## 証明している法則

### `lnx-protocol` — Broker 状態機械（排他 lease・二段階 handoff・出力フェンス）

| 定理 | 内容・Rust との対応 |
| --- | --- |
| `setEnabled_rejects_stale_revision` | `Broker::enable` / `Broker::disable`: `expected_revision` が現在の `assignment.revision` と異なれば、`PendingRelease` の有無にかかわらず必ず `AccessError::StaleRevision` で拒否する |
| `enable_rejected_while_pending` | `Broker::enable`: `PendingRelease`（`Phase::Releasing`）進行中は、revision が一致していても新規の `enable` を必ず `AccessError::Pending` で拒否する |
| `setEnabled_requires_takeover_for_foreign_owner` | `Broker::enable`: 他アプリが所有中の Gear に対する `takeover = false` の獲得要求は必ず `AccessError::Conflict` で拒否する |
| `takeover_enters_releasing_and_keeps_old_lease` | `Broker::enable`: 他アプリが active lease を持つ状態で `takeover = true` が来ると、即座に `Active` を奪わず `Phase::Releasing` に遷移し、`fromLease` を保持したまま解放待ちに入る |
| `disable_while_releasing_cancels_target` | `Broker::disable`: `Phase::Releasing` 中に引き継ぎ先オーナーが `disable` すると、旧 lease の解放待ちは維持したまま `releasing_to = None` にキャンセルされる |
| `releasing_rejects_all_outputs` | `Broker::authorize_output`: `Phase::Releasing` の間は旧所有者・新所有者ともに `SendMidi` / `Present` が必ず `AccessError::StaleLease` で拒否される |
| `non_active_rejects_output` | `Broker::authorize_output`: `Phase::Off` / `Waiting` / `Releasing` / `Error` のいずれでも出力は必ず拒否される |
| `authorizeOutput_ok_implies_active_and_matching_lease` | `Broker::authorize_output`: 出力が許可されるなら、必ず `Phase::Active` かつ `lease` の `session_id` と `token` が一致している |
| `quiesced_alone_stays_releasing` | `Broker::quiesced`: アプリ側 `Quiesced` 完了だけでは（物理 I/O の `drained` が未完の間は）`Phase::Releasing` に留まる |
| `drained_before_quiesced_returns_pending` | `Broker::drained`: アプリ側 `Quiesced` より先に `drained` が呼ばれると必ず `AccessError::Pending` で拒否される（`quiesced → drained` の単方向順序契約） |
| `markQuiesced_rejects_wrong_token` | `Broker::quiesced`: 引き継ぎ対象の `fromLease` と session または token が一致しない `Quiesced` は必ず `AccessError::StaleLease` で拒否される |
| `handoff_completion_issues_fresh_token` | `Broker::drained` + `Broker::activate`: `quiesced → drained` 完了時、新所有者のセッション（同一セッション再接続を含む）には必ず単調増加した新しい `nextToken + 1` が発行され `Phase::Active` に遷移する |
| `old_lease_rejected_after_handoff` | `Broker::authorize_output`: 新しい lease token へ遷移した後は、旧 token による遅延出力要求は必ず `AccessError::StaleLease` で拒否される |
| `unplug_with_lease_enters_releasing`, `disconnect_with_lease_enters_releasing_and_quiescent` | `Broker::set_present(false)` / `Broker::disconnect_session`: active lease がある状態で抜線・セッション切断が起きると、即座に lease を破棄せず `Phase::Releasing` に入ってドライバの `drained` を待つ |
| `absent_gear_never_holds_lease`, `disconnected_owner_never_holds_lease` | `Broker::activate`: `drained` 完了後、機器不在（`present = false`）または所有者セッション切断時は、必ず `lease = none` に落ちて `Waiting`（または `Off`）へ退避する |
| `active_implies_present_and_has_lease` | `Broker::activate`: 状態が `Phase::Active` ならば、必ず `present = true` かつ `lease ≠ none` である |

### `lnx-gear` — 7bit/14bit 正規化・`maru` SysEx 安全性・Keystage 13 バイト切断フレーム

| 定理 | 内容・Rust との対応 |
| --- | --- |
| `mask7_is_sysex_safe`, `mask7_never_f7` | `crates/lnx-gear/src/gear_profile.rs`: `& 0x7F` でマスクした任意のバイトは最上位ビットが 0 であり、SysEx 終端 `0xF7` やステータスバイトと決して衝突しない |
| `unpack14Hi_sysex_safe`, `unpack14Lo_sysex_safe` | `gear_profile::maru::split14`: 任意の 14bit 値から切り出した上位・下位バイトはともに常に SysEx データバイトとして安全（MSB = 0）かつ `0xF7` と等しくならない |
| `word14_roundtrip` | `MaruInput` / `RotoInput` / `MaruProfile`: 上位 7bit × 下位 7bit の 14bit 表現は 2 バイトへのエンコードとデコードで完全に往復する |
| `maru_consecutive_lo_preserves_hi` | `MaruInput::parse`: 上位 CC（CC 1 ノブ / CC 2 エンコーダ）が記憶された後、下位 CC（CC 33 / CC 34）が連続して届いても記憶された上位 7bit は破壊されず最新の 14bit 値を合成し続ける |
| `keystage_disconnect_after_is_disconnect_and_idempotent` | `keystage::disconnect_after` / `keystage::is_disconnect`: 13 バイトの Keystage 接続フレーム `[F0 42 (40|ch) 00 01 69 model 02 00 00 6F 01 F7]` に対し、`disconnect_after` は常に `is_disconnect == true` な切断フレーム（12 バイト目 `0x00`）を返し、`ch` と `model` を保持し、再適用すると `none` になる |

### `lnx-gear::minilab` (`MiniLabCore.lean`) — Arturia MiniLab mkII パッド LED 量子化・SysEx 安全性・Relative #1

| 定理 | 内容・Rust との対応 |
| --- | --- |
| `colorByte_lt_128`, `colorByte_injective` | `MiniLabLedColor::to_sysex_byte`: 離散 8 色の SysEx 色コードはすべて `< 128` かつ単射 |
| `padControlId_in_7bit_range`, `padControlId_injective` | `pad_control_id`: 16 パッド（Bank 1/2）の control ID は `0x70..=0x7F`（`< 128`）で単射 |
| `encodePadLedSysex_length`, `encodePadLedSysex_valid_midi_sysex`, `encodePadLedSysex_injective` | `encode_minilab_pad_led_sysex`: 12 バイト SysEx（先頭 `0xF0`・末尾 `0xF7`・内部全バイト `< 128`・単射） |
| `naiveRawBytePadSysex_violates_7bit` | 反例定理: 量子化せず 8-bit 値 (`255`) を流すと MIDI 1.0 7-bit SysEx 規約が破綻する |
| `quantize_dark_below_floor_is_off`, `quantize_surjective` | `quantize_rgb_to_minilab`: 暗転閾値 (`peak < 24` → `Off`) と 8 色パレットの全射性 |
| `decodeRelative1_center_is_zero`, `decodeRelative1_cw_ccw_ticks`, `applyRelativeStep_bounded`, `naiveAbsoluteMisread_causes_large_jump` | `MiniLabEncoderMode::Relative1`: 64 基準デコード・クランプ境界・Absolute 誤認による値飛び反例 |
