# Lnx Create Product Portal (`lnx.anycreative.tech`)

`Lnx Create`（基盤・概念名 `lnx`）の公開ポータル兼ガイド・App Store 審査対応法務サイトです。
`@chronista-club/creo-ui`（SolidJS 2 + Vite 8）と Cloudflare Workers Static Assets で動作し、Unison 4 兄弟（`lnx` / `Ladyland` / `DarkNight` / `FloorBurst`）の共通ポータル骨格として設計されています。

## 開発・検証コマンド

```bash
cd apps/site
bun install

bun run dev         # ローカル開発サーバ (:13610、VP Inspect / Editor Link 連動)
bun run test        # 単体テスト（表記規約 spec 01・DL 切替・4 ルート・権限網羅）
bun run typecheck   # TypeScript 型検査
bun run build       # 本番ビルド (dist/)
bun run preview     # 本番ビルドのローカルプレビュー (http://127.0.0.1:4174)
bun run deploy:dry  # Cloudflare Workers Static Assets ドライラン検証
```

## App Store URL の有効化

App Store 公開 URL が確定したら、`src/content/lnx.ts` の `APP_STORE_URL` 定数を URL 文字列に変更するだけで `Coming Soon` バッジからストアリンクへ切り替わります。
