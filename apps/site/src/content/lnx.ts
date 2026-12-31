// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import type { DownloadAction, PortalSpec } from './schema'

/**
 * App Store 公開 URL が確定したらこの 1 定数を差し替えるだけで
 * ポータル全体の App Store ボタンが自動で有効化される。
 */
export const APP_STORE_URL: string | null = null

export const MAC_RELEASES_URL = 'https://github.com/chronista-club/lnx/releases/latest'

export function resolveDownloads(appStoreUrl: string | null = APP_STORE_URL): DownloadAction[] {
  const storeReady = Boolean(appStoreUrl && appStoreUrl.trim().length > 0)
  return [
    {
      id: 'mac-dmg',
      label: {
        ja: 'Mac 版をダウンロード (.dmg)',
        en: 'Download for Mac (.dmg)',
      },
      sublabel: {
        ja: 'Apple Silicon · Developer ID 署名済 · 自動更新対応',
        en: 'Apple Silicon · Developer ID Signed · Auto-Update',
      },
      href: MAC_RELEASES_URL,
      available: true,
      primary: true,
    },
    {
      id: 'app-store',
      label: {
        ja: 'App Store (iPad / iPhone / Mac)',
        en: 'App Store (iPad / iPhone / Mac)',
      },
      sublabel: {
        ja: storeReady
          ? 'iOS / iPadOS / macOS ユニバーサル配信'
          : 'iOS / iPadOS / macOS 版は審査・公開準備中',
        en: storeReady
          ? 'Universal app for iOS, iPadOS, and macOS'
          : 'iOS, iPadOS, and macOS Store release in preparation',
      },
      badge: storeReady
        ? undefined
        : {
            ja: 'Coming Soon',
            en: 'Coming Soon',
          },
      href: storeReady ? appStoreUrl!.trim() : null,
      available: storeReady,
      primary: false,
    },
  ]
}

export const lnxPortal: PortalSpec = {
  slug: 'lnx',
  domain: 'lnx.anycreative.tech',
  appName: 'Lnx Create',
  conceptName: 'lnx',
  publisher: 'ANYCREATIVE, K.K.',
  corporateUrl: 'https://anycreative.tech',
  contactUrl: 'https://anycreative.tech/contact',
  repoUrl: 'https://github.com/chronista-club/lnx',
  issuesUrl: 'https://github.com/chronista-club/lnx/issues',

  hero: {
    eyebrow: {
      ja: 'Signal Hub & Vision Creative Tool',
      en: 'Signal Hub & Vision Creative Tool',
    },
    tagline: {
      ja: '機器と場をつなぐ、表現のためのシグナルハブ。',
      en: 'Connect your gear and creative space without friction.',
    },
    lead: {
      ja: 'lnx（リンクス）とその入り口となるアプリ Lnx Create は、MIDI・USB コントローラーの所有権と受け渡しを一元管理し、Mac・iPad・複数のクリエイティブアプリをひとつの表現空間として低遅延につなぎます。',
      en: 'Lnx Create, powered by the lnx signal hub, unifies MIDI and USB controller ownership, seamless app-to-app handoff, and low-latency QUIC synchronization across Mac, iPad, and creative tools.',
    },
    motto: 'Low-Latency, High-Quality, Human-Friendly',
    platforms: {
      ja: 'macOS (メニューバー常駐 + コックピット) / iPadOS · iOS / Rust & Swift SDK / MCP',
      en: 'macOS (Menu Bar Daemon + Cockpit) / iPadOS · iOS / Rust & Swift SDK / MCP',
    },
  },

  pillars: [
    {
      id: 'plug-and-lease',
      eyebrow: '01 · Plug & Identify / Gear Lease',
      title: {
        ja: '挿すだけで機材を認識、アプリ間の衝突ゼロ',
        en: 'Plug & Identify with Conflict-Free Gear Leasing',
      },
      body: {
        ja: 'USB VID:PID と MIDI-CI で接続機材を型番まで自動識別して Rack にマウント。複数のアプリを同時に立ち上げても、使用権（Lease）と二段階ハンドオフによってモーターフェーダーや RGB LED、SysEx 状態が混線しません。',
        en: 'Automatically identifies connected controllers via USB VID:PID and MIDI-CI. Multiple creative apps can stay open simultaneously while two-phase leasing guarantees clean handoff of motorized controls, RGB LEDs, and SysEx state.',
      },
      highlights: [
        {
          ja: 'Lean 4 定理証明と Quint モデル検査で排他制御・引き継ぎの安全性を検証済み',
          en: 'Exclusive ownership and two-phase handoff formally verified with Lean 4 and Quint',
        },
        {
          ja: 'Rack Profile をワンクリックで保存・切り替えし、制作とライブの配線構成を即座に再現',
          en: 'Save and switch Rack Profiles in one click for studio, live, or UI tuning setups',
        },
      ],
    },
    {
      id: 'unison-field',
      eyebrow: '02 · Unison QUIC & QR Pairing',
      title: {
        ja: 'Mac と iPad を QR ひとつで常時リンク',
        en: 'Instant QR Pairing & Always-On QUIC Sync',
      },
      body: {
        ja: 'Mac のメニューバーで常駐する lnx-server と手元の iPad / iPhone の Lnx Create が club-unison（QUIC）で直結。ペアリング QR を読み取るだけで証明書ピンニングとトークン認証が整い、机の上の機材状態とルーティングを手元から見渡せます。',
        en: 'Link your Mac menu bar server with Lnx Create on iPad or iPhone over club-unison (QUIC). A single QR scan establishes certificate pinning and token authentication for real-time rack monitoring and routing.',
      },
      highlights: [
        {
          ja: 'Bonjour (_lnx._udp) 自動発見とペアリングトークン必須の LAN セキュリティ',
          en: 'Zero-config Bonjour (_lnx._udp) discovery secured by mandatory pairing tokens',
        },
        {
          ja: 'KDL v2 構造化ライブドックで、信号と状態遷移をリアルタイムに観測',
          en: 'Structured KDL v2 Live Dock for transparent real-time signal and lease observation',
        },
      ],
    },
    {
      id: 'creative-ecosystem',
      eyebrow: '03 · Unison Siblings × Vantage Point × MCP',
      title: {
        ja: '音楽・映像・開発環境・AI エージェントの共通ハブ',
        en: 'One Backbone for Music, Visuals, Dev Tools, and AI',
      },
      body: {
        ja: 'Ladyland・DarkNight・FloorBurst の表現アプリ群から、Vantage Point の R-Peek / Creo Inspector による GUI ライブ微調整まで同じ機材を自在に横断。さらにパッチベイ CLI と MCP サーバにより、AI エージェントから結線グラフ（KDL / Draw.io）の参照や切り替えも可能です。',
        en: 'Share physical controllers effortlessly across Ladyland, DarkNight, FloorBurst, and Vantage Point / Creo Inspector. Built-in Patchbay CLI and MCP let scripts and AI agents inspect or switch routing graphs in KDL and Draw.io.',
      },
      highlights: [
        {
          ja: 'ROTO-CONTROL / LPD8 は微調整、nanoKONTROL2 はワークスペース操作など役割分担も自在',
          en: 'Dedicate ROTO-CONTROL or LPD8 to fine parameter tuning while nanoKONTROL2 drives workspace navigation',
        },
        {
          ja: 'Rust (lnx-client) / Swift (LnxClient) SDK を MIT・Apache-2.0 のオープンソースで公開',
          en: 'Open-source Rust (lnx-client) and Swift (LnxClient) SDKs under MIT / Apache-2.0',
        },
      ],
    },
  ],

  gears: [
    {
      id: 'roto',
      maker: 'Melbourne Instruments',
      model: 'ROTO-CONTROL',
      category: { ja: 'モーターノブ & LCD', en: 'Motorized Knobs & LCD' },
      highlights: {
        ja: '14-bit モーター追従・ハプティクス・LCD ラベル・83 色カラーバーの双方向投影に対応',
        en: '14-bit motorized tracking, haptics, track LCD labels, and 83-color LED bar projection',
      },
    },
    {
      id: 'lpd8',
      maker: 'AKAI Professional',
      model: 'LPD8 mk2',
      category: { ja: 'パッド & ノブ', en: 'RGB Pads & Knobs' },
      highlights: {
        ja: '8 ノブとフルカラー RGB 8 パッド（SysEx 一括投影）に対応。モバイル開発・微調整に最適',
        en: '8 knobs and full-RGB 8 pads via SysEx batch projection, ideal for portable parameter tuning',
      },
    },
    {
      id: 'nanokontrol2',
      maker: 'KORG',
      model: 'nanoKONTROL2',
      category: { ja: 'フェーダー & トランスポート', en: 'Faders & Transport' },
      highlights: {
        ja: '専用エディタ不要で External LED モード設定と Luau スクリプトによる LED 状態同期を実現',
        en: 'Direct External LED configuration via lnx without vendor editors, paired with hot-reloadable Luau scripts',
      },
    },
    {
      id: 'xtouch',
      maker: 'Behringer',
      model: 'X-Touch',
      category: { ja: 'モーターフェーダー卓', en: 'Motorized Control Surface' },
      highlights: {
        ja: '9 モーターフェーダー・タッチ検知・LCD スクリブルストリップ・V-Pot リング投影に対応',
        en: '9 touch-sensitive motorized faders, RGB scribble strips, and V-Pot LED ring projection',
      },
    },
    {
      id: 'keystage',
      maker: 'KORG',
      model: 'Keystage',
      category: { ja: 'MIDI 2.0 キーボード', en: 'MIDI 2.0 Keyboard' },
      highlights: {
        ja: 'MIDI 2.0 Property Exchange・高解像度制御・有機 EL パラメータ表示に対応',
        en: 'MIDI 2.0 Property Exchange, high-resolution control, and per-knob OLED parameter projection',
      },
    },
    {
      id: 'l6max',
      maker: 'ZOOM',
      model: 'LiveTrak L6max',
      category: { ja: 'デジタルミキサー', en: 'Digital Mixer & Recorder' },
      highlights: {
        ja: 'KDL + Luau サーフェス定義によりチャンネル・MONITOR / SUB-OUT・EQ を直感制御',
        en: 'Scriptable KDL + Luau mixer surface for channels, MONITOR / SUB-OUT buses, and EQ control',
      },
    },
    {
      id: 'minilab',
      maker: 'Arturia',
      model: 'MiniLab mkII',
      category: { ja: 'コンパクト鍵盤 & パッド', en: 'Compact Keys & Pads' },
      highlights: {
        ja: '形式検証済みの純粋 Gear VM による相対エンコーダ変換とパッドカラー制御を搭載',
        en: 'Formally verified pure Gear VM for relative encoders and RGB pad state management',
      },
    },
    {
      id: 'fgdp',
      maker: 'Yamaha',
      model: 'FGDP-50',
      category: { ja: 'フィンガードラム', en: 'Finger Drum Pad' },
      highlights: {
        ja: 'プラグ＆アイデンティファイ自動認識と低遅延ノート入力ルーティングに対応',
        en: 'Automatic Plug & Identify detection and low-latency drum pad input routing',
      },
    },
  ],

  ecosystemApps: [
    {
      id: 'ladyland',
      name: 'Ladyland',
      role: { ja: 'ライブ楽器・サウンドシステム', en: 'Live Instrument & Sound System' },
      summary: {
        ja: '演奏フォーカスは CoreMIDI 直結の超低遅延を保ちつつ、双方向コントローラの所有権を lnx と協調切り替え。',
        en: 'Combines ultra-low-latency performance input with cooperative lnx lease handoff for bidirectional surfaces.',
      },
      href: 'https://anycreative.tech/projects/ladyland',
    },
    {
      id: 'darknight',
      name: 'DarkNight',
      role: { ja: 'リアルタイム映像・ビジュアル表現', en: 'Real-Time Visual Performance' },
      summary: {
        ja: '音楽と同期するシェーダー・空間演出パラメータを物理ノブとパッドへ即座にマッピング。',
        en: 'Maps real-time visual shaders and lighting parameters directly onto physical knobs and RGB pads.',
      },
      href: 'https://anycreative.tech/projects/dark-night',
    },
    {
      id: 'floorburst',
      name: 'FloorBurst',
      role: { ja: 'フロア演出・空間インタラクション', en: 'Floor & Spatial Interaction' },
      summary: {
        ja: 'club-unison と lnx を通じて現場の機材・センサー・スクリーンをひとつの場として同期。',
        en: 'Synchronizes venue controllers, sensors, and displays as a unified creative field over club-unison.',
      },
      href: 'https://anycreative.tech/projects/floor-burst',
    },
    {
      id: 'vantage-point',
      name: 'Vantage Point & Creo Inspector',
      role: { ja: 'AI 協働開発環境・GUI ライブ調律', en: 'AI Development Cockpit & Live UI Inspector' },
      summary: {
        ja: 'R-Rail Lnx タブと InspectRack を内蔵。Web やネイティブ UI の余白・配色を実機のツマミで直接追い込めます。',
        en: 'Built-in R-Rail Lnx rack and InspectRack let you fine-tune live Web and native UI tokens with physical knobs.',
      },
      href: 'https://anycreative.tech/projects/vantage-point',
    },
  ],

  guide: {
    intro: {
      ja: 'Lnx Create は「設定より先に体験が始まる」設計です。Mac 1 台だけでも、iPad を組み合わせても 3 ステップで動き出します。',
      en: 'Lnx Create is built around "Open and Create." Get running in three quick steps on a single Mac or paired with iPad.',
    },
    quickSteps: [
      {
        step: '01',
        title: {
          ja: 'Lnx Create を起動し、メニューバー常駐をオンにする',
          en: 'Launch Lnx Create and Enable the Menu Bar Server',
        },
        body: {
          ja: 'Mac 版 Lnx Create を開くとメニューバーに lnx アイコンが現れます。「開始（常駐登録）」を押すと macOS 標準の SMAppService により lnx-server がバックグラウンドで常駐し、再起動後も自動で立ち上がります。',
          en: 'Open Lnx Create on your Mac and enable background service from the menu bar. macOS SMAppService keeps lnx-server resident automatically across reboots.',
        },
      },
      {
        step: '02',
        title: {
          ja: 'MIDI / USB 機材を挿して、使いたいアプリへ割り当てる',
          en: 'Plug In Your Gear and Assign Target Apps',
        },
        body: {
          ja: 'USB または MIDI 機材を接続すると Plug & Identify が自動で型番を識別し、Main Rack にマウントします。カード上のルーティングボタンから接続中アプリ（Ladyland / Vantage Point / Creo Inspector 等）へワンクリックで Lease を渡せます。',
          en: 'Connect any supported USB or MIDI controller. Plug & Identify mounts it into your Main Rack automatically, ready for one-click lease assignment to connected apps.',
        },
      },
      {
        step: '03',
        title: {
          ja: 'iPad / iPhone からペアリング QR を読み取る（任意）',
          en: 'Scan the Pairing QR from iPad or iPhone (Optional)',
        },
        body: {
          ja: 'Mac 側の「ペアリング QR」を表示し、同一 LAN 上の iPad / iPhone 版 Lnx Create で読み取ります。TLS 証明書ピンニングとペアリングトークンが自動保存され、手元のタッチ画面から Rack と場を常時コントロールできます。',
          en: 'Open the Pairing QR on your Mac and scan it with Lnx Create on iPad or iPhone on the same LAN. Certificate pinning and token auth configure automatically.',
        },
      },
    ],
    sections: [
      {
        id: 'patchbay-mcp',
        title: {
          ja: 'パッチベイ CLI & AI エージェント (MCP) 連携',
          en: 'Patchbay CLI & AI Agent (MCP) Integration',
        },
        body: {
          ja: 'コマンドラインや MCP 対応エージェントから、現在の機材とアプリの結線状態を KDL や Draw.io ダイアグラムとして取得・変更できます。',
          en: 'Inspect or switch live gear-to-app routing from your terminal or any MCP-capable AI agent in KDL, JSON, or Draw.io format.',
        },
        bullets: [
          {
            ja: '現在の Rack 結線状態を KDL / Draw.io / JSON で出力',
            en: 'Export live patchbay topology as KDL, Draw.io XML, or JSON',
          },
          {
            ja: 'プロファイルの切り替えや機材 Lease の接続・解放をスクリプト化',
            en: 'Script profile switching and clean gear lease handoffs',
          },
        ],
        code: `# 現在の結線グラフを KDL で表示
lnx graph --format kdl

# AI エージェント向けに MCP サーバ (stdio) として起動
lnx mcp`,
      },
      {
        id: 'sdk-integration',
        title: {
          ja: '自作アプリからの接続（Rust / Swift SDK）',
          en: 'Connect Your Own Apps (Rust & Swift SDKs)',
        },
        body: {
          ja: 'lnx はオープンソース（MIT / Apache-2.0）で公開されています。Rust クレート lnx-client または Swift パッケージ LnxClient を使うことで、独自の楽器アプリやツールからも安全に機材 Lease に参加できます。',
          en: 'lnx is open source under MIT / Apache-2.0. Integrate lnx-client (Rust) or LnxClient (Swift) to join cooperative gear leasing from your own instruments and tools.',
        },
        bullets: [
          {
            ja: '仕様書（docs/spec）・設計書（docs/design）・Lean 4 / Quint 形式検証モデルをすべてリポジトリに同梱',
            en: 'Full specs, architecture docs, and Lean 4 / Quint formal verification models included in the repository',
          },
          {
            ja: 'KDL サーフェス定義とサンドボックス化された Luau スクリプトによるホットリロード拡張',
            en: 'Declarative KDL surface schemas and sandboxed Luau hot-reload scripting',
          },
        ],
      },
    ],
  },

  privacy: {
    updatedAt: '2026-12-31',
    summary: {
      ja: 'Lnx Create（提供元: ANYCREATIVE, K.K.）は、ユーザーのプライバシーと制作環境の独立性を最優先に設計されています。機材操作・ルーティング・ペアリング通信はすべてお客様自身のローカル機器間で完結し、当社サーバーへ演奏データや個人情報を収集・送信することはありません。',
      en: 'Lnx Create (published by ANYCREATIVE, K.K.) is designed privacy-first for local creative studios and live venues. Hardware control, routing, and device pairing run entirely between your own devices without transmitting performance or personal data to external servers.',
    },
    principles: [
      {
        ja: 'アカウント登録不要・トラッキング広告 SDK・行動解析ビーコンの埋め込みなし',
        en: 'No account required, zero ad-tracking SDKs, and zero behavioral telemetry beacons',
      },
      {
        ja: '設定・Rack プロファイル・ペアリング証明書はご自身の端末内（Application Support / Keychain）にのみ保存',
        en: 'Settings, Rack Profiles, and pairing certificates are stored solely on your own devices (Application Support / Keychain)',
      },
      {
        ja: 'LAN 内の QUIC 通信は自己署名 TLS ピンニングと必須ペアリングトークンにより暗号化・認証',
        en: 'All LAN QUIC traffic is encrypted and authenticated with pinned TLS certificates and mandatory pairing tokens',
      },
    ],
    permissions: [
      {
        id: 'local-network',
        title: {
          ja: 'ローカルネットワーク（Bonjour / _lnx._udp）',
          en: 'Local Network (Bonjour / _lnx._udp)',
        },
        purpose: {
          ja: '同一ネットワーク上の Mac（lnx-server）と iPad / iPhone（Lnx Create）を発見し、低遅延 QUIC で同期するためにのみ使用します。',
          en: 'Used solely to discover your Mac (lnx-server) from Lnx Create on iPad or iPhone on the same LAN and synchronize state over QUIC.',
        },
        detail: {
          ja: 'ペアリング済みの端末以外からの接続はトークン認証により遮断され、インターネット上の外部サーバーへ通信内容を中継しません。',
          en: 'Unpaired devices on the LAN are rejected by token authentication, and no local network traffic is relayed to external servers.',
        },
      },
      {
        id: 'midi-usb',
        title: {
          ja: 'MIDI・USB・Bluetooth LE MIDI 機器へのアクセス',
          en: 'MIDI, USB, and Bluetooth LE MIDI Access',
        },
        purpose: {
          ja: '接続されたコントローラーや楽器の自動識別（Plug & Identify）、アプリ間の Lease 調停、LED・モーター表示の同期に使用します。',
          en: 'Used for automatic controller identification (Plug & Identify), cooperative app-to-app lease handoff, and LED / motorized feedback.',
        },
        detail: {
          ja: 'MIDI 入出力および SysEx メッセージはローカルの接続先アプリケーションへルーティングされるのみで、外部へ記録・送信されません。',
          en: 'MIDI signals and SysEx messages are routed strictly to your local target applications and are never uploaded externally.',
        },
      },
      {
        id: 'microphone-speech',
        title: {
          ja: 'マイクおよび音声認識（ハンズフリー操作・任意機能）',
          en: 'Microphone & Speech Recognition (Optional Hands-Free Control)',
        },
        purpose: {
          ja: '演奏中や機材操作中にハンズフリー音声コマンド機能を有効にした場合にのみ、ウェイクコールと操作指示の認識に使用します。',
          en: 'Used only when you explicitly enable optional hands-free voice control to recognize wake calls and mixer/routing commands.',
        },
        detail: {
          ja: '初期状態ではオフであり、ユーザーが明示的に有効化しない限りマイク入力へアクセスしません。またバックグラウンドでの無断録音・保存は一切行いません。',
          en: 'Disabled by default. Lnx Create never accesses the microphone unless explicitly turned on by you, and never records or stores audio in the background.',
        },
      },
      {
        id: 'camera-qr',
        title: {
          ja: 'カメラ（iOS / iPadOS ペアリング QR 読み取り・任意）',
          en: 'Camera (iOS / iPadOS Pairing QR Scan, Optional)',
        },
        purpose: {
          ja: 'iPad / iPhone から Mac のペアリング QR コードをスキャンする画面を開いた瞬間にのみ使用します。',
          en: 'Used exclusively while scanning the Mac pairing QR code on iPad or iPhone.',
        },
        detail: {
          ja: 'QR コードの文字列（接続先情報と証明書フィンガープリント）の読み取りのみを行い、写真や映像の保存・送信は行いません。',
          en: 'Extracts only the `lnx://` pairing URI and certificate fingerprint in memory; no images or video frames are saved or transmitted.',
        },
      },
    ],
    contactNote: {
      ja: '本プライバシーポリシーに関するお問い合わせは、ANYCREATIVE, K.K. お問い合わせ窓口（anycreative.tech/contact）までご連絡ください。',
      en: 'For any questions regarding this Privacy Policy, please contact ANYCREATIVE, K.K. via anycreative.tech/contact.',
    },
  },

  support: {
    intro: {
      ja: 'Lnx Create の導入・ペアリング・対応機材に関するサポート情報と問い合わせ窓口です。',
      en: 'System requirements, troubleshooting answers, and direct support channels for Lnx Create.',
    },
    requirements: [
      {
        label: { ja: 'macOS', en: 'macOS' },
        value: {
          ja: 'Apple Silicon (M1 以降) 搭載 Mac · 最新 macOS 対応',
          en: 'Mac with Apple Silicon (M1 or later) · Latest macOS release',
        },
      },
      {
        label: { ja: 'iPadOS / iOS', en: 'iPadOS / iOS' },
        value: {
          ja: '最新 iPadOS / iOS 対応（同一 Wi-Fi / LAN 上でのペアリング推奨）',
          en: 'Latest iPadOS / iOS (same Wi-Fi / LAN recommended for pairing)',
        },
      },
      {
        label: { ja: '提供元 / ライセンス', en: 'Publisher / License' },
        value: {
          ja: 'ANYCREATIVE, K.K. · OSS コア MIT / Apache-2.0',
          en: 'ANYCREATIVE, K.K. · Open-source core under MIT / Apache-2.0',
        },
      },
    ],
    faqs: [
      {
        q: {
          ja: 'Mac 版の常駐サーバ（lnx-server）はどこから起動・停止できますか？',
          en: 'How do I start or stop the background lnx-server on Mac?',
        },
        a: {
          ja: 'Lnx Create を起動すると画面右上のメニューバーにアイコンが表示されます。メニュー内の「開始 / 停止 / 再起動」からワンクリックで常駐状態を切り替えられます（システム設定 ＞ 一般 ＞ ログイン項目と機能拡張 からも確認できます）。',
          en: 'Click the Lnx Create icon in your macOS menu bar to start, stop, or restart the background service at any time. You can also manage it in System Settings > General > Login Items & Extensions.',
        },
      },
      {
        q: {
          ja: 'iPad から Mac のサーバが見つからない場合はどうすればよいですか？',
          en: 'What if my iPad cannot find my Mac on the network?',
        },
        a: {
          ja: '① 両端末が同じ Wi-Fi / LAN（ゲスト Wi-Fi の端末分離がオフのネットワーク）に接続されていること、② iOS / macOS の「システム設定 ＞ プライバシーとセキュリティ ＞ ローカルネットワーク」で Lnx Create が許可されていること、③ Mac 側でペアリング QR を新しく開いてスキャンしていることを確認してください。',
          en: 'Verify that (1) both devices are on the same non-isolated Wi-Fi/LAN, (2) Local Network permission is enabled for Lnx Create in Privacy & Security settings, and (3) you scanned a fresh Pairing QR from the Mac menu bar.',
        },
      },
      {
        q: {
          ja: '直接ダウンロード版（.dmg）と App Store 版の違いはありますか？',
          en: 'What is the difference between the direct .dmg download and the App Store edition?',
        },
        a: {
          ja: '基本の機材ルーティングと iPad 連携は共通です。App Store 版は Apple の App Sandbox 内で動作し OS 標準アップデートで更新されます。GitHub Releases の直接配布版（.dmg）は Developer ID 署名と Sparkle によるアプリ内自動更新に対応しています。',
          en: 'Core gear routing and iPad sync work identically. The App Store edition runs inside Apple App Sandbox with Store updates, while the direct .dmg edition is Developer ID signed with built-in Sparkle updates.',
        },
      },
      {
        q: {
          ja: '一覧にない MIDI コントローラーも接続できますか？',
          en: 'Can I connect MIDI controllers not listed in the showcase?',
        },
        a: {
          ja: 'はい。標準クラスコンプライアントな USB-MIDI / CoreMIDI 機器であれば自動認識され、ノブ・フェーダー・パッドの推定と KDL / Luau スクリプトによるカスタムマッピングが可能です。対応機材の追加リクエストは GitHub Issues でも受け付けています。',
          en: 'Yes. Any class-compliant USB-MIDI / CoreMIDI device is detected automatically with control inference, and can be customized via KDL surface files and Luau scripts. Feel free to request first-class gear profiles on GitHub Issues.',
        },
      },
    ],
  },
}
