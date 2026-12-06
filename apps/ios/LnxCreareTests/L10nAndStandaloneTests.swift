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
            #expect(!L10n.exploreGearDeskButton(count: 11, in: lang).isEmpty)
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
            #expect(DeskGearLiveState.waiting(assignedTo: "ladyland").badgeText(in: lang) != "ladyland 待")
        }
    }
    #endif
}
