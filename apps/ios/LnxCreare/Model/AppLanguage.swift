import Foundation
import Observation
import SwiftUI

/// 対応する表示言語（既定は英語 `en`、日本語 `ja`、ドイツ語 `de`）
enum AppLanguage: String, CaseIterable, Sendable, Identifiable {
    case en
    case ja
    case de

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .en: "English"
        case .ja: "日本語"
        case .de: "Deutsch"
        }
    }

    var shortCode: String {
        switch self {
        case .en: "EN"
        case .ja: "JA"
        case .de: "DE"
        }
    }

    static func resolve(
        stored: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        if let stored, let explicit = AppLanguage(rawValue: stored) {
            return explicit
        }
        for tag in preferredLanguages {
            let lower = tag.lowercased()
            if lower.hasPrefix("ja") { return .ja }
            if lower.hasPrefix("de") { return .de }
            if lower.hasPrefix("en") { return .en }
        }
        return .en
    }
}

@MainActor
@Observable
final class LanguageSettings {
    static let storageKey = "lnx.appLanguage"
    static let shared = LanguageSettings()

    var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.language = AppLanguage.resolve(stored: defaults.string(forKey: Self.storageKey))
    }
}

/// 3言語（EN / JA / DE）の文言辞書。画面に出る文字列は大文字 `LNX` 単独を使わず `lnx` または `Lnx Create` に揃える（spec 01）。
enum L10n {
    static func tr(_ lang: AppLanguage, en: String, ja: String, de: String) -> String {
        switch lang {
        case .en: en
        case .ja: ja
        case .de: de
        }
    }

    // MARK: - Language Menu

    static func languageMenuLabel(_ lang: AppLanguage) -> String {
        tr(lang, en: "Language", ja: "言語 (Language)", de: "Sprache")
    }

    // MARK: - Standalone & Connecting (iOS / Shared)

    static func standaloneSubtitle(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Signal Hub, Studio Gear Rack & Live Audio Wave",
            ja: "機材と場をつなぐハブ・自動認識 Rack・ライブ音響ウェーブ",
            de: "Signal-Hub, Studio-Gear-Rack & Live-Audio-Welle"
        )
    }

    static func connectingStatus(_ state: LinkState, target: LinkTarget?, in lang: AppLanguage) -> String {
        let base: String = switch state {
        case .idle:
            tr(
                lang,
                en: "Ready standalone · Auto-discovering lnx server on LAN…",
                ja: "単体モード稼働中 · 同じネットワークの lnx サーバを自動探索中…",
                de: "Standalone bereit · Suche automatisch nach lnx-Server im LAN…"
            )
        case .connecting(let attempt):
            if attempt <= 1 {
                tr(lang, en: "Connecting to lnx…", ja: "lnx につないでいます…", de: "Verbinde mit lnx…")
            } else {
                tr(
                    lang,
                    en: "Connecting to lnx (attempt \(attempt))…",
                    ja: "lnx につないでいます（\(attempt) 回目）…",
                    de: "Verbinde mit lnx (Versuch \(attempt))…"
                )
            }
        case .reconnecting(let attempt, let delay):
            tr(
                lang,
                en: "Reconnecting (attempt \(attempt), in \(delay.formatted(.units(allowed: [.seconds], fractionalPart: .hide))))",
                ja: "つなぎ直します（\(attempt) 回目、\(delay.formatted(.units(allowed: [.seconds], fractionalPart: .hide))) 後）",
                de: "Neuverbindung (Versuch \(attempt), in \(delay.formatted(.units(allowed: [.seconds], fractionalPart: .hide))))"
            )
        case .connected:
            tr(lang, en: "Connected", ja: "つながりました", de: "Verbunden")
        case .needsPairing:
            tr(lang, en: "Pairing required", ja: "ペアリングが要ります", de: "Kopplung erforderlich")
        }
        if let target {
            return "\(base) (\(target.displayName))"
        }
        return base
    }

    static func repairButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair Again", ja: "ペアリングし直す", de: "Erneut koppeln")
    }

    static func pairWithMacButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair with Mac (QR)", ja: "Mac とペアリング（QR）", de: "Mit Mac koppeln (QR)")
    }

    static func exploreGearRackButton(count: Int, in lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Gear & Rack Catalog (\(count) Models)",
            ja: "Gear & Rack カタログ（\(count) 機種）",
            de: "Gear & Rack Katalog (\(count) Modelle)"
        )
    }

    static func surfaceConsoleButton(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "L6max Mixer & Voice",
            ja: "L6max ミキサー & 音声",
            de: "L6max Mixer & Sprache"
        )
    }

    static func cockpitConsoleButton(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Mixer & Voice",
            ja: "ミキサー & 音声",
            de: "Mixer & Sprache"
        )
    }

    static func audioWaveTitle(_ lang: AppLanguage) -> String {
        tr(lang, en: "Live Sound Wave", ja: "ライブ・サウンドウェーブ", de: "Live-Klangwelle")
    }

    static func audioWaveHint(micOn: Bool, in lang: AppLanguage) -> String {
        if micOn {
            return tr(
                lang,
                en: "Listening to microphone · Touch or drag to sculpt ripples",
                ja: "マイク入力に反応中 · タッチやドラッグでも波紋を作れます",
                de: "Mikrofon aktiv · Tippen oder ziehen für Wellenimpulse"
            )
        }
        return tr(
            lang,
            en: "Touch or drag across the wave, or enable Mic for live audio response",
            ja: "波形をタッチ／ドラッグするか、「マイク連動」で周囲の音に反応します",
            de: "Welle berühren/ziehen oder Mikrofon für Live-Audio aktivieren"
        )
    }

    static func micToggleLabel(isOn: Bool, in lang: AppLanguage) -> String {
        if isOn {
            return tr(lang, en: "Mic: LIVE", ja: "マイク連動: ON", de: "Mikro: LIVE")
        }
        return tr(lang, en: "Enable Mic", ja: "マイク連動", de: "Mikro aktivieren")
    }

    static func micDeniedNotice(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Microphone access is off in Settings. Touch ripples remain active.",
            ja: "設定でマイクがオフになっています（タッチ波紋はそのまま使えます）。",
            de: "Mikrofonzugriff ist deaktiviert. Touch-Wellen bleiben aktiv."
        )
    }

    static func onboardingHowItWorksTitle(_ lang: AppLanguage) -> String {
        tr(lang, en: "How Lnx Create Works", ja: "Lnx Create でできること", de: "So funktioniert Lnx Create")
    }

    static func onboardingStep1(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "1. Plug & Identify Rack: Connect any MIDI 1.0 / 2.0 controller (FGDP-50, Keystage, ROTO-CONTROL, L6max, and more) for automatic model recognition and 1U→4U inline Rack routing.",
            ja: "1. Plug & Identify Rack: FGDP-50・Keystage・ROTO-CONTROL・L6max 等の MIDI 1.0 / 2.0 機材を繋ぐだけで型番まで自動認識し、1U→4U 展開式の Rack にマウントします。",
            de: "1. Plug & Identify Rack: MIDI-1.0/2.0-Geräte (FGDP-50, Keystage, ROTO-CONTROL, L6max u.v.m.) werden beim Anschließen modellgenau erkannt und im 1U→4U-Rack verwaltet."
        )
    }

    static func onboardingStep2(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "2. Mac & iPad Link: Run Lnx Create on your Mac and scan its QR code to monitor live heartbeats, MIDI trace, and shared controller leases across Ladyland & DarkNight.",
            ja: "2. Mac 連携: Mac 版 Lnx Create の「iPad をペアリング」QR を読むと、heartbeat や機材の使用権（Ladyland / DarkNight 連携）がリアルタイム同期します。",
            de: "2. Mac- & iPad-Kopplung: Starten Sie Lnx Create auf dem Mac und scannen Sie den QR-Code, um Heartbeats und Controller-Zuweisungen live zu synchronisieren."
        )
    }

    // MARK: - Home / Pairing / Remote / GearDesk

    static func qrPairingButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "QR Pair", ja: "QR 連携", de: "QR")
    }

    static func pairIPadButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair iPad", ja: "iPad をペアリング", de: "iPad koppeln")
    }

    static func unpairButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Unpair", ja: "ペアリングを解除", de: "Kopplung trennen")
    }

    static func unpairConfirmButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Unpair", ja: "解除する", de: "Trennen")
    }

    static func unpairQuestion(serverName: String?, in lang: AppLanguage) -> String {
        if let serverName {
            return tr(
                lang,
                en: "Unpair from “\(serverName)”?",
                ja: "「\(serverName)」とのペアリングを解除しますか",
                de: "Kopplung mit „\(serverName)“ trennen?"
            )
        }
        return tr(lang, en: "Unpair from server?", ja: "ペアリングを解除しますか", de: "Vom Server trennen?")
    }

    static func unpairMessage(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Next time you connect, scan the “Pair iPad” QR code shown in Lnx Create on your Mac.",
            ja: "次につなぐときは、Mac 版の「iPad をペアリング」の QR を読み直します",
            de: "Scannen Sie beim nächsten Verbinden den QR-Code „iPad koppeln“ auf Ihrem Mac erneut."
        )
    }

    static func menuAccessibility(_ lang: AppLanguage) -> String {
        tr(lang, en: "Menu", ja: "メニュー", de: "Menü")
    }

    static func emptyRemoteServers(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "No active field servers found",
            ja: "稼働中のフィールドサーバはありません",
            de: "Keine aktiven Feld-Server gefunden"
        )
    }

    static func onboardingHeroTagline(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "The studio patchbay connecting your MIDI gear, apps, and fields.",
            ja: "機材とアプリと場を束ねる、スタジオのパッチベイ。",
            de: "Die Studio-Patchbay für Ihre MIDI-Geräte, Apps und Felder."
        )
    }

    static func pairingPrimaryCTA(discoveredServer: String?, isRepair: Bool, in lang: AppLanguage) -> String {
        if isRepair {
            if let name = discoveredServer {
                return tr(
                    lang,
                    en: "Re-pair with “\(name)” (QR)",
                    ja: "「\(name)」と再ペアリング（QR）",
                    de: "Erneut mit „\(name)“ koppeln (QR)"
                )
            }
            return tr(
                lang,
                en: "Scan QR Code to Re-pair",
                ja: "QR コードを読み取って再ペアリング",
                de: "QR-Code zum Neukoppeln scannen"
            )
        }
        if let name = discoveredServer {
            return tr(
                lang,
                en: "Scan QR Code for “\(name)”",
                ja: "「\(name)」の QR コードを読み取る",
                de: "QR-Code für „\(name)“ scannen"
            )
        }
        return tr(
            lang,
            en: "Scan Mac QR Code",
            ja: "Mac の QR コードを読み取る",
            de: "Mac-QR-Code scannen"
        )
    }

    static func pairingTitle(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair with Mac", ja: "Mac とペアリング", de: "Mit Mac koppeln")
    }

    static func pairingGuide(serverName: String?, in lang: AppLanguage) -> String {
        if let serverName {
            return tr(
                lang,
                en: "Click “QR Pair” at the top right of Lnx Create on “\(serverName)” (or Menu Bar › “Pair iPad…”) and scan the QR code.",
                ja: "Mac（「\(serverName)」）の Lnx Create 右上「QR 連携」ボタン（またはメニューバー「iPad をペアリング…」）で QR を表示し、枠内に写してください。",
                de: "Klicken Sie in Lnx Create auf „\(serverName)“ oben rechts auf „QR“ (oder Menüleiste › „iPad koppeln…“) und scannen Sie den QR-Code."
            )
        }
        return tr(
            lang,
            en: "Click “QR Pair” at the top right of Lnx Create on your Mac (or Menu Bar › “Pair iPad…”) and scan the QR code.",
            ja: "Mac 版 Lnx Create 右上の「QR 連携」ボタン（またはメニューバー「iPad をペアリング…」）で QR を表示し、枠内に写してください。",
            de: "Klicken Sie oben rechts in Lnx Create auf dem Mac auf „QR“ (oder Menüleiste › „iPad koppeln…“) und scannen Sie den QR-Code."
        )
    }

    static func pairingPlaceholder(_ lang: AppLanguage) -> String {
        tr(lang, en: "Paste lnx://pair?… URL", ja: "lnx://pair?… を貼り付け", de: "lnx://pair?…-URL einfügen")
    }

    static func pairingSubmit(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair", ja: "ペアリング", de: "Koppeln")
    }

    static func backButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Back", ja: "戻る", de: "Zurück")
    }

    static func closeButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Close", ja: "閉じる", de: "Schließen")
    }

    static func retryButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Retry", ja: "もう一度", de: "Erneut versuchen")
    }

    static func copyURLButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Copy URL", ja: "URL をコピー", de: "URL kopieren")
    }

    static func pairingOtherServerError(_ other: String, in lang: AppLanguage) -> String {
        tr(
            lang,
            en: "This QR code belongs to a different server (\(other)).",
            ja: "別のサーバ（\(other)）の QR です",
            de: "Dieser QR-Code gehört zu einem anderen Server (\(other))."
        )
    }

    static func pairingInvalidQRError(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Not a valid lnx pairing QR code.",
            ja: "ペアリングの QR ではありません",
            de: "Kein gültiger lnx-Kopplungs-QR-Code."
        )
    }

    static func pairingOfferInstruction(serverName: String, in lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Tap “Scan QR Code” in Lnx Create on your iPhone / iPad and scan this QR code (\(serverName)).",
            ja: "iPhone / iPad の Lnx Create で「QR コードを読み取る」を押し、この QR を写してください（\(serverName)）",
            de: "Tippen Sie in Lnx Create auf Ihrem iPhone / iPad auf „QR-Code scannen“ und scannen Sie diesen QR-Code (\(serverName))."
        )
    }

    static func gearRackSubtitle(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Plug & Identify catalog and 1U→4U expandable Rack profiles (rack.kdl)",
            ja: "Plug & Identify カタログと 1U→4U 展開式 Rack プロファイル（rack.kdl）",
            de: "Plug & Identify Katalog und erweiterbare 1U→4U-Rack-Profile (rack.kdl)"
        )
    }

    static func gearInRackCount(_ count: Int, in lang: AppLanguage) -> String {
        tr(lang, en: "Mounted in this Rack profile (\(count)U)", ja: "この Rack プロファイルのモジュール（\(count) 台）", de: "Module in diesem Rack-Profil (\(count)U)")
    }

    static func model3DBadge(has3D: Bool, in lang: AppLanguage) -> String {
        if has3D {
            return tr(lang, en: "3D Model", ja: "3D あり", de: "3D-Modell")
        }
        return tr(lang, en: "Box Bounds", ja: "箱表示", de: "Box-Maße")
    }

    static func remotePlaceholder(kind: String, in lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Connected field server (\(kind)).",
            ja: "接続中のフィールドサーバ（\(kind)）",
            de: "Verbundener Feld-Server (\(kind))."
        )
    }
}

#if os(macOS)
extension L10n {
    static func phaseBadge(_ phase: ServerPhase, in lang: AppLanguage) -> String {
        switch phase {
        case .running:
            tr(lang, en: "Running", ja: "稼働中", de: "Aktiv")
        case .legacy(let running):
            running
                ? tr(lang, en: "Running (LaunchAgent)", ja: "稼働中（server:install）", de: "Aktiv (LaunchAgent)")
                : tr(lang, en: "Stopped (LaunchAgent)", ja: "停止（server:install）", de: "Gestoppt (LaunchAgent)")
        case .stopped:
            tr(lang, en: "Stopped", ja: "停止", de: "Gestoppt")
        case .off:
            tr(lang, en: "Standby", ja: "未常駐", de: "Bereit")
        case .requiresApproval:
            tr(lang, en: "Needs Approval", ja: "許可待ち", de: "Freigabe nötig")
        case .portTaken:
            tr(lang, en: "Port Busy", ja: "ポート競合", de: "Port belegt")
        case .broken:
            tr(lang, en: "Missing Binary", ja: "同梱なし", de: "Binary fehlt")
        }
    }

    static func phaseTitle(_ phase: ServerPhase, in lang: AppLanguage) -> String {
        if lang == .ja { return phase.title }
        return switch phase {
        case .running(let pid):
            tr(lang, en: "lnx server — Running (pid \(pid))", ja: phase.title, de: "lnx-Server — Aktiv (PID \(pid))")
        case .stopped:
            tr(lang, en: "lnx server — Stopped", ja: phase.title, de: "lnx-Server — Gestoppt")
        case .off:
            tr(lang, en: "lnx server — Not running", ja: phase.title, de: "lnx-Server — Nicht gestartet")
        case .requiresApproval:
            tr(lang, en: "lnx server — Awaiting Login Items approval", ja: phase.title, de: "lnx-Server — Anmeldeobjekt-Freigabe ausstehend")
        case .legacy(let running):
            running
                ? tr(lang, en: "lnx server — Running via server:install", ja: phase.title, de: "lnx-Server — Aktiv über server:install")
                : tr(lang, en: "lnx server — Installed via server:install", ja: phase.title, de: "lnx-Server — Installiert über server:install")
        case .broken:
            tr(lang, en: "lnx server — Not bundled in this build", ja: phase.title, de: "lnx-Server — Nicht in diesem Build enthalten")
        case .portTaken(let holder, _):
            tr(lang, en: "lnx server — Port held by \(holder.command) (pid \(holder.pid))", ja: phase.title, de: "lnx-Server — Port belegt durch \(holder.command) (PID \(holder.pid))")
        }
    }

    static func phaseDetail(_ phase: ServerPhase, in lang: AppLanguage) -> String? {
        if lang == .ja { return phase.detail }
        return switch phase {
        case .running:
            nil
        case .stopped(let lastExit):
            if let lastExit, lastExit != "0", lastExit != "(never exited)" {
                tr(lang, en: "Last exit: \(lastExit)", ja: "前の終わり方: \(lastExit)", de: "Letzter Status: \(lastExit)")
            } else {
                nil
            }
        case .off:
            tr(
                lang,
                en: "Click Start to launch the bundled lnx server (and enable auto-start at login).",
                ja: "開始すると、ログイン時にも立ち上がります",
                de: "Klicken Sie auf Start, um den integrierten lnx-Server zu starten (inkl. Autostart bei Anmeldung)."
            )
        case .requiresApproval:
            tr(
                lang,
                en: "Allow Lnx Create under System Settings › General › Login Items.",
                ja: "システム設定 › 一般 › ログイン項目 で Lnx Create を許可してください",
                de: "Erlauben Sie Lnx Create unter Systemeinstellungen › Allgemein › Anmeldeobjekte."
            )
        case .legacy:
            tr(
                lang,
                en: "Run `mise run server:uninstall` first to manage the server from the menu.",
                ja: "メニューから動かすには、先に mise run server:uninstall で外してください",
                de: "Führen Sie zuerst `mise run server:uninstall` aus, um den Server hier zu steuern."
            )
        case .broken:
            tr(lang, en: "Rebuild with `mise run mac:run`.", ja: "mise run mac:run でビルドし直してください", de: "Bitte mit `mise run mac:run` neu bauen.")
        case .portTaken:
            tr(
                lang,
                en: "Another process is holding port 12730/12731. Stop it before starting.",
                ja: phase.detail ?? "",
                de: "Ein anderer Prozess belegt Port 12730/12731. Bitte zuerst beenden."
            )
        }
    }

    static func startButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Start", ja: "開始", de: "Starten")
    }

    static func stopButton(requiresApproval: Bool, in lang: AppLanguage) -> String {
        if requiresApproval {
            return tr(lang, en: "Unregister", ja: "登録解除", de: "Abmelden")
        }
        return tr(lang, en: "Stop", ja: "停止", de: "Stoppen")
    }

    static func restartButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Restart", ja: "再起動", de: "Neustart")
    }

    static func loginItemsButton(_ lang: AppLanguage) -> String {
        tr(lang, en: "Login Items…", ja: "ログイン項目…", de: "Anmeldeobjekte…")
    }

    static func updateAvailablePill(_ version: String, in lang: AppLanguage) -> String {
        tr(lang, en: "Update v\(version)", ja: "更新あり v\(version)", de: "Update v\(version)")
    }

    static func demoPreviewToggle(isOn: Bool, in lang: AppLanguage) -> String {
        if isOn {
            return tr(lang, en: "Exit Demo Preview", ja: "デモ表示を終了", de: "Demo-Vorschau beenden")
        }
        return tr(lang, en: "Preview Demo Gear", ja: "デモ機材をプレビュー", de: "Demo-Geräte anzeigen")
    }

    static func demoModeBanner(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Demo Preview ON — Showing sample MIDI / USB-Serial gear routing (connect real hardware or start the server anytime).",
            ja: "デモプレビュー表示中 — サンプルの機材ルーティングを表示しています（実機接続やサーバ開始で自動切替）",
            de: "Demo-Vorschau aktiv — Beispiel-Geräte-Routing wird angezeigt (echte Hardware hat jederzeit Vorrang)."
        )
    }
}
#endif
