# 01. 開発の回し方

> **Status**: Draft（Status log 参照）
> **Related**: [design 01](../design/01-lnx-server-link.md)（接続の設計、テストの三層）、[design 02](../design/02-architecture.md)（構成）、[apps/ios/README.md](../../apps/ios/README.md)、[README.md](../../README.md)
> **対象**: `.mise.toml`, `tasks/`, `rust-toolchain.toml`, `Cargo.toml`, `apps/ios/project.yml`, `apps/ios/scripts/`, `apps/ios/LaunchAgents/`

## Overview

Rust の workspace（`crates/`）と Apple のアプリ（`apps/ios`）を、**mise のタスク**で回す。
タスクの実体は `tasks/` 以下の Ruby（mise の file task）。一覧は `mise tasks ls`。

| タスク | 何をするか |
|---|---|
| `mise run server:run` | LNX サーバをこの Mac で起動（`[::]:12730`、Bonjour `_lnx._udp`）。一覧は `crates/lnx-server/lnx-server.example.toml`。`LNX_SERVER_CONFIG` で差し替え。常駐中なら止まって案内する |
| `mise run server:install` | LNX サーバを launchd（ユーザーの LaunchAgent）で常駐させる。ログイン中は落ちても立ち上がり直す |
| `mise run server:restart` | 常駐しているサーバを作り直して立て直す（build → 実行ファイルを写す → `kickstart -k`） |
| `mise run server:logs` | 常駐しているサーバのログを追う（`~/Library/Logs/lnx-server.log`） |
| `mise run server:status` | 常駐の様子（launchd の状態、pid、待ち受け、ログの最後） |
| `mise run server:ask [名前]` | Bonjour の名乗りに答えているかを、NIC ごとに IPv4 / IPv6 で直接問う（既定は常駐の名乗り）。問うだけで、サーバには何も書かない |
| `mise run server:uninstall` | 常駐をやめる（`bootout` → plist を消す。実行ファイル・ログ・設定は残す） |
| `mise run server:test [args]` | `cargo test -p lnx-server`（実 QUIC の往復を含む）と、`tasks/_lib/test` の Ruby のテスト（常駐タスクの組み立て、`server:ask` の問いの組み立て）。引数はそのまま cargo test へ |
| `mise run ios:gen` | `apps/ios/project.yml` から `LnxCreare.xcodeproj` を生成（XcodeGen） |
| `mise run ios:test` | Swift Testing の単体テスト + UI テスト（既定は iPad シミュレータ） |
| `mise run ios:run` | シミュレータを起こし、ビルド → インストール → 起動 |
| `mise run mac:run` | Mac 版をビルドして開く（同じターゲットの macOS destination。lnx-server を同梱する） |
| `mise run mac:install` | Mac 版を Release でビルドして `~/Applications/LnxCreare.app` に入れて開く。LNX サーバの常駐はここから登録する |
| `mise run mac:dist` | Mac 版 `LnxCreare.app` を Developer ID + Hardened Runtime で署名・公証・staple し、`dist/LnxCreare-<ver>.dmg` を作る |
| `mise run mac:publish` | HEAD の tag に対して公証済み DMG と EdDSA 署名付き `appcast.xml`（Sparkle 2、Keychain account `lnx`）を生成し GitHub Release へ添付する |
| `mise run mac:test` | Mac 版の単体テスト（`LnxCreareMacTests`: メニューバー、同梱の lnx-server、Sparkle 更新・サービス版合わせ、共有の `LnxCreareTests` も Mac で） |

`ios:test` / `ios:run` / `mac:run` / `mac:install` / `mac:test` は `ios:gen` に依存するので、プロジェクトの生成は自動で走る。

## Prerequisites

- **Rust**: `rust-toolchain.toml` が 1.99.1（rustfmt / clippy 込み）を指す。rustup が入っていれば `cargo` を打つだけで揃う。
  **mise には rust を書かない**（design 02「分岐の答え」）
- **mise**: `.mise.toml` が `xcodegen` / `gh` / `pre-commit` を入れる（`mise install`）。`RUST_LOG=info`、`RUST_BACKTRACE=1` も mise の env
- **Xcode 27 以上**（iOS 27 SDK）。シミュレータの既定は `iPad Pro 11-inch (M5)` / iOS 27.2（`LNX_IOS_SIM` / `LNX_IOS_OS`）。
  同名の端末が runtime ごとにあるので OS も指定する。Simulator.app が無い Mac でも `simctl` だけで動く
- **club-unison**: Rust は crates.io の `club-unison` 2.5（`lnx-client` / `lnx-server`、ECDSA P-384 証明書・耐量子ハイブリッド鍵交換 `X25519MLKEM768` 既定）、Swift は Swift Package（`clients/swift` が `from: "2.5.0"`、`apps/ios` が `exactVersion: 2.5.0`）。どちらも初回ビルドで取れる
- 低遅延のオーディオ I/F は推奨だが、サーバと lnx creare の接続には要らない（音はまだ出ない）

## Usage

### Rust

```bash
cargo build                 # workspace 全体
cargo test                  # 全 crate のテスト
cargo fmt && cargo clippy   # 整形と lint（commit 前）
```

### lnx サーバ

```bash
mise run server:run                               # 既定: example.toml の一覧つき
LNX_SERVER_CONFIG=my.toml mise run server:run     # 設定を差し替える

# 直接
cargo run -p lnx-server -- --config crates/lnx-server/lnx-server.example.toml
cargo run -p lnx-server -- --addr '[::]:12730' --name lnx-mac --no-mdns
```

`mise run server:run` は、同じポート（`LNX_SERVER_ADDR`、既定 12730）で待ち受けている古い lnx-server を止めてから起動する。lnx-server 以外のプロセスがポートを握っていたら止めずに終わる。
サーバは手元用（ペアリング）の待ち受けも `[::1]:12731` に立てる。Mac 版 lnx creare がここからペアリング URL を取って QR を出す。ターミナルに QR を出したいときは `--qr`。QR と URL は秘密（ペアリングトークン）を含むので、人に見せたりログに残したりしない。
`--addr` / `--config` は環境変数 `LNX_SERVER_ADDR` / `LNX_SERVER_CONFIG` でも渡せる。名乗りの確認は `dns-sd -B _lnx._udp`。
`--config` を渡さなければ、証明書と同じ置き場の `lnx-server.toml` を読む（無ければ名乗り `--name` か `lnx-<LocalHostName>` で作って保存する。名乗りは iPad の pin の鍵なので、この Mac で `--config` も `--name` も無しに一度立てると、以後の常駐の名乗りがそれで決まる）。
この Mac を Mac 版の常駐へ移すとき、名乗りを今の `lnx-mac`（iPad の pin の鍵）のまま残すなら、先に `~/Library/Application Support/tech.anycreative.lnx-server/lnx-server.toml` に `name = "lnx-mac"` を置く（`crates/lnx-server/lnx-server.example.toml` を写せばよい）。置かずに立つと `lnx-<LocalHostName>` で作り、iPad は QR でペアリングし直しになる。
`--log-file <path>`（`LNX_SERVER_LOG`）で stdout / stderr をファイルへ向けられる。先頭の `~/` は自分で展開する（launchd の plist は展開しない）。
偽サーバが要るときは club-unison の `unison` CLI で `unison mock --schema crates/lnx-server/schemas/lnx.kdl --addr '[::1]:12730'`（心拍は出さない）。
サーバは SIGTERM / SIGINT（Ctrl-C）で畳んで抜け、Bonjour の goodbye を出す（幽霊を残さない）。

### 常駐させる（launchd）

ふだんの開発機では、サーバを launchd のユーザー LaunchAgent で常駐させる。端末や Claude のバックグラウンドで立てると、
端末を閉じる・セッションの時間切れ・VP の立て直しで一緒に消える。

```bash
mise run server:install     # build → 実行ファイルを写す → plist を書く → bootstrap → 待ち受けを確かめる
mise run server:status      # launchd の状態、pid、12730 / 12731 の待ち受け、ログの最後
mise run server:logs        # tail -F ~/Library/Logs/lnx-server.log
mise run server:restart     # コードを変えたら。build → 実行ファイルを差し替える → kickstart -k
mise run server:uninstall   # 常駐をやめる
```

| 置き場 | 中身 |
|---|---|
| `~/Library/LaunchAgents/tech.anycreative.lnx-server.plist` | LaunchAgent（`RunAtLoad` + `KeepAlive`）。引数は install のときの env で決まる |
| `~/.local/share/lnx-server/bin/lnx-server` | 常駐が指す実行ファイル。`target/` はビルドのたびに変わり、mbx では symlink の先なので、写したものを指す。差し替えは rename（走っているプロセスを壊さない） |
| `~/Library/Application Support/tech.anycreative.lnx-server/lnx-server.toml` | 設定（名乗りと既知サーバの一覧）。無ければ install が example から写す。あれば触らない（手で直した一覧を消さない）。`--config` 無しで立ったサーバもここを読み、無ければ名乗り `lnx-<LocalHostName>` で作る（名乗りは iPad の pin の鍵なので変えない） |
| `~/Library/Application Support/tech.anycreative.lnx-server/{cert,key}.pem` | 証明書。`server:run` と同じ既定の置き場なので、ペアリング済みの pin はそのまま |
| `~/Library/Logs/lnx-server.log` | stdout / stderr（色の制御文字は入れない） |

- 引数を変えて入れる: `LNX_SERVER_ADDR` / `LNX_SERVER_LOCAL_ADDR` / `LNX_SERVER_CONFIG` / `LNX_SERVER_STATE` / `LNX_SERVER_NAME` / `LNX_SERVER_NO_MDNS=1` を付けて `server:install`。
  plist の中身が変わるので、`server:restart` ではなく install し直す。restart / status / uninstall は env ではなく、入っている plist の引数を見る
- 試験は別のラベルで。plist・実行ファイル・ログの置き場はラベルから分かれる。port・名乗り・証明書の置き場も本番と分けないと install が断る
  （本番の 12730 / 12731、`LNX_SERVER_NAME` も `LNX_SERVER_NO_MDNS=1` も無い、`LNX_SERVER_STATE` が無い、のどれでも止まる）:
  `LNX_SERVER_LABEL=tech.anycreative.lnx-server.test LNX_SERVER_ADDR='[::]:12740' LNX_SERVER_LOCAL_ADDR='[::1]:12741' LNX_SERVER_STATE=/tmp/lnx-agent-test LNX_SERVER_NAME=lnx-agent-test mise run server:install`。
  restart / status / logs / uninstall にも同じ `LNX_SERVER_LABEL` を付ける（引数は入っている plist から読む）
- `server:run` / `server:install` が古いサーバを止めるとき、LaunchAgent が管理している lnx-server は止めずに案内する（止めても `KeepAlive` で立ち上がり直す）
- タスクは macOS 付属の Ruby（2.6）でも動く（mise は Ruby を入れない）。`ruby tasks/_lib/test/agent_test.rb` が組み立てのテスト
- 常駐中に `server:run` は使わない。古いサーバを止めても `KeepAlive` で立ち上がり直して取り合うので、`server:run` は案内を出して止まる。端末で回したいときは先に `server:uninstall`
- 初めて install すると、macOS の「ログイン項目」（バックグラウンド項目）に lnx-server が載る
- **ローカルネットワークの許可は lnx-server 自身に掛かる**（端末から立てたときは端末のアプリの許可を使う）。
  初めての起動では、判定がつくまでの数秒、Wi-Fi（en0）からの問い合わせに答えない（lo0 と iPad の USB 共有 bridge100 は答える。2026-11-04 実測）。
  そのあとも LAN から見つからなければ「システム設定 → プライバシーとセキュリティ → ローカルネットワーク」で lnx-server を許可する

### Mac 版のメニューバーから常駐させる（SMAppService）

Mac 版 lnx creare は lnx-server を `.app` に同梱し、メニューバーの LNX（波形のアイコン）から常駐させる（todo `mem_1CgiUS2HyVdxMAGfnfE3QX`、
前例は midistage `mem_1Cfuxqjxy6HUi7p7ByQRY4`）。`server:install` の素の LaunchAgent を置き換える形で、ラベルは同じ `tech.anycreative.lnx-server`。

| メニュー | すること |
|---|---|
| 1 行目 | サーバの今（動いている pid / 止まっている / 常駐していない / ログイン項目の許可待ち / ほかのプロセスが待ち受けを握っている）。アイコンも動いているかで変わる（`waveform` / `waveform-slash`） |
| 開始 | `SMAppService.agent(plistName:).register()`。すぐ立ち上がり、ログイン時にも立ち上がる。「システム設定 › 一般 › ログイン項目」に lnx creare の名前で載る。launchd の外のプロセス（端末の `server:run` など）が 12730 / 12731 を握っていれば出さずに案内する（「再起動」も同じ。握られたまま常駐させると KeepAlive で落ち続ける） |
| 停止 | `unregister()`。launchd が SIGTERM を送り、サーバは goodbye を出して畳む。ログイン時にも立ち上がらない |
| 再起動 | 解除 → 前のプロセスが launchd から消えるのを待つ（最大 5 秒）→ 登録。同梱の lnx-server を作り直したあとはこれで入れ替える（SDK のヘッダは、実行ファイルや plist を変えたら登録し直すよう求めている（しないと立ち上がらないことがある）） |
| ダッシュボードを開く | メインのコクピット窓（`MacCockpitView`）を前に出す。1 枚の中にサーバ稼働・heartbeat・開始／停止／再起動、Gear ステータス一覧、Desk ライブ配置マップ（`home` / `studio`）、場のサーバ一覧（Registry）、および折りたたみ式の Live Dock（「流れ」ログ／「MIDI トレース」表・絞り込み）が統合されており、サーバ停止中でもそのまま開いて操作・ログ確認ができる |
| MIDI トレースを開始 / 見る / 止める | `~/Library/Application Support/tech.anycreative.lnx-server/trace` フラグを置き消しし、`lnx-server` を再起動せずに MIDI トレースの記録をオン／オフする。「開始」「見る」はダッシュボード下部の Live Dock を「MIDI トレース」タブで開く |
| ログファイルを開く | `~/Library/Logs/lnx-server.log`（lnx-server が `--log-file` で自分で書く。`server:logs` と同じ場所） |
| iPad をペアリング… | 今の QR の画面を別の窓で。サーバが動いているときだけ |
| アップデートを確認… / 更新あり（vX.Y.Z） | GitHub Releases の最新 `appcast.xml`（Sparkle 2）を確認して更新・再起動する。定期確認は 1 日 1 回で、作業・演奏中に勝手にダイアログを出さずメニューとコクピット上部に「更新あり」を表示する。アプリ更新後、同梱 `lnx-server` の版が稼働中より新しく、かつどのアプリも Gear lease を握っていなければ自動で再起動して入れ替える（使用中なら解放を待つ） |

```bash
mise run server:uninstall   # server:install の常駐が入っていれば先に外す（入っているとメニューは「開始」を出さずに案内する）
mise run mac:install        # Release でビルドして ~/Applications に入れて開く → メニューバーの LNX → 開始
mise run mac:test           # メニューの組み立てと、同梱の中身（plist の鍵、lnx-server が走るか）を試す（build-mac-test でビルド）
```

- 同梱は `apps/ios/scripts/embed-lnx-server.sh`（`project.yml` の postBuildScripts。macOS のビルドだけ）。repo の root で `cargo build -p lnx-server`
  （Debug は dev、Release は `--release`）→ `Contents/MacOS/lnx-server` に写して、アプリと同じ identity で署名（hardened runtime）→
  `apps/ios/LaunchAgents/tech.anycreative.lnx-server.plist` を `Contents/Library/LaunchAgents/` へ。
  cargo は Xcode の env を剥がして呼ぶ（`MACOSX_DEPLOYMENT_TARGET` などが端末と違うと rustc が全部作り直す）。PATH は rustup の cargo と brew の `protoc`（club-unison の build が使う）だけ
- plist は `BundleProgram` + `KeepAlive = { SuccessfulExit = false }`（落ちたときだけ立ち上がり直す。SIGTERM で畳んだ exit 0 では起こさない）。
  launchd は plist の `~` を展開しないので、設定・証明書・名乗りはサーバの既定の置き場（`~/Library/Application Support/tech.anycreative.lnx-server/`）、ログは `--log-file` がサーバ側で `~` を展開する
- **常駐の実体は、登録した .app の中の lnx-server。** だから登録は `mac:install` で入れた `~/Applications/LnxCreare.app` から行う。
  `mac:run` の `build-mac` の .app は作り直すたびに中身が変わり、worktree を消すと行き先も無くなる（#38 が実行ファイルを `~/.local/share` へ写すのと同じ理由）。
  中身が変わったあとの次の起動は、2026-11-05 に一度だけ測った: 実行ファイルを入れ替えて（同じチーム署名、中身は別）登録し直さずに kill -9 すると、launchd は 1 秒以内に新しい実行ファイルで立て直した（ログイン時は未測定）。SDK のヘッダは、実行ファイルや plist を変えたら登録し直すよう求めている（しないと立ち上がらないことがある）ので、入れ直したら「再起動」する。
  開発用のビルドから開くと、メニューに「開発用のビルドです」と出る。そこからは登録しない
- `mac:install` は、入っている .app が開いていれば終わらせてから入れ替えて開く（ほかの置き場の lnx creare と常駐のサーバには触らない）。常駐中なら、そのあとメニューの「再起動」で新しい lnx-server に入れ替わる。置き場は `LNX_MAC_APPS` で変えられる（試験用）
- 登録・解除はメニューの操作でだけ行う（起動しただけでは登録しない）。状態は 2 秒おきに `launchctl print gui/<uid>/tech.anycreative.lnx-server` を読む
- 窓を閉じてもアプリはメニューバーに残る。終わるときはメニューの「lnx creare を終了」（サーバは常駐したまま）

### lnx creare（iOS / macOS）

```bash
mise run ios:run                              # iPad シミュレータ
mise run mac:run                              # Mac 版
LNX_IOS_SIM="iPhone 17" mise run ios:test     # 端末を変える
mise run ios:testflight                       # iOS / iPadOS 用 App Store アーカイブ作成 & 検証（-- --upload で TestFlight 送信）
mise run mac:testflight                       # macOS MAS 用アーカイブ作成 & Sparkle 除外 / App Sandbox 検証（-- --upload で TestFlight 送信）

# Xcode で開く
cd apps/ios && xcodegen generate && open LnxCreare.xcodeproj
```

`LnxCreare.xcodeproj` は生成物で git 管理外。ターゲットや設定は `project.yml` を直して生成し直す。
ファイルを足すときはディレクトリに置けば次の生成で拾われる。

### 通しで動かす

```bash
mise run server:run          # ターミナル 1
mise run ios:run             # ターミナル 2 → 同じ Mac の LNX につながり、heartbeat が脈打つ
mise run ios:test            # UI テストはサーバが居るときだけ走る（居なければ skip）
```

シミュレータと Mac 版は同じ機械の `[::1]:12730` にも直結する。実機は Bonjour で探す（iPhone / iPad で確認済み 2026-11-04、design 01）。

### 実機（iPhone / iPad）に入れる

署名チームは `3EQKG4B352`（ANYCREATIVE, K.K.）。端末はロックを解除し、USB か同じ Wi-Fi で Mac から見える状態にする。

```bash
cd apps/ios
xcodebuild -project LnxCreare.xcodeproj -scheme LnxCreare -destination 'id=<UDID>' \
  -allowProvisioningUpdates -derivedDataPath build-device build   # 初回は端末をチームに登録する
xcrun devicectl device install app --device <UDID> build-device/Build/Products/Debug-iphoneos/LnxCreare.app
xcrun devicectl device process launch --device <UDID> tech.anycreative.lnx
```

UDID は `xcrun devicectl list devices` で見る。「lnx を探しています」のまま止まるときは、端末の設定でローカルネットワークの許可を確認する（design 01 の「やってはいけない」）。

### 変更の流れ

- 既定ブランチは `master`、開発は `nightly` に積む。作業ブランチは `nightly` から切る（`CONTRIBUTING.md` は `main` と書いているが、実際の既定は `master`）
- 設計に触れる変更は、同じ PR で `docs/design` を触る（[docs/README.md](../README.md) の書き方）
- 長く走るプロセス（`server:run` など）を Claude Code から起こすときは ichimi 経由（`.claude/CLAUDE.md`）。
  LNX サーバを置いておくだけなら `server:install` で常駐させる（Claude のバックグラウンドは時間切れで殺される）
- CI にビルド・テストは無い（`.github/workflows` は Issue / PR の自動アサインだけ）。手元で `cargo test` と `mise run ios:test` を通す

## Troubleshooting

| 症状 | 原因と対処 |
|---|---|
| `mise run` のたびにツールの auto_install が走り、`cargo-edit` が rustc の版で止まる | `.mise.toml` の `[tools]` に cargo 系を書かない（2026-11-04 に外した）。Rust は rustup に任せる |
| 「iOS 27.2 のシミュレータ runtime が無い」 | `xcrun simctl list runtimes` で入っている OS を見て `LNX_IOS_OS` を合わせる（27.0 の runtime は "path not found" で起動できない。`xcodebuild -downloadPlatform iOS` で Xcode に合う runtime を入れる） |
| 端末名が合っているのに見つからない | 同名の端末が runtime ごとにある。`LNX_IOS_SIM` と `LNX_IOS_OS` の両方を指定する |
| UI テストが skip される | LNX サーバが居ない。`mise run server:run` を立ててから `mise run ios:test` |
| Hello の応答が decode できず timeout | `lnx.kdl` と `LnxProtocol.swift` がズレている。codegen は無いので手で揃える（design 01） |
| iPhone / iPad が急にペアリング画面に戻る、ログに「ペアリングしていない接続を断る」が出る | トークンの無い頃（2026-12-29 より前）のペアリングか、サーバの `pairing-token` が作り直された。Mac 版の QR を読み直す。QR を読んでも戻るなら、アプリかサーバのどちらかが古い（design 01「クライアントの認証」） |
| Bonjour で名乗らない | `--no-mdns` を付けていないか確認し、`dns-sd -B _lnx._udp` で見る。広告に失敗しても警告を出して続行する |
| 同じ Mac の `dns-sd -L` / `-G` で、lo0 など一部の NIC にしか出ない | 同じ Mac の mDNSResponder は、どれか 1 つの NIC の答えが新しいうちは他の NIC で問い直さないので、キャッシュの見え方だけで欠けることがある。名乗っているかは別の端末（iPad など）か、`mise run server:ask` で NIC ごとに直接問って確かめる |
| `server:ask` で IPv4 だけ、lo0 → en0 の順に「答えない」（IPv6 は答える） | 消えた IPv4 で multicast から抜けた巻き添え（design 01「事故のときログで何を見るか」の (b)。iPad の USB を抜いたときに出やすい）。サーバは 5 秒静かになってから自分で作り直す（ログに `mdns: Bonjour を作り直した`）。今すぐなら `kill -USR1 <pid>`、それでも戻らなければ「再起動」/ `server:restart` |
| `server:ask` が「問えない（No route to host）」 | 問う側の失敗。端末のアプリ（VP など）のローカルネットワークの許可が判定し直されている間に出る（VP の daemon を再起動した直後など）。少し置いて問い直す |
| `server:run` が「LaunchAgent で常駐している」と言って止まる | 常駐中（`server:status`）。作り直すなら `server:restart`、端末で回すなら先に `server:uninstall` |
| 常駐させたのに iPad が Wi-Fi で見つけない | lnx-server 自身のローカルネットワークの許可を確かめる（上の「常駐させる」）。`server:logs` に `bonjour: … を広告` が出ているかも見る |
| `server:*` が「Mac 版 lnx creare（メニューバー）が SMAppService で常駐させている」と言って止まる | 同じラベルを Mac 版が載せている（`launchctl print` の `managed_by` が ServiceManagement）。開始・停止・再起動はメニューから。端末で回したいときはメニューで止めてから |
| 常駐が立ち上がらない（`server:install` が「立ち上がらない」で止まる） | 出てきたログの最後を見る。ポートを別のプロセスが握っていれば `KeepAlive` が 10 秒おきに立て直し続けるので、`server:status` の待ち受けで握っている pid を探す |
| メニューバーが「…（pid N）が待ち受けを握っています」と言って「開始」を出さない | 端末の `mise run server:run` などが 12730 / 12731 を握っている（`lsof -nP -iUDP:12730`）。それを止めてから「開始」。登録済みなら、握られているあいだ常駐は 10 秒おきに落ちているので、止められないなら「停止」で常駐をやめる（許可待ちなら「登録をやめる」） |
| メニューバーが「server:install の常駐で動いています」/「…が入っています」と言って「開始」を出さない | `~/Library/LaunchAgents/tech.anycreative.lnx-server.plist` がある。`mise run server:uninstall` で外してから「開始」 |
| Mac 版のビルドが「failed to run protoc」で止まる | 同梱の script は brew の `protoc` を `/opt/homebrew/bin` か `/usr/local/bin` に探す。`brew install protobuf` |
| `mac:install` し直したのに、常駐しているサーバが古いまま | 走っているプロセスは前の実行ファイルのまま。メニューの「再起動」で入れ替える（SDK のヘッダは、実行ファイルや plist を変えたら登録し直すよう求めている（しないと立ち上がらないことがある）） |

## Status log

- 2026-12-06: iOS / iPadOS および macOS MAS 向けの App Store / TestFlight パイプライン（`LnxCreareAppStore` スキーム、`scripts/build-appstore.sh`、`mise run ios:testflight` / `mac:testflight`）と App Group `3EQKG4B352.tech.anycreative.lnx` 対応を追加した（design 04、`mem_1ChjKEmCFeYXVvckLfUfXB`）
- 2026-12-05: Mac 版に Sparkle 2（gentle reminders、メニューの「アップデートを確認…」・コクピットの「更新あり」）と同梱 `lnx-server` の自動版合わせ（`bundledServiceUpdate`）、および配布・公開タスク（`mise run mac:dist` / `mac:publish`、`scripts/build-mac-dist.sh`）を追加した
- 2026-12-02: Mac 版のメインウィンドウをオールインワン・コクピット（`MacCockpitView`）へ一本化し、メニューバーの項目を「ダッシュボードを開く」「MIDI トレースを開始 / 見る / 止める」「ログファイルを開く」「iPad をペアリング…」に整理した
- 2026-11-27: Step 2 / Step 3（`mem_1ChTKjX4gofAKD7vNcWB62`、`mem_1ChTLTLa5yr1LQ2CtNHo8p`）で `crates/lnx-protocol`, `crates/lnx-gear`, `crates/lnx-client`, `clients/swift` を追加し、`club-unison` 2.3 の記載を追記した
- 2026-11-27: Step 1（`mem_1ChTKAxCNTrpAgXr4XM1Cc`）で旧 `lnx-engine` / `lnx-cli` / Bevy `lnx-creare` を撤去したのに合わせ、Usage と Troubleshooting からそれらのコマンド記載を整理した

- 2026-11-23: `server:ask`（NIC ごとに IPv4 / IPv6 で名乗りを直接問う）を足した。`server:test` は `tasks/_lib/test` の Ruby のテストをすべて回す
- 2026-11-05: Mac 版のメニューバーから lnx-server を常駐させる（SMAppService）。`mac:install` と `mac:test` を足した。
  同梱の中身と署名（`codesign --verify --deep --strict`）、メニューの項目と読み上げ名（System Events）を確認。この Mac での登録の通し（開始・停止・再起動・kill -9・`server:*` の守り）は design 01 の Status log
- 2026-11-04: Mac 版のメニューバーに同梱する準備。サーバに `--log-file`（`~/` を自分で展開）と、`--config` 無しのときの
  state dir の設定（無ければ名乗り `lnx-<LocalHostName>` で作る）を足した。`server:*` は Mac 版が載せたジョブを降ろさない
- 2026-11-04: LNX サーバの常駐（launchd）を足した。`server:install` / `restart` / `logs` / `status` / `uninstall`、`server:run` は常駐中なら止まる。
  試験用ラベル（12740 / 12741）で install → kill -9 から立ち上がり直す → restart → uninstall（goodbye を確認）まで通した。本番の install はまだ
- 2026-11-04: Draft。`README.md`、`apps/ios/README.md`、`tasks/`、`.mise.toml`、`rust-toolchain.toml` から事実を集めて起こした。
  手順の通しは design 01 の確認（2026-11-03 / 04）に依る。README の `cargo run --bin lnx -- devices` と環境変数
  `LNX_AUDIO_DEVICE` / `LNX_BUFFER_SIZE` はコードに無いので載せていない
