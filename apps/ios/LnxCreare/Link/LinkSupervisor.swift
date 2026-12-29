import Foundation
import Observation

/// 常時接続の番人。つなぐ、名乗りと心拍を映す、切れたら間を置いてつなぎ直す。
/// iOS では背面に回ると接続は切れる — 「常時」の実際の意味は
/// 「前面にいる間は常時、戻ったら即つなぎ直す」（design 01）
@MainActor
@Observable
final class LinkSupervisor {
    private(set) var state: LinkState = .idle {
        didSet { LinkLog.note("state: \(state)") }
    }
    private(set) var heartbeat: Heartbeat?
    private(set) var servers: [RemoteServer] = []
    private(set) var target: LinkTarget?
    /// 一覧から選んだサーバ。選ぶと画面が切り替わる
    var selection: RemoteServer?

    private let transport: any LnxTransport
    private let pins: any PinStore
    private let backoff: BackoffPolicy
    /// 心拍が最初に届いたあと、この間なにも来なければ死んだとみなす
    private let heartbeatTimeout: Duration
    private var runner: Task<Void, Never>?
    /// 接続の世代。止める・解除・切り替えのたびに進め、古い世代のタスクには状態を書かせない。
    /// cancel と応答が競うと、遅れて戻った古い世代が connected を書き戻しうる
    /// （club-unison 2.2 までは待ちが cancel に応じず、なおさら起きた。deep レビュー P3-2）
    private var epoch = 0
    private var heartbeatCount = 0

    init(
        transport: any LnxTransport,
        pins: any PinStore,
        backoff: BackoffPolicy = BackoffPolicy(),
        heartbeatTimeout: Duration = .seconds(5)
    ) {
        self.transport = transport
        self.pins = pins
        self.backoff = backoff
        self.heartbeatTimeout = heartbeatTimeout
    }

    func start(target: LinkTarget) {
        LinkLog.note("start: \(target.displayName)")
        halt()
        self.target = target
        switch LinkTrust.decide(for: target, pins: pins) {
        case .needsPairing(let name):
            LinkLog.note("target: \(target.displayName) はペアリングが要る（\(name ?? "名前なし")）")
            heartbeat = nil
            state = .needsPairing(serverName: name)
        case .connect(let access):
            LinkLog.note("target: \(target.displayName) へつなぐ（\(access.trust == .skipVerify ? "skipVerify" : "pinned")\(access.token == nil ? "、トークン無し" : "")）")
            let epoch = epoch
            runner = Task { [weak self] in
                await self?.loop(target: target, access: access, epoch: epoch)
            }
        }
    }

    /// QR を読み終えた。今の先の QR なら pin を残してつなぎ直す。
    /// 名前が違う・今の先の名前が分からないときは受け取らない（pin を引けず、成功したように見えて固まるので）
    @discardableResult
    func paired(_ code: PairingCode) -> Bool {
        guard let target, case .host(_, _, let name?) = target, name == code.serverName else {
            LinkLog.note("paired: \(code.serverName) は今の先（\(target?.displayName ?? "なし")）の QR ではない")
            return false
        }
        LinkLog.note("paired: \(code.serverName)（証明書 \(code.certificate.count) バイト）")
        pins.save(code.certificate, token: code.token, for: code.serverName)
        start(target: target)
        return true
    }

    /// ペアリングをやめて、今の先へつなぎ直す（pin が残っていればそれで。無ければ needsPairing に戻るだけ）
    func cancelPairing() {
        if let target { start(target: target) }
    }

    /// ペアリング画面から戻れるか（今の先の pin が残っている）
    var canCancelPairing: Bool {
        guard case .host(_, _, let name?) = target else { return false }
        return pins.certificate(for: name) != nil
    }

    /// LAN の先へのつなぎ直しが続けて失敗している。経路が変わって（USB を抜いた、Wi-Fi が変わった）アドレスが
    /// 古い恐れがあるので、RootView が Finder に解き直しを頼む（同じアドレスを叩き続けない。2026-11-23 の実機の例）
    var needsFreshAddress: Bool {
        guard case .host = target, case .reconnecting(let attempt, _) = state else { return false }
        return attempt >= 2
    }

    /// 見つかった先へ張り替えるか。つながっていて健全な間は、同じサーバ（名前が同じ）の別のアドレスには張り替えない。
    /// Wi-Fi と USB の両方があると、Bonjour の変化で解き直すたびに解けるアドレスが入れ替わり、つながったまま
    /// 経路を行き来していた（2026-11-23 の実機、4 秒で 2 回）。張り替えるのはつなぎ直しに入ってから
    func shouldSwitch(to candidate: LinkTarget) -> Bool {
        guard let target else { return true }
        if candidate == target { return false }
        if case .connected = state, LnxFinder.isSameServer(candidate, target) { return false }
        return true
    }

    /// ペアリングを解除できるか（今の先が LAN のサーバ）
    var canUnpair: Bool {
        if case .host(_, _, _?) = target { return true }
        return false
    }

    /// ペアリングを解除する。pin を消して接続を畳み、ペアリング画面へ（LAN の先だけ）
    func unpair() {
        guard case .host(_, _, let name?) = target else { return }
        LinkLog.note("unpair: \(name) の pin を消す")
        pins.remove(for: name)
        halt()
        heartbeat = nil
        selection = nil
        state = .needsPairing(serverName: name)
    }

    /// ペアリングをやり直す（サーバの証明書が変わって pin が合わないとき）。LAN の先だけ
    func requestPairing() {
        guard case .host(_, _, let name) = target else { return }
        halt()
        heartbeat = nil
        state = .needsPairing(serverName: name)
    }

    /// つなぎ直しの待ちを飛ばして、今すぐつなぎにいく（前面に戻ったとき。design 01「戻ったら即つなぎ直す」）。
    /// 待っている（reconnecting）か、止まっている（idle）ときだけ
    func reconnectNow() {
        guard let target else { return }
        switch state {
        case .reconnecting, .idle:
            LinkLog.note("reconnectNow: \(target.displayName)")
            start(target: target)
        case .connecting, .connected, .needsPairing:
            break
        }
    }

    func stop() {
        halt()
        state = .idle
        heartbeat = nil
        servers = []
    }

    /// 今の世代を終わらせる（走っているタスクは以後、状態を書かない）。前の世代の心拍・一覧は残さない
    private func halt() {
        epoch += 1
        runner?.cancel()
        runner = nil
        heartbeat = nil
        servers = []
    }

    private func isCurrent(_ epoch: Int) -> Bool {
        epoch == self.epoch && !Task.isCancelled
    }

    private func loop(target: LinkTarget, access: LinkAccess, epoch: Int) async {
        var attempt = 0
        while isCurrent(epoch) {
            attempt += 1
            state = .connecting(attempt: attempt)
            do {
                let session = try await transport.connect(to: target, access: access)
                guard isCurrent(epoch) else {
                    await session.close()
                    break
                }
                let welcome: Welcome
                do {
                    welcome = try await session.hello(Hello(client: AppInfo.name, clientVersion: AppInfo.version))
                } catch {
                    await session.close()
                    throw error
                }
                guard isCurrent(epoch) else {
                    await session.close()
                    break
                }
                attempt = 0
                heartbeatCount = 0
                state = .connected(welcome)
                await run(session, epoch: epoch)
                if isCurrent(epoch) {
                    heartbeat = nil
                    servers = []
                }
            } catch is CancellationError {
                break
            } catch {
                LinkLog.note("connect failed: \(target.displayName) \(error)")
                // トークンが無い（古いペアリング）か、サーバが作り直した。つなぎ直しても直らないので QR へ案内する
                if isCurrent(epoch), LinkAccess.isRefusal(error), case .host(_, _, let name) = target {
                    state = .needsPairing(serverName: name)
                    return
                }
            }
            guard isCurrent(epoch) else { break }
            let shown = Swift.max(attempt, 1)
            let delay = backoff.delay(attempt: shown)
            state = .reconnecting(attempt: shown, delay: delay)
            do {
                try await Task.sleep(for: delay)
            } catch {
                break
            }
        }
    }

    /// 開いた窓を見張る。心拍・一覧・切断・無音のどれかが終わったら畳む。
    /// 子タスクは nonisolated にして、状態の更新だけ MainActor のメソッドへ渡す
    /// （`@MainActor` 付きの閉包を addTask に渡すと Swift 6 の isolation checker が解けない）
    private func run(_ session: any LnxSession, epoch: Int) async {
        let timeout = heartbeatTimeout
        // 子のどれが先に終わったか（= 切れたと気づいた理由）を足跡に残す
        await withTaskGroup(of: String.self) { group in
            group.addTask { [weak self] in
                for await beat in await session.heartbeats() {
                    guard let self else { return "見張りの持ち主が居ない" }
                    await self.record(beat, epoch: epoch)
                }
                return "heartbeat の流れが終わった"
            }
            group.addTask { [weak self] in
                if let list = try? await session.listServers() {
                    await self?.update(servers: list, epoch: epoch)
                }
                for await servers in await session.registryChanges() {
                    await self?.update(servers: servers, epoch: epoch)
                }
                return "一覧の流れが終わった"
            }
            group.addTask {
                await session.waitUntilDisconnected()
                return "切断の知らせ（.disconnected）"
            }
            group.addTask { [weak self] in
                // 無音の見張り。最初の心拍が来てから数え始める
                while !Task.isCancelled {
                    guard let self else { return "見張りの持ち主が居ない" }
                    let before = await self.heartbeatCount
                    do { try await Task.sleep(for: timeout) } catch { return "見張りを止めた" }
                    if before > 0, await self.heartbeatCount == before { return "heartbeat が \(timeout) 無い" }
                }
                return "見張りを止めた"
            }
            let reason = await group.next() ?? "不明"
            if isCurrent(epoch) { LinkLog.note("切れた: \(reason)") }
            group.cancelAll()
        }
        await session.close()
    }

    private func record(_ beat: Heartbeat, epoch: Int) {
        guard epoch == self.epoch else { return }
        heartbeat = beat
        heartbeatCount += 1
    }

    private func update(servers: [RemoteServer], epoch: Int) {
        guard epoch == self.epoch else { return }
        self.servers = servers
    }
}
