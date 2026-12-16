import SwiftUI

/// サーバ未接続時のスタンドアロン・スタジオ＆接続ハブ画面（iOS / iPadOS）。
/// 外部 Mac サーバや物理 MIDI 機材が無い環境（初回起動や App Review）でも、その場で：
/// 1) 内蔵マイク／タッチ連動のリアルタイム・サウンドウェーブ（Open and Create）
/// 2) Gear & Rack 自動認識カタログ & プロファイル（ROTO-CONTROL / FGDP-50 等）
/// 3) Mac 連携オンボーディングと手動 QR ペアリング
/// をすべて操作でき、同じ LAN に lnx サーバが見つかれば自動でライブ接続画面へ昇格する。
struct ConnectingView: View {
    let state: LinkState
    let target: LinkTarget?
    /// ペアリングをやり直す（LAN の先のときだけ出す）
    var onRepair: () -> Void = {}
    /// 事前 QR スキャンで証明書 pin を登録する
    var onPrePair: (PairingCode) -> Void = { _ in }

    private var langSettings: LanguageSettings { .shared }
    @State private var wave = AudioWaveController()
    @State private var showingGearRack = false
    @State private var showingSurfaceConsole = false
    @State private var showingManualPairing = false

    private var lang: AppLanguage { langSettings.language }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                headerBar

                statusBanner

                AudioWaveCard(wave: wave, lang: lang)

                actionGrid

                onboardingCard
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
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
            BleConsoleCentralClient.shared.startScanning()
            #endif
        }
        .sheet(isPresented: $showingManualPairing) {
            ZStack {
                Backdrop()
                PairingView(
                    serverName: nil,
                    onPaired: { code in
                        onPrePair(code)
                        showingManualPairing = false
                    },
                    onCancel: { showingManualPairing = false }
                )
            }
            .preferredColorScheme(.dark)
        }
    }

    private var headerBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(AppInfo.name)
                    .font(.system(size: 36, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                Text(L10n.standaloneSubtitle(lang))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
            }
            Spacer()
            LanguageMenuButton()
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(.white.opacity(0.75))
            Text(L10n.connectingStatus(state, target: target, in: lang))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.80))
                .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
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
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.cyan, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("connecting.bleDirect")
            }
            #endif
            if case .host? = target, case .reconnecting = state {
                Button(L10n.repairButton(lang), action: onRepair)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .accessibilityIdentifier("connecting.repair")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var actionGrid: some View {
        VStack(spacing: 10) {
            surfaceConsoleActionButton
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    gearRackActionButton
                    manualPairActionButton
                }
                VStack(spacing: 10) {
                    gearRackActionButton
                    manualPairActionButton
                }
            }
        }
    }

    private var surfaceConsoleActionButton: some View {
        Button {
            showingSurfaceConsole = true
        } label: {
            HStack(spacing: 10) {
                Icon.view(.waveform, size: 18)
                    .foregroundStyle(Color.orange)
                Text(L10n.surfaceConsoleButton(lang))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Icon.view(.caretRight, size: 14)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.orange.opacity(0.20))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.orange.opacity(0.60), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("standalone.surfaceConsole")
    }

    private var gearRackActionButton: some View {
        Button {
            showingGearRack = true
        } label: {
            HStack(spacing: 10) {
                Icon.view(.appWindow, size: 18)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.exploreGearRackButton(count: GearCatalog.entries.count, in: lang))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Icon.view(.caretRight, size: 14)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.accentColor.opacity(0.20))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("standalone.gearRack")
    }

    private var manualPairActionButton: some View {
        Button {
            showingManualPairing = true
        } label: {
            HStack(spacing: 10) {
                Icon.view(.qrCode, size: 18)
                    .foregroundStyle(.white.opacity(0.9))
                Text(L10n.pairWithMacButton(lang))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                Spacer()
                Icon.view(.caretRight, size: 14)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("standalone.pairQR")
    }

    private var onboardingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.onboardingHowItWorksTitle(lang))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text(L10n.onboardingStep1(lang))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.onboardingStep2(lang))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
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
