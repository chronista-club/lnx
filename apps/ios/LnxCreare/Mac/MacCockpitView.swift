#if os(macOS)
import AppKit
import SwiftUI

/// Mac 版 lnx creare のメイン画面 — オールインワン・コクピット（A案）
/// 上部: サーバ稼働・heartbeat・KPI・操作バー
/// 中央左: Gear ステータス一覧（接続・担当・holder・phase・SETUP）
/// 中央右: Desk ミニマップ（実寸配置 + ライブ状態投影） & 場のサーバ（Registry）
/// 下部: 折りたたみ可能な Live Dock（流れログ / MIDI トレース）
struct MacCockpitView: View {
    let server: ServerMenuModel
    let supervisor: LinkSupervisor
    @Bindable var logs: GearLogViewModel
    let updater: AppUpdater

    private var langSettings: LanguageSettings { .shared }
    @State private var selectedDeskName = "home"
    @State private var selectedGearID: String?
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

    private var currentDesk: DeskLayout {
        DeskPresets.all.first { $0.name == selectedDeskName } ?? DeskPresets.home
    }

    private var deskTiles: [DeskGearTile] {
        deskGearTiles(desk: currentDesk, rows: effectiveGearRows)
    }

    var body: some View {
        VStack(spacing: 12) {
            topBar
            bannerStrip
            GeometryReader { geo in
                let leftWidth = max(536, (geo.size.width - 12) * 0.58)
                HStack(alignment: .top, spacing: 12) {
                    gearStatusCard
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)
                    VStack(spacing: 12) {
                        deskMinimapCard
                        registryCard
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
        .onAppear { logs.tail.start() }
        .onDisappear { logs.tail.stop() }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        let snap = header
        return HStack(spacing: 14) {
            statusBadge(snap)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(AppInfo.name)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(snap.identityLine)
                        .font(.callout.monospaced())
                        .foregroundStyle(.white.opacity(0.75))
                }
                if let hb = snap.heartbeatLine {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.accentColor.opacity((supervisor.heartbeat?.seq ?? 0).isMultiple(of: 2) ? 0.45 : 0.95))
                            .frame(width: 6, height: 6)
                            .animation(.easeOut(duration: 0.35), value: supervisor.heartbeat?.seq ?? 0)
                        Text(hb)
                            .font(.caption.monospaced())
                            .foregroundStyle(.white.opacity(0.55))
                            .accessibilityIdentifier("home.heartbeat")
                    }
                }
            }

            Spacer(minLength: 8)

            kpiStrip(snap)

            Divider()
                .frame(height: 26)
                .overlay(Color.white.opacity(0.12))

            actionButtons
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(cockpitCardBackground)
    }

    private func statusBadge(_ snap: CockpitHeaderSnapshot) -> some View {
        let color = statusToneColor(snap.tone)
        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(L10n.phaseBadge(server.phase, in: lang))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.20), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
    }

    private func kpiStrip(_ snap: CockpitHeaderSnapshot) -> some View {
        HStack(spacing: 8) {
            kpiPill(
                title: L10n.tr(lang, en: "Connected", ja: "接続", de: "Verbunden"),
                value: L10n.tr(lang, en: "\(snap.presentCount)", ja: "\(snap.presentCount) 台", de: "\(snap.presentCount)"),
                tint: .white.opacity(0.85)
            )
            HStack(spacing: 5) {
                Text(L10n.tr(lang, en: "Active", ja: "使用中", de: "Aktiv"))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                Text("\(snap.activeCount)")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(.green)
                ForEach(snap.activeApps, id: \.self) { app in
                    if let icon = AppIcons.shared.icon(for: app) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 14, height: 14)
                            .help(app)
                    } else {
                        Text(app)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.white.opacity(0.06), in: Capsule())

            if snap.attentionCount > 0 {
                kpiPill(
                    title: L10n.tr(lang, en: "Attention", ja: "要確認", de: "Prüfen"),
                    value: L10n.tr(lang, en: "\(snap.attentionCount)", ja: "\(snap.attentionCount) 件", de: "\(snap.attentionCount)"),
                    tint: .orange
                )
            }
        }
    }

    private func kpiPill(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.white.opacity(0.06), in: Capsule())
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if let available = updater.availableUpdateVersion {
                Button {
                    updater.checkForUpdates()
                } label: {
                    HStack(spacing: 5) {
                        Icon.view(.arrowClockwise, size: 13)
                        Text(L10n.updateAvailablePill(available, in: lang))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            }

            ForEach(server.phase.actions, id: \.self) { action in
                switch action {
                case .start:
                    Button {
                        Task { await server.start() }
                    } label: {
                        HStack(spacing: 5) {
                            Icon.view(.play, size: 13)
                            Text(L10n.startButton(lang))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(server.busy)
                case .restart:
                    Button {
                        Task { await server.restart() }
                    } label: {
                        HStack(spacing: 5) {
                            Icon.view(.arrowClockwise, size: 13)
                            Text(L10n.restartButton(lang))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(server.busy)
                case .stop:
                    Button {
                        Task { await server.stop() }
                    } label: {
                        HStack(spacing: 5) {
                            Icon.view(.stop, size: 13)
                            Text(L10n.stopButton(requiresApproval: server.phase == .requiresApproval, in: lang))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(server.busy)
                case .openLoginItems:
                    Button(L10n.loginItemsButton(lang)) {
                        BundledServer.openLoginItems()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Button {
                if server.tracing {
                    server.stopTrace()
                } else {
                    server.startTrace()
                    logs.tab = .trace
                    logs.dockExpanded = true
                }
            } label: {
                HStack(spacing: 5) {
                    Icon.view(server.tracing ? .waveform : .waveformSlash, size: 13)
                    Text(server.tracing ? "Trace ON" : "Trace")
                }
            }
            .buttonStyle(.bordered)
            .tint(server.tracing ? .green : nil)
            .controlSize(.small)

            Button {
                showingSurfaceConsole = true
            } label: {
                HStack(spacing: 5) {
                    Icon.view(.waveform, size: 13)
                    Text(L10n.cockpitConsoleButton(lang))
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .accessibilityIdentifier("cockpit.surfaceConsole")

            Button {
                offeringPairing = true
            } label: {
                HStack(spacing: 5) {
                    Icon.view(.qrCode, size: 13)
                    Text(L10n.pairIPadButton(lang))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!server.phase.isRunning)
            .accessibilityIdentifier("home.pairIPad")

            LanguageMenuButton()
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

    // MARK: - Left Pane: Gear Status

    private var gearStatusCard: some View {
        let rows = effectiveGearRows
        let summary = effectiveSummary
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Icon.view(.waveform, size: 15)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr(lang, en: "Gear Status", ja: "Gear ステータス", de: "Gerätestatus"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(
                    L10n.tr(
                        lang,
                        en: "\(summary.present) / \(rows.count) connected",
                        ja: "\(summary.present) / \(rows.count) 接続",
                        de: "\(summary.present) / \(rows.count) verbunden"
                    )
                )
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.5))
                Spacer()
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
                if let selectedGearID {
                    Button {
                        self.selectedGearID = nil
                    } label: {
                        Text(L10n.tr(lang, en: "Selected: \(selectedGearID) ×", ja: "選択中: \(selectedGearID) ×", de: "Auswahl: \(selectedGearID) ×"))
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.25), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            if rows.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Text(
                        server.phase.isRunning
                            ? L10n.tr(
                                lang,
                                en: "Waiting for MIDI / USB-Serial gear snapshot…",
                                ja: "Gear の情報を待っています…",
                                de: "Warte auf MIDI- / USB-Seriell-Gerätedaten…"
                            )
                            : L10n.tr(
                                lang,
                                en: "Start the bundled lnx server above to detect MIDI & USB-Serial gear, or preview a sample studio setup.",
                                ja: "上の「開始」で lnx サーバを起動すると機材を自動検出します（実機なしでも下のボタンでデモ表示できます）",
                                de: "Starten Sie oben den lnx-Server zur Geräteerkennung oder öffnen Sie die Demo-Vorschau."
                            )
                    )
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.60))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)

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
            } else {
                gearTableHeader
                Divider().overlay(Color.white.opacity(0.08))
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in
                            gearRowView(row)
                        }
                    }
                    .padding(6)
                }
            }
        }
        .background(cockpitCardBackground)
    }

    private var gearTableHeader: some View {
        HStack(spacing: 8) {
            Text("Gear")
                .frame(minWidth: 116, maxWidth: .infinity, alignment: .leading)
            Text(L10n.tr(lang, en: "Assigned", ja: "担当", de: "Zugewiesen"))
                .frame(width: 72, alignment: .leading)
            Text(L10n.tr(lang, en: "Lease", ja: "使用権", de: "Lease"))
                .frame(width: 72, alignment: .leading)
            Text("phase")
                .frame(width: 82, alignment: .leading)
            Text(L10n.tr(lang, en: "Status / Setup", ja: "状態 / SETUP", de: "Status / Setup"))
                .frame(width: 124, alignment: .leading)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.white.opacity(0.45))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func gearRowView(_ row: GearRow) -> some View {
        let isSelected = selectedGearID == row.id
        let isPresent = row.presence == "挿さっている"
        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(isPresent ? gearPhaseColor(gearPhaseTone(row.phase)) : Color.white.opacity(0.18))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        if let maker = row.maker {
                            Text(maker)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(isPresent ? 0.48 : 0.28))
                        }
                        Text(row.model)
                            .font(.callout.weight(row.tone == .attention ? .semibold : .medium))
                            .foregroundStyle(.white.opacity(isPresent ? 0.95 : 0.42))
                            .lineLimit(1)
                    }
                    if !isPresent {
                        Text(L10n.tr(lang, en: "Offline", ja: "見当たらない", de: "Offline"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.32))
                    }
                }
            }
            .frame(minWidth: 116, maxWidth: .infinity, alignment: .leading)

            GearAppLabel(name: row.displayAssignment(in: lang))
                .font(.caption)
                .foregroundStyle(.white.opacity(row.assignment == "なし" ? 0.35 : 0.85))
                .frame(width: 72, alignment: .leading)

            GearAppLabel(name: row.displayHolder(in: lang))
                .font(.caption)
                .foregroundStyle(.white.opacity(row.holder == "—" ? 0.35 : 0.92))
                .frame(width: 72, alignment: .leading)

            HStack(spacing: 5) {
                Text(row.phase)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(gearPhaseColor(gearPhaseTone(row.phase)).opacity(0.18), in: Capsule())
                    .foregroundStyle(
                        gearPhaseTone(row.phase) == .off
                            ? Color.white.opacity(0.45)
                            : gearPhaseColor(gearPhaseTone(row.phase))
                    )
                    .lineLimit(1)
            }
            .frame(width: 82, alignment: .leading)

            let shownNote = row.displayNote(in: lang)
            HStack(spacing: 6) {
                Text(shownNote ?? "—")
                    .font(.caption)
                    .foregroundStyle(
                        row.tone == .attention
                            ? Color.orange
                            : Color.white.opacity(shownNote == nil ? 0.25 : 0.65)
                    )
                    .lineLimit(1)
                    .help(shownNote ?? "")
                Spacer(minLength: 0)
                if isSelected {
                    Button {
                        logs.query = cockpitNextLogQuery(current: logs.query, gearID: row.id)
                        logs.dockExpanded = true
                    } label: {
                        Text(
                            logs.query.lowercased() == row.id.lowercased()
                                ? L10n.tr(lang, en: "Clear", ja: "絞込解除", de: "Alle")
                                : L10n.tr(lang, en: "Logs", ja: "ログ", de: "Logs")
                        )
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 124, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.22)
                        : (row.tone == .attention ? Color.orange.opacity(0.10) : Color.white.opacity(0.025))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.7) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedGearID = cockpitToggledGearID(current: selectedGearID, tapped: row.id)
        }
    }

    // MARK: - Right Pane Top: Desk Minimap

    private var deskMinimapCard: some View {
        let tiles = deskTiles
        let selectedTile = tiles.first { $0.id == selectedGearID }
        let selectedCatalog = selectedGearID.flatMap(GearCatalog.entry(for:))
        let selectedRow = effectiveGearRows.first { $0.id == selectedGearID }

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Icon.view(.appWindow, size: 15)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr(lang, en: "Desk Layout", ja: "Desk 配置", de: "Tisch-Layout"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Picker("", selection: $selectedDeskName) {
                    Text("home (\(DeskPresets.home.gears.count))").tag("home")
                    Text("studio (\(DeskPresets.studio.gears.count))").tag("studio")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            CockpitDeskCanvas(
                desk: currentDesk,
                tiles: tiles,
                lang: lang,
                selectedGearID: $selectedGearID
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.22))

            Divider().overlay(Color.white.opacity(0.08))

            if let gid = selectedGearID {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(selectedRow?.name ?? selectedCatalog?.displayName ?? gid)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            if let catalog = selectedCatalog {
                                Text("\(Int(catalog.widthMM))×\(Int(catalog.depthMM))×\(Int(catalog.heightMM)) mm")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                        if let tile = selectedTile {
                            Text("surface: \(tile.placement.surface) · (\(Int(tile.placement.posX)), \(Int(tile.placement.posZ))) mm")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.5))
                        } else {
                            Text(
                                L10n.tr(
                                    lang,
                                    en: "Not placed on the current desk preset (\(selectedDeskName))",
                                    ja: "現在の机プリセット（\(selectedDeskName)）には未配置の Gear です",
                                    de: "Im aktuellen Tisch-Preset (\(selectedDeskName)) nicht platziert"
                                )
                            )
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    Spacer()
                    Button {
                        logs.query = cockpitNextLogQuery(current: logs.query, gearID: gid)
                        logs.dockExpanded = true
                    } label: {
                        Text(
                            logs.query.lowercased() == gid.lowercased()
                                ? L10n.tr(lang, en: "Clear Log Filter", ja: "ログ絞込を解除", de: "Log-Filter aufheben")
                                : L10n.tr(lang, en: "Filter Logs by Gear", ja: "この Gear でログを絞る", de: "Logs nach Gerät filtern")
                        )
                        .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 12) {
                    legendDot(color: .green, label: L10n.tr(lang, en: "Active", ja: "使用中", de: "Aktiv"))
                    legendDot(color: .yellow, label: L10n.tr(lang, en: "Waiting", ja: "待機", de: "Wartend"))
                    legendDot(color: .cyan, label: L10n.tr(lang, en: "Idle", ja: "接続・未割当", de: "Bereit"))
                    legendDot(color: .white.opacity(0.25), label: L10n.tr(lang, en: "Offline", ja: "未接続", de: "Offline"))
                    Spacer()
                    Text(L10n.tr(lang, en: "Click to inspect", ja: "クリックで Gear 選択", de: "Klicken zur Auswahl"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .background(cockpitCardBackground)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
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
                Text(L10n.tr(lang, en: "Stage Registry", ja: "場のサーバ（Registry）", de: "Stage-Registry"))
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
                    Text(L10n.tr(lang, en: "Start lnx server to inspect stage peers", ja: "lnx サーバ未接続のため未取得です", de: "lnx-Server starten, um Peers zu sehen"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.42))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            case .empty:
                HStack {
                    Text(L10n.tr(lang, en: "No external servers configured (lnx-server.toml)", ja: "登録された外部サーバはありません（lnx-server.toml）", de: "Keine externen Server konfiguriert (lnx-server.toml)"))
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
                .frame(maxHeight: 130)
            }
        }
        .fixedSize(horizontal: false, vertical: isCompact)
        .background(cockpitCardBackground)
    }

    // MARK: - Bottom Pane: Live Dock (Flow & MIDI Trace)

    private var liveDockCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        logs.dockExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Icon.view(.caretRight, size: 12)
                            .rotationEffect(.degrees(logs.dockExpanded ? 90 : 0))
                            .foregroundStyle(.white.opacity(0.7))
                        Text("Live Dock")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Picker("", selection: $logs.tab) {
                    ForEach(GearLogTab.allCases) { tab in
                        Text(tab.title(in: lang)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
                .controlSize(.small)
                .onChange(of: logs.tab) { _, _ in
                    if !logs.dockExpanded { logs.dockExpanded = true }
                }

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

                if logs.dockExpanded {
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
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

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

/// 実寸（mm）の机配置にライブ Gear 状態を投影するキャンバス
private struct CockpitDeskCanvas: View {
    let desk: DeskLayout
    let tiles: [DeskGearTile]
    let lang: AppLanguage
    @Binding var selectedGearID: String?

    var body: some View {
        GeometryReader { geo in
            let fp = desk.footprint
            let pad: CGFloat = 18
            let availW = max(1, geo.size.width - pad * 2)
            let availH = max(1, geo.size.height - pad * 2)
            let scale = min(availW / max(1, CGFloat(fp.width)), availH / max(1, CGFloat(fp.depth)))
            let cx = geo.size.width / 2
            let cz = geo.size.height / 2

            ZStack {
                ForEach(desk.surfaces) { surface in
                    let sx = cx + CGFloat(surface.centerX - fp.centerX) * scale
                    let sz = cz + CGFloat(surface.centerZ - fp.centerZ) * scale
                    let sw = CGFloat(surface.width) * scale
                    let sd = CGFloat(surface.depth) * scale
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.white.opacity(surface.elevation > 780 ? 0.08 : 0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .frame(width: sw, height: sd)
                        .position(x: sx, y: sz)
                }

                ForEach(tiles) { tile in
                    let w = max(22, CGFloat(tile.widthMM) * scale)
                    let d = max(16, CGFloat(tile.depthMM) * scale)
                    let gx = cx + CGFloat(tile.placement.posX - fp.centerX) * scale
                    let gz = cz + CGFloat(tile.placement.posZ - fp.centerZ) * scale
                    let isSelected = selectedGearID == tile.id
                    let style = tileColors(for: tile.liveState, isSelected: isSelected)

                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(style.fill)
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(style.stroke, lineWidth: isSelected ? 2 : 1)
                        VStack(spacing: 1) {
                            Text(tile.id)
                                .font(.system(size: max(8, min(11, w * 0.16)), weight: .semibold, design: .monospaced))
                                .foregroundStyle(style.text)
                                .lineLimit(1)
                            if let badge = tile.liveState.badgeText(in: lang), d >= 24 {
                                Text(badge)
                                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                                    .foregroundStyle(style.text.opacity(0.9))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                    .frame(width: w, height: d)
                    .rotationEffect(.degrees(-tile.placement.yaw))
                    .position(x: gx, y: gz)
                    .help("\(tile.model) (\(tile.id))")
                    .onTapGesture {
                        selectedGearID = cockpitToggledGearID(current: selectedGearID, tapped: tile.id)
                    }
                }
            }
        }
    }

    private func tileColors(
        for state: DeskGearLiveState,
        isSelected: Bool
    ) -> (fill: Color, stroke: Color, text: Color) {
        if isSelected {
            return (Color.accentColor.opacity(0.45), Color.accentColor, .white)
        }
        switch state {
        case .active:
            return (Color.green.opacity(0.28), Color.green.opacity(0.85), .white)
        case .waiting:
            return (Color.yellow.opacity(0.18), Color.yellow.opacity(0.75), .white.opacity(0.92))
        case .releasing:
            return (Color.orange.opacity(0.25), Color.orange.opacity(0.85), .white)
        case .presentIdle:
            return (Color.cyan.opacity(0.16), Color.cyan.opacity(0.65), .white.opacity(0.9))
        case .attention:
            return (Color.red.opacity(0.28), Color.orange, .white)
        case .absent:
            return (Color.white.opacity(0.03), Color.white.opacity(0.20), .white.opacity(0.42))
        }
    }
}
#endif
