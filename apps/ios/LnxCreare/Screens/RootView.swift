import SwiftUI

/// 窓の枠。Mac はオールインワン・コクピット、iOS / iPadOS は接続と選んだサーバで画面を切り替える
struct RootView: View {
    @State private var supervisor: LinkSupervisor
    @State private var finder = LnxFinder()
    @State private var isPairingRequested = false
    @Environment(\.scenePhase) private var scenePhase
    /// pin の置き場はアプリ全体で 1 つ（窓が複数あっても cache を共有する）
    private let pins: any PinStore = CachedPinStore.shared

    #if os(macOS)
    let server: ServerMenuModel
    let logs: GearLogViewModel
    let updater: AppUpdater

    init(server: ServerMenuModel, logs: GearLogViewModel, updater: AppUpdater) {
        self.server = server
        self.logs = logs
        self.updater = updater
        _supervisor = State(initialValue: LinkSupervisor(transport: UnisonLnxTransport(), pins: CachedPinStore.shared))
    }
    #else
    init() {
        _supervisor = State(initialValue: LinkSupervisor(transport: UnisonLnxTransport(), pins: CachedPinStore.shared))
    }
    #endif

    private var currentRoute: ScreenRoute {
        ScreenRoute.resolve(
            state: supervisor.state,
            selection: supervisor.selection,
            isPairingRequested: isPairingRequested
        )
    }

    var body: some View {
        ZStack {
            Backdrop()
            #if os(macOS)
            if case .connected = supervisor.state, let remote = supervisor.selection {
                RemoteServerView(server: remote, target: supervisor.target) { supervisor.selection = nil }
            } else {
                MacCockpitView(server: server, supervisor: supervisor, logs: logs, updater: updater)
            }
            #else
            switch currentRoute {
            case .connecting:
                ConnectingView(
                    state: supervisor.state,
                    target: supervisor.target,
                    hasPreviousPin: supervisor.canCancelPairing,
                    onStartPairing: {
                        isPairingRequested = true
                    },
                    onRepair: {
                        supervisor.requestPairing()
                        isPairingRequested = true
                    }
                )
            case .pairing(let name):
                PairingView(
                    serverName: name,
                    allowAnyServer: !supervisor.canCancelPairing,
                    onPaired: { code in
                        pins.save(code.certificate, token: code.token, for: code.serverName)
                        if !supervisor.paired(code),
                           let matched = finder.found.first(where: {
                               if case .host(_, _, let foundName?) = $0 { return foundName == code.serverName }
                               return false
                           })
                        {
                            supervisor.start(target: matched)
                        }
                        isPairingRequested = false
                    },
                    onCancel: {
                        isPairingRequested = false
                        if supervisor.canCancelPairing {
                            supervisor.cancelPairing()
                        }
                    }
                )
                // 待つサーバが変わったら作り直す（スキャナの覚えている中身やエラー文を持ち越さない）
                .id(name)
            case .lnxHome:
                LnxHomeView(supervisor: supervisor)
            case .remote(let server):
                RemoteServerView(server: server, target: supervisor.target) { supervisor.selection = nil }
            }
            #endif
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.30), value: currentRoute)
        .onChange(of: supervisor.state) { _, next in
            if case .connected = next {
                isPairingRequested = false
            }
        }
        .task { await connectWhenFound() }
        // 前面に戻ったら、つなぎ直しの待ちを飛ばして今すぐ（design 01「戻ったら即つなぎ直す」）
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { supervisor.reconnectNow() }
        }
        .onDisappear {
            supervisor.stop()
            finder.stop()
        }
    }

    /// 見つかった先へつなぐ。見つかるまでは探し続ける
    private func connectWhenFound() async {
        #if !os(macOS)
        if let preview = ProcessInfo.processInfo.environment["LNX_PREVIEW_ONBOARDING"],
           !preview.isEmpty
        {
            switch preview {
            case "found":
                supervisor.start(target: .host("192.168.1.10", port: 12730, name: "lnx-mac"))
            case "pairing":
                supervisor.start(target: .host("192.168.1.10", port: 12730, name: "lnx-mac"))
                isPairingRequested = true
            default:
                break
            }
            return
        }
        #endif
        finder.start()
        while !Task.isCancelled {
            // LAN の先へのつなぎ直しが続けて失敗していたら、アドレスを解き直してもらう（経路が変わった恐れ）
            if supervisor.needsFreshAddress { finder.refresh() }
            if let target = finder.preferred(pins: pins, current: supervisor.target) {
                if supervisor.shouldSwitch(to: target) {
                    supervisor.start(target: target)
                } else if supervisor.state == .idle {
                    // 窓が消えて戻った（onDisappear で stop 済み）。先は同じでも、つなぎ直す
                    supervisor.reconnectNow()
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}
