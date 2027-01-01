# 01. lnx サーバと lnx creare の常時接続

> **Status**: Draft（Status log 参照）
> **Related**: [spec 01](../spec/01-core-concept.md)（場の同期）、[spec 02](../spec/02-creare.md)（統合のハブ）、[design 02](02-architecture.md)（全体の構成）、`mem_1Cgfoo741LiQbchNsvJrY6`（起票・裁定）
> **対象**: `crates/lnx-server/`, `apps/ios/LnxCreare/Link/`, `apps/ios/LnxCreare/Screens/`, `apps/ios/LnxCreare/Mac/`

## Abstract

iPad の lnx creare は、LNX サーバへ 1 本の常時接続（Unison Protocol / QUIC）を張る。
アプリからは request、サーバからは event。サーバは名乗り（Welcome）と心拍（Heartbeat）を返し、
知っているサーバの一覧（registry）を持つ。一覧から選ぶと、iPad の画面がそのサーバ用に切り替わる。

第一区切りではサーバを開発中の Mac で立てる。Raspberry Pi への配置は次。

## Architecture

```mermaid
graph LR
    subgraph iPad["lnx creare（iPad）"]
        Finder["LnxFinder<br/>Bonjour _lnx._udp<br/>（シミュレータは localhost）"]
        Sup["LinkSupervisor<br/>状態機械・再接続・無音の見張り"]
        Transport["UnisonLnxTransport<br/>club-unison Swift client"]
        Route["ScreenRoute<br/>connecting / pairing / lnxHome / remote"]
        Finder --> Sup --> Route
        Sup --> Transport
    end
    subgraph Mac["lnx-server（Mac、次は Pi）"]
        Session["channel session<br/>Hello → Welcome<br/>Heartbeat 1Hz"]
        Registry["channel registry<br/>List → ServerList<br/>RegistryChanged"]
        Config["lnx-server.toml<br/>既知サーバの固定リスト"]
        Bonjour["mdns-sd<br/>_lnx._udp 広告"]
        Config --> Registry
    end
    Transport == "QUIC :12730（1 本・双方向）" ==> Session
    Transport ==> Registry
    Bonjour -. 名乗り .-> Finder
    Registry -. 一覧 .-> Route
```

### 分岐の答え（GO で決まったこと）

| 分岐 | 答え | 理由 |
|---|---|---|
| ハブの形 | **紹介型（A案）**から。LNX は一覧を返し、相手には iPad が直接つなぐ | Unison は今 1 対 1。経由型（中継）は Unison の Hub 層ができたら載せ替える |
| 画面の切り替え | **内蔵 2 画面**（LNX 自身の画面、相手の名前だけ出す汎用画面） | サーバが画面を配る案（C）は北極星。まず切り替わる体験を作る |
| サーバの場所 | **Mac** | 「別に今ラズパイいらないね。ここのサーバで良いわ」 |
| iPad 側の接続 | **club-unison の Swift client**（Rust / UniFFI は使わない） | SDK があり配布実績もある。Rust コアは音の段で |
| 再接続 | **アプリが持つ**（Unison の client は意図的に auto-reconnect しない） | 倍々の間（0.5 秒 → 上限 10 秒）。心拍が止まったら切れたとみなす |
| 信頼 | サーバは保存した自己署名（起動ごとに作り直さない）。アプリは同じ機械（localhost）なら手元用の口 `[::1]:12731` で得た証明書に pin し（得られなければ `skipVerify`）、LAN のサーバは **QR でペアリング**した leaf 証明書に `TrustPolicy.pinned` | TOFU（初回を信頼）は club-unison に証明書を取り出す口が無い。ビルド時の同梱はサーバが増えると破綻する（裁定 2026-11-04、`mem_1Cgghdxbp4bGRPyQccDFDn`） |
| 経路が変わったとき | Bonjour の結果が変わるたび、広告中の先を**全部解き直す**（解けている先も）。LAN の先へのつなぎ直しが 2 回続けて失敗したら、Finder に解き直しを頼む（`needsFreshAddress` → `refresh()`、3 秒に一度まで）。前のアドレスは新しいのが解けるまで残す。今の先は名前で照合する（アドレスが変わっても別のサーバへ飛ばない）。つながっていて健全な間は、同じサーバ（名前）の別アドレスには張り替えない（`shouldSwitch`）。張り替えるのはつなぎ直しに入ってから。Wi-Fi と USB の両方があると、解き直すたびに解けるアドレスが入れ替わり、つながったまま経路を 4 秒で 2 回行き来した（2026-11-23） | iPad の USB を抜いたら、Bonjour の名前は残ったまま USB 側のアドレスだけが消え、アプリは消えたアドレスに 21 回つなぎ続けた（2026-11-23 の実機） |
| 音 | この区切りでは出さない | lnx-engine の接続は次 |

### 「常時接続」の iOS での意味

背面に回るとアプリは止まり、QUIC は切れる。実際の意味は
**前面にいる間は常時、戻ったら即つなぎ直す、サーバ側に状態を預けない**。
再接続のたびに Hello からやり直し、一覧は List で取り直す。

## Data Model

スキーマの正本は `crates/lnx-server/schemas/lnx.kdl`（`unison schema-lint` を通す）。
Swift 側の写しは `apps/ios/LnxCreare/Link/LnxProtocol.swift`（codegen は無い。手で揃える）。

| channel | request → returns | event | 備考 |
|---|---|---|---|
| `session` | `Hello{client, client_version}` → `Welcome{server_name, server_version, server_time_ms}` | `Heartbeat{seq, uptime_ms}` | 心拍は Hello のあと 1 秒ごと。最初の 1 拍は即座 |
| `registry` | `List{}` → `ServerList{servers}` | `RegistryChanged{servers}` | event は差分ではなく snapshot 全体 |
| `rack` | `GetSnapshot{}` → `RackSnapshotReply{snapshot}` / `AssignGear`・`SelectRackProfile`・`SaveRackProfile`・`DeleteRackProfile`・`ReorderRack`・`UpdateGearMeta`・`ForgetGear`・`ForgetClient` → `RackActionReply{ok, error_code?, error?, snapshot}` | `RackEvent{kind, snapshot}` | ペアリング認証必須。`runtime.hello` を呼ばずに Mac の実機材 `Snapshot` を同期・操作し、指紋（`gears` / `clients` / `rack`）変化時のみ push |

### ペアリングの QR（サーバ → アプリ）

```
lnx://pair?v=1&name=<サーバ名>&token=<ペアリングトークン>&cert=<leaf 証明書 DER の base64url、padding なし>
```

- `token` はサーバに提示する秘密（256 bit の base64url、43 文字）。URL と QR は秘密として扱う（下の「クライアントの認証」）。トークンの無い頃のサーバの URL には無く、アプリはそれも読む

- `name` はサーバの名乗り（`cfg.name`、例 `lnx-mac`）で、Bonjour の TXT の `name` と同じ値。アプリは Keychain（service `tech.anycreative.lnx.pin`、account = name）に DER を置き、Bonjour で見つけた先の TXT の `name` で引く（TXT に無い古いサーバはインスタンス名）
- club-unison Swift の `pinned` は leaf DER の**バイト一致だけ**を見る（hostname / SAN は見ない）。だからサーバは証明書を**作り直してはいけない**（作り直すと pin が外れ、アプリは「ペアリングし直す」まで回り続ける）
- 読み取りは VisionKit の `DataScannerViewController`（実機のみ）。読めない機械（シミュレータ、Mac）は同じ文字列を貼る
- `cert` は `SecCertificateCreateWithData` で証明書として読めるものだけ受け取る（壊れた QR を pin にすると回り続ける）
- QR を出すのは **Mac 版**（裁定 `mem_1CggiZeAYrK7rqz3VNpszU`）。ホームの「iPad をペアリング」→ 手元用 `[::1]:12731` に `skipVerify` でつなぎ `pairing.Get` → `PairingCode` で読めるか確かめてから `CIQRCodeGenerator` で出す（`PairingOffer` / `PairingOfferView`）

`servers` の 1 件（`ServerEntry`）: `id`（例 `club.field`）, `name`（例 `#studio`）, `kind`（画面の選択に使う）, `host`, `port`。
設定ファイル（TOML）の `[[servers]]` がそのまま一覧になる。例は `crates/lnx-server/lnx-server.example.toml`。

Swift の channel meta は **1 channel に 1 つの Event 型**しか持てない（`StreamChannelMeta.Event`）。
だから registry の変化は「現れた / 消えた」の 2 種類ではなく、snapshot 1 種類にした。

### クライアントの認証（ペアリングトークン）

証明書の pin はアプリがサーバを確かめるためのもの。証明書は TLS で誰にでも見えるので、サーバがアプリを確かめる役には立たない。
そこで `[::]:12730` は、ペアリングトークンを提示した接続だけに応える（F-06、2026-12-29）。

- **作る・置く**: 最初の起動で OS の乱数から 256 bit を作り、証明書と同じ置き場の `pairing-token` に 0600 で置いて使い続ける（`identity::PairingToken`）。証明書だけの置き場には足すだけで、証明書は変えない
- **配る**: ペアリング URL だけ。同じ Mac のアプリは `[::1]:12731` の `pairing.Get`、iPhone / iPad は QR で受け取る。常駐のログには URL を出さない（端末での起動と `--qr` では出す）
- **隠す**: トークンを持つ型（Rust の `PairingToken`、Swift の `PairingCode` / `LinkAccess` / `PairingInfo` / `PairingOffer`）は、文字列にしても中身を出さない
- **提示する**: アプリはつないだ直後、channel を開く前に `unison.auth` の `Authenticate` へ token の UTF-8 をそのまま渡す（`LinkAccess.connect`。アプリの本体への接続はすべてここを通る）。同じ機械のサーバには、手元用の口で得た証明書に pin してから渡す
- **確かめる**: サーバは定数時間で比べる。`session` / `registry` / `console` / `field` は `serve::register_paired` で登録し、認証していない接続の要求には error `{"code":"unauthenticated"}` を返して閉じる。event も流さない
- **古いペアリング**: トークンの無い pin（この版より前の QR）でつなぐと断られる。アプリはつなぎ直しを続けずにペアリング画面を出すので、QR を一度読み直す。証明書は公開なので、証明書だけのペアリングを通す抜け道は作れない
- **版の組み合わせ**: 新しいアプリは古いサーバにもつながる（URL に token が無ければ提示しない。認証の口が無ければ提示を省く）。古いアプリは新しいサーバにつながらない（アプリの更新が要る）
- **取り消す**: `pairing-token` を消してサーバを立て直すと作り直され、すべての端末がペアリングし直しになる。端末ごとの取り消しは無い

守らないもの（分かって残している）:

- **同じ Mac のほかのプロセス。** `[::1]:12731` はループバックなら誰にでもトークンを渡す（App Sandbox の中でもネットワークの許可があれば届く）。守りの線は LAN との境目
- **ペアリング済みの端末どうしの権限の差。** `RegisterAgent` や `ControlDaemon` も、ペアリング済みの端末ならどれでも使える

## Implementation

### サーバ（Rust、`crates/lnx-server`）

- `serve::build(cfg, &token)` が `ProtocolServer` を組む。`with_identity(name, VERSION, "club.chronista.lnx")` → `enable_discovery(LNX_KDL)` → `enable_auth`（ペアリングトークン）→ `register_paired("session" | "registry" | "console" | "field")`
- `serve_session`: `Hello` で Welcome を返し、心拍タスクを 1 本起こす（多重 Hello では張り直さない）。`recv` が閉じたら心拍を止める
- `serve_registry`: `List` で `Registry::snapshot()`、`watch` の変化を `RegistryChanged` で押し出す
- `Registry` は `tokio::sync::watch` の `Sender` を正本に持つ（`send_replace` で購読者ゼロでも更新できる）
- `Advertiser`（mdns-sd）が `_lnx._udp` を広告する。広告は手元用と本体の両方の待ち受けを bind できてから始める（確保できずに落ちるプロセスに、goodbye で本物の記録を消させない。試験は `tests/startup.rs`）。TXT に `name`（名乗り = QR の name）と `version` と `protocol=unison`。Bonjour のインスタンス名は同名が二つあると「lnx-mac (2)」に改名されるので、アプリは pin の鍵に TXT の `name` を使う
- 待ち受けは `[::]:12730`（UDP / QUIC、dual stack）。cert は `identity::ServerIdentity` が一度だけ作って保存した自己署名（`--state-dir` / `LNX_SERVER_STATE`、既定は `~/Library/Application Support/tech.anycreative.lnx-server` の `cert.pem` と `key.pem`、鍵は 0600）。起動時にペアリング用の QR と URL（`lnx://pair?v=1&name=<名乗り>&token=<トークン>&cert=<leaf DER の base64url、padding なし>`）を端末に出す（QR は `--qr` のときだけ。ふだんは Mac 版が窓に出す。秘密を含むので常駐のログには出さない）。`--no-mdns` / `--name` / `--config` / `--log-file` / `LNX_SERVER_ADDR`
- 止め方: SIGTERM（launchd の `bootout` / `kickstart -k`）と SIGINT（Ctrl-C）を main の最初で受け、待ち受けを畳んで抜ける。
  `Advertiser` の drop は goodbye（TTL 0）の取り下げを最大 1 秒待ち、mdns-sd が +120ms に予約する再送が出るまで 200ms 置いてから、
  daemon の停止をまた最大 1 秒待つ（待たずにプロセスが抜けると送られず、幽霊が残る。shutdown は再送の予約を捨てる）。
  ログは端末でなければ色の制御文字を入れない（常駐のログはファイル）。試験は `tests/shutdown.rs`（実プロセスにシグナルを送る）
- Bonjour の作り直し: mdns-sd の daemon は専用のスレッド（`mdns-keeper`）が持ち、出来事をログに出し、IPv4 の `IpDel` を受けたら daemon を作り直して名乗り直す
  （消えた IPv4 で multicast から抜けると XNU が別の NIC の membership を外し、mdns-sd は気づかない。「事故のときログで何を見るか」の (b)）。
  いつ作り直すかは純粋な `RebuildPlan`（試験は `tests/advertise.rs`）:
  - 引き金は IPv4 の `IpDel` だけ（IPv6 は index で抜けるので巻き添えが無い）
  - 最後の引き金から 5 秒（`REBUILD_QUIET`、mdns-sd の IP check と同じ間）静かになってから。USB を差すと en9 の 169.254 と bridge100 の 192.168.234.1 が続けて出入りするので、続けて来る `IpDel` を一回にまとめる
  - 作り直し同士は 30 秒（`REBUILD_MIN_GAP`）空ける。作れなかったときも 30 秒おいて試し直す（NIC がばたついても嵐にしない）
  - daemon が思いがけず止まっていたら（出来事の受け口が閉じる）、5 秒おいて作り直す
  - SIGUSR1 は間を待たずにすぐ作り直す（試験と、名乗りに答えなくなったときの当座の手当て）

  作り直しの順は、新しい daemon を作る → 古いほうを shutdown（goodbye が出る）→ 新しいほうで probe を飛ばしてすぐ名乗る。
  ただし一度でも改名（NameChange）していたら、作り直しでも probe する。mdns-sd が名前のぶつかりを見るのは probe 中の名前だけで、改名の結果も daemon ごとに持つ。
  probe を飛ばすと元の名前に戻り、LAN にいる同じ名前の相手の記録を cache-flush で押しのける（同じ名前の試験用サーバを 2 つ立てて確かめた。作り直した側は `(2)` に改名し直し、元の名前は相手の port のまま）
  このときは probe → ぶつかって改名 → 新しい名前でもう一度 probe となり、名乗るまで 1.5 秒ほどかかり得る。goodbye の 1 秒より遅いので、`(2)` の記録は LAN のキャッシュからいったん消えて戻る見込み（相手を押しのけないことと引き換え）
  goodbye を受けた側は記録を 1 秒後に消すので、それより先にアナウンスが届けば消えない。2026-11-23 に別名（`lnx-rebuild-check`、12748 / 12749）で SIGUSR1 を 5 回試した結果:
  - アナウンスは goodbye の 2〜3 ms 後に出た
  - 同じ Mac の `dns-sd -B` に Rmv は一度も出ず、消えたのは SIGTERM の後だけ
  - en0 から 0.2 秒おきに直接問うと、入れ替わりの瞬間に送った 1 問だけ答えが無かった（5 回中 1 回。次の問いには答えた）

  残る隙は、Wi-Fi で最初のアナウンスだけが落ちたとき。mdns-sd の 2 度目のアナウンスは約 1.1 秒後で、1 秒の期限より遅い。iPad のキャッシュからは 0.1 秒ほど消えてすぐ戻る見込み（未確認）
- 常駐: この Mac では launchd のユーザー LaunchAgent（`tech.anycreative.lnx-server`、`RunAtLoad` + `KeepAlive`）。
  `tasks/_lib/agent.rb` が plist を組み、`server:install` / `restart` / `logs` / `status` / `uninstall` が出し入れする（guide 01）。
  証明書は `server:run` と同じ既定の置き場を使う（pin を外さない）。実行ファイルは `~/.local/share/lnx-server/bin` へ写したものを指し、
  設定は `~/Library/Application Support/tech.anycreative.lnx-server/lnx-server.toml`（無ければ example から写す）
- 設定と名乗り: `--config` が無ければ、証明書と同じ置き場の `lnx-server.toml` を読む。それも無ければ、最初の起動で
  名乗り（`--name` があればそれ、無ければ `lnx-<LocalHostName を小文字に>`）・既知サーバ無しで作って保存する（`ServerConfig::load_or_create`。同じ置き場の一時ファイルに書いてから hard link で無いときだけ置くので、書きかけの空ファイルは残らず、同時に立ち上がっても取り合わない。読むときは `name` が無ければ止まる）。
  名乗りは iPad が pin を引く鍵なので、証明書と同じく一度決めたら使い続ける（`lnx` 固定だと LAN に 2 台あると改名でぶつかる）
- ログの置き場: `--log-file <path>`（`LNX_SERVER_LOG`）は先頭の `~/` を自分で展開し、stdout / stderr をそのファイル（追記）へ dup2 で向ける。
  tracing を始める前に向けるので、最初の行も panic も入り、色は付かない（ペアリング URL は秘密を含むので出さない）。SMAppService の plist は `~` を展開せず
  StandardOutPath に家のパスを書けないための口（試験は `tests/startup.rs`）
- Mac 版 lnx creare（メニューバー）が lnx-server を同梱し、SMAppService で同じラベル `tech.anycreative.lnx-server` を載せる（mac lane）。
  launchd は同じラベルを二つ載せないので、`server:install` の LaunchAgent とは二重に立たない。`server:*` のタスクは
  launchd の持ち主が `managed_by = com.apple.xpc.ServiceManagement`（`launchctl print`）のものをアプリのジョブとみなし、降ろさずに止まってメニューを案内する
  （plist の有無では決めない。#38 の plist が残っていても消えていても取り違えない）
- Mac 版の常駐（SMAppService）: Mac 版 lnx creare が lnx-server を `.app` に同梱し（`Contents/MacOS/lnx-server`、アプリと同じ identity で署名）、
  `Contents/Library/LaunchAgents/tech.anycreative.lnx-server.plist` をメニューバーの「開始」で `SMAppService.agent` に登録する（前例 midistage `mem_1Cfuxqjxy6HUi7p7ByQRY4`）。
  アプリの側は、`server:install` の plist が残っていれば登録せずに `server:uninstall` を案内する（同じラベルなので、走っているのはそちら）。
  常駐が走っていないのに launchd の外のプロセスが 12730 / 12731 を握っていれば（`lsof -F pcn`。常駐自身の pid は除く）、「開始」「再起動」を出さずに握っている pid を案内する（`ServerPhase.portTaken`。2026-11-05 の事故の守り）。
  登録済みで落ち続けているとき・許可待ちのときは「停止」（許可待ちは「登録をやめる」）だけ出す。見張り（2 秒おき）の lsof は常駐が走っていないときだけ回し、
  開始・再起動の前には必ず読む。見張りでも開始・再起動の確認でも、外のものに見えたら launchd を読み直す（開始の直後や KeepAlive がちょうど起こし直したとき、launchd を読んだあとで常駐が bind していることがある）
  `KeepAlive = { SuccessfulExit = false }`（SIGTERM で畳んだ exit 0 は起こし直さない）。plist は `~` を書けないので、設定・名乗り・証明書はサーバの既定の置き場、ログは `--log-file`。
  停止 = 登録の解除、再起動 = 解除 → 前のプロセスが消えるのを待つ → 登録（SMAppService の unregister は reap を待たない）。
  常駐の実体は登録した .app の中の実行ファイルなので、登録は `mac:install` で `~/Applications` に入れた .app から（`build-mac` の .app は作り直しのたびに変わる）。
  入れ直したら「再起動」で登録し直す（SDK のヘッダが実行ファイルを変えたら登録し直すよう求めている。2026-11-05 に一度だけ測った: 実行ファイルを入れ替えて（同じチーム署名、中身は別）登録し直さずに kill -9 すると、launchd は 1 秒以内に新しい実行ファイルで立て直した。ログイン時は未測定）。アプリ側は `apps/ios/LnxCreare/Mac/`、手順は guide 01
- 試験は実 QUIC で回す（`tests/link.rs`）: `listener("[::1]:0").spawn()` → `ProtocolClient::new(QuicClient::insecure_localhost())`

### アプリ（Swift、`apps/ios/LnxCreare/Link`）

- `LnxTransport` / `LnxSession` が接続の抽象。実物は `UnisonLnxTransport`（connect / openChannel / request を**すべて timeout で包む**）、テストは `FakeTransport`
- `withTimeout`（`Link/Timeout.swift`）: 各呼び出しに短い期限を付ける（connect 5 秒、openChannel / hello / List 3 秒。club-unison 2.3.0 の既定は request 30 秒・openChannel 5 秒で、心拍の見張りには長い）。処理と期限を構造化しない Task で競わせ、先に終わった方で一度だけ戻る。外からの cancel でもすぐ戻る。遅れて成功した値は `onLateSuccess` へ（connect は接続を閉じる）。club-unison 2.2 までは待ちが cancel に応じず、`withThrowingTaskGroup` だと期限で戻れなかったのがこの形の由来
- `LinkTrust.decide(target, pins)`: localhost は `.connect(LinkAccess(trust: .skipVerify))`（つなぐときに `LinkAccess.resolved` が手元用の口で得た証明書とトークンに置き換える）、ペアリング済みの LAN は `.connect(LinkAccess(trust: .pinned(der), token:))`、未ペアリングは `.needsPairing(name)`。`PinStore` の実物は `CachedPinStore.shared`（Keychain の上の cache をアプリ全体で 1 つ。画面が 0.5 秒ごとに pin の有無を見るので、Keychain は名前ごとに一度だけ読む。窓ごとに作ると解除・ペアリングが他の窓に届かない）、テストは `MemoryPinStore`
- `LinkSupervisor`（`@MainActor @Observable`）: `idle → connecting(attempt) → connected(Welcome) → reconnecting(attempt, delay)`。
  未ペアリングの LAN の先では `needsPairing(serverName)` で止まり、つながない。`paired(code)` で pin を残してつなぎ直す。
  `requestPairing()` は再接続中の画面の「ペアリングし直す」から呼ぶ（LAN の先だけ）。前の pin が残っていれば `cancelPairing()` で戻れる。
  ホームの「ペアリングを解除」（下のボタンと右上のメニューの両方、確認は一段）は `unpair()`（pin を消してペアリング画面へ。iPhone / iPad の LAN の先だけ）。Mac 版の「iPad をペアリング」もボタンと右上のメニューの両方。アプリを消しても Keychain の pin は残るので、やり直しはこちらで
  `paired(code)` は今の先と名前が同じ QR だけ受け取る（違う・今の先の名前が分からないときは false）。
  接続の世代（epoch）を持ち、止める・解除・切り替えのたびに進める。古い世代のタスクは状態を書かない（cancel 後に遅れて戻った応答が connected を書き戻さない）。
  `reconnectNow()` はつなぎ直しの待ちを飛ばす。前面に戻ったとき（`scenePhase == .active`）と、窓が戻って idle のときに `RootView` が呼ぶ。
  窓を開けたら心拍・一覧・切断・無音を並行に見張り、どれかが終わったら畳んでつなぎ直す。
  無音の見張りは**最初の心拍が来てから**数え始める（`unison mock` のように心拍を出さない相手を切らない）
- `BackoffPolicy`: 0.5 秒から倍々、上限 10 秒
- `LnxFinder`: 実機は Bonjour（`NWBrowser` の `.bonjourWithTXTRecord` → UDP の "接続" で host:port に解く）。見つけた先は `.host(address, port:, name: TXT の name、無ければインスタンス名)`。
  解けた先は service ごとの帳簿（`FoundTargets`）に載せ、Bonjour から消えた service の先は忘れる。browse の結果が変わるたびに、解けている先も解き直す（経路が変わるとアドレスが変わる）。解決が 5 秒で決まらない・失敗したら、広告が残っている間は IPv4 / IPv6 を交互に試し直す。browser が失敗したら作り直す。
  実機はペアリング済みの先を優先し（LAN に別の `_lnx._udp` が居ても縛られない）、無ければ先頭（IPv4 が前）。
  シミュレータと Mac は常に `[::1]:12730`（カメラで QR を読めず、同じ機械のサーバで足りる。Mac から別の LNX へつなぐのは次）
- `ScreenRoute.resolve(state, selection)`: つながるまで `connecting`、つながれば `lnxHome`、選べば `remote(server)`、ペアリングが要れば `pairing(serverName)`
- `RemoteServer.endpointLabel`: 画面用の `host:port`。`Text("\(port)")` は桁区切り（7,879）になるので文字列で組む

### 開発の回し方

```bash
mise run server:install  # Mac で LNX サーバを常駐させる（launchd。ふだんはこれ）
mise run server:run      # 端末で LNX サーバ（example.toml の一覧つき。常駐中は止まって案内する）
mise run server:test     # cargo test -p lnx-server（実 QUIC の往復を含む）と常駐タスクのテスト
mise run ios:test        # Swift の単体テストと UI テスト（iPad シミュレータ）
mise run ios:run         # ビルド → シミュレータへインストール → 起動
```

タスクの実体は `tasks/` 以下の Ruby（mise の file task）。偽サーバが要るときは `unison mock --schema crates/lnx-server/schemas/lnx.kdl --addr '[::1]:12730'` を直接打つ。

テストは三層。Rust は `tests/link.rs` が実 QUIC で Hello → 心拍 → List を往復する。Swift の単体テストは
`FakeTransport` で supervisor の状態機械を回す。`LnxCreareUITests` は実サーバ相手に一覧をタップして画面が
切り替わり戻ることを見る（サーバが居なければ skip。`mise run server:run` を立ててから `mise run ios:test`）。
シミュレータの端末は `LNX_IOS_SIM` と `LNX_IOS_OS` で選ぶ（同名の端末が runtime ごとにあるため）。

## 事故のときログで何を見るか

「iPad が LNX を見つけない / 解決が時間切れ」のとき、サーバが LAN 側で名乗りに答えているかを、ログと直接の問い合わせで切り分ける。

- **ログ:** 常駐（Mac 版のメニュー、`server:install`）は `~/Library/Logs/lnx-server.log`（`mise run server:logs`）。
  mdns-sd の出来事を `mdns:` で始まる行で出す（`advertise::describe_event`）。立ち上がりに、名乗った NIC ごとの `mdns: 名乗った <名前>（<ホスト>:<NIC>）` が出る
- **直接問う:** 同じ Mac の `dns-sd -L` / `-G` は mDNSResponder のキャッシュの見え方で、当てにならない。
  NIC ごとに legacy unicast（エフェメラルな port から 224.0.0.251 / ff02::fb へ SRV を問う）で、IPv4 と IPv6 を別々に問う。
  `mise run server:ask [名前]`（既定は常駐の名乗り。`tasks/_lib/mdns_ask.rb`）。問い合わせを送るだけで、サーバには何も書かない。
  「問えない（No route to host）」は問う側の失敗で、端末のアプリ（VP など）のローカルネットワークの許可が判定し直されている間に出る
  （2026-11-23、VP の daemon を再起動した直後の約 20 秒）。少し置いて問い直す

| 形 | NIC ごとに問った結果 | ログ |
|---|---|---|
| (a) ローカルネットワークの許可 | lo0 は答え、LAN 側（en0 など）は IPv4 も IPv6 も答えない | `mdns:` の出来事が無いまま黙る。常駐の初めての起動では、判定がつくまでの数秒だけ起きる |
| (b) XNU の巻き添え | IPv4 だけ、join の早い NIC から順に答えない（lo0 → en0 → …）。IPv6 は答える | その前に `mdns: アドレスが消えた <IPv4>（IPv4）`（warn）。bridge100（iPad の USB）の抜き差しで起きやすい。5 秒後に `mdns: Bonjour を作り直した`（warn）が出て戻る |
| (ii) 改名 | 元の名前で問うと、その NIC だけ答えない（改名後の名前なら答える） | `mdns: 名前がぶつかって改名した <元> → <新>（<RR>、<NIC>）`（warn）。作り直しのあとにも同じ行が出る（probe し直して改名し直す） |

- **戻し方:** (b) はサーバが自分で作り直す（上の「Bonjour の作り直し」）。手で今すぐ作り直すなら `kill -USR1 <pid>`（ログに `SIGUSR1 を受けたので Bonjour を作り直す`）。
  それでも戻らなければサーバを立て直す（Mac 版のメニュー「再起動」、`server:restart`）。mdns-sd 側の直し（消えたアドレスで leave しない）は上流に報告した（keepsimple1/mdns-sd#557）
- **深く追うとき:** `RUST_LOG=info,mdns_sd=debug` で mdns-sd の中のログがそのまま出る（受けた packet ごとに出るので常駐には多すぎる。Mac 版では plist の EnvironmentVariables）
- `get_metrics()` の定期の debug 出力は入れていない。上の 3 つは出来事で見分けられるため。要るなら間隔をここに書いてから足す

## やってはいけない

- **手元用の listener を `[::]` や LAN のアドレスに bind しない。** ペアリング URL（= 本体を使える秘密）を誰にでも渡すことになる。`serve::loopback_only` が起動時に断る
- **`[::]:12730` に channel を足すとき、`register_channel` を直に呼ばない。** 認証の無い口が LAN に開く。`serve::register_paired` を使い、`tests/auth.rs` の一覧に要求を足す
- **ペアリング URL やトークンをログに出さない。** `PairingToken` の Debug は中身を隠すが、`expose()` した文字列は隠れない

- **request を timeout なしで await しない。** 応答が消えると永遠に固まり、再接続も起きない（Ladyland の fieldd で踏んだ実例）
- **`withTaskGroup` の `addTask` に `@MainActor` 付きの閉包を渡さない。** Swift 6.4 の isolation checker が「解けない」と言って止まる。子は nonisolated にし、状態の更新だけ `@MainActor` のメソッドへ渡す
- **スキーマを変えたら `LnxProtocol.swift` も同じ PR で。** codegen は無く、ズレると Hello の応答が decode できずに timeout になる
- **mdns-sd の TXT はタプルの slice で渡さない。** `IntoTxtProperties` は `HashMap<String, String>` と `Vec<TxtProperty>` だけ
- **Swift の 1 channel に複数の event 型を置かない。** `Event` は 1 つ。種類が要るなら payload に `kind` を持たせるか channel を分ける
- **実機で「lnx を探しています」のまま動かないときは、まず「ローカルネットワーク」の許可を疑う。** 許可しないと Bonjour は何も返さない。アプリを消して入れ直すと聞き直す（iPad の実例 2026-11-04）
- **実機の足跡は stderr に出す。** stdout はパイプ先でバッファされ、`devicectl … --console` に届かない。`--console` の devicectl を殺すとアプリも終わる。行の頭に時刻（その機械の時刻、ミリ秒）を付けている。**ログは起動ごとに別のファイルへ取る**（同じファイルに `>` で取り直すと、前の起動の区間が消える。サーバ側の出来事と突き合わせられなくなった実例 2026-11-04）
- **同じ Mac で、本番と同じ名前の lnx-server をもう一つ立てない。** 試験は別の `--name` か `--no-mdns`。
  Bonjour を始めてから落ちると goodbye を出し、動いている本物の記録（SRV / TXT / A）を LAN 中のキャッシュから消す。
  （2026-11-05 から、port を確保できずに落ちるものは名乗らない。それでも、別の port で立った同じ名前のものは名乗って落ちる）
  改名（`lnx-mac (2)`）してから落ちても、共有しているホスト名 `lnx-mac.local` の A / AAAA を消す（2026-11-04 に同じ mdns-sd で再現）
- **ほかの lnx-server が 12730 / 12731 を握っているうちに、Mac 版の「開始」で常駐させない。** 同梱の lnx-server は bind に失敗して exit 1 し、`KeepAlive` で 10 秒おきに立ち上がり直し続ける。bind の前に Bonjour を始めていた版では、そのたびに同じ名前で名乗っては goodbye を出し、握っている本物の記録を LAN から消した（2026-11-05 06:46〜07:28、端末の `server:run` が握っている間に「開始」され、244 回。System Events でメニューを読んだ操作が「開始」を押した）。今は bind してから名乗る（#40）が、落ち続けるのは同じ
- **常駐中に `server:run` で二つ目を立てない。** 古いサーバを止めても `KeepAlive` で立ち上がり直して取り合う（`server:run` は止まって案内する）

## 関連 / 未決

- 経由型（iPad は LNX と 1 本だけ、LNX が中継）は Unison の Hub 層の仕事。LNX で先行実装してよい
- registry の生きた供給源（VP daemon の `registry.list`、Ladyland の fieldd）、Pi 配置、音（lnx-engine）は次の区切り
- QR のカメラ読み取りは iPad（iPad13,16）の実機で確認済み（2026-11-04）。iPhone は未
- Bonjour 探索は iPhone 16 Pro と iPad（iPad13,16）の実機で確認済み（2026-11-04）。解決は IPv4 を優先し、だめなら IPv6（scope つき）
- macOS のローカルネットワークの許可は、端末から立てたサーバでは端末のアプリ（VP など）に、常駐（LaunchAgent）では lnx-server 自身に掛かる。
  常駐の初めての起動では、判定がつくまでの数秒、en0 の問い合わせに答えない（lo0 と bridge100 は答える。2026-11-04 実測）。
  ad-hoc 署名のまま作り直した実行ファイルでも、restart の 3 秒後には en0 で答えた（2026-11-04、一度の観測）
- 2026-11-04 07:08〜07:20 に、端末から立てたサーバ（pid 72720）が LAN 側（en0 / bridge100）で SRV / A に答えなくなり、iPad が解決できなかった。
  原因は未確定（サーバのログと iPad の 07:00〜07:19 のログが残っていない）。候補は二つ。
  (a) 07:08 に VP と Claude のセッションが立ち上がり直し、サーバの許可の持ち主（親のアプリ）が消えた。常駐ならこの筋は起きない。
  (b) mdns-sd が消えたアドレスで multicast から抜け、XNU が別の NIC の membership を外す（カーネルの挙動は実験で確認済み）。
  次に起きたら、常駐のログ（`server:logs`）と時刻で突き合わせる
- 2026-11-06 20:1x に Mac 版の常駐（pid 26369）で同じ形が生きたまま出た。IPv4 は en0 と lo0 が答えず bridge100 だけ答え、IPv6 は en0 と lo0 が答えた。
  (b) の形そのもの（(a) なら lo0 は塞がれず、en0 の IPv6 も塞がれる）。引き金は bridge100 の IPv4 が 2 回消えたこととみられるが、unified log が残っておらず時刻は不明
- 2026-11-23 の実機確認（昼）で、A の前の常駐（pid 729）は、iPad の USB を一度差して抜いただけで、lo0 と en0 の IPv4 が両方答えなくなった（IPv6 は答える）。
  巻き添えは、差したときに 1 つ、抜いたときに 1 つ出たと読む（この版は `mdns:` の出来事を出さないので、下の流れは夜の観測と mdns-sd のソースからの推定）:
  - **差したとき**: USB の en9 は、まず自己割り当ての IPv4（169.254.x）を得る。約 3 秒後に bridge100 の一員になり、IPv4 も IPv6 も失う（system log の `LINKLOCAL en9: setting 169.254…` → `bridge_set_lro: en9`。13:52:31 → 13:52:34）。
    アドレスを全部失った NIC は、mdns-sd が消えた NIC と扱い、消えた 169.254 で抜けるので、join の早い lo0 が外れる
  - **抜いたとき**: bridge100 が消え（13:56:25）、mdns-sd は消えた 192.168.234.1 で抜けるので、次の en0 が外れる。
    同時に外れる en9 と anri0 は抜けない。en9 は差した時点で mdns-sd の一覧から外れている（169.254 は bridge に入った時点でカーネルから消える。夜の同じ形で IpDel を確かめた。
    configd は 13:56:25 に外そうとして Device not configured で失敗しているが、帳簿の上だけ）。anri0 は IPv6 のリンクローカルだけ

  抜き差しの回数ではなく、アドレスを全部失う NIC の、最後の IPv4 の数だけ外れる（IPv4 だけ消えて IPv6 が残る NIC は抜けない）。
  11/6 の形（lo0 と en0 が黙り、bridge100 だけ答える）も、差して抜いて、また差した流れと合う（時刻の記録は無い）
- 2026-11-23 の実機確認（夜）で、A を入れた常駐（pid 5357、nightly bafe757）が、USB を差したときに自分で作り直した。
  mdns-sd は 19:07:18.857 に en9 の 169.254.213.227 を見つけ（configd が付けたのは 19:07:16.266）、19:07:19.612 に失ったと報せた（`mdns: アドレスが消えた 169.254.213.227（IPv4）`、同じ瞬間に en9 の IPv6 も消え、bridge100 に 192.168.234.1 が付く）。
  19:07:24.768 に `mdns: Bonjour を作り直した`（IpDel の 5.16 秒後）、19:07:25.898 に lo0 / en0 / anri0 / bridge100 で名乗り直した。
  その後 `server:ask` で lo0 / en0 / bridge100 は IPv4 でも答え、mDNS のソケットは v4 / v6 が 1 つずつのまま（古いほうは閉じた）
- 2026-11-24 の実機確認で、A を入れた常駐（pid 912。実行ファイルの sha256 が mac lane の入れた nightly bafe757 のものと一致）が、USB を抜いたときにも自分で作り直した。
  17:35:15.93 に USB を抜く（system log の link inactive）→ 17:35:20.504 `mdns: アドレスが消えた 192.168.234.1（IPv4）`（次の IP check）→
  17:35:25.770 `mdns: Bonjour を作り直した`（IpDel の 5.27 秒後）→ 17:35:26.924 en0 / lo0 で名乗り直した。
  その後 `server:ask` で lo0 / en0 とも IPv4 / IPv6 で答え、mDNS のソケットは新しいものに入れ替わって v4 / v6 が 1 つずつ。
  iPad は抜いて 8.9 秒後（17:35:24.863）に Wi-Fi から新しくつないだ。作り直しより先なので、作り直しを待たずにつながった
  （17:34:44 に Wi-Fi の先を解いていたことは ios lane の足跡にあるが、つなぎ直しでそれを使ったか、解き直したかは、足跡が USB を抜いた瞬間に切れていて見ていない）。
  古い USB の 1 本は抜いて 30.6 秒後にサーバの無音の見張り（accept_bi timed out）で閉じた。
  この日は USB を差したとき、en9 に 169.254 が付いていたのは約 3.3 秒（17:02:55.682 → 17:02:58.988）で、mdns-sd はそれを一度も報せなかった。
  en9 の 169.254 での join も leave も、作り直しも起きていない（bridge100 の 192.168.234.1 での join はある。mDNS のソケットは基準のときと同じもの）。差したときに巻き添えが出るかは、mdns-sd がこの数秒の間に 169.254 を見るか次第

## Status log

- 2027-01-01: `[::]:12730` にペアリング認証済み `rack` チャネル（`serve_rack`）を追加し、Mac 版 `MacCockpitView` 右上に 1 クリック `QR 連携` ボタン、iOS / iPadOS 接続後 `LnxHomeView` を Mac 統一 Rack コックピットへ刷新
- 2026-12-31: Hub 流の iOS 導入 1st View（`LnxBrandIconView` 透過マーク・3 本柱カード・動的接続ガイド・単体カタログ / サウンドウェーブ展開）を導入。`ScreenRoute.resolve(..., isPairingRequested:)` により未ペアリングでも起動直後に QR カメラへ飛ばさず、明示操作で `PairingView`（`‹ 戻る`・枠付きスキャナ・折りたたみ URL 入力）へ遷移するよう刷新
- 2026-12-29: `[::]:12730` にペアリングトークンの認証を付けた（監査 F-06、`mem_1CiUUHEZ4WeQCHghC2cXZ3`）。この版の前にペアリングした iPhone / iPad は、アプリを更新して QR を一度読み直す
- 2026-11-24: 画面と [link] の足跡の「心拍」を「heartbeat」に（mako の依頼「馴染みがある単語で」）。識別子（KDL の `Heartbeat` 等）はそのまま
- 2026-11-24: A の作り直しを、USB を抜いたときにも本番で確かめた（「関連 / 未決」）。差したとき（11/23）と合わせて、A の実機確認は済み
- 2026-11-23: iPad 実機（Wi-Fi と USB の両方）で、USB を差したことによる常駐の作り直し（A）の名乗り直しを受けて、つながったまま en0 → bridge100 → en0 と張り替えた。つながっている間は同じサーバの別アドレスに張り替えないようにした。張り替えのたびに前の接続はきちんと閉じ、サーバ側の UDP は増えなかった（club-unison 2.3.0 の close は iOS でも効いている）
- 2026-11-23: A を入れた常駐が、iPad の USB を差したときに自分で作り直したのを本番で確かめた（「関連 / 未決」）。昼の巻き添えの読みを「抜いたときに 2 つ」から「差したときに 1 つ、抜いたときに 1 つ」に直した
- 2026-11-23: iPad 実機で club-unison 2.3.0 を確かめた（USB を抜く）。切断には約 6 秒で気づいたが、Bonjour の名前が残ったままアドレスだけ消えたのを解き直さず、消えた USB 側のアドレスに 21 回つなぎ続けた。Bonjour の変化と 2 回続けての失敗で解き直すように直し、切断の理由（heartbeat の流れの終わり / `.disconnected` / heartbeat の無音）を足跡に出す
- 2026-11-23: IPv4 の IpDel を受けたら Bonjour を作り直す（A、mako の GO）。`RebuildPlan`（5 秒静かになってから・作り直し同士は 30 秒・SIGUSR1 はすぐ）。
  作り直しで記録が消えないことを別名で試した（goodbye の 2〜3 ms 後にアナウンス、`dns-sd -B` に Rmv 無し）。NIC ごとに直接問う `server:ask` を足した。
  mdns-sd の leave の件は上流に報告（keepsimple1/mdns-sd#557）
- 2026-11-23: club-unison 2.3.0 に上げた（ios lane の報告 3 件の修正入り）。`disconnect()` しても UDP ソケットが 1 本ずつ残っていたのが止まった（再現パッケージで 2.2.0: 5 回で 5 本 → 2.3.0: 0 本、macOS）。待ちが cancel に応じ、相手からの切断で `connectionEvents` に `.disconnected` が出る（`waitUntilDisconnected` が実物でも戻る）。iOS 実機での確認は未
- 2026-11-06: mdns-sd の出来事をログに出す（G、mako の GO）。Advertiser が monitor() を受ける専用スレッドを持ち、IpAdd / IpDel / NameChange / Error / Announce を `mdns:` の行で出す
  （IPv4 の IpDel と NameChange と Error は warn、Respond は出さない）。「事故のときログで何を見るか」を足した
- 2026-11-05: 守り（外のプロセスが待ち受けを握っていたら「開始」「再起動」を出さない）をこの Mac で実測。常駐を「停止」して端末と同じ `server:run`（pid 9028）を立てると、
  メニューは「lnx-server（pid 9028）が待ち受けを握っています」「端末の mise run server:run なら Ctrl-C で止めてから「開始」」になり、「開始」は出なかった。
  止めてから「開始」で常駐に戻した。そのあいだ lnx-mac を名乗ったのは常に一つ。アプリが前面にいるとステータス項目は Accessibility に出ない（System Events の最後のメニューバーがアプリ本体のものになる）
- 2026-11-05: この Mac で通しを確認（`~/Applications/LnxCreare.app` から登録、名乗り lnx-mac）。開始 → 12730 / 12731 で待ち受け、ログは `~/Library/Logs/lnx-server.log`、
  en0 から lnx-mac が答える、Mac 版と iPad（USB の bridge100）が hello、QR が出る。停止 → SIGTERM で畳んで launchd から消え、立ち上がり直さず en0 も答えなくなる。
  再起動 → 0.3 秒で新しい pid、port の取り合い無し。kill -9 → 1 秒で立ち上がり直す（en0 で答えるまで約 13 秒）。`server:install` / `restart` / `uninstall` / `run` はアプリのジョブを見て止まる。
  主の窓を閉じてもメニューバーに残り、メニューから開き直すとつなぎ直す。入れ替えた実行ファイルは、登録し直さなくても kill -9 のあと新しい版で立った（一度の観測）。
  ログイン時の自動起動と、iPad / iPhone の Wi-Fi 越しは mako の実機確認。途中、ポートが握られている間に「開始」されて 42 分落ち続けた（「やってはいけない」）
- 2026-11-05: Mac 版のメニューバーから lnx-server を常駐させる（裁定「midistageみたいに、LNXのメニューがあって」→ GO、`mem_1CgiUS2HyVdxMAGfnfE3QX`）。
  `.app` に同梱して SMAppService で登録し、`server:install` の素の LaunchAgent を置き換える。設定・ログの置き場は server lane が持つ
- 2026-11-05: Bonjour の広告を、手元用と本体の待ち受けを bind できてから始める（D、mako の GO）。今までは名乗ってから bind していたので、
  port を握られた起動（KeepAlive の 10 秒おきを含む）が、落ちるときの goodbye で本物の記録を消していた。本体も `spawn` で bind し、
  待ち受けが自分で終わっていないかを 1 秒おきに見て、終わっていたら非 0 で抜ける（club-unison はそのとき Ok を返すが、
  exit 0 だと Mac 版の `KeepAlive = { SuccessfulExit = false }` が立て直さない。この枝は endpoint を外から落とせず試験していない）。
  止めるときは `shutdown` で畳む（最大 2 秒）
- 2026-11-04: Mac 版のメニューバー（SMAppService）に同梱する準備（mac lane の相談 a〜d）。`--config` が無ければ state dir の
  `lnx-server.toml`（無ければ名乗り `lnx-<LocalHostName>` で作って保存）、`--log-file`（`~/` を展開して stdout / stderr を向ける）、
  `server:*` はアプリのジョブを降ろさない。`~/Library/LaunchAgents` の外の plist から試験用ラベルを載せ、`~/` のログ・設定の作成・
  SIGTERM で exit 0 → `SuccessfulExit = false` で立ち上がり直さないこと、を確かめた（4 つのタスクが止まることもこのとき見たが、それは前の判定（plist の有無）でのこと）。
  team-b の指摘で、アプリのジョブの見分けは launchd の持ち主（managed_by）に、設定の作り方は一時ファイル + hard link にした。
  今の判定は、fixture のテストと、SMAppService で載っている midistaged の読み取りで確かめた。Mac 版での端から端までの確認は Mac 版ができてから
- 2026-11-04: サーバを launchd で常駐させる（裁定「常駐させようか」）。SIGTERM / SIGINT で畳んで goodbye を出して抜け、ログに色の制御文字を入れない。
  試験用ラベル（12740 / 12741）で install → kill -9 から立ち上がり直す → restart（SIGTERM で畳む）→ uninstall（en0 に goodbye が出る）まで通した。
  あわせて、同じ名前の二つ目の lnx-server が goodbye で本物の記録を消すことを「やってはいけない」に足した
- 2026-11-04: team-b の deep レビューを受けて接続を固めた: `withTimeout` が期限で必ず戻る、古い世代が状態を書かない、TXT の `name` で pin を引く、消えた service を忘れる、`paired` が名前を確かめる、前面に戻ったら即つなぎ直す、pin の読み出しを cache

- 2026-11-04: Bonjour の TXT に `name` を載せた（ios lane の相談、同名の改名で QR の name と合わなくなる対策）

- 2026-11-04: ペアリング QR は Mac 版が出す（裁定「QRコードは、MacAppが担当したいね」「Bで行こう」、mem_1CggiZeAYrK7rqz3VNpszU）。サーバは手元用の listener を `[::1]:12731` にだけ bind し（`--local-addr` / `LNX_SERVER_LOCAL_ADDR`、ループバック以外は起動を断る）、`lnx-local.kdl` の `pairing` channel の `Get` で `PairingInfo{url, name, cert}` を返す。club-unison 2.2 の channel ハンドラは相手のアドレスを取れないので、判定ではなく bind で守る。ターミナルの QR は `--qr` のときだけ

- 2026-11-04: 証明書を保存して使い続けるようにし、起動時にペアリング用 QR / URL を出す（ios lane の QR ペアリングと合意した契約、起票 mem_1Cgghdxbp4bGRPyQccDFDn）。保存した証明書だけを信頼するクライアントでつながる結合テストを追加
- 2026-11-04: iPad 実機で「ペアリングを解除 → Mac 版の QR をカメラで読む（539 バイト）→ paired（証明書 379 バイト）→ pinned で connected」を通した。サーバを立て直しても pin のままつながる
- 2026-11-04: 証明書 pin（アプリ側）。QR / 貼り付けでペアリングし、LAN のサーバには pin でつなぐ。シミュレータと Mac 版は localhost 固定

- 2026-11-04: LnxCreare ターゲットを iOS + macOS の multiplatform に。`mise run mac:run` で Mac 版が開き、同じ Mac のサーバにつながる
- 2026-11-04: iPhone 16 Pro と iPad の実機で Bonjour → 接続を確認（署名チームは ANYCREATIVE, K.K.）。LnxFinder は IPv4 優先で解決し、`[link]` の足跡を stderr に出す

- 2026-11-03: Draft。第一区切りの実装と同じブランチ（`wip/lnx-server`）
- 2026-11-03: Mac の lnx-server と iPad シミュレータで通しを確認。接続・名乗り・心拍・一覧、サーバを落として戻すと再接続、一覧から選んで画面が切り替わり戻る（UI テスト）。Bonjour の広告は `dns-sd -B _lnx._udp` で確認、実機からの探索は未
