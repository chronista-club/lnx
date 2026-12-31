import Foundation
import Testing
@testable import LnxCreare

@Suite("3言語切り替えとスタンドアロン波形計算")
struct L10nAndStandaloneTests {
    @Test("既定言語は en、端末ロケール ja / de は自動追従し、保存値があれば最優先する")
    func languageResolution() {
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: []) == .en)
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: ["en-US"]) == .en)
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: ["fr-FR", "es-ES"]) == .en)
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: ["ja-JP", "en-US"]) == .ja)
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: ["de-DE", "en-US"]) == .de)
        #expect(AppLanguage.resolve(stored: nil, preferredLanguages: ["de-AT"]) == .de)
        #expect(AppLanguage.resolve(stored: "de", preferredLanguages: ["ja-JP"]) == .de)
        #expect(AppLanguage.resolve(stored: "en", preferredLanguages: ["ja-JP"]) == .en)
        #expect(AppLanguage.resolve(stored: "unknown", preferredLanguages: ["de-CH"]) == .de)
    }

    @Test("3言語すべてで主要な画面文言が空でなく切り替わる")
    func localizedStringsCoverThreeLanguages() {
        let en = L10n.standaloneSubtitle(.en)
        let ja = L10n.standaloneSubtitle(.ja)
        let de = L10n.standaloneSubtitle(.de)
        #expect(!en.isEmpty && !ja.isEmpty && !de.isEmpty)
        #expect(en != ja && en != de && ja != de)

        for lang in AppLanguage.allCases {
            #expect(!L10n.connectingStatus(.idle, target: nil, in: lang).isEmpty)
            #expect(!L10n.pairWithMacButton(lang).isEmpty)
            #expect(!L10n.exploreGearRackButton(count: 11, in: lang).isEmpty)
        }
    }

    @Test("音声 RMS とタッチ波紋の正規化計算が 0...1 に収まる")
    func audioWaveCalculations() {
        #expect(AudioWaveMath.rms([]) == 0)
        #expect(AudioWaveMath.rms([0, 0, 0, 0]) == 0)
        let half = AudioWaveMath.rms([0.5, -0.5, 0.5, -0.5])
        #expect(abs(half - 0.5) < 0.0001)

        let silentBar = AudioWaveMath.barLevel(index: 2, count: 16, time: 1.0, micLevel: 0.0, touchPulse: 0.0)
        let activeBar = AudioWaveMath.barLevel(index: 2, count: 16, time: 1.0, micLevel: 0.8, touchPulse: 0.5)
        #expect(silentBar >= 0.05 && silentBar <= 1.0)
        #expect(activeBar > silentBar && activeBar <= 1.0)
    }

    @Test("フィールドサーバ空一覧と汎用画面の 3 言語文言に開発用プレースホルダが残らない")
    func remoteServerStringsHaveNoDeveloperPlaceholders() {
        for lang in AppLanguage.allCases {
            let placeholder = L10n.remotePlaceholder(kind: "synth", in: lang)
            #expect(!placeholder.isEmpty)
            #expect(!placeholder.contains("素通し"))
            #expect(!placeholder.localizedCaseInsensitiveContains("will appear here"))
            #expect(!placeholder.localizedCaseInsensitiveContains("erscheint hier"))

            let empty = L10n.emptyRemoteServers(lang)
            #expect(!empty.isEmpty)
            #expect(empty != "登録されている他のサーバはありません")
            #expect(!empty.localizedCaseInsensitiveContains("stage"))
        }
    }

    @Test("PrivacyInfo.xcprivacy が必須理由 API（UserDefaults / FileTimestamp）を宣言して同梱される")
    func privacyManifestDeclaresRequiredReasonAPIs() throws {
        let url = try #require(
            Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        )
        let data = try Data(contentsOf: url)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(plist["NSPrivacyTracking"] as? Bool == false)
        let apis = try #require(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let reasonsByCategory = Dictionary(
            uniqueKeysWithValues: apis.compactMap { entry -> (String, [String])? in
                guard let cat = entry["NSPrivacyAccessedAPIType"] as? String,
                      let reasons = entry["NSPrivacyAccessedAPITypeReasons"] as? [String]
                else { return nil }
                return (cat, reasons)
            }
        )
        #expect(reasonsByCategory["NSPrivacyAccessedAPICategoryUserDefaults"]?.contains("CA92.1") == true)
        #expect(reasonsByCategory["NSPrivacyAccessedAPICategoryFileTimestamp"]?.contains("C617.1") == true)
    }

    @Test("UnisonFieldBridge は要求開始時と現在世代が一致するときだけ失敗時切断を許可する")
    func fieldBridgeGenerationGuard() {
        #expect(UnisonFieldBridge.shouldDisconnectAfterFailure(requestGeneration: 2, currentGeneration: 2))
        #expect(!UnisonFieldBridge.shouldDisconnectAfterFailure(requestGeneration: 2, currentGeneration: 3))
    }

    @Test("iOS 導入 1st View とペアリング案内文言が 3 言語で揃い、旧「起動時に出す」表記を含まない")
    func onboardingAndPairingCopyCoversThreeLanguagesAccurately() {
        let taglines = AppLanguage.allCases.map { L10n.onboardingHeroTagline($0) }
        #expect(taglines.allSatisfy { !$0.isEmpty })
        #expect(Set(taglines).count == AppLanguage.allCases.count)

        for lang in AppLanguage.allCases {
            let discoveredCTA = L10n.pairingPrimaryCTA(discoveredServer: "lnx-mac", isRepair: false, in: lang)
            #expect(discoveredCTA.contains("lnx-mac"))
            #expect(!L10n.pairingPrimaryCTA(discoveredServer: nil, isRepair: false, in: lang).isEmpty)

            let guide = L10n.pairingGuide(serverName: "lnx-mac", in: lang)
            #expect(!guide.contains("起動時に出す"))
            #expect(guide.contains("QR"))
        }
    }

    #if os(macOS)
    @Test("Mac 版デモ機材プレビューと 3 言語ステータス表記が破綻しない")
    func macDemoGearAndPhaseLocalization() {
        let demo = DemoGearPreview.rows
        #expect(demo.count == 4)
        #expect(demo.contains { $0.id == "roto" && $0.holder == "ladyland" && $0.phase == "active" })
        for lang in AppLanguage.allCases {
            #expect(!L10n.phaseTitle(.running(pid: 99), in: lang).isEmpty)
            #expect(!L10n.phaseBadge(.off, in: lang).isEmpty)
        }
        for lang in [AppLanguage.en, .de] {
            for row in demo {
                #expect(row.displayAssignment(in: lang) != "なし")
                if let note = row.displayNote(in: lang) {
                    #expect(!note.contains("模型なし") && !note.contains("接続していません"))
                }
            }
            #expect(RackUnitLiveState.waiting(assignedTo: "ladyland").badgeText(in: lang) != "ladyland 待")
        }
    }
    #endif
}
