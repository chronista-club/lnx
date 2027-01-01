# lnx

lnx（リンクス）— 機器と場をつなぐ Signal Hub + Routing と、統一コックピットアプリ **Lnx Create**。

## 概要

lnx（リンクス）は、機器と場をつなぐもの。読みの「リンクス」は links（つなぐもの）に通じます。
**Low-Latency, High-Quality, Human-Friendly** をモットーとした、リアルタイム表現と外部機器ルーティングのためのプロジェクトです。
表示アプリ名は **Lnx Create**、画面と文書では小文字の **lnx** と書きます（大文字の単独表記は Linux と読まれやすいため。識別子は変えない。[spec 01](docs/spec/01-core-concept.md)）。

製品ポータル: **<https://lnx.anycreative.tech>**

## アーキテクチャ

```
lnx/
├── Cargo.toml               # Rust ワークスペース設定（v1.0.0）
├── crates/
│   ├── lnx-protocol/        # [data + calculations] Gear の使用権・引き継ぎ・wire 型の純粋状態機械
│   ├── lnx-gear/            # [calculations] 機材プロファイル・変換・SysEx 投影（visionOS 純粋境界）
│   ├── lnx-surface/         # [calculations] Gear Surface KDL / Luau 定義
│   ├── lnx-vp-plugin/       # [calculations] Vantage Point 汎用 R-Peek Plugin 契約
│   ├── lnx-client/          # [actions] Rust SDK（endpoint.json 自動発見・App Group 対応）
│   ├── lnx-cli/             # [actions] パッチベイ CLI / MCP（lnx、Mac アプリに同梱）
│   └── lnx-server/          # [actions] Signal Hub + Router（Unison / QUIC、Bonjour _lnx._udp、KDL v2 ログ）
├── clients/
│   └── swift/               # [actions] Swift SDK「LnxClient」（Swift Package、Ladyland / Mac 用）
├── apps/
│   ├── ios/                 # iOS / iPadOS / macOS アプリ「Lnx Create」（SwiftUI + XcodeGen）
│   │                        #   iPad / iPhone: QR ペアリング後の統一 Rack 監視・単体機材カタログ & サウンドウェーブ
│   │                        #   Mac: メニューバー常駐管理（SMAppService）+ Rack / Live Dock / QR 連携 / CLI・MCP 設定
│   └── site/                # 製品ポータル https://lnx.anycreative.tech（Cloudflare Workers）
├── gear/                    # Gear の 3D 資産（<id>/gear.json + <id>.blend）
├── formal/
│   ├── lean/                # Lean 4 空公理定理証明（LnxCore.lean, MiniLabCore.lean）
│   └── quint/               # Quint 状態機械モデル検査（gear_handoff.qnt, minilab_vm.qnt）
├── tasks/                   # mise の開発タスク（Ruby）
└── docs/                    # ドキュメント索引（docs/README.md）
```

文書の索引は [docs/README.md](docs/README.md) を参照してください。

## 配布と開発

### 一般配布（App Store 一本化）

一般ユーザー向けの配布は **App Store（iOS / iPadOS / macOS ユニバーサル、Bundle ID `tech.anycreative.lnx`）** に一本化しています。
開発者・AI エージェント向けの `lnx` CLI / MCP は macOS 版の **「設定 › CLI / MCP」** から導入できます。

### ローカル開発要件
- **Rust**: 1.99.1（[`rust-toolchain.toml`](rust-toolchain.toml) で固定）
- **Xcode**: 27 以上
- **mise**: タスク実行と `xcodegen` の管理（[`.mise.toml`](.mise.toml)）

### 主なタスク

```bash
cargo fmt --all -- --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace
bun formal/lean/check.ts && bun formal/quint/check.ts

mise run mac:test            # Mac 版単体テスト（同梱 lnx-server / lnx CLI 検証含む）
mise run ios:test            # iOS 版単体・UI テスト（既定は iPad シミュレータ）
mise run app:swap            # ローカル開発用 LnxCreare.app と常駐 lnx-server を更新・再起動
mise run site:check          # 製品ポータルのテスト・型検査・ビルド・dry-run
mise run site:deploy         # 製品ポータル本番デプロイ（https://lnx.anycreative.tech）
scripts/build-appstore.sh all --upload   # iOS / macOS MAS アーカイブ検証・TestFlight 提出
```

詳細は [docs/guide/01-development.md](docs/guide/01-development.md)、[docs/design/04-app-store-sandbox.md](docs/design/04-app-store-sandbox.md)、[docs/guide/04-product-portal.md](docs/guide/04-product-portal.md) を参照してください。

## ライセンス

[MIT License](LICENSE-MIT) または [Apache License 2.0](LICENSE-APACHE)。
