# 07. LNX 主導パッチベイ結線 CLI / MCP ＋ グラフ一発取得

> **Status**: Active
> **Related**: spec 01 (`docs/spec/01-core-concept.md`), spec 02 (`docs/spec/02-creare.md`), spec 05 (`docs/spec/05-plug-identify-and-rack.md`), design 09 (`docs/design/09-patchbay-cli-mcp.md`), `mem_1CiN6wRQPuUo5ZvpdtYmCa`
> **対象**: `crates/lnx-cli/`

## Abstract

`lnx-server` が管理する物理機材（Gear）と接続クライアントアプリ（`ladyland` / `vp` / `creo-inspector` / `dark-night` / `mf-studio` 等）の結線状態を、外部から **CLI（`lnx`）** および **stdio MCP サーバ（`lnx mcp`）** で一発取得・操作できるようにする。グラフ出力は **KDL（情報のみの正本）** と **Draw.io XML（図で一望できるレイアウト済み配線図）** の 2 軸を主軸とする。

## Motivation

- アプリ側からの Lease 要求だけでなく、人間（ターミナル）や AI エージェント（MCP）が **LNX 主導で「どの機材をどのアプリへ繋ぐか」を指名結線・切替・解除** できる口が必要である（2026-12-25 mako 裁定 `mem_1CiN6wRQPuUo5ZvpdtYmCa`）。
- 現在の配線全体像を把握する際、個別の機材・アプリ一覧を何度も叩くのではなく、**1 回の呼び出しでパッチベイのグラフ（KDL 情報 または Draw.io 図）を一発取得** できると、デバッグ・スタジオ編成確認・AI による自律配線が飛躍的に速くなる。

## Scope

### In（案 A: Gear ⇄ App パッチベイ）

- 単一バイナリ **`lnx`**（`crates/lnx-cli`）の新設と、`lnx mcp`（`rmcp` stdio MCP サーバ）の内蔵
- パッチベイ・グラフの一発取得（`lnx graph` / MCP `patchbay_graph`）：
  - 主軸出力: **`kdl`**（情報のみ・KDL v2 準拠）および **`drawio`**（Draw.io `mxfile` XML、左列 Gears ──直交エッジ──▶ 右列 Apps）
  - 補助出力: **`json`**
  - `--connected-only` / `connected_only` による接続中機材・アプリ絞り込み
- LNX 主導の指名結線操作：
  - 結線（`lnx connect <gear> <app> [--takeover]` / MCP `patchbay_connect`）
  - 解除（`lnx disconnect <gear>` / MCP `patchbay_disconnect`）
  - Rack Profile 管理（`lnx profile list|use|save|delete` / MCP `patchbay_profile`）
- `endpoint.json` 自動解決（`LNX_ENDPOINT_PATH` → App Group / 標準パス）によるローカル常駐 `lnx-server` への安全な TLS ピンニング接続

### Out

- `club-field`（`#hq`）のストリーム合流エッジを同一グラフに含める拡張（案 B・後続検討）
- `lnx-server` 側の新規 RPC 追加（既存の `gear` チャネル `Snapshot` / `AssignGear` / `*RackProfile` のみで完結させる）

## Requirements

### REQ-PATCHBAY-001: グラフ一発取得（KDL & Draw.io）

- **KDL 出力**は `club-kdl`（KDL v2）で無エラーでパースできる正しい構文であり、現在の `profile`、`gears`（`id`, `title`, `kind`, `present`, `phase`, `owner`, `releasing_to`）、`apps`（`id`, `name`, `connected`）、`edges`（`from`, `to`, `state`）を含む。Unicode 改行（U+2028/U+2029）や Bidi 制御文字・BOM 等のリテラル禁止文字は安全にエスケープする。
- **Draw.io 出力**は有効な `<mxfile>` XML 1.0 であり、左列に Gears、右列に Apps を重なりなく配置し、結線状態（`active`: 緑実線、`waiting`: 黄破線、`releasing`: 橙点線 — handoff 中は `assignment.client_id` が移行先へ切り替わっているため、橙点線は移行先アプリを指す）を直交エッジ（`orthogonalEdgeStyle`）で結ぶ。XML 特殊文字（`&`, `<`, `>`, `"`, `'`）のエスケープと XML 1.0 禁止文字（U+FFFE / U+FFFF / 制御文字）の除去を行う。
- `--connected-only` / `connected_only: true` 時は `present == true` の機材のみを残し、アプリは `connected == true` のものに加えて、表示中の機材からエッジが張られている offline アプリも参照整合性のため保持する。

### REQ-PATCHBAY-002: LNX 主導の指名結線・解除・プロファイル切替

- `connect` は対象 Gear の最新 `assignment.revision` を取得して `AssignGear` を送信する。別アプリに割当済みかつ `takeover == false` の場合は暗黙上書きせず、既存オーナー名を明示したエラーを返す。
- `disconnect` は `client_id: None` で `AssignGear` を送信して割当解除する（安全に `takeover: true` で現在の割当を外す）。
- `profile use` はサーバ側の Rack Profile 一括適用を呼び出し、プロファイル定義に従って既存割当を強制的に引き継ぐ（`connect` のような確認ガードは挟まない）。
- すべての操作は操作後の最新パッチベイグラフ（既定 `kdl`）を返す。

### REQ-PATCHBAY-003: 観察・操作クライアントの汚染防止

- `lnx` CLI / MCP が `lnx-server` の `gear` チャネルへ接続する際の `client_id`（`lnx-cli:*` / `lnx-mcp:*`）は、観察・管理専用クライアントとして扱い、通常の演奏アプリ一覧（`apps`）および永続設定（`client_names` / `initialized_clients`）に自分自身を誤って残留させない。

## Status log

- 2026-12-26: 初版作成（Draft、`mem_1CiN6wRQPuUo5ZvpdtYmCa`）。
