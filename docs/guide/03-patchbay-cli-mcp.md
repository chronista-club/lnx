# 03. LNX パッチベイ CLI / MCP の使い方

## Overview

`lnx` コマンドを使うと、ターミナルや AI エージェント（MCP）から **`lnx-server` のパッチベイ結線（Gear ⇄ App）を一発でグラフ取得（KDL / Draw.io）し、LNX 主導で結線・切替・解除** できます。

## Prerequisites

- ローカルで最新版の `lnx-server`（`Lnx Create.app` 常駐）が起動しており、`endpoint.json` が生成されていること。
  - **重要**: `mise run cli:install` は `lnx` CLI のみを更新します。observer 隔離（`lnx-cli:*` / `lnx-mcp:*` をアプリ一覧・永続設定に残さない仕組み）を有効にするため、初回導入時は必ず常駐 `Lnx Create.app` / `lnx-server` も更新（`mise run app:swap`）してください。旧版サーバに接続すると、コマンド実行のたびに `LNX CLI` がアプリ一覧へ残留します。
- バイナリ導入: `mise run cli:install`（`~/.local/bin/lnx` に配置）

## Usage

### 1. パッチベイのグラフを一発取得する

```bash
# KDL（情報のみ・既定）
lnx graph

# 接続中の機材・アプリだけに絞る（接続中機材に割当済みの offline アプリは参照整合性のため保持）
lnx graph --connected-only

# Draw.io 図を一発生成してファイルへ保存
lnx graph --format drawio -o patchbay.drawio

# JSON 出力
lnx graph --format json
```

### 2. LNX 主導で結線・切替・解除する

```bash
# 空いている機材をアプリへ結線
lnx connect fgdp ladyland

# 別アプリに割当済みの機材を強制引き継ぎ（Quiesce → Lease 切替）
lnx connect lpd8 mf-studio --takeover

# 結線解除（Off）
lnx disconnect fgdp
```

### 3. Rack Profile（編成プリセット）の操作

```bash
lnx profile list
lnx profile list --format json
lnx profile save Studio
lnx profile use Studio    # 既存割当をプロファイル定義で一括強制切替（takeover 確認なし）
lnx profile delete Studio
```

### 4. MCP サーバとして接続する（`lnx mcp`）

MCP クライアント設定にコマンド `lnx`・引数 `["mcp"]` を登録すると、以下の 4 ツールが利用できます：

- `patchbay_graph`（`format`: `"kdl"` | `"drawio"` | `"json"`, `connected_only`）
- `patchbay_connect`（`gear_id`, `client_id`, `takeover`）
- `patchbay_disconnect`（`gear_id`）
- `patchbay_profile`（`action`: `"list"` | `"use"` | `"save"` | `"delete"`, `name`）

## Troubleshooting

- `endpoint.json` が見つからない場合: `Lnx Create`（または `lnx-server`）を起動してください。別パスのサーバへ繋ぐ場合は `LNX_ENDPOINT_PATH=/path/to/endpoint.json` を指定できます。
- 別のアプリに割当済みで `connect` が拒否された場合: 意図的な引き継ぎなら `--takeover`（MCP では `takeover: true`）を付けて再実行してください。
