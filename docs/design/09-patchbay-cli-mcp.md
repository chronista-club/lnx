# 09. LNX パッチベイ CLI / MCP (`crates/lnx-cli`) の設計

> **Status**: Active
> **Related**: spec 07 (`docs/spec/07-patchbay-cli-mcp.md`), design 02 (`docs/design/02-architecture.md`), design 07 (`docs/design/07-plug-identify-and-rack.md`), `mem_1CiN6wRQPuUo5ZvpdtYmCa`
> **対象**: `crates/lnx-cli/src/{lib,patchbay,mcp,main}.rs`, `crates/lnx-server/src/gear/runtime.rs`

## Abstract

spec 07 を実装する。新規クレート **`crates/lnx-cli`**（バイナリ名 `lnx`）を追加し、既存の `lnx-client` 経由でローカル常駐 `lnx-server` の `gear` チャネルに接続してパッチベイグラフの一発取得（`kdl` / `drawio` / `json`）と結線操作を行う。`lnx mcp` サブコマンドで `rmcp`（stdio transport）による MCP サーバを起動する。

## Architecture

```mermaid
flowchart LR
    Human["人間 / Script\n(lnx graph / connect / disconnect / profile)"] --> CLI["crates/lnx-cli\n(バイナリ: lnx)"]
    Agent["AI Agent\n(Claude / Antigravity / VP)"] <-->|"MCP stdio (rmcp)"| CLI
    CLI --> Pure["patchbay 純粋層\nSnapshot → PatchbayGraph\n→ KDL / Draw.io XML / JSON"]
    CLI <-->|"lnx-client (QUIC + TLS pin)\nendpoint.json 自動解決"| Server["lnx-server\n(gear channel)"]
```

### 1. 純粋グラフモデル（`crates/lnx-cli/src/patchbay.rs`、I/O なし）

- `PatchbayGraph::from_snapshot(snapshot: &Snapshot, connected_only: bool) -> PatchbayGraph`
  - **Gear 並び順**: `snapshot.rack.order` を優先し、残りを `gear_id` 昇順で決定論的に整列する。`connected_only` 時は `present == true` の機材のみ残す。
  - **App 一覧**: `snapshot.clients` に加え、Gear の `assignment.client_id` や `releasing_to` に現れる未登録クライアント ID も欠落しないよう補完する（`connected_only` 時は `connected == true` または表示中の Edge の宛先になっている App を残す）。
  - **Edge 生成**:
    - `gear.state.assignment.client_id` が `Some(cid)` のとき `PatchbayEdge { from: gear_id, to: cid, state }` を生成する。
    - `state` は `Phase::Active => Active`、`Phase::Releasing => Releasing`、それ以外（`Waiting` / `Off` / `Error` で割当あり）は `Waiting` とする。
- **KDL レンダラ（`render_kdl`）**:
  - 文字列は常に KDL v2 準拠でエスケープし（Unicode 改行 U+2028/U+2029・Bidi 制御文字・BOM 含む）、`club_kdl::Document::parse` で往復検証できる出力を生成する。
- **Draw.io レンダラ（`render_drawio`）**:
  - 決定論的な 2 列レイアウト（左列 `x=40`, 幅 `260`, 高さ `54`, 間隔 `16` / 右列 `x=540`, 幅 `230`, 高さ `54`, 間隔 `16`）。
  - 背景ダークテーマ（`#0F172A`）に映えるカラー設計（Gear 接続中: `#1E293B` 実線枠・未接続: 破線枠、App 接続中: `#052E16` 塗り＋`#22C55E` 枠、Edge: `active` `#22C55E` 太実線 / `waiting` `#F59E0B` 破線 / `releasing` `#F97316` 点線、`edgeStyle=orthogonalEdgeStyle;rounded=1`）。
  - XML 属性・値は専用エスケープ関数を通して特殊文字をエスケープし、XML 1.0 禁止文字（U+FFFE/U+FFFF 等）を除去する。

### 2. 観察・管理クライアントの隔離（`is_observer_only_client`）

- `crates/lnx-server/src/gear/runtime.rs` の `is_observer_only_client` に `"lnx-cli"` / `"lnx-mcp"` および `"lnx-cli:"` / `"lnx-mcp:"` 接頭辞を追加し、`Runtime::hello` で observer の場合は `client_names` 登録だけでなく `saved.initialized_clients` への追記・初期有効化分岐全体もスキップする。
- さらに CLI / MCP は 1 コマンドごとに `Client::load_default_endpoint`（または `Client::load_endpoint`）→ `Client::connect` → 要求 → `client.close().await` を確実に実行してセッションを残さない。

### 3. `rmcp` MCP サーバ（`crates/lnx-cli/src/mcp.rs`）

- `rmcp` の `#[tool_router]` + `#[tool_handler]` + `rmcp::transport::stdio()` で 4 ツールを公開する：
  - `patchbay_graph`: `format` (`"kdl"` 既定 / `"drawio"` / `"json"`), `connected_only` (`false` 既定)
  - `patchbay_connect`: `gear_id`, `client_id`, `takeover` (`false` 既定), `format` (`"kdl"` 既定)
  - `patchbay_disconnect`: `gear_id`, `format` (`"kdl"` 既定)
  - `patchbay_profile`: `action` (`"list" | "use" | "save" | "delete"`), `name` (optional), `format` (`"kdl"` 既定)
- エラー契約: 入力起因エラー（未知 `gear_id`、takeover 必須競合、必須引数欠落、不正な `action`/`format`）は `OpError::InvalidInput` → `McpError::invalid_params`、通信・サーバ障害は `OpError::Internal` → `McpError::internal_error(format!("{err:#}"))` として CLI と同等の原因詳細を返す。
- MCP 実行時は接続をコマンドごとに張って即閉じるため、`lnx-server` 再起動（`app:swap`）を跨いでも MCP サーバを再起動せずに最新の `endpoint.json` へ自動追従する。

## Implementation Notes & やってはいけない

- **やってはいけない 1: MCP (`lnx mcp`) の stdout にログを書かない**
  - stdio MCP は stdout が JSON-RPC フレーム専用。ログは必ず `stderr` に出す。
- **やってはいけない 2: `AssignGear` の `expected_revision` を `0` 固定にしない**
  - 必ず直前の `Snapshot` から対象 Gear の `state.assignment.revision` を読んで渡す。対象 Gear が存在しない場合は明確なエラーを返す。
- **やってはいけない 3: `lnx-cli` の `client_id` を通常アプリとして永続化しない**
  - `lnx-server` 側で `is_observer_only_client` に登録し、パッチベイの `apps` ノードに `lnx-cli` 自身が混ざるのを防ぐ。

## Status log

- 2026-12-26: 初版作成・実装・Santa 敵対的レビュー通過に伴い Active 昇格（`mem_1CiN6wRQPuUo5ZvpdtYmCa`）。
