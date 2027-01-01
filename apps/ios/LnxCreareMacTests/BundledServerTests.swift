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
        #expect(plist["ProgramArguments"] as? [String] == ["lnx-server", "--log-file", "~/.local/state/chronista/log/lnx-server.kdl.log"])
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

    @Test("Mac アプリ本体の LC_RPATH に @executable_path/../Frameworks が入り、全 @rpath 依存が .app 内で解決できる")
    func executableRpathsResolveEmbeddedFrameworksWithoutDyldEnv() async throws {
        let appRealPath = app.resolvingSymlinksInPath().path
        let execURL = try #require(Bundle.main.executableURL).resolvingSymlinksInPath()
        let execDir = execURL.deletingLastPathComponent()

        func extractRpaths(from binaryURL: URL) async throws -> [String] {
            let loadCmds = try #require(await Command.run("/usr/bin/otool", ["-l", binaryURL.path]))
            #expect(loadCmds.status == 0)
            var result: [String] = []
            let lines = loadCmds.output.components(separatedBy: "\n")
            for (idx, line) in lines.enumerated() where line.contains("cmd LC_RPATH") {
                for lookahead in lines[(idx + 1)..<min(lines.count, idx + 5)] {
                    let trimmed = lookahead.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("path ") {
                        let raw = String(trimmed.dropFirst("path ".count))
                        let path = raw.components(separatedBy: " (offset ").first ?? raw
                        result.append(path)
                        break
                    }
                }
            }
            return result
        }

        func extractSelfInstallName(from binaryURL: URL) async throws -> String? {
            let idOut = try #require(await Command.run("/usr/bin/otool", ["-D", binaryURL.path]))
            guard idOut.status == 0 else { return nil }
            let lines = idOut.output
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return lines.count >= 2 ? lines[1] : nil
        }

        let execRpaths = try await extractRpaths(from: execURL)
        #expect(
            execRpaths.contains("@executable_path/../Frameworks"),
            "macOS バンドルは Contents/Frameworks を解決するため @executable_path/../Frameworks が必須（現在: \(execRpaths)）"
        )

        // Debug ビルド (ENABLE_DEBUG_DYLIB=YES) では実行ファイルが stub になり、実体のリンク依存は <Exec>.debug.dylib に入る
        var binaries: [URL] = [execURL]
        let debugDylibURL = execDir.appendingPathComponent("\(execURL.lastPathComponent).debug.dylib")
        if FileManager.default.fileExists(atPath: debugDylibURL.path) {
            binaries.append(debugDylibURL.resolvingSymlinksInPath())
        }

        var sawSparkle = false
        for binURL in binaries {
            let ownRpaths = binURL == execURL ? execRpaths : try await extractRpaths(from: binURL)
            // DerivedData 等の絶対 LC_RPATH を除外し、バンドル相対 (@executable_path / @loader_path) のみで解決できるか検証する
            let bundleRelativeRpaths = (execRpaths + ownRpaths).filter {
                $0.hasPrefix("@executable_path") || $0.hasPrefix("@loader_path")
            }
            let selfInstallName = try await extractSelfInstallName(from: binURL)

            let linked = try #require(await Command.run("/usr/bin/otool", ["-L", binURL.path]))
            #expect(linked.status == 0)
            let rpathDeps = linked.output
                .components(separatedBy: "\n")
                .dropFirst()
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .compactMap { $0.components(separatedBy: " (").first }
                .filter { $0.hasPrefix("@rpath/") && $0 != selfInstallName }

            let loaderDir = binURL.deletingLastPathComponent().path
            for dep in rpathDeps {
                if dep.hasPrefix("@rpath/Sparkle.framework/") {
                    sawSparkle = true
                }
                let suffix = String(dep.dropFirst("@rpath/".count))
                let resolved = bundleRelativeRpaths.contains { rpath in
                    let base: String
                    if rpath.hasPrefix("@executable_path") {
                        base = execDir.path + String(rpath.dropFirst("@executable_path".count))
                    } else if rpath.hasPrefix("@loader_path") {
                        base = loaderDir + String(rpath.dropFirst("@loader_path".count))
                    } else {
                        return false
                    }
                    let candidate = URL(fileURLWithPath: base)
                        .appendingPathComponent(suffix)
                        .resolvingSymlinksInPath()
                    return FileManager.default.fileExists(atPath: candidate.path)
                        && candidate.path.hasPrefix(appRealPath + "/")
                }
                #expect(
                    resolved,
                    "\(binURL.lastPathComponent) の \(dep) が .app 内のバンドル相対 LC_RPATH (\(bundleRelativeRpaths)) だけで解決できません"
                )
            }
        }

        #expect(sawSparkle, "LnxCreare (macOS) は @rpath/Sparkle.framework をリンクしているはず")
    }

    @Test("同梱 lnx CLI が Contents/MacOS にあり、空白入りパスのセットアップコマンドと MCP JSON が正しい")
    func bundledCliAndSetupHelpers() throws {
        let cliURL = BundledCliSetup.cliExecutableURL(bundleURL: app)
        #expect(FileManager.default.isExecutableFile(atPath: cliURL.path))

        let spacedPath = "/Applications/Lnx Create.app/Contents/MacOS/lnx"
        let cmd = BundledCliSetup.symlinkCommand(cliPath: spacedPath)
        #expect(cmd == "mkdir -p ~/.local/bin && ln -sf '/Applications/Lnx Create.app/Contents/MacOS/lnx' ~/.local/bin/lnx")

        let quotedPath = "/Applications/O'Brien/Lnx Create.app/Contents/MacOS/lnx"
        let quotedCmd = BundledCliSetup.symlinkCommand(cliPath: quotedPath)
        #expect(quotedCmd.contains("O'\\''Brien"))

        let jsonString = BundledCliSetup.mcpConfigJSON(cliPath: spacedPath)
        let parsed = try #require(
            JSONSerialization.jsonObject(with: Data(jsonString.utf8)) as? [String: Any]
        )
        let servers = try #require(parsed["mcpServers"] as? [String: Any])
        let lnx = try #require(servers["lnx"] as? [String: Any])
        #expect(lnx["command"] as? String == spacedPath)
        #expect(lnx["args"] as? [String] == ["mcp"])
    }
}
