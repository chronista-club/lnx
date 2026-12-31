# 04. App Store / TestFlight 配信構成と macOS App Sandbox・App Group 共有

> **Status**: Active（Status log 参照）
> **Related**: [spec 02](../spec/02-creare.md)（macOS / iOS 統一コードベース）、[design 02](02-architecture.md)（Signal Hub + Routing と Gear 層）、`mem_1ChjK5XawJnDTwUYUY7sL2`（決定: 4 プロダクトの App Store / TestFlight 先行開通）、`mem_1ChjKEmCFeYXVvckLfUfXB`（アクション: `lnx` App Store / TestFlight Step 1）
> **対象**: `apps/ios/project.yml`, `apps/ios/Entitlements/`, `apps/ios/LnxCreare/Info-AppStore.plist`, `apps/ios/LnxCreare/Mac/AppUpdater.swift`, `apps/ios/LnxCreare/Mac/BundledServer.swift`, `crates/lnx-protocol/`, `crates/lnx-client/`, `crates/lnx-server/`, `clients/swift/`, `scripts/build-appstore.sh`

## Abstract

日常のローカル高速開発および Developer ID 直販版（`LnxCreare` ターゲット・Sparkle 2 同梱・Sandbox OFF）をそのまま維持しつつ、iOS / iPadOS App Store と Mac App Store（MAS / TestFlight）に配信するための `LnxCreareAppStore` ターゲット・App Sandbox 権限・および同一法人チーム（`3EQKG4B352`）のアプリ間で `endpoint.json` を共有する macOS App Group（`3EQKG4B352.tech.anycreative.lnx`）構成を定義する。

## Architecture

### 1. 2 系統のビルド・配布ターゲット

| 項目 | ローカル開発 / Developer ID 直販（`LnxCreare`） | App Store / TestFlight（`LnxCreareAppStore`） |
|---|---|---|
| 対応プラットフォーム | iOS / macOS | iOS / iPadOS / macOS（MAS） |
| 自動更新 | macOS のみ **Sparkle 2**（gentle reminders + EdDSA `appcast.xml`） | **App Store 標準更新**（`Sparkle` パッケージ非リンク・`SU*` Info.plist キー無し — Guideline 2.5.2 準拠） |
| macOS App Sandbox | OFF | **ON**（メインアプリ・同梱 `Contents/MacOS/lnx-server` ともに独立 Sandbox） |
| スクリプト / タスク | `mise run mac:install`, `mac:dist`, `mac:publish` | `mise run ios:testflight`, `mise run mac:testflight`（`scripts/build-appstore.sh`） |

### 2. macOS App Sandbox と App Group（`3EQKG4B352.tech.anycreative.lnx`）

MAS 版では `LnxCreare.app`（`tech.anycreative.lnx`）と同梱 `Contents/MacOS/lnx-server`（`tech.anycreative.lnx-server`）、さらに接続クライアントアプリ（`Ladyland`, `DarkNight` 等）がそれぞれ個別の Sandbox コンテナ（`~/Library/Containers/<id>/Data`）に隔離される。

```mermaid
flowchart TD
    SERVER["lnx-server (Contents/MacOS/lnx-server)<br/>SMAppService.agent / App Sandbox"]
    CREARE["LnxCreare.app (macOS MAS)<br/>App Sandbox"]
    GROUP["App Group Container<br/>~/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/<br/>endpoint.json / server/ / log/lnx-server.kdl.log"]
    CLIENTS["Sandboxed / Unsandboxed Clients<br/>Ladyland / DarkNight / Vantage Point"]

    SERVER -->|writes endpoint.json, server/, Logs/| GROUP
    CREARE -->|reads Logs, trace, runtime.lock, endpoint.json| GROUP
    CLIENTS -->|lnx-client resolves newest mtime| GROUP
```

- **State / Log の共有**: `APP_SANDBOX_CONTAINER_ID` 環境変数が存在する Sandbox 実行時は、`lnx-server` と `LnxCreare.app` の双方が共有 App Group 配下の `server/`（証明書・設定・`runtime.lock`・`trace`）と `log/lnx-server.kdl.log` を既定パスとして使う（非 Sandbox 時は `~/.local/state/chronista/log/lnx-server.kdl.log`）。
- **非 Sandbox との透過的な相互運用**:
  - 非 Sandbox で稼働する `lnx-server` も、既定 `state_dir`（`~/Library/Application Support/tech.anycreative.lnx-server`）に加えて App Group コンテナ（`~/Library/Group Containers/3EQKG4B352.tech.anycreative.lnx/endpoint.json`）へ `endpoint.json` をベストエフォートでミラー出力し、終了時に `server_epoch` 一致を確認して削除する。
  - `lnx-client`（Rust `crates/lnx-client` および Swift `clients/swift`）は、`LNX_ENDPOINT_PATH` 環境変数 → 標準パスと App Group パスのうち**実在して `mtime` が最も新しい `endpoint.json`** を自動選択する。これにより MAS 版と非 MAS 版が混在しても常に生きている `lnx-server` へ繋がる。
- **`launchctl` / `lsof` 非依存の稼働判定**: App Sandbox 内では `/bin/launchctl` や `/usr/sbin/lsof` の起動が拒否されるため、`BundledServer` は `server/runtime.lock` に対する非ブロッキング `flock(LOCK_EX | LOCK_NB)`（`EWOULDBLOCK` なら稼働中）と `endpoint.json` の `pid` フィールドから稼働状態を判定する。

### 3. MAS Entitlements 一覧

`LnxCreare-AppStore-macOS.entitlements` と `LnxServer-AppStore-macOS.entitlements` の双方に以下を付与する：

- `com.apple.security.app-sandbox = true`
- `com.apple.security.network.client = true` / `com.apple.security.network.server = true`（QUIC・loopback Gear Hub・Bonjour `_lnx._udp`）
- `com.apple.security.device.usb = true` / `com.apple.security.device.serial = true`（ROTO-CONTROL USB シリアル `/dev/cu.usbmodem*`）
- `com.apple.security.application-groups = ["3EQKG4B352.tech.anycreative.lnx"]`

## やってはいけない

- **マルチプラットフォーム（`supportedDestinations: [iOS, macOS]`）ターゲットで `LD_RUNPATH_SEARCH_PATHS` を XcodeGen 任せにしない**: iOS が先頭にあると XcodeGen は iOS 用の `@executable_path/Frameworks` のみを出力し、macOS バンドル標準の `@executable_path/../Frameworks` が欠落して `Contents/Frameworks/Sparkle.framework` 等を `dyld` が解決できず起動直後に `SIGABRT` する（`xcodebuild test` は `DYLD_FRAMEWORK_PATH` で隠れてしまう — `mem_1ChmsUSCNXk67MwMGnsKkF`）。必ず `LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]` に `@executable_path/../Frameworks` を明示し、`BundledServerTests` と `scripts/verify-macos-rpaths.sh` で機械検査する。
- **同梱 `lnx-server` に `com.apple.security.inherit` を付けない**: `SMAppService.agent(plistName:)` は親アプリからの `fork/exec` ではなく `launchd`（PID 1、非 Sandbox）が直接起動する。`inherit` を付けるとログイン時起動で親 Sandbox が存在せず即座にクラッシュする。
- **`LnxCreareAppStore` に `Sparkle` や `SUFeedURL` を残さない**: App Store Review Guideline 2.5.2 により自己更新フレームワークのリンクはバイナリスキャン段階でリジェクト対象になる。`scripts/build-appstore.sh` で `otool -L` と `Info.plist` を毎回自動検査する。
- **AppIcon PNG にアルファチャネルを入れない**: iOS App Store は `1024x1024` アイコンに透過情報があると `ITMS-90717` で拒否するため、`CGImageAlphaInfo.noneSkipLast`（不透明 RGB）で生成する。
- **設定画面等の UI で `updater.isAvailable` を確認せずに「アップデートを確認…」ボタンを表示しない**: `LnxCreareAppStore`（MAS 版）では `AppUpdater` が no-op になるため、`if updater.isAvailable || updater.availableUpdateVersion != nil` で囲んで MAS 版では行ごと非表示にする。

## Status log

- 2026-12-31: Hub 流の iOS 導入 1st View（透過ブランドマーク・3 本柱カード・動的接続ガイド・明示操作での段階的 QR ペアリング画面遷移）を追加。
- 2026-12-31: MAS 版設定メタレイヤー（`MacSettingsOverlay`）で `updater.isAvailable` ガードにより「アップデートを確認…」行を非表示化し、iOS/Mac 1st ビューの未成熟な音声コンソール導線除外・`"フィールドサーバ"` 表記統一・`remotePlaceholder` 仮文言整理、加えて `PrivacyInfo.xcprivacy`（`CA92.1` / `C617.1`）同梱および `scripts/build-appstore.sh` の `<true/>` entitlement 値・`PrivacyInfo.xcprivacy` 存在検証を追加。

- 2026-12-07 (`v0.4.1`): macOS 版の `LC_RPATH` 欠落修正（`@executable_path/../Frameworks` 明示・`BundledServerTests` & `scripts/verify-macos-rpaths.sh` 機械検証ゲート追加 — PR #65、`mem_1ChmsUSCNXk67MwMGnsKkF`）と、Wave 1 先行出荷整備（`EN/JA/DE` 3言語対応・スタンドアロン体験 — PR #64）を含めて **`v0.4.1`** としてリリース。
- 2026-12-07: Wave 1 先行出荷整備（`four-brothers-two-wave-roadmap-2027`）として、3言語切り替え対応（`English` [`en` 既定] / `日本語` [`ja`] / `Deutsch` [`de`]、`{en,ja,de}.lproj/InfoPlist.strings` + アプリ内即時切替 `LanguageSettings`）と、外部サーバ・実機未接続時の初見／App Review 体験強化（Guideline 4.2 対策：iOS スタンドアロン・サウンドウェーブ `AVAudioEngine` マイク連動＋タッチ波紋・`Gear & Desk` 実寸プランナー・QR 事前登録シート、および Mac 版デモ機材プレビュー `DemoGearPreview`）を追加。
- 2026-12-06 (`v0.4.0`): Bundle ID `tech.anycreative.lnx` 統一（PR #63）を含めて **`v0.4.0`** としてリリース。
- 2026-12-06: 初版作成・Active 化（`mem_1ChjKEmCFeYXVvckLfUfXB`）。`LnxCreareAppStore` ターゲット、MAS 用 Entitlements、Rust/Swift 両 `lnx-client` と `lnx-server` の App Group（`3EQKG4B352.tech.anycreative.lnx`）解決、不透明 `AppIcon`、および `scripts/build-appstore.sh`（`mise run ios:testflight` / `mac:testflight`）を実装。
