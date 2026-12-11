#if os(macOS)
import AppKit
import SwiftUI

/// Mac 版の窓の id（メニューバーから開く）
enum LnxWindow {
    static let main = "main"
    static let pairing = "pairing"
    static let console = "console"
}

/// メニューバーの lnx。
/// サーバの今、Gear の接続・使用権サマリ、MIDI トレース、ログ、iPad をペアリング、ダッシュボード窓
struct LnxMenu: View {
    let model: ServerMenuModel
    var logs: GearLogViewModel
    let updater: AppUpdater
    @Environment(\.openWindow) private var openWindow
    private var langSettings: LanguageSettings { .shared }

    private var lang: AppLanguage { langSettings.language }

    var body: some View {
        Text(L10n.phaseTitle(model.phase, in: lang))
        if let detail = L10n.phaseDetail(model.phase, in: lang) {
            Text(detail)
        }
        if let gearSummary = model.gearSummaryLine(in: lang) {
            Text(gearSummary)
        }
        if !model.pendingServiceUpdateHolders.isEmpty, let bundled = model.bundledVersion {
            Text(
                L10n.tr(
                    lang,
                    en: "Service update pending (\(model.pendingServiceUpdateHolders.joined(separator: ", ")) active) — will switch to v\(bundled) when idle",
                    ja: "サービスの更新待ち（\(model.pendingServiceUpdateHolders.joined(separator: "、")) が使用中）— 空いたら v\(bundled) へ入れ替えます",
                    de: "Service-Update wartet (\(model.pendingServiceUpdateHolders.joined(separator: ", ")) aktiv) — wechselt im Leerlauf auf v\(bundled)"
                )
            )
        }
        if let error = model.lastError {
            Text(L10n.tr(lang, en: "Error: \(error)", ja: "失敗: \(error)", de: "Fehler: \(error)"))
        }
        if !BundledServer.isInstalled(Bundle.main.bundleURL) {
            Text(
                L10n.tr(
                    lang,
                    en: "Development build. Register background service from Lnx Create installed in Applications.",
                    ja: "開発用のビルドです。常駐は mise run mac:install で入れた Lnx Create から",
                    de: "Entwicklungs-Build. Hintergrunddienst bitte über Lnx Create in Programme registrieren."
                )
            )
        }
        Divider()
        serverActions
            .disabled(model.busy)
        Divider()
        Button {
            show(LnxWindow.main)
        } label: {
            Label {
                Text(L10n.tr(lang, en: "Open Dashboard", ja: "ダッシュボードを開く", de: "Dashboard öffnen"))
            } icon: {
                Icon.menuImage(.appWindow)
            }
        }
        Button {
            show(LnxWindow.console)
        } label: {
            Label {
                Text(L10n.surfaceConsoleButton(lang))
            } icon: {
                Icon.menuImage(.waveform)
            }
        }
        if model.tracing {
            Button {
                logs.tab = .trace
                logs.dockExpanded = true
                show(LnxWindow.main)
            } label: {
                Label {
                    Text(L10n.tr(lang, en: "View MIDI Trace", ja: "MIDI トレースを見る", de: "MIDI-Trace anzeigen"))
                } icon: {
                    Icon.menuImage(.waveform)
                }
            }
            Button(L10n.tr(lang, en: "Stop MIDI Trace", ja: "MIDI トレースを止める", de: "MIDI-Trace stoppen")) {
                model.stopTrace()
            }
        } else {
            Button(L10n.tr(lang, en: "Start MIDI Trace", ja: "MIDI トレースを開始（開発用）", de: "MIDI-Trace starten")) {
                model.startTrace()
                logs.tab = .trace
                logs.dockExpanded = true
                show(LnxWindow.main)
            }
        }
        Button { NSWorkspace.shared.open(BundledServer.logURL) } label: {
            Label {
                Text(L10n.tr(lang, en: "Open Log File", ja: "ログファイルを開く", de: "Logdatei öffnen"))
            } icon: {
                Icon.menuImage(.fileText)
            }
        }
        .disabled(!FileManager.default.fileExists(atPath: BundledServer.logURL.path))
        Divider()
        // QR は同じ Mac のサーバ（手元用 [::1]:12731）から取るので、動いているときだけ
        Button { show(LnxWindow.pairing) } label: {
            Label { Text("\(L10n.pairIPadButton(lang))…") } icon: { Icon.menuImage(.qrCode) }
        }
        .disabled(!model.phase.isRunning)
        Menu(L10n.languageMenuLabel(lang)) {
            ForEach(AppLanguage.allCases) { option in
                Button {
                    langSettings.language = option
                } label: {
                    if lang == option {
                        Text("✓ \(option.nativeName)")
                    } else {
                        Text(option.nativeName)
                    }
                }
            }
        }
        if let available = updater.availableUpdateVersion {
            Divider()
            Button {
                NSApp.activate()
                updater.checkForUpdates()
            } label: {
                Label {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Update Available (v\(available)) — Review & Install…",
                            ja: "更新あり（v\(available)）— 確認して適用…",
                            de: "Update verfügbar (v\(available)) — Prüfen & installieren…"
                        )
                    )
                } icon: {
                    Icon.menuImage(.arrowClockwise)
                }
            }
        } else if updater.isAvailable {
            Divider()
            Button(L10n.tr(lang, en: "Check for Updates…", ja: "アップデートを確認…", de: "Nach Updates suchen…")) {
                NSApp.activate()
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)
        }
        Divider()
        Button(L10n.tr(lang, en: "Quit Lnx Create", ja: "Lnx Create を終了", de: "Lnx Create beenden")) {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// どの状態で何を出すかは ServerPhase.actions（試験はそちら）。server:install の常駐と壊れたビルドは案内（detail）だけ
    @ViewBuilder
    private var serverActions: some View {
        ForEach(model.phase.actions, id: \.self) { action in
            switch action {
            case .start:
                Button { Task { await model.start() } } label: {
                    Label { Text(L10n.startButton(lang)) } icon: { Icon.menuImage(.play) }
                }
            case .stop:
                Button { Task { await model.stop() } } label: {
                    Label {
                        Text(
                            lang == .ja
                                ? model.phase.stopTitle
                                : L10n.stopButton(requiresApproval: model.phase == .requiresApproval, in: lang)
                        )
                    } icon: {
                        Icon.menuImage(.stop)
                    }
                }
            case .restart:
                Button { Task { await model.restart() } } label: {
                    Label { Text(L10n.restartButton(lang)) } icon: { Icon.menuImage(.arrowClockwise) }
                }
            case .openLoginItems:
                Button(L10n.loginItemsButton(lang)) { BundledServer.openLoginItems() }
            }
        }
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

/// メニューバーのアイコン。サーバが動いているかを兼ねる
struct LnxMenuBarIcon: View {
    let running: Bool

    var body: some View {
        Icon.menuImage(running ? .waveform : .waveformSlash, size: 18)
            .accessibilityLabel(Self.accessibilityName(running: running))
    }

    /// 読み上げの名前。メニューバーの項目の名前にもなる（System Events で項目を確かめるときもこれ）
    nonisolated static func accessibilityName(running: Bool) -> String {
        running ? "lnx サーバ（動いています）" : "lnx サーバ（止まっています）"
    }
}

/// メニューバーの「iPad をペアリング」で開く窓。中身はホームのシートと同じ PairingOfferView
struct PairingWindow: View {
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        PairingOfferView { dismissWindow(id: LnxWindow.pairing) }
            .preferredColorScheme(.dark)
    }
}

/// メニューバーから開く L6max ミキサー & @Generable 音声コンソール窓
struct SurfaceConsoleWindow: View {
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        GearSurfaceConsoleView(target: .localDaemon(port: LnxDefaults.port)) {
            dismissWindow(id: LnxWindow.console)
        }
        .preferredColorScheme(.dark)
    }
}
#endif
