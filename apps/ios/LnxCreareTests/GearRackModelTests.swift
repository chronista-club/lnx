import Foundation
import Testing
@testable import LnxCreare

@Suite("GearCatalog & RackKdlParser")
struct GearRackModelTests {
    static let repoRoot = URL(filePath: #filePath)
        .deletingLastPathComponent() // LnxCreareTests
        .deletingLastPathComponent() // ios
        .deletingLastPathComponent() // apps
        .deletingLastPathComponent() // lnx (repoRoot)

    @Test("GearCatalog は maru・FGDP-50 を含む全 11 種のメーカー・モデル・種別・capability・実寸を持ち、実ファイルの gear.json / .blend と一致する")
    func catalogHasAllElevenGearsAndMatchesGearJSON() throws {
        #expect(GearCatalog.entries.count == 11)
        for entry in GearCatalog.entries {
            #expect(!entry.maker.isEmpty)
            #expect(!entry.model.isEmpty)
            #expect(!entry.kind.isEmpty)
            #expect(!entry.capabilities.isEmpty)
            #expect(entry.widthMM > 0 && entry.depthMM > 0 && entry.heightMM > 0)
            #expect(!entry.model.contains(entry.maker))

            let jsonURL = Self.repoRoot.appending(path: "gear/\(entry.id)/gear.json")
            let blendURL = Self.repoRoot.appending(path: "gear/\(entry.id)/\(entry.id).blend")
            if entry.hasModel3D {
                #expect(FileManager.default.fileExists(atPath: jsonURL.path), "missing \(jsonURL.path)")
                #expect(FileManager.default.fileExists(atPath: blendURL.path), "missing \(blendURL.path)")
                let data = try Data(contentsOf: jsonURL)
                let json = try #require(
                    try JSONSerialization.jsonObject(with: data) as? [String: Any]
                )
                #expect(json["maker"] as? String == entry.maker)
                #expect(json["model"] as? String == entry.model)
                let size = try #require((json["size"] as? [NSNumber])?.map(\.doubleValue))
                #expect(size == [entry.widthMM, entry.depthMM, entry.heightMM])
            } else {
                #expect(entry.id == "maru")
                #expect(!FileManager.default.fileExists(atPath: jsonURL.path))
            }
        }
        // Multi-unit サフィックス（maru#2 等）でもベース資産を引けること
        #expect(GearCatalog.entry(for: "fgdp#2")?.model == "FGDP-50")
    }

    @Test("Rack プロファイル KDL（default / Studio）を解釈し、スロット順序とアプリ割当を復元する")
    func parsesRackProfilesAndMatchesExampleFile() throws {
        let exampleURL = Self.repoRoot.appending(path: "config/examples/rack-default.kdl")
        #expect(FileManager.default.fileExists(atPath: exampleURL.path))

        let parsedFromFile = try RackKdlParser.parse(String(contentsOf: exampleURL, encoding: .utf8))
        #expect(parsedFromFile == RackPresets.example)
        #expect(parsedFromFile.activeProfile == "default")
        #expect(parsedFromFile.profiles.count == 2)

        let def = try #require(parsedFromFile.profile(named: "default"))
        #expect(def.slots.first == RackSlotSpec(gearID: "fgdp", assignedTo: "vantage-point"))
        #expect(def.slots.contains(RackSlotSpec(gearID: "l6max", assignedTo: nil)))

        let studio = try #require(parsedFromFile.profile(named: "Studio"))
        #expect(studio.slots.first == RackSlotSpec(gearID: "l6max", assignedTo: nil))
        #expect(studio.slots.contains(RackSlotSpec(gearID: "keystage", assignedTo: "darknight")))
    }

    @Test("RackKdlParser の異常系（ヘッダ欠落・存在しない active プロファイル・重複スロット・未閉クォート）を拒否する")
    func rejectsInvalidRackKdl() {
        #expect(throws: RackKdlError.missingRackHeader) {
            try RackKdlParser.parse("// comment only\n")
        }
        #expect(throws: RackKdlError.missingActiveProfile("Ghost")) {
            try RackKdlParser.parse("""
                rack active="Ghost" {
                    profile "default" {
                    }
                }
                """)
        }
        #expect(throws: RackKdlError.self) {
            try RackKdlParser.parse("""
                rack active="default" {
                    profile "default" {
                        slot "fgdp"
                        slot "fgdp"
                    }
                }
                """)
        }
        #expect(throws: RackKdlError.self) {
            try RackKdlParser.parse("rack active=\"unclosed {\n}")
        }
    }
}
