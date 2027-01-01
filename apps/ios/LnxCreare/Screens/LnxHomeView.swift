import LnxClient
import SwiftUI

/// iOS / iPadOS 接続後 1st View — Mac 版 `MacCockpitView` と統一した Rack コックピット。
/// 旧来の巨大な丸い縁アニメーション（`Pulse`）を廃止し、実機の Main Rack・接続アプリ履歴・フィールドサーバを表示する。
struct LnxHomeView: View {
    let supervisor: LinkSupervisor
    private var langSettings: LanguageSettings { .shared }
    @State private var rack = RackSessionModel()
    @State private var expandedGearIDs: Set<String> = []
    @State private var offlineBayExpanded = false
    @State private var editingGearID: String?
    @State private var editMaker = ""
    @State private var editModel = ""
    @State private var editKind = "custom"
    @State private var showingGearRack = false
    @State private var showingSurfaceConsole = false
    #if os(macOS)
    @State private var offeringPairing = false
    #else
    @State private var confirmingUnpair = false
    #endif

    private var lang: AppLanguage { langSettings.language }

    private var isDemoPreview: Bool {
        ProcessInfo.processInfo.environment["LNX_PREVIEW_ONBOARDING"] == "home_demo"
    }

    private var effectiveGearRows: [GearRow] {
        isDemoPreview ? DemoGearPreview.rows : rack.gearRows
    }

    private var effectiveSummary: GearSummary {
        if isDemoPreview {
            let presentCount = DemoGearPreview.rows.filter { $0.presence == "挿さっている" }.count
            return GearSummary(present: presentCount, releasingStuck: 0, errors: 0)
        }
        return rack.gearSummary
    }

    private var effectiveClients: [ClientEntry] {
        if isDemoPreview {
            return [
                ClientEntry(clientID: "ladyland", displayName: "Ladyland", connected: true),
                ClientEntry(clientID: "vantage-point", displayName: "Vantage Point", connected: true),
                ClientEntry(clientID: "darknight", displayName: "DarkNight", connected: false),
            ]
        }
        return rack.clients
    }

    private var effectiveRackView: RackView {
        isDemoPreview
            ? RackView(activeProfile: "anycreative-hq", profiles: ["default", "anycreative-hq"], order: [])
            : rack.rackView
    }

    private var partition: RackPartition {
        partitionRackUnits(rows: effectiveGearRows, rackOrder: effectiveRackView.order)
    }

    private var header: CompanionHeaderSnapshot {
        CompanionHeaderSnapshot.make(
            linkState: supervisor.state,
            heartbeat: supervisor.heartbeat,
            gearRows: effectiveGearRows,
            summary: effectiveSummary,
            in: lang
        )
    }

    private var canMutate: Bool {
        rack.isSynced && !isDemoPreview
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 740
            let outerPadding: CGFloat = isWide ? 16 : 12

            VStack(spacing: 12) {
                topBar(isWide: isWide)

                if let err = rack.lastError, !isDemoPreview {
                    errorBanner(err)
                }

                if isWide {
                    let leftWidth = max(440, (geo.size.width - outerPadding * 2 - 12) * 0.64)
                    HStack(alignment: .top, spacing: 12) {
                        rackCard(cardWidth: leftWidth, scrollable: true)
                            .frame(width: leftWidth)
                            .frame(maxHeight: .infinity)
                        ScrollView {
                            VStack(spacing: 12) {
                                clientsCard
                                registryCard
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            rackCard(
                                cardWidth: max(280, geo.size.width - outerPadding * 2),
                                scrollable: false
                            )
                            clientsCard
                            registryCard
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                footerBar
            }
            .padding(outerPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showingGearRack) {
            GearRackView { showingGearRack = false }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showingSurfaceConsole) {
            GearSurfaceConsoleView(target: supervisor.target) {
                showingSurfaceConsole = false
            }
            .preferredColorScheme(.dark)
        }
        #if os(macOS)
        .sheet(isPresented: $offeringPairing) {
            PairingOfferView { offeringPairing = false }
        }
        #else
        .confirmationDialog(unpairQuestion, isPresented: $confirmingUnpair, titleVisibility: .visible) {
            Button(L10n.unpairConfirmButton(lang), role: .destructive) { supervisor.unpair() }
        } message: {
            Text(L10n.unpairMessage(lang))
        }
        #endif
        .onChange(of: rack.pendingTakeover) { _, prompt in
            if let gid = prompt?.gearID {
                expandedGearIDs.insert(gid)
            }
        }
        .onAppear {
            if !isDemoPreview {
                rack.start(target: supervisor.target)
            }
        }
        .onChange(of: supervisor.target) { _, next in
            if !isDemoPreview {
                rack.start(target: next)
            }
        }
        .onDisappear {
            rack.stop()
        }
    }

    // MARK: - Top Bar

    private func topBar(isWide: Bool) -> some View {
        let snap = header
        let isConnected: Bool = {
            if case .connected = supervisor.state { return true }
            return false
        }()
        let badgeColor: Color = isConnected ? .green : .orange

        return HStack(spacing: isWide ? 10 : 7) {
            HStack(spacing: 5) {
                Circle()
                    .fill(badgeColor)
                    .frame(width: 7, height: 7)
                Text(
                    isConnected
                        ? L10n.tr(lang, en: "Connected", ja: "稼働中", de: "Aktiv")
                        : L10n.tr(lang, en: "Syncing", ja: "接続中", de: "Verbinden")
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(badgeColor.opacity(0.18), in: Capsule())
            .overlay(Capsule().stroke(badgeColor.opacity(0.45), lineWidth: 1))
            .fixedSize(horizontal: true, vertical: false)

            LnxBrandIconView(size: 22)

            if isWide {
                Text(AppInfo.name)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Text(
                snap.versionLabel.map { "\(snap.serverName) · \($0)" } ?? snap.serverName
            )
            .font(.caption.monospaced())
            .foregroundStyle(.white.opacity(0.62))
            .lineLimit(1)
            .truncationMode(.tail)

            Spacer(minLength: 4)

            if isWide || rack.isSynced || isDemoPreview {
                HStack(spacing: 5) {
                    Text("\(snap.presentCount)U")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))
                    Text("\(snap.activeCount)")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.green)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(.white.opacity(0.055), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }

            if snap.attentionCount > 0 {
                HStack(spacing: 4) {
                    if isWide {
                        Text(L10n.tr(lang, en: "Attention", ja: "要確認", de: "Prüfen"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Text("\(snap.attentionCount)")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }

            LanguageMenuButton()
            menu
        }
        .padding(.horizontal, isWide ? 12 : 10)
        .padding(.vertical, 8)
        .background(cockpitCardBackground)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.orange)
                .frame(width: 6, height: 6)
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.28), lineWidth: 1))
        )
    }

    @ViewBuilder
    private var menu: some View {
        #if os(macOS)
        Menu {
            Button { showingGearRack = true } label: {
                Label {
                    Text(L10n.tr(lang, en: "Gear Catalog", ja: "収録機材カタログ", de: "Gerätekatalog"))
                } icon: {
                    Icon.menuImage(.appWindow)
                }
            }
            Button { offeringPairing = true } label: {
                Label { Text(L10n.pairIPadButton(lang)) } icon: { Icon.menuImage(.qrCode) }
            }
        } label: {
            Icon.menuImage(.dotsThreeCircle, size: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.menuAccessibility(lang))
        .accessibilityIdentifier("home.menu")
        #else
        Menu {
            Button { showingGearRack = true } label: {
                Label(
                    L10n.tr(lang, en: "Gear Catalog", ja: "収録機材カタログ", de: "Gerätekatalog"),
                    systemImage: "square.grid.2x2"
                )
            }
            if supervisor.canUnpair {
                Divider()
                Button(role: .destructive) { confirmingUnpair = true } label: {
                    Label(L10n.unpairButton(lang), systemImage: "link.slash")
                }
            }
        } label: {
            Icon.view(.dotsThreeCircle, size: 24, label: L10n.menuAccessibility(lang))
                .foregroundStyle(.white.opacity(0.78))
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.menu")
        #endif
    }

    // MARK: - Main Rack Card

    private func rackCard(cardWidth: CGFloat, scrollable: Bool) -> some View {
        let part = partition
        let profiles = effectiveRackView.profiles.isEmpty ? ["default"] : effectiveRackView.profiles
        let activeProf = effectiveRackView.activeProfile.isEmpty ? "default" : effectiveRackView.activeProfile
        let compactRows = cardWidth < 520

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Icon.view(.waveform, size: 15)
                    .foregroundStyle(Color.accentColor)
                Text("Main Rack")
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
                .lineLimit(1)

                Spacer(minLength: 4)

                Menu {
                    ForEach(profiles, id: \.self) { prof in
                        Button {
                            Task { await rack.selectRackProfile(prof) }
                        } label: {
                            Text(prof == activeProf ? "✓ \(prof)" : prof)
                        }
                    }
                    Divider()
                    Button {
                        Task { await rack.saveRackProfile(activeProf) }
                    } label: {
                        Text(
                            L10n.tr(
                                lang,
                                en: "Overwrite “\(activeProf)”",
                                ja: "「\(activeProf)」を上書き保存",
                                de: "„\(activeProf)“ überschreiben"
                            )
                        )
                    }
                    if activeProf != "default" {
                        Button(role: .destructive) {
                            Task { await rack.deleteRackProfile(activeProf) }
                        } label: {
                            Text(
                                L10n.tr(
                                    lang,
                                    en: "Delete Profile “\(activeProf)”",
                                    ja: "プロファイル「\(activeProf)」を削除",
                                    de: "Profil „\(activeProf)“ löschen"
                                )
                            )
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(
                            compactRows
                                ? activeProf
                                : L10n.tr(lang, en: "Profile: \(activeProf)", ja: "Profile: \(activeProf)", de: "Profil: \(activeProf)")
                        )
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .disabled(!canMutate)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().overlay(Color.white.opacity(0.08))

            if rack.channelUnsupported && !isDemoPreview {
                VStack(spacing: 10) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Update Lnx Create on your Mac to enable live Rack sync.",
                            ja: "ライブ Rack 同期を使うには Mac 版 Lnx Create を最新版に更新してください。",
                            de: "Aktualisieren Sie Lnx Create auf Ihrem Mac für Live-Rack-Sync."
                        )
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    catalogButton
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            } else if !rack.isSynced && !isDemoPreview {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(0.75))
                    Text(
                        L10n.tr(
                            lang,
                            en: "Loading Rack from Mac…",
                            ja: "Mac から Rack 情報を読み込み中…",
                            de: "Lade Rack vom Mac…"
                        )
                    )
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.62))
                    Spacer()
                }
                .padding(16)
            } else if part.mainRack.isEmpty && part.offlineBay.isEmpty {
                VStack(spacing: 12) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Connect a USB / MIDI controller to your Mac to recognize its model and mount it in the Rack.",
                            ja: "Mac に USB / MIDI 機材を繋ぐと型番まで自動認識して Main Rack にマウントします。",
                            de: "Schließen Sie ein USB-/MIDI-Gerät am Mac an, um es automatisch im Rack zu erkennen."
                        )
                    )
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.60))
                    .multilineTextAlignment(.center)
                    catalogButton
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            } else if scrollable {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        rackCardRows(part: part, compactRows: compactRows)
                    }
                    .padding(10)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    rackCardRows(part: part, compactRows: compactRows)
                }
                .padding(10)
            }
        }
        .background(cockpitCardBackground)
    }

    @ViewBuilder
    private func rackCardRows(part: RackPartition, compactRows: Bool) -> some View {
        if part.mainRack.isEmpty {
            Text(
                L10n.tr(
                    lang,
                    en: "No USB / MIDI gear currently plugged in on your Mac.",
                    ja: "現在 Mac に接続中の機材はありません。",
                    de: "Derzeit kein USB-/MIDI-Gerät am Mac angeschlossen."
                )
            )
            .font(.caption)
            .foregroundStyle(.white.opacity(0.55))
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        } else {
            ForEach(Array(part.mainRack.enumerated()), id: \.element.id) { idx, row in
                rackModuleView(
                    row: row,
                    slotLabel: String(format: "%02dU", idx + 1),
                    isOffline: false,
                    compact: compactRows,
                    canMoveUp: idx > 0,
                    canMoveDown: idx + 1 < part.mainRack.count
                )
            }
        }

        if !part.offlineBay.isEmpty {
            offlineBaySection(part.offlineBay, compact: compactRows)
        }
    }

    private var catalogButton: some View {
        Button {
            showingGearRack = true
        } label: {
            HStack(spacing: 6) {
                Icon.view(.appWindow, size: 14)
                Text(L10n.tr(lang, en: "Browse Gear Catalog", ja: "収録機材カタログを見る", de: "Gerätekatalog öffnen"))
                    .font(.footnote.weight(.medium))
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("home.gearRack")
    }

    // MARK: - 1U -> 2U..4U Expandable Rack Module

    private func rackModuleView(
        row: GearRow,
        slotLabel: String,
        isOffline: Bool,
        compact: Bool,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> some View {
        let isExpanded = expandedGearIDs.contains(row.id)
        let phaseTone = gearPhaseTone(row.phase)
        let ledColor = isOffline ? Color.white.opacity(0.20) : gearPhaseColor(phaseTone)

        return VStack(alignment: .leading, spacing: 0) {
            if compact {
                compactStripHeader(
                    row: row,
                    slotLabel: slotLabel,
                    isOffline: isOffline,
                    isExpanded: isExpanded,
                    ledColor: ledColor,
                    phaseTone: phaseTone
                )
            } else {
                wideStripHeader(
                    row: row,
                    slotLabel: slotLabel,
                    isOffline: isOffline,
                    isExpanded: isExpanded,
                    ledColor: ledColor,
                    phaseTone: phaseTone
                )
            }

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
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    row.tone == .attention
                        ? Color.orange.opacity(0.11)
                        : (isExpanded ? Color.accentColor.opacity(0.12) : Color.white.opacity(0.035))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(
                    isExpanded
                        ? Color.accentColor.opacity(0.55)
                        : (row.tone == .attention ? Color.orange.opacity(0.45) : Color.white.opacity(0.08)),
                    lineWidth: 1
                )
        )
    }

    private func wideStripHeader(
        row: GearRow,
        slotLabel: String,
        isOffline: Bool,
        isExpanded: Bool,
        ledColor: Color,
        phaseTone: GearPhaseTone
    ) -> some View {
        HStack(spacing: 8) {
            Button { toggleExpanded(row.id) } label: {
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
                                .lineLimit(1)
                        }
                        Text(row.model)
                            .font(.callout.weight(row.tone == .attention ? .bold : .semibold))
                            .foregroundStyle(.white.opacity(isOffline ? 0.48 : 0.96))
                            .lineLimit(1)
                    }

                    metadataBadges(for: row)

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            routingMenu(for: row)

            if !isOffline {
                phaseBadge(row.phase, tone: phaseTone)
            }

            if isOffline {
                forgetGearButton(row.id)
            }

            expandChevron(isExpanded: isExpanded) { toggleExpanded(row.id) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func compactStripHeader(
        row: GearRow,
        slotLabel: String,
        isOffline: Bool,
        isExpanded: Bool,
        ledColor: Color,
        phaseTone: GearPhaseTone
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Button { toggleExpanded(row.id) } label: {
                    HStack(spacing: 7) {
                        Text(slotLabel)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.38))
                            .frame(width: 26, alignment: .leading)

                        Circle()
                            .fill(ledColor)
                            .frame(width: 7, height: 7)

                        VStack(alignment: .leading, spacing: 1) {
                            if let maker = row.maker, !maker.isEmpty {
                                Text(maker)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(isOffline ? 0.35 : 0.55))
                                    .lineLimit(1)
                            }
                            Text(row.model)
                                .font(.subheadline.weight(row.tone == .attention ? .bold : .semibold))
                                .foregroundStyle(.white.opacity(isOffline ? 0.48 : 0.96))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                routingMenu(for: row)
                expandChevron(isExpanded: isExpanded) { toggleExpanded(row.id) }
            }

            HStack(spacing: 6) {
                metadataBadges(for: row)
                Spacer(minLength: 4)
                if !isOffline {
                    phaseBadge(row.phase, tone: phaseTone)
                } else {
                    forgetGearButton(row.id)
                }
            }
            .padding(.leading, 40)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func metadataBadges(for row: GearRow) -> some View {
        Text(GearCatalog.kindDisplayName(row.kind, in: lang))
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.68))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.07), in: Capsule())
            .lineLimit(1)

        if row.midiCiPe {
            Text("MIDI 2.0")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.cyan)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.cyan.opacity(0.15), in: Capsule())
                .lineLimit(1)
        } else if let usb = row.usbID {
            Text(usb)
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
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
    }

    private func phaseBadge(_ phase: String, tone: GearPhaseTone) -> some View {
        Text(phase)
            .font(.caption2.monospaced())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(gearPhaseColor(tone).opacity(0.18), in: Capsule())
            .foregroundStyle(tone == .off ? Color.white.opacity(0.48) : gearPhaseColor(tone))
            .lineLimit(1)
    }

    private func forgetGearButton(_ gearID: String) -> some View {
        Button(role: .destructive) {
            Task { await rack.forgetGear(gearID) }
        } label: {
            Text(L10n.tr(lang, en: "Forget", ja: "削除", de: "Entfernen"))
                .font(.caption2)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .controlSize(.mini)
        .disabled(!canMutate)
    }

    private func expandChevron(isExpanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon.view(.caretRight, size: 12)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .foregroundStyle(.white.opacity(0.55))
                .padding(4)
        }
        .buttonStyle(.plain)
    }

    private func toggleExpanded(_ id: String) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if expandedGearIDs.contains(id) {
                expandedGearIDs.remove(id)
            } else {
                expandedGearIDs.insert(id)
            }
        }
    }

    private func routingMenu(for row: GearRow) -> some View {
        let current = row.assignment == "なし" ? nil : row.assignment
        let onlineApps = effectiveClients.filter(\.connected)
        let historyApps = effectiveClients.filter { !$0.connected }

        return Menu {
            Button {
                Task { await rack.assignGear(row, to: nil) }
            } label: {
                Text(current == nil ? "✓ Off" : "Off")
            }

            if !onlineApps.isEmpty {
                Divider()
                ForEach(onlineApps) { app in
                    Button {
                        Task { await rack.assignGear(row, to: app.clientID) }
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
                        Task { await rack.assignGear(row, to: app.clientID) }
                    } label: {
                        let mark = current == app.clientID ? "✓ " : ""
                        Text("\(mark)\(app.displayName) (Offline)")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                GearAppLabel(name: current ?? "Off")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(current == nil ? 0.65 : 0.94))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
        }
        .disabled(!canMutate)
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
            if let takeover = rack.pendingTakeover, takeover.gearID == row.id {
                HStack(spacing: 10) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "“\(takeover.gearName)” is held by \(takeover.currentOwner). Hand over to \(takeover.targetClientID ?? "Off")?",
                            ja: "「\(takeover.gearName)」は現在 \(takeover.currentOwner) が使用中です。\(takeover.targetClientID ?? "Off") へ引き継ぎますか？",
                            de: "„\(takeover.gearName)“ wird von \(takeover.currentOwner) genutzt. An \(takeover.targetClientID ?? "Off") übergeben?"
                        )
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.tr(lang, en: "Take Over", ja: "引き継ぐ", de: "Übernehmen")) {
                        Task { await rack.confirmPendingTakeover() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    Button(L10n.tr(lang, en: "Cancel", ja: "キャンセル", de: "Abbrechen")) {
                        rack.cancelPendingTakeover()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            }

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
                            onSelect: { Task { await rack.assignGear(row, to: nil) } },
                            onDeleteHistory: nil
                        )
                        ForEach(effectiveClients) { app in
                            routingChip(
                                label: app.displayName,
                                isOnline: app.connected,
                                selected: current == app.clientID,
                                onSelect: { Task { await rack.assignGear(row, to: app.clientID) } },
                                onDeleteHistory: app.connected
                                    ? nil
                                    : { Task { await rack.forgetClient(app.clientID) } }
                            )
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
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
                }
            }

            if let note = row.displayNote(in: lang) {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(row.tone == .attention ? .orange : .white.opacity(0.60))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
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

                Spacer()

                if !isOffline {
                    Button("↑") {
                        Task {
                            await rack.moveGearInRack(
                                gearID: row.id,
                                delta: -1,
                                currentOrder: partition.orderedIDs
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canMoveUp || !canMutate)

                    Button("↓") {
                        Task {
                            await rack.moveGearInRack(
                                gearID: row.id,
                                delta: 1,
                                currentOrder: partition.orderedIDs
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canMoveDown || !canMutate)
                }

                Button(L10n.tr(lang, en: "Edit Model", ja: "型番編集", de: "Modell bearbeiten")) {
                    if editingGearID == row.id {
                        editingGearID = nil
                    } else {
                        editingGearID = row.id
                        editMaker = row.maker ?? ""
                        editModel = row.model
                        editKind = row.kind
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(!canMutate)
            }

            if editingGearID == row.id {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField("Maker", text: $editMaker)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        TextField("Model", text: $editModel)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                    HStack(spacing: 8) {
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
                        .tint(.white)

                        Spacer()

                        Button(L10n.tr(lang, en: "Apply", ja: "保存", de: "Speichern")) {
                            let gid = row.id
                            let mk = editMaker
                            let md = editModel
                            let kd = editKind
                            let caps = row.capabilities
                            editingGearID = nil
                            Task {
                                await rack.updateGearMeta(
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
                        .disabled(editModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !canMutate)
                    }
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
            .disabled(!canMutate)

            if let onDeleteHistory {
                Button(action: onDeleteHistory) {
                    Text("×")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 3)
                }
                .buttonStyle(.plain)
                .disabled(!canMutate)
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

    private func offlineBaySection(_ offlineRows: [GearRow], compact: Bool) -> some View {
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
                        compact: compact,
                        canMoveUp: false,
                        canMoveDown: false
                    )
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Right / Secondary Cards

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
                        en: "Apps using lnx MIDI / Gear leases appear here.",
                        ja: "lnx に接続したアプリ（Ladyland / Vantage Point 等）がここに並びます",
                        de: "Mit lnx verbundene Apps erscheinen hier."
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
                                    Task { await rack.forgetClient(app.clientID) }
                                } label: {
                                    Text("×")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.red.opacity(0.85))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.red.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canMutate)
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

    private var registryCard: some View {
        let regState = CockpitRegistryState.resolve(linkState: supervisor.state, servers: supervisor.servers)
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
                    Text(L10n.tr(lang, en: "Connecting to lnx server…", ja: "lnx サーバ未接続のため未取得です", de: "Verbinde mit lnx-Server…"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.42))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            case .empty:
                HStack {
                    Text(L10n.emptyRemoteServers(lang))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.42))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            case .listed(let list):
                VStack(spacing: 6) {
                    ForEach(list) { server in
                        Button {
                            supervisor.selection = server
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.white)
                                    Text("\(server.kind) · \(server.endpointLabel)")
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
                        .accessibilityIdentifier("server.\(server.id)")
                    }
                }
                .padding(8)
            }
        }
        .background(cockpitCardBackground)
    }

    // MARK: - Compact Footer Bar (Heartbeat + Unpair)

    private var footerBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.accentColor.opacity((supervisor.heartbeat?.seq ?? 0).isMultiple(of: 2) ? 0.45 : 0.95))
                .frame(width: 5, height: 5)
                .animation(.easeOut(duration: 0.35), value: supervisor.heartbeat?.seq ?? 0)
            Text(heartbeatLine)
                .accessibilityIdentifier("home.heartbeat")
                .font(.caption2.monospaced())
                .foregroundStyle(.white.opacity(0.52))
                .lineLimit(1)
            Spacer(minLength: 4)
            #if !os(macOS)
            if supervisor.canUnpair {
                Button(L10n.unpairButton(lang)) { confirmingUnpair = true }
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.48))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.unpair")
            }
            #endif
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(cockpitCardBackground)
    }

    private var cockpitCardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
    }

    private var unpairQuestion: String {
        if case .connected(let welcome) = supervisor.state {
            return L10n.unpairQuestion(serverName: welcome.serverName, in: lang)
        }
        return L10n.unpairQuestion(serverName: nil, in: lang)
    }

    private var heartbeatLine: String { Self.heartbeatText(supervisor.heartbeat, in: lang) }

    /// heartbeat の表記。訳語の「心拍」ではなく、見慣れた heartbeat と書く（mako の依頼 2026-11-24）
    nonisolated static func heartbeatText(_ beat: Heartbeat?) -> String {
        heartbeatText(beat, in: .ja)
    }

    nonisolated static func heartbeatText(_ beat: Heartbeat?, in lang: AppLanguage) -> String {
        guard let beat else {
            return L10n.tr(lang, en: "Waiting for heartbeat…", ja: "heartbeat を待っています", de: "Warte auf Heartbeat…")
        }
        let seconds = beat.uptimeMs / 1000
        return switch lang {
        case .en:
            "heartbeat #\(beat.seq) · up \(seconds / 60)m \(seconds % 60)s"
        case .ja:
            "heartbeat #\(beat.seq) · 起動から \(seconds / 60) 分 \(seconds % 60) 秒"
        case .de:
            "heartbeat #\(beat.seq) · Laufzeit \(seconds / 60) Min \(seconds % 60) Sek"
        }
    }
}
