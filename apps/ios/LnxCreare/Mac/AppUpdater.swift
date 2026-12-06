#if os(macOS)
import Foundation
import Observation

#if canImport(Sparkle) && !LNX_APP_STORE
import Combine
import Sparkle

// アプリ本体の更新（Sparkle 2 + gentle reminders）。
// 演奏・作業中に自動でモーダルダイアログを割り込ませず、メニューバーとコクピット上部に控えめに知らせる。
@MainActor
@Observable
final class AppUpdater: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    private(set) var isAvailable = false
    private(set) var canCheckForUpdates = false
    private(set) var availableUpdateVersion: String?

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var cancellable: AnyCancellable?

    static var shouldStartInCurrentEnvironment: Bool {
        // テストホスト実行中や DerivedData の開発ビルドでは updater を起動しない
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return false
        }
        guard BundledServer.isInstalled(Bundle.main.bundleURL) else {
            return false
        }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              !feed.isEmpty
        else {
            return false
        }
        return true
    }

    init(startUpdater: Bool = AppUpdater.shouldStartInCurrentEnvironment) {
        super.init()
        guard startUpdater else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        self.controller = controller
        self.isAvailable = true
        self.cancellable = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] canCheck in
                MainActor.assumeIsolated {
                    self?.canCheckForUpdates = canCheck
                }
            }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        // 起動直後やアイドル復帰も含め、定期確認から自動でダイアログを出さない（手動の checkForUpdates 時のみ表示）
        false
    }

    func recordScheduledUpdate(handleShowingUpdate: Bool, version: String) {
        guard !handleShowingUpdate else { return }
        availableUpdateVersion = version
    }

    func clearAvailableUpdate() {
        availableUpdateVersion = nil
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        recordScheduledUpdate(handleShowingUpdate: handleShowingUpdate, version: update.displayVersionString)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        clearAvailableUpdate()
    }

    func standardUserDriverWillFinishUpdateSession() {
        clearAvailableUpdate()
    }
}
#else
// Mac App Store / TestFlight 配信版（Sparkle 非同梱、Guideline 2.5.2 準拠）。更新は App Store に委ねる。
@MainActor
@Observable
final class AppUpdater {
    let isAvailable = false
    let canCheckForUpdates = false
    private(set) var availableUpdateVersion: String?

    static var shouldStartInCurrentEnvironment: Bool { false }

    init(startUpdater: Bool = false) {}

    func checkForUpdates() {}

    func recordScheduledUpdate(handleShowingUpdate: Bool, version: String) {}

    func clearAvailableUpdate() {
        availableUpdateVersion = nil
    }
}
#endif
#endif
