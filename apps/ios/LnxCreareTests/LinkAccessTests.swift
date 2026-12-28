import Foundation
import Testing
import UnisonClient
@testable import LnxCreare

/// 接続の開き方 — 手元のサーバからトークンを受け取る、断られたことを見分ける
@Suite("LinkAccess")
struct LinkAccessTests {
    let certificate = PairingCodeTests().der
    let remote = LinkTarget.host("192.168.0.2", port: 12730, name: "lnx-mac")

    private func source(token: String?) -> FakePairingSource {
        let code = PairingCode(serverName: "lnx-mac", certificate: certificate, token: token)
        return FakePairingSource(info: PairingInfo(url: code.string, name: "lnx-mac", cert: PairingCodeTests.certText))
    }

    @Test("同じ機械なら、手元用の口からトークンを受け取り、証明書にも pin する")
    func localDaemonGetsToken() async {
        let access = await LinkAccess(trust: .skipVerify)
            .resolved(for: .localDaemon(port: 1), local: source(token: PairingCodeTests.token))
        #expect(access == LinkAccess(trust: .pinned(certificate), token: PairingCodeTests.token))
    }

    @Test("トークンを出さない古いサーバや、手元用の口が無いときは元のまま")
    func localDaemonWithoutToken() async {
        let access = LinkAccess(trust: .skipVerify)
        #expect(await access.resolved(for: .localDaemon(port: 1), local: source(token: nil)) == access)
        #expect(await access.resolved(for: .localDaemon(port: 1), local: UnreachablePairingSource()) == access)
    }

    @Test("LAN のサーバには、手元のサーバのトークンを使わない")
    func remoteHostIsUntouched() async {
        let access = LinkAccess(trust: .pinned(Data([1])))
        #expect(await access.resolved(for: remote, local: source(token: PairingCodeTests.token)) == access)
    }

    @Test("トークンを持つ値は、文字列にしても中身を出さない")
    func hidesToken() async throws {
        let token = PairingCodeTests.token
        let info = try await source(token: token).fetch()
        #expect(info.url.contains(token))
        let access = LinkAccess(trust: .skipVerify, token: token)
        let values: [Any] = [
            access, LinkTrust.connect(access), info,
            try PairingCode(parsing: info.url), PairingOffer(serverName: "lnx-mac", url: info.url),
        ]
        for value in values {
            #expect(!String(describing: value).contains(token))
            #expect(!String(reflecting: value).contains(token))
        }
    }

    @Test("トークンを断られたことを、ほかの失敗と見分ける")
    func recognizesRefusal() {
        #expect(LinkAccess.isRefusal(UnisonError.authenticationDenied))
        #expect(LinkAccess.isRefusal(UnisonError.transport(#"{"code":"unauthenticated","message":"pairing token required"}"#)))
        #expect(!LinkAccess.isRefusal(UnisonError.transport("unauthenticated")))
        #expect(!LinkAccess.isRefusal(UnisonError.transport(#"{"code":"other"}"#)))
        #expect(!LinkAccess.isRefusal(UnisonError.notConnected))
        #expect(!LinkAccess.isRefusal(LinkTimeout(seconds: 1)))
    }
}

private struct UnreachablePairingSource: PairingSource {
    func fetch() async throws -> PairingInfo { throw UnisonError.notConnected }
}
