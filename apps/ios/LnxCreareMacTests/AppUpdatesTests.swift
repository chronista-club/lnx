import Foundation
import Sparkle
import Testing
@testable import LnxCreare

@MainActor
@Suite("AppUpdater")
struct AppUpdatesTests {
    private func makeItem(version: String = "170", shortVersion: String = "0.4.0") throws -> SUAppcastItem {
        try #require(
            SUAppcastItem(dictionary: [
                "sparkle:shortVersionString": shortVersion,
                "enclosure": [
                    "url": "https://example.invalid/LnxCreare.dmg",
                    "sparkle:version": version,
                ],
            ])
        )
    }

    @Test("gentle reminders を有効にし、起動直後を含めて定期確認で勝手にダイアログを出さない", arguments: [false, true])
    func gentleRemindersSuppressAutomaticModal(immediateFocus: Bool) throws {
        let updater = AppUpdater(startUpdater: false)
        let driver: any SPUStandardUserDriverDelegate = updater
        #expect(driver.supportsGentleScheduledUpdateReminders == true)
        let item = try makeItem()
        #expect(
            driver.standardUserDriverShouldHandleShowingScheduledUpdate?(
                item, andInImmediateFocus: immediateFocus
            ) == false
        )
    }

    @Test("バックグラウンド通知を受け取ると availableUpdateVersion に版を保持し、確認・終了で消す")
    func tracksAvailableVersionQuietly() throws {
        let updater = AppUpdater(startUpdater: false)
        let item = try makeItem(version: "170", shortVersion: "0.4.0")

        // Sparkle 自身が標準ダイアログを出す場合（手動確認）は重複バッジを残さない
        updater.recordScheduledUpdate(handleShowingUpdate: true, version: item.displayVersionString)
        #expect(updater.availableUpdateVersion == nil)

        // 定期確認で gentle reminder が引き受けた場合は版を記録する
        updater.recordScheduledUpdate(handleShowingUpdate: false, version: item.displayVersionString)
        #expect(updater.availableUpdateVersion == "0.4.0")

        updater.standardUserDriverDidReceiveUserAttention(forUpdate: item)
        #expect(updater.availableUpdateVersion == nil)

        updater.recordScheduledUpdate(handleShowingUpdate: false, version: item.displayVersionString)
        #expect(updater.availableUpdateVersion == "0.4.0")
        updater.standardUserDriverWillFinishUpdateSession()
        #expect(updater.availableUpdateVersion == nil)
    }
}
