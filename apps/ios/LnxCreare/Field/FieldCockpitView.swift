import SwiftUI

/// `club-field` SSOT コックピット画面（Mac / iPad / iPhone 共通）
/// 左列: Ladyland Sound (`Guitar / Bass / Drums / Kbd`) + DarkNight Vision (`Camera / Light`)
/// 中央ダクト: 6pt 円弧ベンド直交ハーネス配線 (6 本)
/// 右列: `club-field` (`unison::sync`) SSOT 合流ノード
struct FieldCockpitView: View {
    let server: RemoteServer
    let target: LinkTarget?
    let onBack: () -> Void

    @State private var session = FieldSessionModel()
    @State private var targetInput = ""
    @State private var customSlotName = ""
    @State private var customSlotValue = ""
    @State private var showingRawSlots = false

    private var lang: AppLanguage { LanguageSettings.shared.language }

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    addressAndScopeBar
                    if let err = session.bannerError {
                        errorBanner(err)
                    }
                    orthogonalFlowStage
                    interventionBar
                    rawSlotsInspectorCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(red: 0.07, green: 0.065, blue: 0.045))
        .task(id: server.id) {
            targetInput = session.snapshot.target
            session.start(target: target, initialFieldName: server.name)
        }
        .onChange(of: session.snapshot.target) { _, newTarget in
            targetInput = newTarget
        }
        .onDisappear {
            session.stop()
        }
    }

    // MARK: - Top Bar

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Label {
                    Text("lnx")
                } icon: {
                    Icon.view(.caretLeft, size: 16)
                }
                .foregroundStyle(.white.opacity(0.8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("remote.back")

            Divider()
                .frame(height: 16)
                .overlay(.white.opacity(0.15))

            Text(session.snapshot.target)
                .accessibilityIdentifier("remote.title")
                .font(.headline.monospaced())
                .foregroundStyle(.white)

            scopePill(session.snapshot.scope, hubPublishable: session.snapshot.hubPublishable)

            Spacer()

            if session.snapshot.daemonInstalled {
                daemonButton
            }

            connectionStatusBadge
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.35))
    }

    @ViewBuilder
    private var daemonButton: some View {
        if session.snapshot.daemonRunning {
            Button {
                Task { await session.controlDaemon(action: "down") }
            } label: {
                Label {
                    Text(L10n.tr(lang, en: "Stop", ja: "停止", de: "Stopp"))
                } icon: {
                    Icon.view(.stop, size: 12)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(session.isBusy)
        } else {
            Button {
                Task { await session.controlDaemon(action: "up") }
            } label: {
                Label {
                    Text(L10n.tr(lang, en: "Start Field", ja: "Field 起動", de: "Field starten"))
                } icon: {
                    Icon.view(.play, size: 12)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)
            .disabled(session.isBusy)
        }
    }

    private var connectionStatusBadge: some View {
        let ready = session.isFieldReady
        return HStack(spacing: 6) {
            Circle()
                .fill(ready ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(
                ready
                    ? "unison::sync LIVE"
                    : L10n.tr(lang, en: "Waiting", ja: "待機中", de: "Wartend")
            )
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(ready ? .green : .orange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.white.opacity(0.07), in: Capsule())
    }

    // MARK: - 4-Tier Address Switcher

    private var addressAndScopeBar: some View {
        let snap = session.snapshot
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    presetChip("#studio", tag: "Loopback")
                    presetChip(snap.lanInviteAddress, tag: "Studio LAN")
                    presetChip("@world#field", tag: "Hub Public")
                }
            }

            HStack(spacing: 8) {
                TextField("#studio / @mito-mba.local#studio / @mako#studio / @world#field", text: $targetInput)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif

                Button(L10n.tr(lang, en: "Switch", ja: "切替", de: "Wechseln")) {
                    Task { await session.switchTarget(targetInput) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
                .disabled(session.isBusy || targetInput.trimmingCharacters(in: .whitespaces).isEmpty)

                Spacer(minLength: 0)

                Text(
                    snap.hubPublishable
                        ? L10n.tr(lang, en: "Hub Relay Eligible", ja: "Hub 公開可能名義", de: "Hub-fähig")
                        : L10n.tr(lang, en: "Local Only (No Hub Leak)", ja: "ローカル保護（Hub 非公開）", de: "Nur lokal")
                )
                .font(.caption2)
                .foregroundStyle(snap.hubPublishable ? .cyan : .green.opacity(0.85))
            }
        }
        .padding(12)
        .background(panelSurface)
    }

    private func presetChip(_ address: String, tag: String) -> some View {
        let selected = session.snapshot.target == address
        return Button {
            targetInput = address
            Task { await session.switchTarget(address) }
        } label: {
            HStack(spacing: 5) {
                Text(address)
                    .font(.caption.monospaced().weight(.semibold))
                Text("· \(tag)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                selected ? Color.green.opacity(0.24) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 7)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(selected ? Color.green.opacity(0.8) : Color.white.opacity(0.12), lineWidth: 1)
            )
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Orthogonal Node Flow Stage (Sound 4 Stems + Vision 2 Nodes ──▶ club-field SSOT)

    private var orthogonalFlowStage: some View {
        GeometryReader { proxy in
            let availW = proxy.size.width
            ScrollView(.horizontal, showsIndicators: availW < 560) {
                let layout = FieldFlowLayoutMath.compute(availableWidth: availW)
                flowCanvas(layout: layout)
                    .frame(width: layout.canvasSize.width, height: layout.canvasSize.height)
            }
        }
        .frame(height: FieldFlowLayoutMath.compute(availableWidth: 800).canvasSize.height)
        .background(
            Rectangle()
                .fill(Color(red: 0.085, green: 0.075, blue: 0.048))
                .overlay(
                    Rectangle()
                        .strokeBorder(.white.opacity(0.1), lineWidth: 1)
                )
        )
    }

    private func flowCanvas(layout: FieldFlowLayout) -> some View {
        let ssot = session.ssot
        return ZStack(alignment: .topLeading) {
            // 1. Background single Canvas for all orthogonal 6pt-arc cables & ports
            Canvas { ctx, _ in
                for cable in layout.cables {
                    let path = buildRoundedOrthogonalPath(points: cable.points, radius: layout.bendRadius)
                    let (activeLevel, accent) = cableSignalStyle(for: cable.source, ssot: ssot)
                    let baseStroke = cable.isVision
                        ? Color.purple.opacity(0.38)
                        : Color.white.opacity(0.24)
                    ctx.stroke(
                        path,
                        with: .color(activeLevel > 0.01 ? accent.opacity(0.35 + activeLevel * 0.65) : baseStroke),
                        style: StrokeStyle(
                            lineWidth: activeLevel > 0.02 ? 2.2 : 1.5,
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )

                    // Output port dot, probe midpoint dot, and destination input port dot
                    if let first = cable.points.first, let last = cable.points.last {
                        let dotColor = activeLevel > 0.01 ? accent : Color.white.opacity(0.4)
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6)),
                            with: .color(dotColor)
                        )
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)),
                            with: .color(session.isFieldReady ? Color.green : dotColor)
                        )
                        if cable.points.count == 4 {
                            let midX = (first.x + cable.points[1].x) * 0.5
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: midX - 2.5, y: first.y - 2.5, width: 5, height: 5)),
                                with: .color(dotColor.opacity(0.8))
                            )
                        }
                    }
                }
            }

            // 2. Section labels
            Text("LADYLAND · SOUND")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.48))
                .position(x: layout.soundHeaderOrigin.x + 64, y: layout.soundHeaderOrigin.y + 8)

            Text("DARKNIGHT · VISION")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.purple.mix(with: .white, by: 0.45).opacity(0.85))
                .position(x: layout.visionHeaderOrigin.x + 68, y: layout.visionHeaderOrigin.y + 8)

            // 3. Left Sound Stem Nodes (Guitar / Bass / Drums / Kbd)
            ForEach(FieldSoundStem.allCases) { stem in
                if let rect = layout.sourceFrames[.sound(stem)] {
                    soundStemNodeCard(stemState: ssot.stem(stem))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }

            // 4. Left Vision Nodes (Camera / Light)
            ForEach(FieldVisionKind.allCases) { vis in
                if let rect = layout.sourceFrames[.vision(vis)] {
                    visionNodeCard(kind: vis, ssot: ssot)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }

            // 5. Right SSOT Destination Node (`club-field #studio`)
            ssotDestinationCard(ssot: ssot)
                .frame(width: layout.destinationFrame.width, height: layout.destinationFrame.height)
                .position(x: layout.destinationFrame.midX, y: layout.destinationFrame.midY)
        }
    }

    private func soundStemNodeCard(stemState: FieldStemState) -> some View {
        let accent = colorFromHex(stemState.stem.accentHex) ?? .green
        let pct = Int((stemState.muted ? 0 : stemState.level * 100).rounded())
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(stemState.muted ? Color.gray.opacity(0.4) : accent)
                .frame(width: 4, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(stemState.stem.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(stemState.muted ? .white.opacity(0.45) : .white)
                    if stemState.voices > 0 {
                        Text("\(stemState.voices)v")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                Text(stemState.activeName ?? stemState.stem.slotName)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                Task { await session.toggleStemMute(stemState.stem) }
            } label: {
                Text("M")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .frame(width: 18, height: 18)
                    .background(
                        stemState.muted ? Color.orange.opacity(0.85) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
                    .foregroundStyle(stemState.muted ? .black : .white.opacity(0.55))
            }
            .buttonStyle(.plain)
            .disabled(!session.isFieldReady)

            Text("\(pct)%")
                .font(.caption.monospaced())
                .foregroundStyle(pct > 0 ? .white : .white.opacity(0.42))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            stemState.isPresent ? accent.opacity(0.45) : Color.white.opacity(0.14),
                            lineWidth: 1
                        )
                )
        )
    }

    private func visionNodeCard(kind: FieldVisionKind, ssot: FieldSSOTProjection) -> some View {
        let accent = Color.purple.mix(with: .cyan, by: kind == .camera ? 0.25 : 0.65)
        let detail: String = switch kind {
        case .camera:
            ssot.cameraRig.map { "rig: \($0)" } ?? "vision.camera"
        case .light:
            if ssot.lightReleased {
                "auto resonance"
            } else if ssot.lightBlackout {
                "BLACKOUT"
            } else if let c = ssot.lightCeiling {
                String(format: "ceil %.1f · flr %.0f%%", c, (ssot.lightFloor ?? 0) * 100)
            } else {
                "vision.light"
            }
        }
        let badge: String = switch kind {
        case .camera:
            (ssot.cameraRig ?? "—").uppercased()
        case .light:
            ssot.lightBlackout ? "BLK" : (ssot.lightReleased ? "AUTO" : "LIVE")
        }

        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 4, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(badge)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(accent.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.purple.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private func ssotDestinationCard(ssot: FieldSSOTProjection) -> some View {
        let snap = session.snapshot
        let borderColor = session.isFieldReady ? Color.green.opacity(0.85) : Color.orange.opacity(0.55)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.isFieldReady ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text("FIELD · SSOT")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(session.isFieldReady ? .green : .orange)
                Spacer(minLength: 0)
                if let life = snap.life {
                    Text("life \(life % 10000)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            Text("club-field \(snap.target)")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text("⇄ unison::sync · \(snap.endpoint)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.green.opacity(0.85))
                .lineLimit(1)

            Divider().overlay(.white.opacity(0.12))

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PULSE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                    HStack(spacing: 5) {
                        Text(ssot.bpm.map { String(format: "%.1f BPM", $0) } ?? "— BPM")
                            .font(.callout.monospaced().weight(.semibold))
                            .foregroundStyle(.white)
                        if ssot.isPlaying == true {
                            Text("▶")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("LATEST CUE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                    if let kind = ssot.latestCueKind {
                        Text("\(kind.uppercased()) #\(ssot.latestCueSeq ?? 0)")
                            .font(.callout.monospaced().weight(.bold))
                            .foregroundStyle(.yellow)
                    } else {
                        Text("—")
                            .font(.callout.monospaced())
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }

            // Inline Quick Cue triggers right inside the SSOT node
            VStack(alignment: .leading, spacing: 5) {
                Text("EMIT CUE (.cue)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                HStack(spacing: 6) {
                    ForEach(["drop", "build", "break", "pulse"], id: \.self) { cue in
                        Button {
                            Task { await session.sendQuickCue(kind: cue) }
                        } label: {
                            Text(cue.uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(cueTint(cue).opacity(0.24), in: RoundedRectangle(cornerRadius: 5))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(cueTint(cue).opacity(0.6), lineWidth: 1)
                                )
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(!session.isFieldReady)
                        .accessibilityIdentifier("field.cue.\(cue)")
                    }
                }
            }

            Spacer(minLength: 0)

            if let summary = session.lastActionSummary {
                Text("✓ \(summary)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.green.opacity(0.9))
                    .lineLimit(1)
            } else {
                Text("LAN Invite: \(snap.lanInviteAddress)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(Color(red: 0.06, green: 0.09, blue: 0.065))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(borderColor, lineWidth: 1.8)
                )
        )
        .shadow(color: .black.opacity(0.32), radius: 5, y: 3)
    }

    // MARK: - Vision & Custom Slot Intervention Bar

    private var interventionBar: some View {
        let ssot = session.ssot
        let disabled = !session.isFieldReady
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("VISION SET:")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))

                    ForEach(["wide", "stage", "crowd", "orbit"], id: \.self) { rig in
                        let selected = ssot.cameraRig == rig
                        Button {
                            Task { await session.selectCamera(rig: rig) }
                        } label: {
                            Text("CAM · \(rig.uppercased())")
                                .font(.caption.monospaced().weight(selected ? .bold : .regular))
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? .purple : .white)
                        .controlSize(.small)
                        .disabled(disabled)
                        .accessibilityIdentifier("field.camera.\(rig)")
                    }

                    Button {
                        Task { await session.toggleBlackout() }
                    } label: {
                        Text(ssot.lightBlackout ? "BLACKOUT: ON" : "BLACKOUT")
                            .font(.caption.monospaced().weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(ssot.lightBlackout ? .red : .orange)
                    .controlSize(.small)
                    .disabled(disabled)

                    Button {
                        Task { await session.releaseLightingOverrides() }
                    } label: {
                        Text("LIGHT: AUTO")
                            .font(.caption.monospaced())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(disabled)
                }
            }

            HStack(spacing: 8) {
                TextField("slot (e.g. sound.guitar)", text: $customSlotName)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 180)
                    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif

                TextField("JSON value", text: $customSlotValue)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(.white)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif

                Button("Set") {
                    let slot = customSlotName
                    let val = customSlotValue
                    Task { await session.setCustomSlot(slot: slot, rawText: val) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(disabled || customSlotName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(panelSurface)
    }

    // MARK: - Raw SSOT Slots Inspector

    private var rawSlotsInspectorCard: some View {
        let items = session.sortedSlots
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showingRawSlots.toggle()
                }
            } label: {
                HStack {
                    Icon.view(showingRawSlots ? .caretLeft : .caretRight, size: 12)
                        .rotationEffect(.degrees(showingRawSlots ? -90 : 0))
                        .foregroundStyle(.white.opacity(0.6))
                    Text("SSOT Slots (\(items.count))")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showingRawSlots {
                if items.isEmpty {
                    Text(L10n.tr(lang, en: "No slots set in this Field.", ja: "現在この Field に置かれている要素はありません", de: "Keine Slots vorhanden."))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items, id: \.key) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(entry.key)
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(.green)
                                    .frame(width: 120, alignment: .leading)
                                Text(entry.slot.value.compactJSONString)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.white.opacity(0.78))
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                                Text("r\(entry.slot.rev)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.white.opacity(0.42))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(panelSurface)
    }

    // MARK: - Orthogonal Cable Path & Style Helpers

    private func buildRoundedOrthogonalPath(points: [CGPoint], radius: CGFloat) -> Path {
        let cg = CGMutablePath()
        guard let first = points.first else { return Path(cg) }
        cg.move(to: first)
        if points.count <= 2 {
            for pt in points.dropFirst() {
                cg.addLine(to: pt)
            }
            return Path(cg)
        }
        for i in 1..<(points.count - 1) {
            let prev = points[i - 1]
            let curr = points[i]
            let next = points[i + 1]
            let d1 = hypot(curr.x - prev.x, curr.y - prev.y)
            let d2 = hypot(next.x - curr.x, next.y - curr.y)
            let r = min(radius, d1 * 0.5, d2 * 0.5)
            if r > 0.5 {
                cg.addArc(tangent1End: curr, tangent2End: next, radius: r)
            } else {
                cg.addLine(to: curr)
            }
        }
        if let last = points.last {
            cg.addLine(to: last)
        }
        return Path(cg)
    }

    private func cableSignalStyle(for source: FieldFlowNodeID, ssot: FieldSSOTProjection) -> (Double, Color) {
        switch source {
        case .sound(let stem):
            let st = ssot.stem(stem)
            let lvl = st.muted ? 0 : st.level
            let col = colorFromHex(stem.accentHex) ?? .green
            return (st.isPresent ? max(0.18, lvl) : 0, col)
        case .vision(.camera):
            return (ssot.cameraRev != nil ? 0.55 : 0, .purple.mix(with: .cyan, by: 0.25))
        case .vision(.light):
            let active = ssot.lightRev != nil && !ssot.lightBlackout
            return (active ? 0.55 : 0, .cyan)
        case .fieldSSOT:
            return (0, .green)
        }
    }

    private var panelSurface: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(.white.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.white.opacity(0.1), lineWidth: 1)
            )
    }

    private func scopePill(_ scope: FieldScope, hubPublishable: Bool) -> some View {
        Text(scope.badgeLabel(in: lang))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((hubPublishable ? Color.cyan : Color.green).opacity(0.18), in: Capsule())
            .foregroundStyle(hubPublishable ? .cyan : .green)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red.mix(with: .white, by: 0.35))
            Spacer()
        }
        .padding(10)
        .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
    }

    private func cueTint(_ kind: String) -> Color {
        switch kind {
        case "drop": .orange
        case "build": .cyan
        case "break": .purple
        default: .green
        }
    }

    private func colorFromHex(_ hex: String?) -> Color? {
        guard var cleaned = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !cleaned.isEmpty else {
            return nil
        }
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
