# lnx のドキュメント

**spec**（What & Why）/ **design**（How）/ **guide**（Usage）の 3 層。番号で呼ぶ（「spec 01」「design 02」）。
古いものは消さず [archive](archive/README.md) に Deprecated で残す。

| 層 | 答える問い | 読み手 |
|---|---|---|
| spec | 何を、なぜ | 決める人、後から経緯を知りたい人 |
| design | どう作るか | 実装する人、変更する人 |
| guide | どう使うか | 使う人 |

## spec — 何を、なぜ

| 番号 | 文書 | Status | 一行 |
|---|---|---|---|
| 01 | [lnx の本質 — すべての人のための creare](spec/01-core-concept.md) | Active | lnx（リンクス）＝機器と場をつなぐもの、名前と表記（画面と文書は小文字の lnx、識別子は変えない）、3 本柱、場の同期 |
| 02 | [lnx creare — ヴィジョンクリエイティブツールの入り口](spec/02-creare.md) | Draft | "Open and Create"、役割と原則、macOS / iOS 統一 UI 方針 |
| 03 | [Gear Surface KDL & Luau スクリプト仕様](spec/03-gear-surface-kdl.md) | Active | 機材操作 UI と双方向同期の横展開フォーマット（KDL & Luau） |
| 04 | [Vantage Point 汎用 R-Peek Plugin 契約](spec/04-vp-rpeek-plugin.md) | Active | `lnx-vp-plugin` 汎用契約と `vp-rpeek` チャネル仕様 |
| 05 | [Plug & Identify と統一 Rack・全アプリ横断ルーティング](spec/05-plug-identify-and-rack.md) | Active | 型番自動認識・統一 Rack・アプリ間ルーティング仕様 |
| 06 | [`club-field` SSOT コックピット統合](spec/06-club-field-cockpit.md) | Active | `club-field` 自動追従 × Sound 4 ステム & Vision 直交合流 |
| 07 | [lnx 主導パッチベイ結線 CLI / MCP ＋ グラフ一発取得](spec/07-patchbay-cli-mcp.md) | Active | `lnx` CLI / MCP によるパッチベイ結線操作と KDL / Draw.io グラフ取得 |
| 08 | [Arturia MiniLab mkII 純粋 Gear VM](spec/08-minilab-gear-vm.md) | Active | クッション①: 純粋 Gear VM と形式検証境界 |

## design — どう作るか

| 番号 | 文書 | Status | 一行 |
|---|---|---|---|
| 01 | [lnx サーバと Lnx Create の常時接続](design/01-lnx-server-link.md) | Draft | Unison / QUIC の 1 本の接続、認証、再接続、Bonjour、テスト三層 |
| 02 | [lnx の構成 — Unison の上に載せる Signal Hub + Routing](design/02-architecture.md) | Draft | `lnx-server` + Apple アプリの構成要素と Signal Hub + Routing 設計 |
| 03 | [Gear の 3D 資産と机配置（desk.kdl）](design/03-gear-and-desk.md) | Deprecated | 旧 `desk.kdl` 机配置（[design 07](design/07-plug-identify-and-rack.md) が Supersedes。`gear/<id>/` の 3D 資産のみ保持） |
| 04 | [App Store / TestFlight 配信構成と macOS App Sandbox・App Group](design/04-app-store-sandbox.md) | Active | App Store 一本化・`LnxCreareAppStore`・App Group・同梱 `lnx` CLI 最小権限 Sandbox |
| 05 | [Scriptable Gear Surface & Voice Console](design/05-voice-ble-gear-console.md) | Active | `.luau` × `KDL`・実機双方向同期・`@Generable`・BLE 現場直結 |
| 06 | [Vantage Point 汎用 R-Peek Plugin 実装設計](design/06-vp-rpeek-plugin.md) | Active | `lnx-vp-plugin` & `vp-rpeek` チャネル実装設計 |
| 07 | [Plug & Identify・KDL Gear カタログ・統一 Rack・`app:swap` Chain](design/07-plug-identify-and-rack.md) | Active | 型番自動認識・カタログ・統一 Rack・4 段 App Swap 設計 |
| 08 | [`club-field` 自動追従 Slave 中継と直交ハーネス Node Flow](design/08-club-field-cockpit.md) | Active | `field_hub.rs` 中継と直交 Node Flow UI 設計 |
| 09 | [lnx パッチベイ CLI / MCP (`crates/lnx-cli`) の設計](design/09-patchbay-cli-mcp.md) | Active | 単一バイナリ CLI / `rmcp` stdio MCP サーバ設計 |
| 10 | [Arturia MiniLab mkII Gear VM の設計](design/10-minilab-gear-vm.md) | Active | `crates/lnx-gear/src/minilab.rs` と Lean 4 / Quint 形式検証 |
| 11 | [製品ポータル `lnx.anycreative.tech` (`apps/site`) の設計](design/11-product-portal.md) | Active | 単一コンテンツファイル駆動・Cloudflare Workers 配信設計 |

## guide — どう使うか

| 番号 | 文書 | Status | 一行 |
|---|---|---|---|
| 01 | [開発の回し方](guide/01-development.md) | Draft | mise タスク（server / ios / mac / app / site）、`rust-toolchain.toml`、XcodeGen |
| 02 | [MIDI 機器 — Korg Keystage 49 と Akai LPD8](guide/02-midi-devices.md) | Draft | MIDI 仕様と推奨設定、`crates/lnx-gear` 認識・変換 |
| 03 | [lnx パッチベイ CLI / MCP の使い方](guide/03-patchbay-cli-mcp.md) | Active | `lnx graph` / `lnx mcp` の設定・操作ガイド |
| 04 | [製品ポータル `lnx.anycreative.tech` の編集・デプロイガイド](guide/04-product-portal.md) | Active | 確定 URL・編集箇所・`mise run site:deploy` / GitHub Actions CD |

## archive

[archive/README.md](archive/README.md) に一覧。Swift / SwiftUI（LNXX）時代の旧文書、旧 ARCHITECTURE、2017 年の Domains メモほか。

## 書き方（SDG）

正本は chronista-style の `spec-design-guide` スキル。要点だけ。

- **置き場**: `docs/spec|design|guide/NN-kebab.md`。次の番号は `ls docs/design | tail -1`
- **骨格**: spec（Abstract → Motivation → Scope → Requirements）/ design（Abstract → Architecture → Data Model → Implementation）/ guide（Overview → Prerequisites → Usage → Troubleshooting）
- **ヘッダ**: `> **Status**: Draft | Active | Deprecated` / `> **Related**: …` / `> **対象**: <コードパス>`。Author・日付は書かない
- **末尾に `## Status log`**。書き換えより追記。コードと同じ PR で触る
- **What は文書、Why は memory**。裁定と却下した案は memory に原文で置き、文書は Related から memory ID を指す

## Status log

- 2027-01-01: `calibrate` に合わせて `spec 03–08`・`design 04–11`（`design 03` Deprecated 明記）・`guide 03–04` の全 16 本を索引に追加し、表記を現行へ同期。
- 2026-11-04: SDG に沿って再構成（`spec 01–02`、`design 01–03`、`guide 01–02`、`archive/`）。
