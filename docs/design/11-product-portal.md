# 11. 製品ポータル `lnx.anycreative.tech` (`apps/site`) の設計

> **Status**: Active（Status log 参照）
> **Related**: spec 01 (`docs/spec/01-core-concept.md`), spec 02 (`docs/spec/02-creare.md`), design 04 (`docs/design/04-app-store-sandbox.md`), guide 04 (`docs/guide/04-product-portal.md`), `mem_1CiZRoX7UMJEH7P5ECQffs`
> **対象**: `apps/site/`, `tasks/site/{dev,check,deploy}`, `.github/workflows/{ci-site,deploy-site}.yml`

## Abstract

`Lnx Create`（基盤・概念名 `lnx`）の公開製品ポータルを `apps/site/` に構築する。新規ドメインを購入せず、既存の法人ドメイン `anycreative.tech` 配下のサブドメイン **`lnx.anycreative.tech`** に紹介 LP・導入ガイド・App Store 審査必須の法務/サポートページを集約し、今後リリースされる Unison 4 兄弟（`lnx` / `Ladyland` / `DarkNight` / `FloorBurst`）へそのまま横展開できる共通ポータル骨格とする。

## Architecture

### 1. エコシステム 3 面の役割分担

```mermaid
flowchart LR
    Corp["anycreative.tech\n会社カタログ母艦\n(/projects/lnx)"] -->|"Visit →"| Portal["lnx.anycreative.tech\n製品ポータル (apps/site)\nLP / DL / Guide / Privacy / Support"]
    Portal -->|"GitHub Releases"| DMG["Mac 配布版 (.dmg)\nDeveloper ID + Sparkle"]
    Portal -->|"App Store"| Store["App Store (iOS / macOS)\nMarketing / Privacy / Support URL"]
    Portal -->|"深い設計・SDK"| RepoDocs["GitHub docs/ & crates"]
    LibDocs["doc.anycreative.tech\nOSS ライブラリ仕様母艦\n(/creo-ui/ 等)"]
```

- **`anycreative.tech`**: 全プロジェクトの静かな索引（`List ⇄ Structure`）と活動年表に徹し、`externalUrl` で各製品ポータルへ送り出す。
- **`{{app}}.anycreative.tech`**: インストールして使うアプリの正面玄関。App Store 販売・署名主体（`ANYCREATIVE, K.K.` / `tech.anycreative.*`）とドメインが一致するため、審査が求める Marketing / Privacy / Support の 3 URL を 1 サイトで完結させる。
- **`doc.anycreative.tech`**: npm / crates.io で配布する OSS ライブラリのリファレンス専用とし、アプリの使い方ガイドとの二重管理を作らない。

### 2. ディレクトリ構成と責務分離（4 兄弟横展開モデル）

骨格 UI（`layout/`, `pages/`）とアプリ固有コンテンツ（`content/`）を分離し、他アプリへ移植する際は `content/` と `cloudflare.config.ts` の差し替えだけで立ち上がる構造にする。

```text
apps/site/
├── cloudflare.config.ts      # Cloudflare Workers Static Assets (lnx.anycreative.tech)
├── index.html                # FOUC 防止テーマ初期化 (既定 sora-dark) + OGP メタ
├── package.json              # SolidJS 2 + Vite 8 + @chronista-club/creo-ui + editor-host
├── public/                   # 公式 AppIcon (icon-256.png / favicon-64.png)
├── src/
│   ├── content/
│   │   ├── schema.ts         # Unison 4兄弟ポータル共通の型契約 (PortalSpec)
│   │   └── lnx.ts            # Lnx Create / lnx 固有の JA/EN 文言・DL 定数・機材・権限表
│   ├── lib/
│   │   ├── editorLink.ts     # DEV 限定の Editor Link 接続オプション算出
│   │   ├── i18n.ts           # JA / EN ロケール解決・選択ヘルパ
│   │   ├── routes.ts         # 4 ルート正規化・タイトル算出
│   │   └── theme.ts          # Creo UI 12 テーマ検証（既定 sora-dark）
│   ├── layout/               # CUEdgeShell + CUPageShell + Header (Nav / Theme / JA・EN) + Footer
│   ├── pages/                # Home (/), Guide (/guide), Privacy (/privacy), Support (/support)
│   ├── App.tsx
│   └── main.tsx
└── tests/
    └── portal.test.ts        # 表記規約 (spec 01)・DL 切替・4ルート・権限網羅・DEV ガードの単体テスト
```

## Data Model & Invariants

1. **名前と表記の不変条件（spec 01 準拠）**
   - アプリ製品名（タイトル・DL ボタン・審査表記）は **`Lnx Create`** とする。
   - 概念・シグナルハブ・プロトコル表記は小文字の **`lnx`**（日本語初出は `lnx（リンクス）`）とし、Linux と誤読されやすい単独大文字 **`LNX`** を画面文言に含めない（`tests/portal.test.ts` で全 JA/EN 文字列を機械検査する）。
2. **Download 導線の 1 定数切り替え**
   - Mac 直接配布版（Sparkle 対応 `.dmg`）は `https://github.com/chronista-club/lnx/releases/latest` を既定で有効化する。
   - App Store URL は `APP_STORE_URL: string | null` の単一定数で管理し、`null` の間は `Coming Soon` バッジ付きの非活性表示、URL 設定後は自動でアクティブなストア導線に切り替わる純粋関数 `resolveDownloads` を通す。
3. **公開サイトからの loopback 接続抑止**
   - `@chronista-club/creo-ui-editor-host` の `link` オプションは `import.meta.env.DEV === true` のときのみ有効化し、公開環境（`lnx.anycreative.tech`）の閲覧者ブラウザが `ws://127.0.0.1:32000` へ接続試行しないことを保証する。

## やってはいけない

- 公開ビルドで `EditorHostProvider` の `link` を無条件に有効化しない（一般ユーザーのブラウザコンソールに loopback WebSocket 接続エラーが出るため）。
- 画面表示文言に単独大文字の `LNX` を書かない（spec 01 および Mac 版 `NamingTests` と同じ基準を守る。環境変数 `LNX_*` 等のコード識別子のみ例外）。
- SolidJS 2.0 では `createContext` の戻り値自体がコンポーネントであるため、旧 `<Ctx.Provider>` は使わず `<Ctx value={...}>` を使う（`tsc --noEmit` で落ちる）。
- `cf` CLI（`v1.4+`）で事前 `vite build` 成果物を配信する場合、`cloudflare.config.ts` の `worker.assets` に `directory` を書くのではなく、隣の `wrangler.config.ts` に `defineWranglerConfig({ assetsDirectory: './dist' })` を対で置く（`worker.assets.directory` は未知キーで弾かれ、`wrangler.config.ts` が無いと `directory` 欠落エラーで落ちる）。
- `crates/` や `apps/ios/` のビルド設定に `apps/site/` への暗黙依存を持ち込まない（Rust / Xcode ビルドと Web ポータルビルドは疎結合に保つ）。

## Status log

- 2026-12-31: Draft 作成。Unison 4 兄弟共通の `{{app}}.anycreative.tech` 骨格として `apps/site/` を設計（`mem_1CiZRoX7UMJEH7P5ECQffs`）。
- 2026-12-31: Active 化（PR #92 マージ・`https://lnx.anycreative.tech` 初回デプロイ開通）。
