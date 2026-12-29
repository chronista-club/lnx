import Foundation
import UnisonClient

/// つなぐ先ごとの信頼の決め方（design 01）。
/// 同じ機械（localhost）はここでは検証を飛ばすとだけ決め、つなぐときに手元用の口で証明書とトークンを得る（LinkAccess）。LAN のサーバはペアリングした証明書に pin し、
/// ペアリングしていなければつながない
enum LinkTrust: Equatable, Sendable {
    case connect(LinkAccess)
    case needsPairing(serverName: String?)

    static func decide(for target: LinkTarget, pins: any PinStore) -> LinkTrust {
        switch target {
        case .localDaemon:
            return .connect(LinkAccess(trust: .skipVerify))
        case .host(_, _, let name):
            guard let name, let certificate = pins.certificate(for: name) else {
                return .needsPairing(serverName: name)
            }
            return .connect(LinkAccess(trust: .pinned(certificate), token: pins.token(for: name)))
        }
    }
}
