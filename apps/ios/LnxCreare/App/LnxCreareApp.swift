import SwiftUI

/// lnx creare — LNX への入り口。開いたら、すぐ場につながる。
@main
struct LnxCreareApp: App {
    #if os(macOS)
    /// メニューバーとコクピットが共有する lnx サーバ・Gear・ログの状態
    @State private var server: ServerMenuModel
    @State private var gearLogs = GearLogViewModel()

    init() {
        let probe = GearProbe()
        let server = ServerMenuModel(residency: BundledServer(), gearProbe: probe)
        server.startWatching()
        _server = State(initialValue: server)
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
            RootView(server: server, logs: gearLogs)
        }
        .defaultSize(width: 1160, height: 780)
        Window("iPad をペアリング", id: LnxWindow.pairing) {
            PairingWindow()
        }
        .windowResizability(.contentSize)
        MenuBarExtra {
            LnxMenu(model: server, logs: gearLogs)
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
