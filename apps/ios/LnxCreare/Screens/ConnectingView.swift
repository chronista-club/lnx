import SwiftUI

/// Hub 流の iOS / iPadOS 導入 1st View。
/// 未ペアリングでもいきなり QR カメラへ飛ばさず、アプリの価値・接続状況・Mac 側の手順を見せてから
/// ユーザーの明示アクションでペアリング画面へ進める。Mac 無しでも単体でカタログと波形を試せる。
struct ConnectingView: View {
    let state: LinkState
    let target: LinkTarget?
    var hasPreviousPin: Bool = false
    /// QR ペアリング画面を開く（明示操作）
    var onStartPairing: () -> Void = {}
    /// 再ペアリングを開始する（証明書変更・認証拒否時）
    var onRepair: () -> Void = {}

    private var langSettings: LanguageSettings { .shared }
    @State private var wave = AudioWaveController()
    @State private var showingGearRack = false
    @State private var showingSurfaceConsole = false
    @State private var showingSoundWave = false

    private var lang: AppLanguage { langSettings.language }

    private var discoveredServerName: String? {
        if case .needsPairing(let name) = state {
            return name
        }
        return nil
    }

    private var isNeedsPairing: Bool {
        if case .needsPairing = state { return true }
        return false
    }

    private let liveGreen = Color(red: 0.20, green: 0.83, blue: 0.60)
    private let darkInk = Color(red: 0.08, green: 0.06, blue: 0.12)

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 20) {
                    topBar

                    Spacer(minLength: 4)

                    heroSection

                    pillarsCard

                    connectionGuideBox

                    actionArea

                    if showingSoundWave {
                        AudioWaveCard(wave: wave, lang: lang)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .sheet(isPresented: $showingGearRack) {
            GearRackView { showingGearRack = false }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showingSurfaceConsole) {
            GearSurfaceConsoleView(target: target) { showingSurfaceConsole = false }
                .preferredColorScheme(.dark)
        }
        .onAppear {
            #if !os(macOS)
            // 初回起動 0 秒目の不要な Bluetooth 権限ダイアログを避けるため、
            // 既にペアリング済み Mac のトークンがあるときだけ BLE Direct を自動探索する
            if CachedPinStore.shared.hasAnyPairedServer() {
                BleConsoleCentralClient.shared.startScanning()
            }
            #endif
        }
        .onDisappear {
            wave.stopMicrophone()
        }
    }

    // MARK: - Top Bar & Hero

    private var topBar: some View {
        HStack(spacing: 10) {
            #if !os(macOS)
            if BleConsoleCentralClient.shared.isConnected,
               let bleName = BleConsoleCentralClient.shared.matchedServerName
            {
                Button {
                    showingSurfaceConsole = true
                } label: {
                    Text("BLE Direct · \(bleName)")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.cyan, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("connecting.bleDirect")
            }
            #endif
            Spacer()
            LanguageMenuButton()
        }
    }

    private var heroSection: some View {
        VStack(spacing: 12) {
            LnxBrandIconView(size: 64)

            Text(AppInfo.name)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(L10n.onboardingHeroTagline(lang))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 3 Pillars Card

    private var pillarsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            pillarRow(
                systemImage: "slider.horizontal.3",
                title: L10n.tr(
                    lang,
                    en: "Plug & Identify Rack",
                    ja: "自動認識ラック",
                    de: "Auto-Identify-Rack"
                ),
                description: L10n.tr(
                    lang,
                    en: "Auto-detects MIDI 1.0 & 2.0 gear with editable model names and kinds.",
                    ja: "USB / MIDI 機材を自動認識し、型番・種別まで一括で整理",
                    de: "Erkennt MIDI-1.0/2.0-Geräte automatisch samt bearbeitbarem Typ"
                )
            )
            pillarRow(
                systemImage: "arrow.triangle.branch",
                title: L10n.tr(
                    lang,
                    en: "Cross-App Patchbay",
                    ja: "アプリ間パッチベイ",
                    de: "App-Patchbay"
                ),
                description: L10n.tr(
                    lang,
                    en: "Switches exclusive controller leases across DAWs and studio apps.",
                    ja: "Ladyland や DarkNight など、使うアプリをすぐ切替",
                    de: "Wechselt Gerätezuweisungen sauber zwischen Studio-Apps"
                )
            )
            pillarRow(
                systemImage: "ipad.and.iphone",
                title: L10n.tr(
                    lang,
                    en: "Companion & Field Control",
                    ja: "手元のモニター & フィールド",
                    de: "Begleiter & Feld-Steuerung"
                ),
                description: L10n.tr(
                    lang,
                    en: "Checks live heartbeats and manages studio fields over local Wi-Fi.",
                    ja: "同じ Wi-Fi から稼働状況やフィールドをリアルタイム確認",
                    de: "Prüft Heartbeats und steuert Studio-Felder im lokalen WLAN"
                )
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
        )
    }

    private func pillarRow(systemImage: String, title: String, description: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Dynamic Connection Guide Box

    @ViewBuilder
    private var connectionGuideBox: some View {
        switch state {
        case .needsPairing(let name) where !hasPreviousPin:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(liveGreen)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(
                        name.map {
                            L10n.tr(
                                lang,
                                en: "Found “\($0)” on your network",
                                ja: "同じネットワークに「\($0)」が見つかりました",
                                de: "„\($0)“ im Netzwerk gefunden"
                            )
                        } ?? L10n.tr(
                            lang,
                            en: "Found your Mac on this network",
                            ja: "同じネットワークに Mac が見つかりました",
                            de: "Mac im Netzwerk gefunden"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                }

                stepRow(
                    number: "1",
                    tint: liveGreen,
                    text: L10n.tr(
                        lang,
                        en: "Click “QR Pair” at the top right of Lnx Create on your Mac to show the QR code.",
                        ja: "Mac 版 Lnx Create 右上の「QR 連携」ボタンで QR を表示します。",
                        de: "Klicken Sie oben rechts in Lnx Create auf dem Mac auf „QR“, um den QR-Code anzuzeigen."
                    )
                )
                stepRow(
                    number: "2",
                    tint: liveGreen,
                    text: L10n.tr(
                        lang,
                        en: "Tap the button below to scan it and connect securely.",
                        ja: "下のボタンから読み取って接続を完了します。",
                        de: "Tippen Sie unten auf den Button und scannen Sie den Code."
                    )
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(liveGreen.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(liveGreen.opacity(0.35), lineWidth: 1)
                    )
            )

        case .needsPairing(let name):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(
                        L10n.tr(
                            lang,
                            en: "Re-pairing required for “\(name ?? "Mac")”",
                            ja: "「\(name ?? "Mac")」の再ペアリングが必要です",
                            de: "Neukopplung für „\(name ?? "Mac")“ nötig"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                }
                Text(
                    L10n.tr(
                        lang,
                        en: "The server’s pairing credentials changed. Click “QR Pair” at the top right on your Mac and scan the new QR code to reconnect.",
                        ja: "サーバのペアリング情報が更新されました。Mac 版右上の「QR 連携」ボタンに表示される新しい QR コードを読み直してください。",
                        de: "Die Kopplungsdaten des Servers haben sich geändert. Scannen Sie den neuen QR-Code über „QR“ oben rechts auf dem Mac."
                    )
                )
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.orange.opacity(0.11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.orange.opacity(0.38), lineWidth: 1)
                    )
            )

        case .connecting, .reconnecting:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white.opacity(0.8))
                Text(L10n.connectingStatus(state, target: target, in: lang))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if case .host? = target, case .reconnecting = state {
                    Button(L10n.repairButton(lang), action: onRepair)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .accessibilityIdentifier("connecting.repair")
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
            )

        case .idle, .connected:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(
                        L10n.tr(
                            lang,
                            en: "Connect with Lnx Create on your Mac",
                            ja: "Mac 版 Lnx Create とつないで使います",
                            de: "Mit Lnx Create auf Ihrem Mac verbinden"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                }

                stepRow(
                    number: "1",
                    tint: Color.accentColor,
                    text: L10n.tr(
                        lang,
                        en: "Launch Lnx Create on your Mac on the same Wi-Fi network.",
                        ja: "Mac で Lnx Create を起動し、同じ Wi-Fi につなぎます。",
                        de: "Starten Sie Lnx Create auf Ihrem Mac im selben WLAN."
                    )
                )
                stepRow(
                    number: "2",
                    tint: Color.accentColor,
                    text: L10n.tr(
                        lang,
                        en: "Click “QR Pair” at the top right to display the QR code.",
                        ja: "右上の「QR 連携」ボタンをクリックして QR コードを表示します。",
                        de: "Klicken Sie oben rechts auf „QR“, um den QR-Code anzuzeigen."
                    )
                )
                stepRow(
                    number: "3",
                    tint: Color.accentColor,
                    text: L10n.tr(
                        lang,
                        en: "Tap the button below to scan it and connect.",
                        ja: "下のボタンから読み取って接続します。",
                        de: "Tippen Sie unten auf den Button und scannen Sie den Code."
                    )
                )

                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white.opacity(0.65))
                    Text(
                        L10n.tr(
                            lang,
                            en: "Auto-discovering lnx server on LAN…",
                            ja: "同じネットワークの lnx サーバを自動探索中…",
                            de: "Suche automatisch nach lnx-Server im LAN…"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
                }
                .padding(.top, 2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
                    )
            )
        }
    }

    private func stepRow(number: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(number)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(darkInk)
                .frame(width: 18, height: 18)
                .background(tint.opacity(0.92), in: Circle())
                .padding(.top, 1)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.76))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Primary CTA & Quiet Standalone Actions

    private var actionArea: some View {
        VStack(spacing: 14) {
            Button {
                if isNeedsPairing && hasPreviousPin {
                    onRepair()
                } else {
                    onStartPairing()
                }
            } label: {
                HStack(spacing: 8) {
                    Icon.view(.qrCode, size: 18)
                    Text(
                        L10n.pairingPrimaryCTA(
                            discoveredServer: discoveredServerName,
                            isRepair: isNeedsPairing && hasPreviousPin,
                            in: lang
                        )
                    )
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                }
                .foregroundStyle(darkInk)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("standalone.pairQR")

            VStack(spacing: 8) {
                Text(
                    L10n.tr(
                        lang,
                        en: "Explore standalone without a Mac",
                        ja: "Mac が手元にないときも単体で試せます",
                        de: "Auch ohne Mac direkt ausprobieren"
                    )
                )
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        gearRackSecondaryButton
                        soundWaveSecondaryButton
                    }
                    VStack(spacing: 8) {
                        gearRackSecondaryButton
                        soundWaveSecondaryButton
                    }
                }
            }
        }
    }

    private var gearRackSecondaryButton: some View {
        Button {
            showingGearRack = true
        } label: {
            HStack(spacing: 7) {
                Icon.view(.appWindow, size: 15)
                Text(
                    L10n.tr(
                        lang,
                        en: "Gear Catalog",
                        ja: "収録機材カタログ",
                        de: "Gerätekatalog"
                    )
                )
                .font(.footnote.weight(.medium))
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("standalone.gearRack")
    }

    private var soundWaveSecondaryButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showingSoundWave.toggle()
                if !showingSoundWave {
                    wave.stopMicrophone()
                }
            }
        } label: {
            HStack(spacing: 7) {
                Icon.view(.waveform, size: 15)
                Text(
                    L10n.tr(
                        lang,
                        en: showingSoundWave ? "Hide Wave" : "Sound Wave",
                        ja: showingSoundWave ? "波形を閉じる" : "サウンドウェーブ",
                        de: showingSoundWave ? "Welle ausblenden" : "Klangwelle"
                    )
                )
                .font(.footnote.weight(.medium))
            }
            .foregroundStyle(showingSoundWave ? Color.accentColor : .white.opacity(0.88))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(showingSoundWave ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(
                                showingSoundWave ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.12),
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("standalone.toggleWave")
    }
}

/// iOS / macOS 共通のコンパクト 3 言語切替メニュー（EN / 日本語 / Deutsch）
struct LanguageMenuButton: View {
    private var langSettings: LanguageSettings { .shared }

    var body: some View {
        Menu {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    langSettings.language = option
                } label: {
                    if langSettings.language == option {
                        Text("✓ \(option.nativeName)")
                    } else {
                        Text(option.nativeName)
                    }
                }
            }
        } label: {
            Text(langSettings.language.shortCode)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.languageMenuLabel(langSettings.language))
        .accessibilityIdentifier("app.languageMenu")
    }
}
