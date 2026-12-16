# 05. Plug & Identify（型番自動認識）と統一 Rack・全アプリ横断ルーティング仕様

> **Status**: Active（Status log 参照）
> **Related**: [spec 01](01-core-concept.md)（プラグアンドクリエイト）、[spec 03](03-gear-surface-kdl.md)（Gear Surface KDL）、[spec 04](04-vp-rpeek-plugin.md)（VP R-Peek Plugin）、[design 07](../design/07-plug-identify-and-rack.md)（実装設計）、`mem_1Ci5zR44QVXb8J6hKFCdhD`
> **対象**: `crates/lnx-gear/`, `crates/lnx-protocol/`, `crates/lnx-server/`, `crates/lnx-vp-plugin/`, `clients/swift/`, `apps/ios/`, `scripts/chains/`, `tasks/app/swap`

## Abstract

USB / MIDI 機材を接続した瞬間にメーカー名・正確な型番（例: `Yamaha FGDP-50`、`KORG Keystage 61`）・主種別（`kind`）・機能タグ（`capabilities`）まで自動認識して自分の機材台帳へ自動エントリし、旧 `Desk`（物理 mm 座標の机配置）を廃止して Mac / iOS `Lnx Create` と Vantage Point `R-Peek` で共通の **縦積みスロット型 `Rack`（`rack.kdl`）** および **全アプリ横断ルーティング（履歴削除つき）** に統一する。

## Motivation

- 従来のポート名部分一致では、USB 名が `"Finger Drum Pad"` としか返らない `Yamaha FGDP-50` や `"Keystage"` としか返らない `KORG Keystage 61` の型番を特定できず、`generic:...` に分裂していた。また固定 11 機種を起動時に全投入していたため、未所有の機材が常時「未接続」としてノイズになっていた。
- 物理 mm 座標で配置する `Desk`（`desk.kdl`）は、新しく挿した機材をその場でマウントしたり、340〜380px 幅の VP `R-Peek` や iPhone 縦画面と UI 構造を揃えたりするのに不向きだった。
- VP 側でも「VP 用 Luau スクリプトを持つ 4 機種しかスイッチが反応しない」制限があり、本来 `lnx` が担う「どのアプリがどの Gear を使うか」を横断操作できなかった。

## Scope

### In
- KDL v2 単一正本カタログ（`catalog.kdl`）＋ CoreMIDI `USBVendorProduct`（`VID:PID`）＋ 初回未 Lease 時の Identity SysEx / MIDI 2.0 MIDI-CI（Discovery & `DeviceInfo`）による二段型番自動認識
- 主種別 `kind` と機能タグ `capabilities`（`keys`, `pads`, `faders`, `knobs`, `display`, `motorized`, `audio`）の自動付与とユーザー上書き編集
- 個体識別（1 台時は正規 ID でポート移動に追従、同型機 2 台以上同時接続時は `SerialNumber` / `USBLocationID` / `MUID` で `<id>#2` 分離）
- Plug & Entry 自動台帳（接続された機材のみ自動エントリ、不要機材の削除、過去 `generic:finger drum pad` 等の自動統合）
- 2 段構成の統一 `Rack`（上段 Main Rack：`1U` モジュール帯 → `2U〜4U` インライン展開、下段折りたたみ Offline Bay）と `rack.kdl` プロファイル保存・切替
- 全アプリ横断ルーティング（`Off` / 現在接続中アプリ / 削除アイコン付きの過去接続アプリ履歴）
- R-Peek Chains 対応の `app:swap` chain（`.vp.kdl` + `scripts/chains/app-swap.luau` + `tasks/app/swap`）

### Out
- UMP（MIDI 2.0 16bit Velocity / 32bit CC）の演奏パケット中継パイプライン刷新（別ステップ）
- `gear/<id>/*.blend` 3D モデル資産の削除（将来の 3D フェイスプレート・XR 用に保持）

## Requirements

### REQ-RACK-001: 二段の型番・種別自動認識と複数台分離
1. **Stage 1（同期・非侵襲）**: CoreMIDI `MIDIDevice` の `USBVendorProduct`（`(vid << 16) | pid`）・`manufacturer`・`model`・`name`・`SerialNumber` を `catalog.kdl` および USB ベンダー辞書に照合し、`maker`・`model`・`kind`・`capabilities`・`asset_id` を導出する。カタログ未登録の未知機材も名前とベンダーから種別・機能タグを自動推定し、1 級の Gear エントリとして生成する。
2. **Stage 2（初回未 Lease 時 1 ショット SysEx / MIDI-CI プローブ）**: 物理接続された機材が `Phase::Off`（どのアプリも排他 Lease していない）である初回検出時に限り、Universal Identity Request（`F0 7E 7F 06 01 F7`）と MIDI-CI Discovery（`F0 7E 7F 0D 70 ... F7`）および Property Exchange `DeviceInfo` GET を 1 回送出し、応答があれば型番（例: Keystage Member `0x01` → `Keystage 49` / `0x09` → `Keystage 61`、MIDI-CI `DeviceInfo.model` 等）・ファームウェア版・MUID でエントリを精緻化する。排他 Lease 使用中のポートには一切送信しない。
3. **複数台分離**: 同一正規 ID に解決される物理デバイスが同時に 2 台以上存在する場合、エラー停止せず `SerialNumber` → `MUID` → `USBLocationID` の安定順で 1 台目を `<id>`、2 台目以降を `<id>#2`, `<id>#3` として独立稼働させる。

### REQ-RACK-002: Plug & Entry 台帳と全アプリ横断ルーティング
1. 台帳には「一度でも物理接続された機材（またはアクティブな `rack.kdl` プロファイルに含まれる機材）」のみを保持する。ケーブルを抜いた機材は削除されるまで台帳に残り、UI から明示的に削除（`ForgetGear`）できる。
2. 各機材の割り当て先（`AssignGear`）は、`Off`（Surface 対応機は共有双方向同期）・現在起動して接続中のアプリ・過去に接続履歴のあるアプリ（予約割り当て）から任意のアプリへ直接切り替えられる。なお `AssignGear` / `ForgetGear` / `ForgetClient` / `SelectRackProfile` 等の制御プレーン RPC は、同一ユーザーの `endpoint.json`（`0600` 権限の `auth_token`）を持つローカル認証済みクライアント（`Lnx Create` や `Vantage Point` 等）からのクロスアプリ操作として許可され、Active lease を奪う場合は必ず `takeover: true` と二段階 `Releasing` ハンドオフを経由する。
3. 接続アプリ台帳は `client_id` と `display_name` および現在接続中フラグを持ち、未接続の過去アプリ履歴は UI の削除アクション（`ForgetClient`）で消去できる。

### REQ-RACK-003: 統一 Rack UI と `rack.kdl` プロファイル
1. Mac / iOS `Lnx Create` および VP `R-Peek` は共通の縦積み `Rack` 構造を持つ：
   - **上段（Main Rack）**: 物理接続中の機材をプロファイルの並び順で表示する。各段は `1U` コンパクト帯（接続 LED・メーカー＆型番・種別/機能バッジ・MIDI アクティビティ・現在の割当先）を持ち、展開すると `2U〜4U` のインラインパネル（アプリ割当変更＆過去アプリ履歴削除・L6max 等の Surface 操作卓・ROTO Setup・MIDI モニター・型番/種別編集・機材削除）が開く。
   - **下段（Offline Bay）**: 未接続の登録済み機材を折りたたみ可能な控えセクションにまとめ、予約割当や削除を行える。
2. `rack.kdl` は「プロファイル名ごとの機材並び順＋アプリ割り当てマップ」を保持し、`Default`（ライブ）に加えて `Home` / `Studio` / `Live` 等のプロファイルを保存・一括適用できる。

## Status log

- 2026-12-17: 初版作成・実装・全テストおよび実機 `app:swap` 検証に伴い Active 昇格（`mem_1Ci5zR44QVXb8J6hKFCdhD`）。
