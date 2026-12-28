import Foundation
import UnisonClient

/// 接続の開き方。サーバの証明書をどう確かめるかと、こちらが提示するペアリングトークン（design 01「クライアントの認証」）
struct LinkAccess: Equatable, Sendable, CustomStringConvertible {
    var trust: TrustPolicy
    /// nil は、トークンの無い頃にペアリングした pin か、これから手元のサーバに聞く localhost
    var token: String?

    /// トークンをログに出さない
    var description: String { "LinkAccess(\(trust == .skipVerify ? "skipVerify" : "pinned"), token: \(token == nil ? "なし" : "***"))" }

    /// 同じ機械のサーバなら、手元用の口（[::1]:12731）からトークンと証明書を受け取る。
    /// 受け取れたら証明書にも pin する（同じポートを握った別のプロセスにトークンを渡さない）。
    /// 受け取れない（起動前、トークンの無い古いサーバ、偽サーバ）なら元のまま
    func resolved(for target: LinkTarget, local: some PairingSource) async -> LinkAccess {
        guard case .localDaemon = target, token == nil,
              let info = try? await local.fetch(),
              let code = try? PairingCode(parsing: info.url),
              let token = code.token
        else { return self }
        return LinkAccess(trust: .pinned(code.certificate), token: token)
    }

    /// 本体（:12730）へつなぎ、channel を開く前にトークンを提示する。アプリの QUIC 接続はすべてここから開く
    func connect(to target: LinkTarget, seconds: Double) async throws -> Connection {
        let access = await resolved(for: target, local: LocalPairingSource())
        // ⚠️ 全部タイムアウトで包む — 応答が消えると await が永遠に固まる（Ladyland の実例）
        // 期限や cancel のあとで遅れてつながったら、その接続は閉じる
        let connection = try await withTimeout(seconds: seconds, onLateSuccess: { await $0.disconnect() }) {
            try await UnisonClient.connect(to: target.unisonEndpoint, trust: access.trust)
        }
        guard let token = access.token else { return connection }
        do {
            try await withTimeout(seconds: 3) { try await connection.authenticate(Array(token.utf8)) }
        } catch UnisonError.channelRejected {
            // 認証の口が無い古いサーバ（版を戻したとき）。証明書は確かめてあるので、そのまま使う
            LinkLog.note("auth: \(target.displayName) は認証の口が無い古いサーバ")
        } catch {
            await connection.disconnect()
            throw error
        }
        return connection
    }

    /// サーバがトークンを受け付けなかったか。つなぎ直しても直らず、ペアリングし直すしかない
    static func isRefusal(_ error: any Error) -> Bool {
        switch error {
        case UnisonError.authenticationDenied:
            return true
        case UnisonError.transport(let payload):
            // トークン無しでつないだときの、最初の要求への error 応答（crates/lnx-server の serve::refuse）
            struct Refusal: Decodable { var code: String }
            return (try? JSONDecoder().decode(Refusal.self, from: Data(payload.utf8)))?.code == "unauthenticated"
        default:
            return false
        }
    }
}
