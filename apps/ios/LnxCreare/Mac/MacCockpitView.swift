#if os(macOS)
import AppKit
import LnxClient
import SwiftUI

/// Mac 版 Lnx Create のメイン画面 — 統一 Rack コクピット（spec 05 / design 07）
/// 上部: サーバ稼働・heartbeat・KPI・操作バー
/// 中央左: Main Rack（1U → 2U〜4U インライン展開モジュール） + 折りたたみ Offline Bay
/// 中央右: 接続アプリ & 履歴整理（Clients） + 場のサーバ（Stage Registry）
/// 下部: 折りたたみ可能な Live Dock（流れログ / MIDI トレース）
struct MacCockpitView: View {
    let server: ServerMenuModel
    let supervisor: LinkSupervisor
    @Bindable var logs: GearLogViewModel
    let updater: AppUpdater

    private var langSettings: LanguageSettings { .shared }
    @State private var expandedGearIDs: Set<String> = []
    @State private var offlineBayExpanded = false
    @State private var newProfileName = ""
    @State private var editingGearID: String?
    @State private var editMaker = ""
    @State private var editModel = ""
    @State private var editKind = "custom"
    @State private var offeringPairing = false
    @State private var showingSurfaceConsole = false
    @State private var showingDemoGear = false

    private var lang: AppLanguage { langSettings.language }

    private var isUsingDemoGear: Bool {
        server.gearRows.isEmpty && showingDemoGear
    }

    private var effectiveGearRows: [GearRow] {
        isUsingDemoGear ? DemoGearPreview.rows : server.gearRows
    }

    private var effectiveSummary: GearSummary {
        if isUsingDemoGear {
            let presentCount = DemoGearPreview.rows.filter { $0.presence == "挿さっている" }.count
            return GearSummary(present: presentCount, releasingStuck: 0, errors: 0)
        }
        return server.gearSummary
    }

    private var effectiveClients: [ClientEntry] {
        if isUsingDemoGear {
            return [
                ClientEntry(clientID: "ladyland", displayName: "Ladyland", connected: true),
                ClientEntry(clientID: "vantage-point", displayName: "Vantage Point", connected: true),
                ClientEntry(clientID: "darknight", displayName: "DarkNight", connected: false),
            ]
        }
        return server.clients
    }

    private var partition: RackPartition {
        partitionRackUnits(rows: effectiveGearRows, rackOrder: server.rackView.order)
    }

    private var header: CockpitHeaderSnapshot {
        CockpitHeaderSnapshot.make(
            phase: server.phase,
            linkState: supervisor.state,
            heartbeat: supervisor.heartbeat,
            serviceVersion: server.gearServiceVersion,
            gearRows: effectiveGearRows,
            summary: effectiveSummary,
            in: lang
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            topBar
            bannerStrip
            GeometryReader { geo in
                let leftWidth = max(600, (geo.size.width - 12) * 0.68)
                HStack(alignment: .top, spacing: 12) {
                    rackCard
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)
                    VStack(spacing: 12) {
                        clientsCard
                        registryCard
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            liveDockCard
        }
        .padding(14)
        .frame(minWidth: 980, minHeight: 640)
        .sheet(isPresented: $offeringPairing) {
            PairingOfferView { offeringPairing = false }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showingSurfaceConsole) {
            GearSurfaceConsoleView(target: .localDaemon(port: LnxDefaults.port)) {
                showingSurfaceConsole = false
            }
            .frame(minWidth: 940, minHeight: 600)
            .preferredColorScheme(.dark)
        }
        .onChange(of: server.pendingTakeover) { _, prompt in
            if let gid = prompt?.gearID {
                expandedGearIDs.insert(gid)
            }
        }
        .onAppear { logs.tail.start() }
        .onDisappear { logs.tail.stop() }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        let snap = header
        return HStack(spacing: 10) {
            statusBadge(snap)

            Text(AppInfo.name)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Text(snap.identityLine)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.60))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            kpiStrip(snap)

            actionButtons
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(cockpitCardBackground)
    }

    private func statusBadge(_ snap: CockpitHeaderSnapshot) -> some View {
        let color = statusToneColor(snap.tone)
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(L10n.phaseBadge(server.phase, in: lang))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.18), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.45), lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func kpiStrip(_ snap: CockpitHeaderSnapshot) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text("\(snap.presentCount)U")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.35))
                Text("\(snap.activeCount)")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.green)
                ForEach(snap.activeApps, id: \.self) { app in
                    if let icon = AppIcons.shared.icon(for: app) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 13, height: 13)
                            .help(app)
                    } else {
                        Text(app)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.70))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(.white.opacity(0.055), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)

            if snap.attentionCount > 0 {
                kpiPill(
                    title: L10n.tr(lang, en: "Attention", ja: "要確認", de: "Prüfen"),
                    value: "\(snap.attentionCount)",
                    tint: .orange
                )
            }
        }
    }

    private func kpiPill(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.60))
            Text(value)
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(tint.opacity(0.14), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actionButtons: some View {
        HStack(spacing: 6) {
            if let available = updater.availableUpdateVersion {
                Button {
                    updater.checkForUpdates()
                } label: {
                    HStack(spacing: 4) {
                        Icon.view(.arrowClockwise, size: 12)
                        Text(L10n.updateAvailablePill(available, in: lang))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            }

            // 停止中・要承認時のみ 1st ビューに起動/承認ボタンを出す
            ForEach(server.phase.actions, id: \.self) { action in
                switch action {
                case .start:
                    Button {
                        Task { await server.start() }
                    } label: {
                        HStack(spacing: 4) {
                            Icon.view(.play, size: 12)
                            Text(L10n.startButton(lang))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(server.busy)
                case .openLoginItems:
                    Button(L10n.loginItemsButton(lang)) {
                        BundledServer.openLoginItems()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                case .restart, .stop:
                    EmptyView()
                }
            }

            if server.tracing {
                Button {
                    server.stopTrace()
                } label: {
                    HStack(spacing: 4) {
                        Icon.view(.waveform, size: 12)
                        Text("Trace ON")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .help(L10n.tr(lang, en: "Stop MIDI Trace", ja: "MIDI トレースを止める", de: "MIDI-Trace stoppen"))
            }

            Button {
                showingSurfaceConsole = true
            } label: {
                HStack(spacing: 4) {
                    Icon.view(.waveform, size: 12)
                    Text(L10n.tr(lang, en: "Console", ja: "音声", de: "Konsole"))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .help(L10n.tr(lang, en: "Open Mixer & Voice Console", ja: "ミキサー & 音声コンソールを開く", de: "Mixer- & Sprachkonsole öffnen"))
            .accessibilityIdentifier("cockpit.surfaceConsole")

            Menu {
                Button {
                    offeringPairing = true
                } label: {
                    Label(
                        L10n.tr(
                            lang,
                            en: "Pair iPhone / iPad (QR)…",
                            ja: "iPhone / iPad をペアリング (QR)…",
                            de: "iPhone / iPad koppeln (QR)…"
                        ),
                        systemImage: "qrcode"
                    )
                }
                .disabled(!server.phase.isRunning)
                .accessibilityIdentifier("home.pairIPad")

                Button {
                    if server.tracing {
                        server.stopTrace()
                    } else {
                        server.startTrace()
                        logs.tab = .trace
                        logs.dockExpanded = true
                    }
                } label: {
                    Label(
                        server.tracing
                            ? L10n.tr(lang, en: "Stop MIDI Trace", ja: "MIDI トレースを止める", de: "MIDI-Trace stoppen")
                            : L10n.tr(lang, en: "Start MIDI Trace", ja: "MIDI トレースを開始", de: "MIDI-Trace starten"),
                        systemImage: server.tracing ? "waveform.slash" : "waveform"
                    )
                }

                if server.phase.actions.contains(.restart) || server.phase.actions.contains(.stop) {
                    Divider()
                    if server.phase.actions.contains(.restart) {
                        Button {
                            Task { await server.restart() }
                        } label: {
                            Label(L10n.restartButton(lang), systemImage: "arrow.clockwise")
                        }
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
                        }
                        .disabled(server.busy)
                    }
                }

                Divider()

                Menu {
                    ForEach(AppLanguage.allCases) { option in
                        Button {
                            langSettings.language = option
                        } label: {
                            Text(lang == option ? "✓ \(option.nativeName)" : option.nativeName)
                        }
                    }
                } label: {
                    Label(
                        L10n.tr(lang, en: "Language (\(lang.shortCode))", ja: "言語 (\(lang.shortCode))", de: "Sprache (\(lang.shortCode))"),
                        systemImage: "globe"
                    )
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderedButton)
            .menuIndicator(.hidden)
            .controlSize(.small)
            .fixedSize()
            .help(L10n.tr(lang, en: "Settings, Server & Pairing", ja: "設定・サーバ操作・ペアリング", de: "Einstellungen, Server & Kopplung"))
            .accessibilityIdentifier("cockpit.metaMenu")
        }
    }

    @ViewBuilder
    private var bannerStrip: some View {
        let messages = bannerMessages
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(messages, id: \.text) { item in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(item.isWarning ? Color.orange : Color.white.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(item.text)
                            .font(.caption)
                            .foregroundStyle(item.isWarning ? Color.orange : Color.white.opacity(0.75))
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.orange.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.28), lineWidth: 1))
            )
        }
    }

    private var bannerMessages: [(text: String, isWarning: Bool)] {
        var out: [(String, Bool)] = []
        if let error = server.lastError {
            out.append((L10n.tr(lang, en: "Operation error: \(error)", ja: "操作エラー: \(error)", de: "Fehler: \(error)"), true))
        }
        if let detail = L10n.phaseDetail(server.phase, in: lang) {
            let warn: Bool = switch server.phase {
            case .off: false
            default: true
            }
            out.append((detail, warn))
        }
        if isUsingDemoGear {
            out.append((L10n.demoModeBanner(lang), false))
        }
        if !server.pendingServiceUpdateHolders.isEmpty, let bundled = server.bundledVersion {
            out.append((
                L10n.tr(
                    lang,
                    en: "Bundled lnx-server v\(bundled) update pending (\(server.pendingServiceUpdateHolders.joined(separator: ", ")) active — will restart automatically once idle)",
                    ja: "同梱 lnx-server v\(bundled) への更新待機中（\(server.pendingServiceUpdateHolders.joined(separator: "、")) が使用中 — 解放後に自動で入れ替えます）",
                    de: "Update für integrierten lnx-Server v\(bundled) ausstehend (\(server.pendingServiceUpdateHolders.joined(separator: ", ")) aktiv — automatischer Neustart im Leerlauf)"
                ),
                false
            ))
        }
        if !BundledServer.isInstalled(Bundle.main.bundleURL) {
            out.append((
                L10n.tr(
                    lang,
                    en: "Development build. Register background service from Lnx Create in Applications.",
                    ja: "開発用のビルドです。SMAppService 常駐の登録は ~/Applications の Lnx Create から行います",
                    de: "Entwicklungs-Build. Hintergrunddienst über Lnx Create in Programme registrieren."
                ),
                false
            ))
        }
        return out
    }

    // MARK: - Main Left Pane: Unified Studio Rack (1U -> 2U..4U) + Offline Bay

    private var rackCard: some View {
        let part = partition
        let profiles = server.rackView.profiles.isEmpty ? ["default"] : server.rackView.profiles
        let activeProf = server.rackView.activeProfile.isEmpty ? "default" : server.rackView.activeProfile

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Icon.view(.waveform, size: 15)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr(lang, en: "Main Rack", ja: "Main Rack", de: "Main Rack"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(
                    L10n.tr(
                        lang,
                        en: "\(part.mainRack.count)U mounted",
                        ja: "\(part.mainRack.count) 台マウント中",
                        de: "\(part.mainRack.count)U montiert"
                    )
                )
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.55))

                Spacer()

                // Rack Profile Selector & Save
                Menu {
                    ForEach(profiles, id: \.self) { prof in
                        Button {
                            Task { await server.selectRackProfile(prof) }
                        } label: {
                            Text(prof == activeProf ? "✓ \(prof)" : prof)
                        }
                    }
                    Divider()
                    Button {
                        Task { await server.saveRackProfile(activeProf) }
                    } label: {
                        Text(L10n.tr(lang, en: "Overwrite “\(activeProf)”", ja: "「\(activeProf)」を上書き保存", de: "„\(activeProf)“ überschreiben"))
                    }
                    if activeProf != "default" {
                        Button(role: .destructive) {
                            Task { await server.deleteRackProfile(activeProf) }
                        } label: {
                            Text(L10n.tr(lang, en: "Delete Profile “\(activeProf)”", ja: "プロファイル「\(activeProf)」を削除", de: "Profil „\(activeProf)“ löschen"))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr(lang, en: "Profile: \(activeProf)", ja: "Profile: \(activeProf)", de: "Profil: \(activeProf)"))
                            .font(.caption.monospaced().weight(.medium))
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(!server.phase.isRunning || isUsingDemoGear)

                Button {
                    Task { await server.saveRackProfile(activeProf) }
                } label: {
                    Label(
                        L10n.tr(lang, en: "Overwrite", ja: "上書き", de: "Überschreiben"),
                        systemImage: "square.and.arrow.down"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L10n.tr(lang, en: "Overwrite “\(activeProf)” with current rack layout and routing", ja: "現在の並び・割当で「\(activeProf)」を上書き保存", de: "Aktuelles Rack-Layout in „\(activeProf)“ überschreiben"))
                .disabled(!server.phase.isRunning || isUsingDemoGear)

                HStack(spacing: 4) {
                    TextField(
                        L10n.tr(lang, en: "Save profile…", ja: "名前を付けて保存…", de: "Profil speichern…"),
                        text: $newProfileName
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 128)
                    .onSubmit {
                        let name = newProfileName
                        newProfileName = ""
                        Task { await server.saveRackProfile(name) }
                    }
                    Button(L10n.tr(lang, en: "Save", ja: "保存", de: "Speichern")) {
                        let name = newProfileName
                        newProfileName = ""
                        Task { await server.saveRackProfile(name) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !server.phase.isRunning || isUsingDemoGear)
                }

                if server.gearRows.isEmpty {
                    Button {
                        showingDemoGear.toggle()
                    } label: {
                        Text(L10n.demoPreviewToggle(isOn: showingDemoGear, in: lang))
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityIdentifier("cockpit.demoToggle")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            if part.mainRack.isEmpty && part.offlineBay.isEmpty {
                emptyRackPlaceholder
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if part.mainRack.isEmpty {
                            Text(
                                L10n.tr(
                                    lang,
                                    en: "No USB / MIDI gear currently plugged in. Connect any controller for automatic model identification.",
                                    ja: "現在接続中の機材はありません。USB / MIDI 機材を繋ぐと型番を自動認識してここにマウントします。",
                                    de: "Derzeit kein USB-/MIDI-Gerät angeschlossen. Beim Verbinden wird das Modell automatisch erkannt."
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                        } else {
                            ForEach(Array(part.mainRack.enumerated()), id: \.element.id) { idx, row in
                                rackModuleView(
                                    row: row,
                                    slotLabel: String(format: "%02dU", idx + 1),
                                    isOffline: false,
                                    canMoveUp: idx > 0,
                                    canMoveDown: idx + 1 < part.mainRack.count
                                )
                            }
                        }

                        if !part.offlineBay.isEmpty {
                            offlineBaySection(part.offlineBay)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(cockpitCardBackground)
    }

    private var emptyRackPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            Text(
                server.phase.isRunning
                    ? L10n.tr(
                        lang,
                        en: "Plug in any USB / MIDI 1.0 or 2.0 controller — Plug & Identify will recognize its exact model and mount it in the Rack.",
                        ja: "USB / MIDI 1.0・2.0 機材を繋ぐと型番まで自動認識して Main Rack にマウントします",
                        de: "Schließen Sie ein USB-/MIDI-Gerät an — Plug & Identify erkennt das Modell automatisch."
                    )
                    : L10n.tr(
                        lang,
                        en: "Start the bundled lnx server above to detect MIDI & USB-Serial gear, or preview a sample Rack.",
                        ja: "上の「開始」で lnx サーバを起動すると機材を自動検出します（実機なしでも下のボタンでデモ表示できます）",
                        de: "Starten Sie oben den lnx-Server zur Geräteerkennung oder öffnen Sie die Demo-Vorschau."
                    )
            )
            .font(.callout)
            .foregroundStyle(.white.opacity(0.60))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)

            Button {
                showingDemoGear = true
            } label: {
                Text(L10n.demoPreviewToggle(isOn: false, in: lang))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 1U -> 2U..4U Expandable Rack Module

    private func rackModuleView(
        row: GearRow,
        slotLabel: String,
        isOffline: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        let isExpanded = expandedGearIDs.contains(row.id)
        let phaseTone = gearPhaseTone(row.phase)
        let ledColor = isOffline ? Color.white.opacity(0.20) : gearPhaseColor(phaseTone)

        return VStack(alignment: .leading, spacing: 0) {
            // 1U Strip Header
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isExpanded {
                            expandedGearIDs.remove(row.id)
                        } else {
                            expandedGearIDs.insert(row.id)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(slotLabel)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.38))
                            .frame(width: 28, alignment: .leading)

                        Circle()
                            .fill(ledColor)
                            .frame(width: 8, height: 8)

                        HStack(spacing: 5) {
                            if let maker = row.maker, !maker.isEmpty {
                                Text(maker)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(isOffline ? 0.35 : 0.55))
                            }
                            Text(row.model)
                                .font(.callout.weight(row.tone == .attention ? .bold : .semibold))
                                .foregroundStyle(.white.opacity(isOffline ? 0.48 : 0.96))
                                .lineLimit(1)
                        }

                        Text(GearCatalog.kindDisplayName(row.kind, in: lang))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.07), in: Capsule())

                        if row.midiCiPe {
                            Text("MIDI 2.0")
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.cyan.opacity(0.15), in: Capsule())
                        } else if let usb = row.usbID {
                            Text(usb)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.45))
                        }

                        if let midi = row.lastMidiSummary {
                            Text(midi)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Quick Cross-App Routing Menu right on the 1U strip
                routingMenu(for: row)

                if !isOffline {
                    Text(row.phase)
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(gearPhaseColor(phaseTone).opacity(0.18), in: Capsule())
                        .foregroundStyle(phaseTone == .off ? Color.white.opacity(0.45) : gearPhaseColor(phaseTone))
                        .lineLimit(1)
                }

                if isOffline {
                    Button(role: .destructive) {
                        Task { await server.forgetGear(row.id) }
                    } label: {
                        Text(L10n.tr(lang, en: "Forget", ja: "削除", de: "Entfernen"))
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.mini)
                    .disabled(!server.phase.isRunning || isUsingDemoGear)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isExpanded {
                            expandedGearIDs.remove(row.id)
                        } else {
                            expandedGearIDs.insert(row.id)
                        }
                    }
                } label: {
                    Icon.view(.caretRight, size: 12)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            // 2U..4U Inline Faceplate when Expanded
            if isExpanded {
                Divider().overlay(Color.white.opacity(0.08))
                expandedFaceplate(
                    row: row,
                    isOffline: isOffline,
                    canMoveUp: canMoveUp,
                    canMoveDown: canMoveDown
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(
                    row.tone == .attention
                        ? Color.orange.opacity(0.11)
                        : (isExpanded ? Color.accentColor.opacity(0.12) : Color.white.opacity(0.035))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(
                    isExpanded
                        ? Color.accentColor.opacity(0.55)
                        : (row.tone == .attention ? Color.orange.opacity(0.45) : Color.white.opacity(0.08)),
                    lineWidth: 1
                )
        )
    }

    private func routingMenu(for row: GearRow) -> some View {
        let current = row.assignment == "なし" ? nil : row.assignment
        let onlineApps = effectiveClients.filter(\.connected)
        let historyApps = effectiveClients.filter { !$0.connected }

        return Menu {
            Button {
                Task { await server.assignGear(row, to: nil) }
            } label: {
                Text(current == nil ? "✓ Off" : "Off")
            }

            if !onlineApps.isEmpty {
                Divider()
                ForEach(onlineApps) { app in
                    Button {
                        Task { await server.assignGear(row, to: app.clientID) }
                    } label: {
                        let mark = current == app.clientID ? "✓ " : ""
                        Text("\(mark)\(app.displayName) (Online)")
                    }
                }
            }

            if !historyApps.isEmpty {
                Divider()
                ForEach(historyApps) { app in
                    Button {
                        Task { await server.assignGear(row, to: app.clientID) }
                    } label: {
                        let mark = current == app.clientID ? "✓ " : ""
                        Text("\(mark)\(app.displayName) (Offline)")
                    }
                }
            }
        } label: {
            GearAppLabel(name: current ?? "Off")
                .font(.caption.weight(.medium))
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .fixedSize()
        .disabled(!server.phase.isRunning || isUsingDemoGear)
    }

    @ViewBuilder
    private func expandedFaceplate(
        row: GearRow,
        isOffline: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        let current = row.assignment == "なし" ? nil : row.assignment

        VStack(alignment: .leading, spacing: 10) {
            // Takeover Confirmation Banner (when switching away from an active owner)
            if let takeover = server.pendingTakeover, takeover.gearID == row.id {
                HStack(spacing: 10) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "“\(takeover.gearName)” is currently held by \(takeover.currentOwner). Hand over lease to \(takeover.targetClientID ?? "Off")?",
                            ja: "「\(takeover.gearName)」は現在 \(takeover.currentOwner) が使用中です。\(takeover.targetClientID ?? "Off") へ引き継ぎますか？",
                            de: "„\(takeover.gearName)“ wird von \(takeover.currentOwner) verwendet. An \(takeover.targetClientID ?? "Off") übergeben?"
                        )
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.tr(lang, en: "Take Over", ja: "引き継ぐ", de: "Übernehmen")) {
                        Task { await server.confirmPendingTakeover() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    Button(L10n.tr(lang, en: "Cancel", ja: "キャンセル", de: "Abbrechen")) {
                        server.cancelPendingTakeover()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            }

            // Cross-App Routing Pills + Past Client Delete Icons
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr(lang, en: "App Routing (Cross-App Lease)", ja: "アプリ割当（現在接続中 & 過去履歴）", de: "App-Zuweisung (Aktive & Verlauf)"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        routingChip(
                            label: "Off",
                            isOnline: nil,
                            selected: current == nil,
                            onSelect: { Task { await server.assignGear(row, to: nil) } },
                            onDeleteHistory: nil
                        )
                        ForEach(effectiveClients) { app in
                            routingChip(
                                label: app.displayName,
                                isOnline: app.connected,
                                selected: current == app.clientID,
                                onSelect: { Task { await server.assignGear(row, to: app.clientID) } },
                                onDeleteHistory: app.connected
                                    ? nil
                                    : { Task { await server.forgetClient(app.clientID) } }
                            )
                        }
                    }
                }
            }

            // Capabilities + Hardware Details + Actions
            HStack(spacing: 8) {
                ForEach(row.capabilities, id: \.self) { cap in
                    Text(cap)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }

                if let sn = row.serial {
                    Text("SN: \(sn)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.45))
                }
                if let fw = row.firmware {
                    Text("FW: \(fw)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.45))
                }
                if let note = row.displayNote(in: lang) {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(row.tone == .attention ? .orange : .white.opacity(0.60))
                }

                Spacer()

                if row.id.hasPrefix("l6max") {
                    Button {
                        showingSurfaceConsole = true
                    } label: {
                        HStack(spacing: 4) {
                            Icon.view(.waveform, size: 12)
                            Text(L10n.surfaceConsoleButton(lang))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)
                }

                if !isOffline {
                    Button("↑") {
                        Task {
                            await server.moveGearInRack(
                                gearID: row.id,
                                delta: -1,
                                currentOrder: partition.orderedIDs
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canMoveUp || !server.phase.isRunning || isUsingDemoGear)

                    Button("↓") {
                        Task {
                            await server.moveGearInRack(
                                gearID: row.id,
                                delta: 1,
                                currentOrder: partition.orderedIDs
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canMoveDown || !server.phase.isRunning || isUsingDemoGear)
                }

                Button {
                    if editingGearID == row.id {
                        editingGearID = nil
                    } else {
                        editingGearID = row.id
                        editMaker = row.maker ?? ""
                        editModel = row.model
                        editKind = row.kind
                    }
                } label: {
                    Text(L10n.tr(lang, en: "Edit Model", ja: "型番編集", de: "Modell bearbeiten"))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(!server.phase.isRunning || isUsingDemoGear)

                Button {
                    logs.query = cockpitNextLogQuery(current: logs.query, gearID: row.id)
                    logs.dockExpanded = true
                } label: {
                    Text(
                        logs.query.lowercased() == row.id.lowercased()
                            ? L10n.tr(lang, en: "Clear Logs", ja: "絞込解除", de: "Alle Logs")
                            : L10n.tr(lang, en: "Logs", ja: "ログ", de: "Logs")
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if editingGearID == row.id {
                HStack(spacing: 6) {
                    TextField("Maker", text: $editMaker)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 120)
                    TextField("Model", text: $editModel)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 160)
                    Picker("", selection: $editKind) {
                        Text("Keyboard").tag("keyboard")
                        Text("Pad").tag("pad_controller")
                        Text("Mixer").tag("mixer")
                        Text("Knob").tag("knob_controller")
                        Text("Fader").tag("fader_controller")
                        Text("Audio IF").tag("audio_interface")
                        Text("Custom").tag("custom")
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 110)

                    Button(L10n.tr(lang, en: "Apply", ja: "保存", de: "Speichern")) {
                        let gid = row.id
                        let mk = editMaker
                        let md = editModel
                        let kd = editKind
                        let caps = row.capabilities
                        editingGearID = nil
                        Task {
                            await server.updateGearMeta(
                                gearID: gid,
                                maker: mk,
                                model: md,
                                kind: kd,
                                capabilities: caps
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(editModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func routingChip(
        label: String,
        isOnline: Bool?,
        selected: Bool,
        onSelect: @escaping () -> Void,
        onDeleteHistory: (() -> Void)?
    ) -> some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 5) {
                    if let isOnline {
                        Circle()
                            .fill(isOnline ? Color.green : Color.white.opacity(0.3))
                            .frame(width: 6, height: 6)
                    }
                    Text(label)
                        .font(.caption.weight(selected ? .semibold : .regular))
                }
            }
            .buttonStyle(.plain)
            .disabled(!server.phase.isRunning || isUsingDemoGear)

            if let onDeleteHistory {
                Button(action: onDeleteHistory) {
                    Text("×")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 3)
                }
                .buttonStyle(.plain)
                .help(L10n.tr(lang, en: "Remove from past app history", ja: "過去アプリ履歴から削除", de: "Aus App-Verlauf löschen"))
                .disabled(!server.phase.isRunning || isUsingDemoGear)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            selected ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.07),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .stroke(selected ? Color.accentColor : Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func offlineBaySection(_ offlineRows: [GearRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    offlineBayExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Icon.view(.caretRight, size: 12)
                        .rotationEffect(.degrees(offlineBayExpanded ? 90 : 0))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(
                        L10n.tr(
                            lang,
                            en: "Offline Bay (\(offlineRows.count) unplugged)",
                            ja: "Offline Bay（未接続 \(offlineRows.count) 台）",
                            de: "Offline Bay (\(offlineRows.count) getrennt)"
                        )
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if offlineBayExpanded {
                ForEach(offlineRows) { row in
                    rackModuleView(
                        row: row,
                        slotLabel: "OFF",
                        isOffline: true,
                        canMoveUp: false,
                        canMoveDown: false
                    )
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Right Pane Top: Connected Apps & Past History

    private var clientsCard: some View {
        let apps = effectiveClients
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Icon.view(.appWindow, size: 14)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr(lang, en: "Apps & Routing History", ja: "接続アプリ & 履歴", de: "Apps & Verlauf"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(apps.count)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider().overlay(Color.white.opacity(0.08))

            if apps.isEmpty {
                Text(
                    L10n.tr(
                        lang,
                        en: "Apps using lnx MIDI / Gear leases (Ladyland, Vantage Point, DarkNight, etc.) appear here.",
                        ja: "lnx に接続したアプリ（Ladyland / Vantage Point 等）がここに並びます",
                        de: "Mit lnx verbundene Apps (Ladyland, Vantage Point usw.) erscheinen hier."
                    )
                )
                .font(.caption)
                .foregroundStyle(.white.opacity(0.42))
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            } else {
                VStack(spacing: 6) {
                    ForEach(apps) { app in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(app.connected ? Color.green : Color.white.opacity(0.28))
                                .frame(width: 7, height: 7)
                            GearAppLabel(name: app.displayName)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white.opacity(app.connected ? 0.95 : 0.60))
                            Spacer()
                            if app.connected {
                                Text("Online")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.green)
                            } else {
                                Button(role: .destructive) {
                                    Task { await server.forgetClient(app.clientID) }
                                } label: {
                                    Text("×")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.red.opacity(0.85))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.red.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(L10n.tr(lang, en: "Delete past app from history", ja: "過去の接続履歴から削除", de: "Aus Verlauf löschen"))
                                .disabled(!server.phase.isRunning || isUsingDemoGear)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(8)
            }
        }
        .background(cockpitCardBackground)
    }

    // MARK: - Right Pane Bottom: Registry Servers

    private var registryCard: some View {
        let regState = CockpitRegistryState.resolve(linkState: supervisor.state, servers: supervisor.servers)
        let isCompact: Bool = switch regState {
        case .disconnected, .empty: true
        case .listed: false
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.tr(lang, en: "Field Servers", ja: "フィールドサーバ", de: "Feld-Server"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text(
                    {
                        switch regState {
                        case .disconnected: "—"
                        case .empty: "0"
                        case .listed(let list): "\(list.count)"
                        }
                    }()
                )
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider().overlay(Color.white.opacity(0.08))

            switch regState {
            case .disconnected:
                HStack {
                    Text(L10n.tr(lang, en: "Start lnx server to discover field servers", ja: "lnx サーバ未接続のため未取得です", de: "lnx-Server starten, um Feld-Server zu finden"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.42))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            case .empty:
                HStack {
                    Text(L10n.tr(lang, en: "No active field servers found", ja: "稼働中のフィールドサーバはありません", de: "Keine aktiven Feld-Server gefunden"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.42))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            case .listed(let list):
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(list) { remote in
                            Button {
                                supervisor.selection = remote
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(remote.name)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(.white)
                                        Text("\(remote.kind) · \(remote.endpointLabel)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.white.opacity(0.5))
                                    }
                                    Spacer()
                                    Icon.view(.caretRight, size: 14)
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("server.\(remote.id)")
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 150)
            }
        }
        .fixedSize(horizontal: false, vertical: isCompact)
        .background(cockpitCardBackground)
    }

    // MARK: - Bottom Pane: Live Dock (Flow & MIDI Trace)

    private var liveDockCard: some View {
        let snap = header
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        logs.dockExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Icon.view(.caretRight, size: 11)
                            .rotationEffect(.degrees(logs.dockExpanded ? 90 : 0))
                            .foregroundStyle(.white.opacity(0.65))
                        Text("Live Dock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        if server.tracing && !logs.dockExpanded {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if logs.dockExpanded {
                    Picker("", selection: $logs.tab) {
                        ForEach(GearLogTab.allCases) { tab in
                            Text(tab.title(in: lang)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                    .controlSize(.small)

                    HStack(spacing: 4) {
                        TextField(L10n.tr(lang, en: "Filter (gear, app, text)", ja: "絞り込み（Gear・app・文字）", de: "Filter (Gerät, App, Text)"), text: $logs.query)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 210)
                        if !logs.query.isEmpty {
                            Button("×") { logs.query = "" }
                                .buttonStyle(.plain)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }

                    if logs.tab == .flow {
                        Toggle(L10n.tr(lang, en: "Hide transport noise", ja: "通信ライブラリを隠す", de: "Bibliotheks-Logs ausblenden"), isOn: $logs.hideLibrary)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .font(.caption)
                    } else {
                        Toggle(L10n.tr(lang, en: "Hide clock", ja: "クロックを隠す", de: "Clock ausblenden"), isOn: $logs.hideClock)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .font(.caption)
                    }
                }

                Spacer()

                if logs.dockExpanded {
                    Toggle(
                        L10n.tr(lang, en: "Follow", ja: "追従", de: "Folgen"),
                        isOn: Binding(
                            get: { logs.tail.following },
                            set: { logs.tail.following = $0 }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                    Button(L10n.tr(lang, en: "Clear", ja: "消去", de: "Leeren")) { logs.tail.clear() }
                        .controlSize(.small)

                    if logs.tab == .trace {
                        if server.tracing {
                            Button(L10n.tr(lang, en: "Stop Trace", ja: "トレースを止める", de: "Trace stoppen")) { server.stopTrace() }
                                .controlSize(.small)
                        } else {
                            Button(L10n.tr(lang, en: "Start Trace", ja: "トレースを開始", de: "Trace starten")) { server.startTrace() }
                                .controlSize(.small)
                        }
                    }

                    Button {
                        NSWorkspace.shared.open(BundledServer.logURL)
                    } label: {
                        HStack(spacing: 4) {
                            Icon.view(.fileText, size: 12)
                            Text(L10n.tr(lang, en: "Log File", ja: "ログファイル", de: "Logdatei"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!FileManager.default.fileExists(atPath: BundledServer.logURL.path))
                } else {
                    if let hb = snap.heartbeatLine {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.accentColor.opacity((supervisor.heartbeat?.seq ?? 0).isMultiple(of: 2) ? 0.45 : 0.95))
                                .frame(width: 5, height: 5)
                                .animation(.easeOut(duration: 0.35), value: supervisor.heartbeat?.seq ?? 0)
                            Text(hb)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.45))
                                .accessibilityIdentifier("home.heartbeat")
                        }
                    }

                    Button {
                        NSWorkspace.shared.open(BundledServer.logURL)
                    } label: {
                        Icon.view(.fileText, size: 12)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr(lang, en: "Open Log File", ja: "ログファイルを開く", de: "Logdatei öffnen"))
                    .disabled(!FileManager.default.fileExists(atPath: BundledServer.logURL.path))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, logs.dockExpanded ? 8 : 6)

            if logs.dockExpanded {
                Divider().overlay(Color.white.opacity(0.08))
                Group {
                    switch logs.tab {
                    case .flow:
                        GearFlowList(tail: logs.tail, query: logs.query, hideLibrary: logs.hideLibrary)
                    case .trace:
                        GearTraceTable(
                            tail: logs.tail,
                            query: logs.query,
                            tracing: server.tracing,
                            hideClock: logs.hideClock,
                            onStartTrace: { server.startTrace() }
                        )
                    }
                }
                .frame(height: 195)
            }
        }
        .background(cockpitCardBackground)
    }

    // MARK: - Styling Helpers

    private var cockpitCardBackground: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.white.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
    }

    private func statusToneColor(_ tone: CockpitStatusTone) -> Color {
        switch tone {
        case .running: .green
        case .warning: .orange
        case .stopped: .secondary
        }
    }
}
#endif
