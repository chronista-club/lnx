import Foundation
import Synchronization
import Testing
@testable import LnxCreare

/// サーバ名ごとの pin（leaf 証明書 DER）の置き場
@Suite("PinStore")
struct PinStoreTests {
    @Test("memory: 保存・読み出し・上書き・削除")
    func memory() {
        let store = MemoryPinStore()
        exercise(store)
    }

    @Test("Keychain: 保存・読み出し・上書き・削除")
    func keychain() {
        // 本物の pin と混ざらないよう、試験ごとに service を分ける
        let store = KeychainPinStore(service: "tech.anycreative.lnx.pin.test.\(UUID().uuidString)")
        exercise(store)
    }

    @Test("cache: 保存・読み出し・上書き・削除（下の置き場と同じ振る舞い）")
    func cached() {
        exercise(CachedPinStore(MemoryPinStore()))
    }

    @Test("cache: 同じ名前は一度しか下の置き場を読まない（無いことも覚える）")
    func cacheReadsOnce() {
        let base = CountingPinStore()
        base.save(Data([1]), for: "lnx-mac")
        let store = CachedPinStore(base)
        for _ in 0..<5 {
            #expect(store.certificate(for: "lnx-mac") == Data([1]))
            #expect(store.certificate(for: "other") == nil)
        }
        #expect(base.reads == 2)
    }

    @Test("cache: 保存・削除は下の置き場にも書く")
    func cacheWritesThrough() {
        let base = MemoryPinStore()
        let store = CachedPinStore(base)
        store.save(Data([3]), for: "lnx-mac")
        #expect(base.certificate(for: "lnx-mac") == Data([3]))
        store.remove(for: "lnx-mac")
        #expect(base.certificate(for: "lnx-mac") == nil)
    }

    @Test("cache: トークンも一度しか下の置き場を読まない")
    func cacheReadsTokenOnce() {
        let base = CountingPinStore()
        base.save(Data([1]), token: "t", for: "lnx-mac")
        let store = CachedPinStore(base)
        for _ in 0..<5 {
            #expect(store.token(for: "lnx-mac") == "t")
            #expect(store.token(for: "other") == nil)
        }
        #expect(base.reads == 2)
    }

    private func exercise(_ store: some PinStore) {
        #expect(store.token(for: "lnx-mac") == nil)
        #expect(store.hasAnyPairedServer() == false || store is KeychainPinStore)
        store.save(Data([1]), token: "first", for: "lnx-mac")
        #expect(store.hasAnyPairedServer() == true)
        #expect(store.token(for: "lnx-mac") == "first")
        store.save(Data([1]), token: "second", for: "lnx-mac")
        #expect(store.token(for: "lnx-mac") == "second")
        #expect(store.token(for: "other") == nil)
        // トークンの無い QR で上書きしたら、前のトークンは残さない
        store.save(Data([1]), token: nil, for: "lnx-mac")
        #expect(store.certificate(for: "lnx-mac") == Data([1]))
        #expect(store.token(for: "lnx-mac") == nil)
        if !(store is KeychainPinStore) {
            #expect(store.hasAnyPairedServer() == false)
        }
        store.save(Data([1]), token: "third", for: "lnx-mac")
        store.remove(for: "lnx-mac")
        #expect(store.token(for: "lnx-mac") == nil)

        #expect(store.certificate(for: "lnx-mac") == nil)
        store.save(Data([1, 2, 3]), for: "lnx-mac")
        #expect(store.certificate(for: "lnx-mac") == Data([1, 2, 3]))
        #expect(store.certificate(for: "other") == nil)
        store.save(Data([4, 5]), for: "lnx-mac")
        #expect(store.certificate(for: "lnx-mac") == Data([4, 5]))
        store.remove(for: "lnx-mac")
        #expect(store.certificate(for: "lnx-mac") == nil)
    }
}

/// 読み出しを数える置き場（cache の試験用）
final class CountingPinStore: PinStore {
    private let base = MemoryPinStore()
    private let count = Mutex(0)
    var reads: Int { count.withLock { $0 } }

    func certificate(for serverName: String) -> Data? {
        count.withLock { $0 += 1 }
        return base.certificate(for: serverName)
    }
    func token(for serverName: String) -> String? {
        count.withLock { $0 += 1 }
        return base.token(for: serverName)
    }
    func hasAnyPairedServer() -> Bool { base.hasAnyPairedServer() }
    func save(_ certificate: Data, token: String?, for serverName: String) {
        base.save(certificate, token: token, for: serverName)
    }
    func remove(for serverName: String) { base.remove(for: serverName) }
}

extension PinStore {
    /// トークンの無い頃のペアリング
    func save(_ certificate: Data, for serverName: String) { save(certificate, token: nil, for: serverName) }
}
