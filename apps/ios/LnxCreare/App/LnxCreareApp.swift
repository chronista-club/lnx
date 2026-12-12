import SwiftUI

/// lnx creare — LNX への入り口。開いたら、すぐ場につながる。
@main
struct LnxCreareApp: App {
    @State private var languageSettings = LanguageSettings.shared
    #if os(macOS)
    /// メニューバーとコクピットが共有する lnx サーバ・Gear・ログ・更新の状態
    @State private var server: ServerMenuModel
    @State private var gearLogs = GearLogViewModel()
    @State private var updater = AppUpdater()

    init() {
        let probe = GearProbe()
        let server = ServerMenuModel(residency: BundledServer(), gearProbe: probe)
        server.startWatching()
        _server = State(initialValue: server)
        MacConsoleAgentHost.shared.startIfNeeded()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { await probe.close() }
        }
    }
    #endif

    var body: some Scene {
        #if os(macOS)
        // メインのコクピット窓は 1 つ（メニューバーの「ダッシュボードを開く」で前に出す）
        Window(AppInfo.name, id: LnxWindow.main) {
            RootView(server: server, logs: gearLogs, updater: updater)
        }
        .defaultSize(width: 1160, height: 780)
        Window(L10n.pairIPadButton(languageSettings.language), id: LnxWindow.pairing) {
            PairingWindow()
        }
        .windowResizability(.contentSize)
        Window(L10n.surfaceConsoleButton(languageSettings.language), id: LnxWindow.console) {
            SurfaceConsoleWindow()
        }
        .defaultSize(width: 960, height: 640)
        MenuBarExtra {
            LnxMenu(model: server, logs: gearLogs, updater: updater)
        } label: {
            LnxMenuBarIcon(running: server.phase.isRunning)
        }
        .menuBarExtraStyle(.menu)
        #else
        WindowGroup {
            RootView()
        }
        #endif
    }
}
