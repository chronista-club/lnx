import Foundation
import Security
import Synchronization

/// サーバ名ごとの pin（leaf 証明書 DER）と、そのサーバに提示するペアリングトークンの置き場
protocol PinStore: Sendable {
    func certificate(for serverName: String) -> Data?
    /// トークンの無い頃にペアリングした pin には無い
    func token(for serverName: String) -> String?
    /// 過去に 1 台でもペアリング済み（トークン保存済み）の Mac があるか
    func hasAnyPairedServer() -> Bool
    /// 証明書とトークンは組で置き換える（token が nil なら、前のトークンは消す）
    func save(_ certificate: Data, token: String?, for serverName: String)
    func remove(for serverName: String)
}

/// 試験用。プロセスが終われば消える
final class MemoryPinStore: PinStore {
    private let pins = Mutex<[String: (certificate: Data, token: String?)]>([:])

    func certificate(for serverName: String) -> Data? { pins.withLock { $0[serverName]?.certificate } }
    func token(for serverName: String) -> String? { pins.withLock { $0[serverName]?.token } }
    func hasAnyPairedServer() -> Bool {
        pins.withLock { $0.values.contains { ($0.token?.isEmpty == false) } }
    }
    func save(_ certificate: Data, token: String?, for serverName: String) {
        pins.withLock { $0[serverName] = (certificate, token) }
    }
    func remove(for serverName: String) { _ = pins.withLock { $0.removeValue(forKey: serverName) } }
}

/// 読み出しを覚える置き場。画面は 0.5 秒ごとに pin の有無を見るので、毎回 Keychain（main thread の
/// SecItemCopyMatching）を読まない。無いことも覚える。保存・削除は下の置き場にも書く（deep レビュー P3-6）
final class CachedPinStore: PinStore {
    /// アプリ全体で 1 つ。窓（scene）ごとに作ると、ある窓の解除・ペアリングが他の窓の cache に届かない
    static let shared = CachedPinStore(KeychainPinStore())

    private let base: any PinStore
    private struct Cache {
        var certificates: [String: Data?] = [:]
        var tokens: [String: String?] = [:]
    }
    private let cache = Mutex(Cache())

    init(_ base: any PinStore) {
        self.base = base
    }

    func certificate(for serverName: String) -> Data? {
        if let hit = cache.withLock({ $0.certificates[serverName] }) { return hit }
        let read = base.certificate(for: serverName)
        cache.withLock { $0.certificates[serverName] = .some(read) }
        return read
    }

    func token(for serverName: String) -> String? {
        if let hit = cache.withLock({ $0.tokens[serverName] }) { return hit }
        let read = base.token(for: serverName)
        cache.withLock { $0.tokens[serverName] = .some(read) }
        return read
    }

    func hasAnyPairedServer() -> Bool {
        if cache.withLock({ $0.tokens.values.contains { ($0?.isEmpty == false) } }) {
            return true
        }
        return base.hasAnyPairedServer()
    }

    func save(_ certificate: Data, token: String?, for serverName: String) {
        base.save(certificate, token: token, for: serverName)
        cache.withLock {
            $0.certificates[serverName] = .some(certificate)
            $0.tokens[serverName] = .some(token)
        }
    }

    func remove(for serverName: String) {
        base.remove(for: serverName)
        cache.withLock {
            $0.certificates[serverName] = .some(nil)
            $0.tokens[serverName] = .some(nil)
        }
    }
}

/// 実物。Keychain の generic password（service 固定、account = サーバ名）。
/// トークンは別の項目に置く（証明書だけの古い項目をそのまま読める）
struct KeychainPinStore: PinStore {
    var service = "tech.anycreative.lnx.pin"
    private var tokenService: String { service + ".token" }

    func certificate(for serverName: String) -> Data? { read(service, serverName) }

    func token(for serverName: String) -> String? {
        read(tokenService, serverName).flatMap { String(data: $0, encoding: .utf8) }
    }

    func hasAnyPairedServer() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    func save(_ certificate: Data, token: String?, for serverName: String) {
        remove(for: serverName)
        add(certificate, service, serverName)
        if let token { add(Data(token.utf8), tokenService, serverName) }
    }

    func remove(for serverName: String) {
        SecItemDelete(baseQuery(service, serverName) as CFDictionary)
        SecItemDelete(baseQuery(tokenService, serverName) as CFDictionary)
    }

    private func read(_ service: String, _ serverName: String) -> Data? {
        var query = baseQuery(service, serverName)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private func add(_ value: Data, _ service: String, _ serverName: String) {
        var item = baseQuery(service, serverName)
        item[kSecValueData as String] = value
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { LinkLog.note("\(service) を保存できない: \(serverName) OSStatus \(status)") }
    }

    private func baseQuery(_ service: String, _ serverName: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverName,
        ]
    }
}
