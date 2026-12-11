import SwiftUI

/// LNX 自身の画面。心拍が脈打ち、知っているサーバが並ぶ
struct LnxHomeView: View {
    let supervisor: LinkSupervisor
    private var langSettings: LanguageSettings { .shared }
    @State private var showingGearDesk = false
    @State private var showingSurfaceConsole = false
    #if os(macOS)
    @State private var offeringPairing = false
    #else
    @State private var confirmingUnpair = false
    #endif

    private var lang: AppLanguage { langSettings.language }

    var body: some View {
        VStack(spacing: 24) {
            header
            HStack(spacing: 16) {
                #if os(macOS)
                Button(L10n.pairIPadButton(lang)) { offeringPairing = true }
                    .accessibilityIdentifier("home.pairIPad")
                #endif
                Button(L10n.surfaceConsoleButton(lang)) { showingSurfaceConsole = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .accessibilityIdentifier("home.surfaceConsole")
                Button("Gear & Desk") { showingGearDesk = true }
                    .accessibilityIdentifier("home.gearDesk")
            }
            Spacer()
            Pulse(seq: supervisor.heartbeat?.seq ?? 0)
            Text(heartbeatLine)
                .accessibilityIdentifier("home.heartbeat")
                .font(.footnote.monospaced())
                .foregroundStyle(.white.opacity(0.5))
            Spacer()
            serverList
            #if !os(macOS)
            // 右上のメニューと同じもの。ここにも置く（わかりやすい。裁定 2026-11-04）
            if supervisor.canUnpair {
                Button(L10n.unpairButton(lang)) { confirmingUnpair = true }
                    .font(.footnote)
                    .tint(.white.opacity(0.5))
                    .accessibilityIdentifier("home.unpair")
            }
            #endif
        }
        .padding(32)
        // 画面いっぱいに広げてから重ねる（VStack は中身の幅に縮むので、そのままだと見出しの右上に乗る）
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 12) {
                LanguageMenuButton()
                menu
            }
            .padding(20)
        }
        .sheet(isPresented: $showingGearDesk) {
            GearDeskView { showingGearDesk = false }
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showingSurfaceConsole) {
            GearSurfaceConsoleView(target: supervisor.target) { showingSurfaceConsole = false }
                .preferredColorScheme(.dark)
        }
        #if os(macOS)
        .sheet(isPresented: $offeringPairing) {
            PairingOfferView { offeringPairing = false }
        }
        #else
        // 確認は一段だけ
        .confirmationDialog(unpairQuestion, isPresented: $confirmingUnpair, titleVisibility: .visible) {
            Button(L10n.unpairConfirmButton(lang), role: .destructive) { supervisor.unpair() }
        } message: {
            Text(L10n.unpairMessage(lang))
        }
        #endif
    }

    /// 右上のメニュー（裁定 2026-11-04。下 / 上のボタンと同じものをここにも）。Mac 版は「iPad をペアリング」（QR を出す）、
    /// iPhone / iPad は「ペアリングを解除」（pin を消して切断 → ペアリング画面）。Mac 版は手元の localhost なので解除は無い
    @ViewBuilder
    private var menu: some View {
        #if os(macOS)
        Menu {
            Button { offeringPairing = true } label: {
                Label { Text(L10n.pairIPadButton(lang)) } icon: { Icon.menuImage(.qrCode) }
            }
        } label: {
            // macOS の Menu は label を AppKit のボタンに移すとき frame を落とし、素の大きさ（256）で出す。
            // メニュー項目と同じく、小さく描き直した画像を渡す（2026-11-04、Mac の実画面で確認）
            Icon.menuImage(.dotsThreeCircle, size: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // label の中の修飾は AppKit へ移すときに落ちうるので、読み上げの名前は Menu 本体に付ける
        .accessibilityLabel(L10n.menuAccessibility(lang))
        .accessibilityIdentifier("home.menu")
        #else
        if supervisor.canUnpair {
            Menu {
                Button(role: .destructive) { confirmingUnpair = true } label: {
                    Label { Text(L10n.unpairButton(lang)) } icon: { Icon.menuImage(.linkBreak) }
                }
            } label: {
                Icon.view(.dotsThreeCircle, size: 28, label: L10n.menuAccessibility(lang))
                    .foregroundStyle(.white.opacity(0.7))
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.menu")
        }
        #endif
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text(AppInfo.name)
                .font(.system(size: 36, weight: .light, design: .rounded))
                .foregroundStyle(.white)
            if case .connected(let welcome) = supervisor.state {
                Text("\(welcome.serverName) · v\(welcome.serverVersion)")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private var unpairQuestion: String {
        if case .connected(let welcome) = supervisor.state {
            return L10n.unpairQuestion(serverName: welcome.serverName, in: lang)
        }
        return L10n.unpairQuestion(serverName: nil, in: lang)
    }

    private var heartbeatLine: String { Self.heartbeatText(supervisor.heartbeat, in: lang) }

    /// heartbeat の表記。訳語の「心拍」ではなく、見慣れた heartbeat と書く（mako の依頼 2026-11-24）
    static func heartbeatText(_ beat: Heartbeat?) -> String {
        heartbeatText(beat, in: .ja)
    }

    static func heartbeatText(_ beat: Heartbeat?, in lang: AppLanguage) -> String {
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

    @ViewBuilder
    private var serverList: some View {
        if supervisor.servers.isEmpty {
            Text(L10n.emptyRemoteServers(lang))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.4))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr(lang, en: "Servers on Stage", ja: "場にいるサーバ", de: "Server im Raum"))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.5))
                ForEach(supervisor.servers) { server in
                    Button {
                        supervisor.selection = server
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(server.name).foregroundStyle(.white)
                                Text("\(server.kind) · \(server.endpointLabel)")
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                            Spacer()
                            Icon.view(.caretRight, size: 16)
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .padding(14)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("server.\(server.id)")
                }
            }
            .frame(maxWidth: 520)
        }
    }
}

/// 心拍のたびにひと脈
private struct Pulse: View {
    let seq: Int

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 2)
                .frame(width: 180, height: 180)
                .scaleEffect(seq.isMultiple(of: 2) ? 1.0 : 1.12)
            Circle()
                .fill(Color.accentColor.opacity(seq == 0 ? 0.15 : 0.6))
                .frame(width: 24, height: 24)
                .scaleEffect(seq.isMultiple(of: 2) ? 1.0 : 1.6)
        }
        .animation(.easeOut(duration: 0.6), value: seq)
    }
}
