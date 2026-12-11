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
            en: "Signal Hub, Studio Gear Planner & Live Audio Wave",
            ja: "機材と場をつなぐハブ・実寸デスク設計・ライブ音響ウェーブ",
            de: "Signal-Hub, Studio-Gear-Planer & Live-Audio-Welle"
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

    static func exploreGearDeskButton(count: Int, in lang: AppLanguage) -> String {
        tr(
            lang,
            en: "Gear & Desk Planner (\(count) Devices)",
            ja: "Gear & Desk 実寸配置（\(count) 機種）",
            de: "Gear & Desk Planer (\(count) Geräte)"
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
            en: "1. Standalone Studio Planner: Inspect 1:1 millimeter desk layouts (home / studio) and hardware specs for ROTO-CONTROL, Keystage, LPD8, and more.",
            ja: "1. 単体スタジオ設計: ROTO-CONTROL や Keystage など対応機材の実寸（mm）と机配置（home / studio）をその場で確認できます。",
            de: "1. Standalone-Studio-Planer: Prüfen Sie maßstabsgetreue Schreibtisch-Layouts (mm) und Gerätedaten für ROTO-CONTROL, Keystage, LPD8 u.v.m."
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
            en: "No remote stage servers registered yet",
            ja: "登録されている他のサーバはありません",
            de: "Noch keine weiteren Stage-Server registriert"
        )
    }

    static func pairingTitle(_ lang: AppLanguage) -> String {
        tr(lang, en: "Pair with lnx", ja: "lnx とペアリング", de: "Mit lnx koppeln")
    }

    static func pairingGuide(serverName: String?, in lang: AppLanguage) -> String {
        if let serverName {
            return tr(
                lang,
                en: "Scan the QR code shown by “\(serverName)” on your Mac.\nFirst-time pairing verifies the server’s certificate.",
                ja: "「\(serverName)」が起動時に出す QR を読んでください。\nはじめてつなぐ lnx は、本物かどうかをこれで確かめます",
                de: "Scannen Sie den QR-Code von „\(serverName)“ auf Ihrem Mac.\nBeim ersten Verbinden wird so das Server-Zertifikat geprüft."
            )
        }
        return tr(
            lang,
            en: "Scan the QR code from Lnx Create on your Mac (Menu Bar › Pair iPad), or paste a lnx://pair?… URL below.",
            ja: "Mac 版 Lnx Create の「iPad をペアリング」で表示される QR を読むか、下に URL を貼り付けてください",
            de: "Scannen Sie den QR-Code aus Lnx Create auf dem Mac oder fügen Sie unten eine lnx://pair?…-URL ein."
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
            en: "Open “Pair with Mac (QR)” in Lnx Create on your iPad and scan this QR code (\(serverName)).",
            ja: "iPad の Lnx Create で「lnx とペアリング」を開き、この QR を読んでください（\(serverName)）",
            de: "Öffnen Sie „Mit lnx koppeln“ in Lnx Create auf Ihrem iPad und scannen Sie diesen QR-Code (\(serverName))."
        )
    }

    static func gearDeskSubtitle(_ lang: AppLanguage) -> String {
        tr(
            lang,
            en: "1:1 millimeter desk layouts (desk.kdl) & hardware dimensions",
            ja: "机配置（desk.kdl）と Gear の実寸（mm）",
            de: "Maßstabsgetreue Tisch-Layouts (desk.kdl) & Geräteabmessungen (mm)"
        )
    }

    static func gearDeskPresetLabel(name: String, count: Int, in lang: AppLanguage) -> String {
        switch name {
        case "home":
            tr(lang, en: "home (\(count) Gear)", ja: "home（家・\(count) Gear）", de: "home (\(count) Gear)")
        case "studio":
            tr(lang, en: "studio (\(count) Gear)", ja: "studio（スタジオ・\(count) Gear）", de: "studio (\(count) Gear)")
        default:
            "\(name) (\(count))"
        }
    }

    static func gearOnDeskCount(_ count: Int, in lang: AppLanguage) -> String {
        tr(lang, en: "Gear on this desk (\(count))", ja: "この机の Gear（\(count) 台）", de: "Geräte auf diesem Tisch (\(count))")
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
            en: "Connected stage endpoint (\(kind)). Dedicated surface view will appear here.",
            ja: "この窓はまだ素通し。ここに \(kind) の画面が入る",
            de: "Verbundener Stage-Endpunkt (\(kind)). Die Detailansicht erscheint hier."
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
