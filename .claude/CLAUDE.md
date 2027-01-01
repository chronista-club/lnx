# lnx — リポジトリ常駐ガイド

- **製品名 / 概念名**: 表示名は **`Lnx Create`**（Bundle ID: `tech.anycreative.lnx`, App ID: `6843598261`）。基盤・概念名は小文字 **`lnx`**（日本語初出 `lnx（リンクス）`）。画面・文書で単独大文字の `LNX` は使わない（[docs/spec/01-core-concept.md](../docs/spec/01-core-concept.md)）。
- **Living Docs 索引**: [docs/README.md](../docs/README.md)（`spec 01–08` / `design 01–11` / `guide 01–04`）。設計に触れる変更は同じ PR で `docs/design/` も更新する。
- **外部脳 (SSOT)**: Creo Memories Atlas `Lnx`（`atl_1CZZPyCQefqWyyKLnafM9S`）。

## 構成

- `crates/lnx-protocol`: I/O なしの `GearState` / `Broker` / wire 型
- `crates/lnx-gear`: I/O なしの機材プロファイル・変換・SysEx 投影（**`visionOS` `-Z build-std` 純粋境界**: OS / ネットワーク / tokio / CoreMIDI 依存追加禁止）
- `crates/lnx-surface`: Gear Surface KDL / Luau 定義
- `crates/lnx-vp-plugin`: Vantage Point 汎用 R-Peek Plugin 契約
- `crates/lnx-client` / `clients/swift`: Rust / Swift SDK（`endpoint.json` 自動発見・App Group 対応）
- `crates/lnx-cli`: パッチベイ結線 CLI / MCP（`lnx`、Mac アプリ `Contents/MacOS/lnx` に最小権限 Sandbox で同梱）
- `crates/lnx-server`: 常駐 Signal Hub + Router（Unison / QUIC・Bonjour `_lnx._udp`・1 行 KDL v2 ログ）
- `apps/ios`: iOS / iPadOS / macOS 統一 SwiftUI アプリ（XcodeGen: `project.yml`）
- `apps/site`: 製品ポータル `https://lnx.anycreative.tech`（Cloudflare Workers）
- `formal/{lean,quint}`: Lean 4 空公理証明・Quint 状態機械モデル検査

## 主要コマンド

- Rust 検証: `cargo fmt --all -- --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace`
- 形式検証: `bun formal/lean/check.ts && bun formal/quint/check.ts`
- Mac / iOS テスト: `mise run mac:test` / `mise run ios:test`
- ローカル Mac 版更新: `mise run app:swap`（開発用 `LnxCreare` ターゲット）
- ポータル検査: `mise run site:check`（本番反映: `mise run site:deploy`）
- App Store / TestFlight: `scripts/build-appstore.sh all --upload`（一般配布は App Store 一本化）

## 運用ルール

- Rust の版は `rust-toolchain.toml`（rustup）で固定する（`.mise.toml` に rust を書かない）。
- ブランチ運用は `branch-step`（`wip/` → `git next --memory mem_xxx` → `review/` → squash merge to `nightly`）。commit 本文にも `Refs: mem_xxx` を書く。
