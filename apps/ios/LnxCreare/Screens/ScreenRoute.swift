import Foundation

/// 画面の振り分け。未接続・未ペアリング時はまず導入 1st View（connecting）を見せ、
/// ユーザーが QR 読み取りへ進んだときだけ pairing を出す。つながれば LNX の画面、選べば相手の画面。
enum ScreenRoute: Equatable {
    case connecting
    case lnxHome
    case remote(RemoteServer)
    case pairing(serverName: String?)

    static func resolve(
        state: LinkState,
        selection: RemoteServer?,
        isPairingRequested: Bool = false
    ) -> ScreenRoute {
        if case .connected = state {
            if let selection { return .remote(selection) }
            return .lnxHome
        }
        if isPairingRequested {
            if case .needsPairing(let name) = state {
                return .pairing(serverName: name)
            }
            return .pairing(serverName: nil)
        }
        return .connecting
    }
}
