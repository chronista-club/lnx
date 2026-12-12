import SwiftUI

enum SurfaceSectionTab: String, CaseIterable, Identifiable {
    case faders = "faders"
    case eqPan = "eq_pan"
    case sends = "sends"
    case scenes = "scenes"

    var id: String { rawValue }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .faders:
            return switch lang {
            case .en: "Faders"
            case .ja: "フェーダー"
            case .de: "Fader"
            }
        case .eqPan:
            return "EQ & Pan"
        case .sends:
            return "AUX & EFX"
        case .scenes:
            return switch lang {
            case .en: "Scenes & Pads"
            case .ja: "シーン & Pad"
            case .de: "Szenen & Pads"
            }
        }
    }
}

/// `.luau` × `KDL` Surface Spec から動的に描画される機材専用ミキサー操作 UI ＋ `@Generable` 音声 Agent Dock
struct GearSurfaceConsoleView: View {
    let target: LinkTarget?
    var onClose: () -> Void

    private var langSettings: LanguageSettings { .shared }
    @State private var session = ConsoleSessionModel()
    @State private var speech = SpeechInputController()
    @State private var selectedTab: SurfaceSectionTab = .faders
    @State private var promptInput = ""
    @State private var showingChatDrawer = false

    private var lang: AppLanguage { langSettings.language }

    private var speechLocaleIdentifier: String {
        switch lang {
        case .en: "en-US"
        case .ja: "ja-JP"
        case .de: "de-DE"
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.06, blue: 0.09),
                    Color(red: 0.08, green: 0.09, blue: 0.14),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                headerBar
                sectionTabBar
                if let scriptError = session.snapshot.scriptError {
                    errorBanner(scriptError)
                }
                surfaceBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                voiceAgentDock
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .onAppear { session.start(target: target) }
        .onDisappear {
            speech.cancel()
            session.stop()
        }
    }

    // MARK: - Header & Status Badges

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.snapshot.spec.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                HStack(spacing: 8) {
                    transportBadge
                    hardwareSyncBadge
                    aiStatusBadge
                }
            }
            Spacer()
            Button {
                onClose()
            } label: {
                Text(closeTitle)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("console.close")
        }
    }

    private var transportBadge: some View {
        let (label, color): (String, Color) = switch session.transportMode {
        case .quic:
            ("QUIC Live", Color.green)
        case .ble(let name):
            ("BLE Direct · \(name)", Color.cyan)
        case .localPreview:
            (lang == .ja ? "スタンドアロン" : "Standalone", Color.orange)
        }
        return statusPill(text: label, dotColor: color)
    }

    private var hardwareSyncBadge: some View {
        if let holder = session.snapshot.leasedByOther {
            return statusPill(text: "Lease: \(holder)", dotColor: .yellow)
        }
        if session.snapshot.hardwarePresent {
            let text = lang == .ja ? "実機 同期中" : (lang == .de ? "Hardware Sync" : "Hardware Synced")
            return statusPill(text: text, dotColor: Color(red: 1.0, green: 0.43, blue: 0.03))
        }
        let text = lang == .ja ? "ミラー待機 (.luau×kdl)" : "Mirror Ready (.luau×kdl)"
        return statusPill(text: text, dotColor: .white.opacity(0.45))
    }

    private var aiStatusBadge: some View {
        let ready = session.snapshot.agentAvailable || GenerableSurfaceAgent.isAvailable
        return statusPill(
            text: ready ? "Link (@Generable)" : "Link Off",
            dotColor: ready ? Color.purple : Color.gray
        )
    }

    private func statusPill(text: String, dotColor: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    private var sectionTabBar: some View {
        HStack(spacing: 8) {
            ForEach(SurfaceSectionTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    Text(tab.title(in: lang))
                        .font(.footnote.weight(active ? .bold : .medium))
                        .foregroundStyle(active ? .black : .white.opacity(0.82))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            active
                                ? Color(red: 1.0, green: 0.48, blue: 0.10)
                                : Color.white.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        Text(text)
            .font(.caption.monospaced())
            .foregroundStyle(Color.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Dynamic Surface Sections

    @ViewBuilder
    private var surfaceBody: some View {
        switch selectedTab {
        case .faders:
            fadersSection
        case .eqPan:
            knobGridSection(sectionKey: "eq_pan")
        case .sends:
            knobGridSection(sectionKey: "sends")
        case .scenes:
            scenesAndPadsSection
        }
    }

    private var fadersSection: some View {
        let masterFaders = (session.snapshot.spec.master?.controls ?? []).filter {
            $0.kind == .fader && $0.section == "faders"
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(session.snapshot.spec.strips) { strip in
                    faderStripCard(
                        title: strip.label,
                        accentHex: strip.accent ?? "#FF6E08",
                        fader: strip.controls.first { $0.kind == .fader && $0.section == "faders" },
                        mute: strip.controls.first { $0.kind == .toggle && $0.section == "faders" }
                    )
                }
                if !masterFaders.isEmpty {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 2)

                    ForEach(masterFaders) { outFader in
                        faderStripCard(
                            title: outFader.label,
                            accentHex: outFader.accent ?? "#F43F5E",
                            fader: outFader,
                            mute: nil
                        )
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func faderStripCard(
        title: String,
        accentHex: String,
        fader: SurfaceControlSpec?,
        mute: SurfaceControlSpec?
    ) -> some View {
        let accent = Color(hexString: accentHex) ?? Color.orange
        let isMuted = mute.map { session.snapshot.value(for: $0) >= 0.5 } ?? false

        return VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)

            if let fader {
                let val = session.snapshot.value(for: fader)
                Text(fader.formattedValue(val))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isMuted ? .white.opacity(0.38) : accent)
                    .lineLimit(1)

                VerticalTouchFader(
                    value: val,
                    minValue: fader.min,
                    maxValue: fader.max,
                    isL6AudioTaper: fader.taper == .l6Audio,
                    accent: isMuted ? .gray : accent
                ) { nextVal, committed in
                    session.setControlLive(id: fader.id, value: nextVal, commitImmediately: committed)
                }
                .frame(maxHeight: .infinity)
            }

            if let mute {
                Button {
                    let next = isMuted ? 0.0 : 1.0
                    session.setControlLive(id: mute.id, value: next, commitImmediately: true)
                } label: {
                    Text(isMuted ? "MUTED" : "MUTE")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(isMuted ? .white : .white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            isMuted ? Color.red.opacity(0.88) : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                }
                .buttonStyle(.plain)
            } else {
                Text("OUT")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
                    .padding(.vertical, 8)
            }
        }
        .padding(10)
        .frame(width: 86)
        .frame(maxHeight: .infinity)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(accent.opacity(0.32), lineWidth: 1)
        )
    }

    private func knobGridSection(sectionKey: String) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(session.snapshot.spec.strips) { strip in
                    let controls = strip.controls.filter { $0.section == sectionKey }
                    if !controls.isEmpty {
                        let accent = Color(hexString: strip.accent ?? "#FF6E08") ?? .orange
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Circle().fill(accent).frame(width: 8, height: 8)
                                Text(strip.label)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                Spacer()
                            }
                            ForEach(controls) { ctrl in
                                HorizontalParamSlider(
                                    control: ctrl,
                                    value: session.snapshot.value(for: ctrl),
                                    accent: accent
                                ) { nextVal, committed in
                                    session.setControlLive(id: ctrl.id, value: nextVal, commitImmediately: committed)
                                }
                            }
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
        }
    }

    private var scenesAndPadsSection: some View {
        let masterControls = session.snapshot.spec.master?.controls ?? []
        let sceneCtrl = masterControls.first { $0.kind == .selector }
        let pads = masterControls.filter { $0.kind == .trigger }

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let sceneCtrl {
                    let currentScene = Int(session.snapshot.value(for: sceneCtrl).rounded())
                    VStack(alignment: .leading, spacing: 10) {
                        Text(lang == .ja ? "シーン切り替え (Program Change)" : "Scene Recall (Program Change)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 10)], spacing: 10) {
                            ForEach(Int(sceneCtrl.min)...Int(sceneCtrl.max), id: \.self) { idx in
                                let active = currentScene == idx
                                Button {
                                    session.setControlLive(id: sceneCtrl.id, value: Double(idx), commitImmediately: true)
                                } label: {
                                    VStack(spacing: 4) {
                                        Text("SCENE")
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(active ? .black.opacity(0.75) : .white.opacity(0.5))
                                        Text("\(idx)")
                                            .font(.system(size: 20, weight: .bold, design: .rounded))
                                            .foregroundStyle(active ? .black : .white)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        active ? Color.orange : Color.white.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 12)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                }

                if !pads.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Sound Pads (MIDI Note)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        HStack(spacing: 10) {
                            ForEach(pads) { pad in
                                Button {
                                    session.setControlLive(id: pad.id, value: 1.0, commitImmediately: true)
                                } label: {
                                    Text(pad.label)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 20)
                                        .background(Color.blue.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12)
                                                .strokeBorder(Color.cyan.opacity(0.5), lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    // MARK: - Voice & @Generable Agent Dock

    private var voiceAgentDock: some View {
        VStack(spacing: 8) {
            if let last = session.messages.last ?? (session.lastSummary.map { ConsoleChatEntry(role: .agent, text: $0, summary: nil) }) {
                Button {
                    showingChatDrawer.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Icon.view(.waveform, size: 15)
                            .foregroundStyle(Color.purple)
                        Text(last.text)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(showingChatDrawer ? 4 : 2)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        if let sum = last.summary, sum != last.text {
                            Text(sum)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Color.orange)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.purple.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            if showingChatDrawer && session.messages.count > 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(session.messages.suffix(8)) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.role == .user ? "YOU" : "LINK")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(entry.role == .user ? Color.cyan : Color.purple)
                                    .frame(width: 34, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.text)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.9))
                                    if let summary = entry.summary {
                                        Text(summary)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(Color.orange.opacity(0.9))
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .padding(10)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }

            if speech.isRecording {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 9, height: 9)
                    Text(speech.transcript.isEmpty ? listeningPlaceholder : speech.transcript)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            } else if speech.isStandbyEnabled {
                standbyStatusBanner
            } else if let speechErr = speech.errorMessage {
                Text(speechErr)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button {
                    speech.toggleRecording(localeIdentifier: speechLocaleIdentifier) { recognized in
                        Task { await session.sendPrompt(recognized, language: lang) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Icon.view(speech.isRecording ? .stop : .waveform, size: 17)
                        Text(speech.isRecording ? stopTalkLabel : talkLabel)
                            .font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        speech.isRecording ? Color.red : Color(red: 0.56, green: 0.24, blue: 0.96),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("console.mic")

                Button {
                    speech.toggleStandby(
                        localeIdentifier: speechLocaleIdentifier,
                        shouldSuppress: { session.isSpeakingTTS || session.isBusy },
                        checkWake: { prefix in
                            await session.checkWakeCall(prefix: prefix, language: lang)
                        },
                        onCommand: { command in
                            Task { await session.sendPrompt(command, language: lang) }
                        }
                    )
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(standbyButtonDotColor)
                            .frame(width: 8, height: 8)
                        Text(standbyButtonLabel)
                            .font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(speech.isStandbyEnabled ? .black : .white.opacity(0.88))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .background(
                        speech.isStandbyEnabled
                            ? standbyActiveBackgroundColor
                            : Color.white.opacity(0.09),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("console.linkStandby")

                TextField(promptPlaceholder, text: $promptInput)
                    .textFieldStyle(.plain)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .onSubmit { submitTypedPrompt() }
                    .accessibilityIdentifier("console.prompt")

                Button {
                    submitTypedPrompt()
                } label: {
                    if session.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    } else {
                        Text(sendLabel)
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .buttonStyle(.plain)
                .disabled(session.isBusy || promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    session.voiceReplyEnabled.toggle()
                } label: {
                    Text(session.voiceReplyEnabled ? "TTS ON" : "TTS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(session.voiceReplyEnabled ? .black : .white.opacity(0.7))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 10)
                        .background(
                            session.voiceReplyEnabled ? Color.cyan : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }

    private func submitTypedPrompt() {
        let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        promptInput = ""
        Task { await session.sendPrompt(text, language: lang) }
    }

    private var closeTitle: String {
        switch lang {
        case .en: "Done"
        case .ja: "閉じる"
        case .de: "Fertig"
        }
    }

    private var talkLabel: String {
        switch lang {
        case .en: "Voice"
        case .ja: "声で操作"
        case .de: "Sprache"
        }
    }

    private var stopTalkLabel: String {
        switch lang {
        case .en: "Send"
        case .ja: "送信"
        case .de: "Senden"
        }
    }

    private var sendLabel: String {
        switch lang {
        case .en: "Ask"
        case .ja: "実行"
        case .de: "Los"
        }
    }

    private var listeningPlaceholder: String {
        switch lang {
        case .en: "Listening… (e.g. 'Turn Track 1 up 3 dB')"
        case .ja: "聞き取り中…（例：「1トラックのボリューム 3dB 上げて」）"
        case .de: "Hört zu… (z. B. „Spur 1 um 3 dB anheben“)"
        }
    }

    private var promptPlaceholder: String {
        switch lang {
        case .en: "Ask Link (e.g. Track 1 +3 dB, mute Ch 2)…"
        case .ja: "リンクに指示（例：1トラック 3dB上げて）…"
        case .de: "Link fragen (z. B. Spur 1 +3 dB)…"
        }
    }

    private var standbyButtonLabel: String {
        switch speech.standbyPhase {
        case .off, .listeningForWake:
            return switch lang {
            case .en: speech.isStandbyEnabled ? "Link: ON" : "Call Link"
            case .ja: speech.isStandbyEnabled ? "リンク待機 ON" : "リンク待機"
            case .de: speech.isStandbyEnabled ? "Link: AN" : "Link-Ruf"
            }
        case .checkingWake:
            return lang == .ja ? "リンク判定中…" : "Checking…"
        case .capturingCommand:
            return lang == .ja ? "リンク応答中" : "Link Listening"
        }
    }

    private var standbyButtonDotColor: Color {
        switch speech.standbyPhase {
        case .off:
            Color.green.opacity(0.85)
        case .listeningForWake:
            Color.black
        case .checkingWake:
            Color.purple
        case .capturingCommand:
            Color.red
        }
    }

    private var standbyActiveBackgroundColor: Color {
        switch speech.standbyPhase {
        case .capturingCommand:
            Color.orange
        case .checkingWake:
            Color.cyan
        default:
            Color.green
        }
    }

    @ViewBuilder
    private var standbyStatusBanner: some View {
        switch speech.standbyPhase {
        case .off:
            EmptyView()
        case .listeningForWake:
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text(
                    lang == .ja
                        ? "リンク待機中 — 「リンク、1トラック 3dB 上げて」のように話しかけてください（雑談は自動スルー）"
                        : "Link standby — Say “Link, turn Track 1 up 3 dB” (studio chatter is ignored)"
                )
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))

        case .checkingWake(let prefix):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.cyan)
                Text(lang == .ja ? "呼びかけ判定中: “\(prefix)”" : "Checking wake prefix: “\(prefix)”")
                    .font(.caption)
                    .foregroundStyle(Color.cyan)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

        case .capturingCommand(let liveCommand, let provider):
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 9, height: 9)
                Text(
                    liveCommand.isEmpty
                        ? (lang == .ja ? "リンクが聞いています… 続けて指示をどうぞ" : "Link is listening…")
                        : (lang == .ja ? "リンク聞き取り中: \(liveCommand)" : "Link hearing: \(liveCommand)")
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                Spacer()
                Text(provider.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.orange)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.20), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - Custom Tactile Vertical Fader & Bipolar Param Slider

private struct VerticalTouchFader: View {
    let value: Double
    let minValue: Double
    let maxValue: Double
    let isL6AudioTaper: Bool
    let accent: Color
    let onChange: (Double, Bool) -> Void

    private func normalizedPosition(for db: Double) -> Double {
        if isL6AudioTaper {
            if db <= -65.0 { return 0.0 }
            let clamped = min(max(db, -60.0), 10.0)
            if clamped <= -20.0 {
                return 0.02 + ((clamped + 60.0) / 40.0) * 0.28
            } else if clamped <= 0.0 {
                return 0.30 + ((clamped + 20.0) / 20.0) * 0.48
            } else {
                return 0.78 + (clamped / 10.0) * 0.22
            }
        }
        return min(1.0, max(0.0, (db - minValue) / max(0.001, maxValue - minValue)))
    }

    private func valueFromNormalized(_ norm: Double) -> Double {
        let t = min(1.0, max(0.0, norm))
        if isL6AudioTaper {
            if t <= 0.015 { return -90.0 }
            if t <= 0.30 {
                return -60.0 + ((t - 0.02) / 0.28) * 40.0
            } else if t <= 0.78 {
                return -20.0 + ((t - 0.30) / 0.48) * 20.0
            } else {
                return ((t - 0.78) / 0.22) * 10.0
            }
        }
        return minValue + t * (maxValue - minValue)
    }

    var body: some View {
        GeometryReader { geo in
            let height = max(60, geo.size.height - 26)
            let norm = normalizedPosition(for: value)
            let unityNorm = isL6AudioTaper ? normalizedPosition(for: 0.0) : 0.5
            let knobY = (1.0 - norm) * height + 13
            let unityY = (1.0 - unityNorm) * height + 13

            ZStack {
                // Unity (0 dB) tick line
                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 34, height: 1)
                    .position(x: geo.size.width / 2, y: unityY)

                // Fader slot track
                Capsule()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 8, height: height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)

                // Lit fill from bottom to current fader cap
                let fillHeight = max(4, norm * height)
                Capsule()
                    .fill(accent.opacity(0.85))
                    .frame(width: 8, height: fillHeight)
                    .position(
                        x: geo.size.width / 2,
                        y: (height + 13) - fillHeight / 2
                    )

                // Tactile mixer fader cap
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.30), Color(white: 0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 42, height: 24)
                    .overlay(
                        Rectangle()
                            .fill(accent)
                            .frame(width: 28, height: 2.5)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                    )
                    .position(x: geo.size.width / 2, y: knobY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let clampedY = min(max(drag.location.y - 13, 0), height)
                        let n = 1.0 - (clampedY / height)
                        onChange(valueFromNormalized(n), false)
                    }
                    .onEnded { drag in
                        let clampedY = min(max(drag.location.y - 13, 0), height)
                        let n = 1.0 - (clampedY / height)
                        onChange(valueFromNormalized(n), true)
                    }
            )
        }
        .frame(minHeight: 165)
    }
}

private struct HorizontalParamSlider: View {
    let control: SurfaceControlSpec
    let value: Double
    let accent: Color
    let onChange: (Double, Bool) -> Void

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(control.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                Text(control.formattedValue(value))
                    .font(.caption.monospaced())
                    .foregroundStyle(accent)
            }
            Slider(
                value: Binding(
                    get: { min(max(value, control.min), control.max) },
                    set: { onChange($0, false) }
                ),
                in: control.min...control.max
            ) { editing in
                if !editing {
                    onChange(min(max(value, control.min), control.max), true)
                }
            }
            .tint(accent)
        }
    }
}

private extension Color {
    init?(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0
        )
    }
}
