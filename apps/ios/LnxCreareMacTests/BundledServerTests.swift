import Foundation
import Testing
@testable import LnxCreare

/// ビルドした .app に lnx-server と LaunchAgent の plist が入っているか（scripts/embed-lnx-server.sh の仕事）。
/// テストの host は LnxCreare.app なので、Bundle.main がそれ
@Suite("同梱の lnx-server")
struct BundledServerTests {
    let app = Bundle.main.bundleURL

    @Test("plist は Contents/Library/LaunchAgents にあり、ラベルは server:install と同じ")
    func plist() throws {
        let url = app.appending(path: "Contents/Library/LaunchAgents/\(BundledServer.plistName)")
        let data = try Data(contentsOf: url)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == "tech.anycreative.lnx-server")
        #expect(plist["BundleProgram"] as? String == "Contents/MacOS/lnx-server")
        // launchd は ~ を展開しないので、ログの置き場はサーバが --log-file で展開する
        #expect(plist["ProgramArguments"] as? [String] == ["lnx-server", "--log-file", "~/Library/Logs/lnx-server.log"])
        #expect(plist["RunAtLoad"] as? Bool == true)
        // crash だけ立ち上がり直す。SIGTERM で畳んだ（exit 0）ときは起こし直さない
        let keepAlive = try #require(plist["KeepAlive"] as? [String: Any])
        #expect(keepAlive["SuccessfulExit"] as? Bool == false)
        #expect(plist["AssociatedBundleIdentifiers"] as? [String] == ["tech.anycreative.lnx"])
    }

    @Test("lnx-server の実行ファイルが Contents/MacOS にあり、走る")
    func executable() throws {
        let url = app.appending(path: "Contents/MacOS/lnx-server")
        #expect(FileManager.default.isExecutableFile(atPath: url.path))
        let process = Process()
        process.executableURL = url
        process.arguments = ["--help"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(out.contains("--local-addr"))
        // plist が渡す --log-file を受ける版が入っている（無い版だと clap が断り、KeepAlive で立て直し続ける）
        #expect(out.contains("--log-file"))
    }

    @Test("App Sandbox 時は runtime.lock の flock と endpoint.json の pid から稼働状態を組み立てる")
    func sandboxJobUsesRuntimeLockAndEndpointPid() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lnx-sb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let epURL = dir.appendingPathComponent("endpoint.json")
        try Data(#"{"protocol_version":1,"port":55000,"server_epoch":"e1","certificate_der":[1],"auth_token":"t","pid":7788}"#.utf8)
            .write(to: epURL)

        #expect(BundledServer.sandboxJob(stateDirectory: dir, endpointURL: epURL) == nil)

        let lockFD = Darwin.open(dir.appendingPathComponent("runtime.lock").path, O_CREAT | O_RDWR, 0o600)
        #expect(lockFD >= 0)
        defer { Darwin.close(lockFD) }
        #expect(flock(lockFD, LOCK_EX | LOCK_NB) == 0)

        let job = BundledServer.sandboxJob(stateDirectory: dir, endpointURL: epURL)
        #expect(job == LaunchdJob(state: "running", pid: 7788, lastExit: nil))
        #expect(job?.isRunning == true)
    }

    @Test("Info.plist の CFBundleIdentifier と表示名が tech.anycreative.lnx / Lnx Create")
    func bundleNamesAreLnxCreate() {
        #expect(Bundle.main.bundleIdentifier == "tech.anycreative.lnx")
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Lnx Create")
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String == "Lnx Create")
    }
}
