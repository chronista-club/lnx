# 04. 製品ポータル `lnx.anycreative.tech` の編集・デプロイガイド

> **Related**: design 11 (`docs/design/11-product-portal.md`), spec 01 (`docs/spec/01-core-concept.md`)

## Overview

`Lnx Create`（基盤・概念名 `lnx`）の公開ポータル（`apps/site/`）は、追加ドメインを購入せず法人ドメイン `anycreative.tech` 配下の **`https://lnx.anycreative.tech`** で配信します。紹介文・対応機材・ダウンロード先・審査法務文言はすべて 1 ファイル（`apps/site/src/content/lnx.ts`）に分離されており、文言やデザインを素早く改善・反映できます。

## 1. 確定 URL 一覧（App Store Connect / 外部リンク登録用）

| 用途 | 確定 URL |
|---|---|
| **Marketing URL（ポータル正面玄関）** | `https://lnx.anycreative.tech/` |
| **Quick Start / 使い方ガイド** | `https://lnx.anycreative.tech/guide` |
| **Privacy Policy URL（App Store 審査用）** | `https://lnx.anycreative.tech/privacy` |
| **Support URL（App Store 審査用）** | `https://lnx.anycreative.tech/support` |
| **母艦 `anycreative.tech` 側の遷移先 (`externalUrl`)** | `https://lnx.anycreative.tech` |

## 2. データの置き場（何をどこで編集するか）

| 変えたいもの | 編集ファイル |
|---|---|
| **文言・対応機材・4兄弟連携・FAQ・プライバシー説明（JA / EN）** | `apps/site/src/content/lnx.ts` |
| **App Store 公開 URL の有効化**（`Coming Soon` → App Store 単一 CTA） | `apps/site/src/content/lnx.ts` の `APP_STORE_URL` 定数 1 箇所 |
| **Unison 4 兄弟（LL / DN / FB）共通のデータ型契約** | `apps/site/src/content/schema.ts` |
| **レイアウト・配色・タイポグラフィ微調整** | `apps/site/src/styles/portal.css`（既定テーマ `sora-dark`） |
| **OGP / `<title>` 初期値 / アプリアイコン** | `apps/site/index.html`, `apps/site/public/` |
| **Cloudflare Workers ドメイン・配信設定** | `apps/site/cloudflare.config.ts`, `apps/site/wrangler.config.ts` |

> **表記ルール（spec 01）**: アプリ製品名は `Lnx Create`、概念・シグナルハブ名は小文字の `lnx`（日本語初出 `lnx（リンクス）`）を使います。画面文言に単独大文字の `LNX` が混入すると `mise run site:check` の自動テストで検出されます。

## 3. 日常の改善・デプロイフロー

### ローカルで見た目を確認・ライブ調整する

```bash
mise run site:dev
```

- `<http://127.0.0.1:13610>` でホットリロード起動します。
- DEV モードでは `@chronista-club/creo-ui-editor-host` が有効なため、Vantage Point の `Inspect` ペインや物理コントローラー（LPD8 / ROTO）からトークンをライブ調律できます。

### テスト・型・ビルド・Cloudflare 設定を一括検査する

```bash
mise run site:check
```

- `bun test`（表記検査・リンク切替・ルート検査）→ `tsc --noEmit` → `vite build` → `cf deploy --dry-run` を一気通貫で検証します。
- PR 作成時・`nightly` プッシュ時も `.github/workflows/ci-site.yml` が同じ検査を自動実行します。

### 本番 `https://lnx.anycreative.tech` へデプロイする（2 経路）

1. **手元から即時反映する（初回開通・文言の素早い改善時）**
   `cf auth login` 済みの開発マシン（または `CLOUDFLARE_API_TOKEN` 環境変数付き）から 1 コマンドで反映できます：
   ```bash
   mise run site:deploy
   ```
   Cloudflare 上の `anycreative.tech` ゾーンに Worker `lnx-portal` と Custom Domain `lnx.anycreative.tech`（SSL 証明書含む）が自動構成されます。

2. **リリース合流時に自動デプロイする（GitHub Actions CD）**
   `nightly → master` のリリース PR がマージされると、`.github/workflows/deploy-site.yml`（または手動 `workflow_dispatch`）が自動で本番デプロイします。
   - リポジトリ Settings ＞ Secrets and variables ＞ Actions に以下の 2 件を登録しておきます（`creo-ui` 等と同一の Cloudflare Workers 用資格情報）：
     - `CLOUDFLARE_API_TOKEN`（1Password `CreoMemories/shared-cloudflare` の `cfworker_token`）
     - `CLOUDFLARE_ACCOUNT_ID`（同 `account_id`: `b0a4144e82158f0e42d64a016bf1600c`）

## 4. 他アプリ（Ladyland / DarkNight / FloorBurst）への横展開手順

1. 対象レポに `apps/site/` と `tasks/site/` をコピーする。
2. `apps/site/cloudflare.config.ts` の `worker.name`（例: `ladyland-portal`）と `domains`（例: `['ladyland.anycreative.tech']`）を書き換える。
3. `apps/site/src/content/` にアプリ固有データ（例: `ladyland.ts`）を `PortalSpec` 型に沿って定義し、`public/` のアイコンを差し替える。
4. `mise run site:check` → `mise run site:deploy` で開通完了。
