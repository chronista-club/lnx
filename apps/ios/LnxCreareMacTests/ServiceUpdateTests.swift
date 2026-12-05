import Testing
@testable import LnxCreare

@Suite("BundledServiceUpdate")
struct ServiceUpdateTests {
    let bundledExec = "/Applications/LnxCreare.app/Contents/MacOS/lnx-server"

    @Test("semver 比較: 数値ドット区切りの版だけを単調比較し、非数値は新しいとみなさない")
    func semverComparison() {
        #expect(isNewerVersion("0.4.0", than: "0.3.0"))
        #expect(isNewerVersion("0.10.0", than: "0.9.0"))
        #expect(isNewerVersion("1.0.0", than: "0.99.9"))
        #expect(!isNewerVersion("0.3.0", than: "0.3.0"))
        #expect(!isNewerVersion("0.3.0", than: "0.4.0"))
        #expect(!isNewerVersion("0.4.0-alpha1", than: "0.3.0"))
        #expect(!isNewerVersion("0.4.0", than: "dev"))
    }

    @Test("同梱版が新しく、誰も lease を握っていなければ今すぐ再起動する")
    func restartsImmediatelyWhenIdle() {
        let decision = bundledServiceUpdate(
            phase: .running(pid: 500),
            runningVersion: "0.3.0",
            runningExecutable: bundledExec,
            bundledVersion: "0.4.0",
            bundledExecutable: bundledExec,
            activeHolders: [],
            triedVersion: nil
        )
        #expect(decision == .restartNow)
    }

    @Test("誰かが Gear lease を握っている間は切らずに空くのを待つ")
    func waitsWhileAppsHoldLeases() {
        let decision = bundledServiceUpdate(
            phase: .running(pid: 500),
            runningVersion: "0.3.0",
            runningExecutable: bundledExec,
            bundledVersion: "0.4.0",
            bundledExecutable: bundledExec,
            activeHolders: ["vp", "ladyland", "vp", "—", "この画面"],
            triedVersion: nil
        )
        #expect(decision == .waitForQuiet(holders: ["ladyland", "vp"]))
    }

    @Test("同じ版で試行済み・別バイナリ・古い同梱版・server:install 常駐では自動再起動しない")
    func skipsWhenIneligible() {
        // 既に 0.4.0 で 1 度試した
        #expect(
            bundledServiceUpdate(
                phase: .running(pid: 500),
                runningVersion: "0.3.0",
                runningExecutable: bundledExec,
                bundledVersion: "0.4.0",
                bundledExecutable: bundledExec,
                activeHolders: [],
                triedVersion: "0.4.0"
            ) == .none
        )
        // 開発用の別バイナリが走っている
        #expect(
            bundledServiceUpdate(
                phase: .running(pid: 500),
                runningVersion: "0.3.0",
                runningExecutable: "/Users/someone/.local/share/lnx-server/bin/lnx-server",
                bundledVersion: "0.4.0",
                bundledExecutable: bundledExec,
                activeHolders: [],
                triedVersion: nil
            ) == .none
        )
        // 同梱版の方が古い / 同じ
        #expect(
            bundledServiceUpdate(
                phase: .running(pid: 500),
                runningVersion: "0.4.0",
                runningExecutable: bundledExec,
                bundledVersion: "0.3.0",
                bundledExecutable: bundledExec,
                activeHolders: [],
                triedVersion: nil
            ) == .none
        )
        // server:install の常駐
        #expect(
            bundledServiceUpdate(
                phase: .legacy(running: true),
                runningVersion: "0.3.0",
                runningExecutable: bundledExec,
                bundledVersion: "0.4.0",
                bundledExecutable: bundledExec,
                activeHolders: [],
                triedVersion: nil
            ) == .none
        )
    }
}
