#if os(macOS)
import AppKit
import SwiftUI

/// アプリ同梱 `lnx` CLI / MCP サーバ向けのセットアップ文字列を生成する純粋ヘルパ
enum BundledCliSetup {
    static func cliExecutableURL(bundleURL: URL = Bundle.main.bundleURL) -> URL {
        bundleURL.appending(path: "Contents/MacOS/lnx")
    }

    static func symlinkCommand(cliPath: String) -> String {
        let escaped = cliPath.replacingOccurrences(of: "'", with: "'\\''")
        return "mkdir -p ~/.local/bin && ln -sf '\(escaped)' ~/.local/bin/lnx"
    }

    static func mcpConfigJSON(cliPath: String) -> String {
        let payload: [String: Any] = [
            "mcpServers": [
                "lnx": [
                    "command": cliPath,
                    "args": ["mcp"],
                ],
            ],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
        let text = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return text
    }
}

/// 1st ビューの上に重なる設定メタレイヤー（一般・サーバ・QR 連携・CLI / MCP・診断/トレース）
struct MacSettingsOverlay: View {
    enum Section: String, CaseIterable, Identifiable {
        case general
        case server
        case pairing
        case cli
        case diagnostics

        var id: String { rawValue }

        func title(in lang: AppLanguage) -> String {
            switch self {
            case .general:
                L10n.tr(lang, en: "General", ja: "一般", de: "Allgemein")
            case .server:
                L10n.tr(lang, en: "Server", ja: "サーバ", de: "Server")
            case .pairing:
                L10n.tr(lang, en: "QR Pairing", ja: "QR 連携", de: "QR-Kopplung")
            case .cli:
                L10n.tr(lang, en: "CLI & MCP", ja: "CLI / MCP", de: "CLI & MCP")
            case .diagnostics:
                L10n.tr(lang, en: "Diagnostics", ja: "診断・トレース", de: "Diagnose")
            }
        }

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .server: "server.rack"
            case .pairing: "qrcode"
            case .cli: "terminal"
            case .diagnostics: "waveform.path.ecg"
            }
        }
    }

    let server: ServerMenuModel
    let supervisor: LinkSupervisor
    @Bindable var logs: GearLogViewModel
    let updater: AppUpdater
    let header: CockpitHeaderSnapshot
    let onClose: () -> Void

    private var langSettings: LanguageSettings { .shared }
    private var lang: AppLanguage { langSettings.language }

    @Binding var selectedSection: Section
    @State private var pairingPhase: PairingPhase = .idle
    @State private var copiedURL = false
    @State private var copiedCliCommand = false
    @State private var copiedMcpJSON = false

    private enum PairingPhase {
        case idle
        case loading
        case ready(PairingOffer, CGImage)
        case failed(String)
    }

    var body: some View {
        ZStack {
            // メタレイヤー背景（クリックで閉じる）
            Rectangle()
                .fill(Color.black.opacity(0.60))
                .background(.ultraThinMaterial.opacity(0.65))
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            // メイン設定パネル
            VStack(spacing: 0) {
                panelHeader
                Divider().overlay(Color.white.opacity(0.10))

                HStack(spacing: 0) {
                    sidebar
                    Divider().overlay(Color.white.opacity(0.08))
                    ScrollView {
                        sectionContent
                            .padding(24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: 780, maxHeight: 560)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.55), radius: 32, y: 14)
            )
            .padding(28)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
        .onChange(of: selectedSection) { _, next in
            if next == .pairing {
                Task { await loadPairing() }
            }
        }
        .onChange(of: server.phase.isRunning) { _, isRunning in
            if isRunning, selectedSection == .pairing {
                Task { await loadPairing() }
            }
        }
        .accessibilityIdentifier("settings.metaLayer")
    }

    // MARK: - Header & Sidebar

    private var panelHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(L10n.tr(lang, en: "Settings", ja: "設定", de: "Einstellungen"))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Spacer()
            Button(action: onClose) {
                HStack(spacing: 5) {
                    Text(L10n.tr(lang, en: "Done", ja: "完了", de: "Fertig"))
                        .font(.caption.weight(.semibold))
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("settings.close")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Section.allCases) { section in
                let isSelected = selectedSection == section
                Button {
                    selectedSection = section
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: section.icon)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.60))
                        Text(section.title(in: lang))
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.75))
                        Spacer()
                        if section == .diagnostics && server.tracing {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.28) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.tab.\(section.rawValue)")
            }
            Spacer()

            VStack(alignment: .leading, spacing: 2) {
                Text(AppInfo.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Text(appVersionLabel)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white.opacity(0.40))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .padding(12)
        .frame(width: 196)
        .background(Color.white.opacity(0.02))
    }

    // MARK: - Section Contents

    @ViewBuilder
    private var sectionContent: some View {
        switch selectedSection {
        case .general:
            generalSection
        case .server:
            serverSection
        case .pairing:
            pairingSection
        case .cli:
            cliSection
        case .diagnostics:
            diagnosticsSection
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionTitle(
                L10n.tr(lang, en: "General", ja: "一般", de: "Allgemein"),
                subtitle: L10n.tr(
                    lang,
                    en: "Display language and application information.",
                    ja: "表示言語とアプリケーションの基本情報",
                    de: "Anzeigesprache und App-Informationen."
                )
            )

            settingsCard(title: L10n.tr(lang, en: "Language", ja: "表示言語", de: "Sprache")) {
                HStack(spacing: 10) {
                    ForEach(AppLanguage.allCases) { option in
                        let selected = lang == option
                        Button {
                            langSettings.language = option
                        } label: {
                            HStack(spacing: 6) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                                Text(option.nativeName)
                                    .font(.callout.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.05))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .stroke(selected ? Color.accentColor.opacity(0.65) : Color.white.opacity(0.10), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            settingsCard(title: L10n.tr(lang, en: "Application", ja: "アプリケーション", de: "Anwendung")) {
                VStack(spacing: 10) {
                    infoRow(
                        label: L10n.tr(lang, en: "Version", ja: "バージョン", de: "Version"),
                        value: appVersionLabel
                    )
                    Divider().overlay(Color.white.opacity(0.06))
                    infoRow(
                        label: "Bundle ID",
                        value: Bundle.main.bundleIdentifier ?? "tech.anycreative.lnx"
                    )
                    if updater.isAvailable || updater.availableUpdateVersion != nil {
                        Divider().overlay(Color.white.opacity(0.06))
                        HStack {
                            Text(L10n.tr(lang, en: "Software Updates", ja: "アップデート", de: "Updates"))
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            if let available = updater.availableUpdateVersion {
                                Button(L10n.updateAvailablePill(available, in: lang)) {
                                    updater.checkForUpdates()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .controlSize(.regular)
                            } else {
                                Button(L10n.tr(lang, en: "Check for Updates…", ja: "アップデートを確認…", de: "Nach Updates suchen…")) {
                                    updater.checkForUpdates()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .disabled(!updater.canCheckForUpdates)
                            }
                        }
                    }
                }
            }
        }
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionTitle(
                L10n.tr(lang, en: "lnx server", ja: "lnx サーバ", de: "lnx-Server"),
                subtitle: L10n.tr(
                    lang,
                    en: "Manage the local lnx-server daemon and background service.",
                    ja: "ローカル常駐 lnx-server の稼働制御とログ確認",
                    de: "Lokalen lnx-server-Dienst verwalten."
                )
            )

            settingsCard(title: L10n.tr(lang, en: "Status", ja: "ステータス", de: "Status")) {
                VStack(spacing: 10) {
                    infoRow(
                        label: L10n.tr(lang, en: "State", ja: "稼働状態", de: "Status"),
                        value: L10n.phaseBadge(server.phase, in: lang)
                    )
                    Divider().overlay(Color.white.opacity(0.06))
                    infoRow(
                        label: L10n.tr(lang, en: "Host & Version", ja: "ホスト / バージョン", de: "Host & Version"),
                        value: header.identityLine
                    )
                    if let hb = header.heartbeatLine {
                        Divider().overlay(Color.white.opacity(0.06))
                        infoRow(label: "Heartbeat", value: hb)
                    }
                }
            }

            settingsCard(title: L10n.tr(lang, en: "Controls", ja: "サーバ操作", de: "Steuerung")) {
                HStack(spacing: 10) {
                    if server.phase.actions.contains(.start) {
                        Button {
                            Task { await server.start() }
                        } label: {
                            Label(L10n.startButton(lang), systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(server.busy)
                    }

                    if server.phase.actions.contains(.restart) {
                        Button {
                            Task { await server.restart() }
                        } label: {
                            Label(L10n.restartButton(lang), systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(server.busy)
                    }

                    if server.phase.actions.contains(.stop) {
                        Button(role: .destructive) {
                            Task { await server.stop() }
                        } label: {
                            Label(
                                L10n.stopButton(requiresApproval: server.phase == .requiresApproval, in: lang),
                                systemImage: "stop.circle"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(server.busy)
                    }

                    if server.phase.actions.contains(.openLoginItems) {
                        Button {
                            BundledServer.openLoginItems()
                        } label: {
                            Label(L10n.loginItemsButton(lang), systemImage: "person.badge.key")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
            }

            settingsCard(title: L10n.tr(lang, en: "Logs", ja: "ログ", de: "Protokolle")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(BundledServer.logURL.lastPathComponent)
                            .font(.callout.monospaced())
                            .foregroundStyle(.white.opacity(0.85))
                        Text(BundledServer.logURL.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(BundledServer.logURL)
                    } label: {
                        Label(L10n.tr(lang, en: "Open Log", ja: "ログを開く", de: "Log öffnen"), systemImage: "doc.text")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!FileManager.default.fileExists(atPath: BundledServer.logURL.path))
                }
            }
        }
    }

    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle(
                L10n.tr(lang, en: "Pair iPhone / iPad (QR)", ja: "iPhone / iPad とペアリング (QR)", de: "iPhone / iPad koppeln (QR)"),
                subtitle: L10n.tr(
                    lang,
                    en: "Scan this QR code with Lnx Create on your iPhone or iPad to link over local network.",
                    ja: "iPhone / iPad 版の Lnx Create でこの QR コードを読み取るとローカル連携できます",
                    de: "Scannen Sie diesen QR-Code mit Lnx Create auf Ihrem iPhone oder iPad."
                )
            )

            if !server.phase.isRunning {
                settingsCard(title: L10n.tr(lang, en: "Server Stopped", ja: "サーバ停止中", de: "Server gestoppt")) {
                    Text(L10n.tr(lang, en: "Start lnx-server first to generate a pairing QR code.", ja: "ペアリング QR を発行するには先に lnx-server を起動してください。", de: "Starten Sie zuerst lnx-server."))
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } else {
                settingsCard(title: L10n.tr(lang, en: "Pairing QR Code", ja: "ペアリング QR コード", de: "Kopplungs-QR-Code")) {
                    VStack(spacing: 14) {
                        switch pairingPhase {
                        case .idle, .loading:
                            ProgressView()
                                .frame(width: 260, height: 260)
                        case .ready(let offer, let image):
                            Image(decorative: image, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 260, height: 260)
                                .padding(14)
                                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityIdentifier("pairing.qr")

                            Text(L10n.pairingOfferInstruction(serverName: offer.serverName, in: lang))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)

                            HStack(spacing: 8) {
                                Text(offer.url)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.white.opacity(0.50))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Button(copiedURL ? L10n.tr(lang, en: "Copied", ja: "コピー済み", de: "Kopiert") : L10n.copyURLButton(lang)) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(offer.url, forType: .string)
                                    copiedURL = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        case .failed(let message):
                            VStack(spacing: 10) {
                                Text(message)
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                    .multilineTextAlignment(.center)
                                Button(L10n.retryButton(lang)) {
                                    Task { await loadPairing() }
                                }
                                .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity, minHeight: 160)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task {
            if server.phase.isRunning, case .idle = pairingPhase {
                await loadPairing()
            }
        }
    }

    private var cliSection: some View {
        let cliPath = BundledCliSetup.cliExecutableURL().path
        let symlinkCmd = BundledCliSetup.symlinkCommand(cliPath: cliPath)
        let mcpJSON = BundledCliSetup.mcpConfigJSON(cliPath: cliPath)

        return VStack(alignment: .leading, spacing: 20) {
            sectionTitle(
                L10n.tr(lang, en: "CLI & MCP Integration", ja: "CLI & MCP 連携", de: "CLI- & MCP-Integration"),
                subtitle: L10n.tr(
                    lang,
                    en: "Set up the bundled lnx command and MCP server for terminals and AI agents.",
                    ja: "アプリ同梱の lnx コマンドと AI エージェント用 MCP サーバのセットアップ",
                    de: "Integrierten lnx-Befehl und MCP-Server für Terminal und KI-Agenten einrichten."
                )
            )

            settingsCard(title: L10n.tr(lang, en: "Terminal CLI (lnx)", ja: "ターミナル CLI (lnx)", de: "Terminal-CLI (lnx)")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Inspect live patchbay graphs (lnx graph --format kdl / drawio) or switch rack profiles from your terminal.",
                            ja: "パッチベイ結線グラフ（lnx graph --format kdl / drawio）やプロファイル切替をターミナルから実行できます。",
                            de: "Patchbay-Graphen (lnx graph --format kdl / drawio) oder Rack-Profile direkt im Terminal steuern."
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))

                    Text(symlinkCmd)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.88))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    HStack(spacing: 10) {
                        Button(
                            copiedCliCommand
                                ? L10n.tr(lang, en: "Copied", ja: "コピー済み", de: "Kopiert")
                                : L10n.tr(lang, en: "Copy Command", ja: "コマンドをコピー", de: "Befehl kopieren")
                        ) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(symlinkCmd, forType: .string)
                            copiedCliCommand = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Text(
                            L10n.tr(
                                lang,
                                en: "If needed, add export PATH=\"$HOME/.local/bin:$PATH\" to ~/.zshrc.",
                                ja: "PATH 未登録なら ~/.zshrc に export PATH=\"$HOME/.local/bin:$PATH\" を追記",
                                de: "Falls nötig, export PATH=\"$HOME/.local/bin:$PATH\" in ~/.zshrc ergänzen."
                            )
                        )
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(2)
                    }
                }
            }

            settingsCard(title: L10n.tr(lang, en: "AI Agents (MCP Server)", ja: "AI エージェント (MCP サーバ)", de: "KI-Agenten (MCP-Server)")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Paste this into Claude Desktop, Claude Code, or Cursor MCP settings (no PATH setup required).",
                            ja: "Claude Desktop / Claude Code / Cursor 等の MCP 設定に貼り付けるだけで結線グラフ取得やルーティング操作が使えます（PATH 通し不要）。",
                            de: "In Claude Desktop, Claude Code oder Cursor MCP-Konfiguration einfügen (kein PATH erforderlich)."
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))

                    Text(mcpJSON)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.88))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button(
                        copiedMcpJSON
                            ? L10n.tr(lang, en: "Copied", ja: "コピー済み", de: "Kopiert")
                            : L10n.tr(lang, en: "Copy MCP Config", ja: "MCP 設定をコピー", de: "MCP-Konfiguration kopieren")
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(mcpJSON, forType: .string)
                        copiedMcpJSON = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            sectionTitle(
                L10n.tr(lang, en: "Diagnostics & Trace", ja: "診断・MIDI トレース", de: "Diagnose & Trace"),
                subtitle: L10n.tr(
                    lang,
                    en: "Control real-time MIDI tracing and Live Dock filters.",
                    ja: "MIDI トレースの切り替えと Live Dock の表示フィルタ",
                    de: "MIDI-Trace und Live-Dock-Filter steuern."
                )
            )

            settingsCard(title: "MIDI Trace") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(server.tracing
                             ? L10n.tr(lang, en: "Tracing active", ja: "MIDI トレース稼働中", de: "Trace aktiv")
                             : L10n.tr(lang, en: "Tracing stopped", ja: "MIDI トレース停止中", de: "Trace gestoppt"))
                            .font(.callout.weight(.medium))
                            .foregroundStyle(server.tracing ? .green : .white)
                        Text(L10n.tr(lang, en: "Records hardware MIDI messages to Live Dock › Trace.", ja: "ハードウェア MIDI メッセージを Live Dock のトレースへ記録します", de: "Zeichnet Hardware-MIDI im Live Dock auf."))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    if server.tracing {
                        Button(L10n.tr(lang, en: "Stop Trace", ja: "止める", de: "Stoppen")) {
                            server.stopTrace()
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                    } else {
                        Button(L10n.tr(lang, en: "Start Trace", ja: "開始", de: "Starten")) {
                            server.startTrace()
                            logs.tab = .trace
                            logs.dockExpanded = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            settingsCard(title: "Live Dock") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        L10n.tr(lang, en: "Show Live Dock panel", ja: "下部の Live Dock を展開表示", de: "Live Dock einblenden"),
                        isOn: $logs.dockExpanded
                    )
                    Toggle(
                        L10n.tr(lang, en: "Hide transport noise in Flow", ja: "流れログで通信ライブラリを隠す", de: "Bibliotheks-Logs ausblenden"),
                        isOn: $logs.hideLibrary
                    )
                    Toggle(
                        L10n.tr(lang, en: "Hide MIDI clock in Trace", ja: "MIDI トレースでクロックを隠す", de: "MIDI-Clock ausblenden"),
                        isOn: $logs.hideClock
                    )
                    Toggle(
                        L10n.tr(lang, en: "Auto-follow latest lines", ja: "最新行に自動追従", de: "Automatisch folgen"),
                        isOn: Binding(
                            get: { logs.tail.following },
                            set: { logs.tail.following = $0 }
                        )
                    )
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private var appVersionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        return "v\(short) (\(build))"
    }

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.60))
                .textCase(.uppercase)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
        )
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.65))
            Spacer()
            Text(value)
                .font(.callout.monospaced())
                .foregroundStyle(.white)
                .textSelection(.enabled)
        }
    }

    private func loadPairing() async {
        guard server.phase.isRunning else { return }
        copiedURL = false
        pairingPhase = .loading
        do {
            let offer = try await PairingOffer.load(from: LocalPairingSource())
            guard let image = PairingOffer.qrImage(for: offer.url) else {
                pairingPhase = .failed(
                    L10n.tr(lang, en: "Could not generate QR code.", ja: "QR を作れませんでした", de: "QR-Code konnte nicht erzeugt werden.")
                )
                return
            }
            pairingPhase = .ready(offer, image)
        } catch {
            pairingPhase = .failed(error.localizedDescription)
        }
    }
}
#endif
