import CoreGraphics
import Foundation
import Testing
@testable import LnxCreare

@Suite("club-field SSOT Schema, 4-Tier Address & Orthogonal Node Flow Layout")
struct FieldCockpitTests {
    @Test("4段階アドレスが Rust FieldAddress と同じスコープと Hub 公開可否を返す")
    func fourTierAddressClassification() {
        let loopback = FieldAddress.parse("#studio")
        #expect(loopback?.canonical == "#studio")
        #expect(loopback?.scope == .loopback)
        #expect(loopback?.isHubPublishable == false)

        let lan = FieldAddress.parse("@mito-mba.local#studio")
        #expect(lan?.canonical == "@mito-mba.local#studio")
        #expect(lan?.scope == .lan)
        #expect(lan?.isHubPublishable == false)

        let shared = FieldAddress.parse("@mako#studio")
        #expect(shared?.scope == .hubShared)
        #expect(shared?.isHubPublishable == true)

        let world = FieldAddress.parse("@world#field")
        #expect(world?.scope == .hubPublic)
        #expect(world?.isHubPublishable == true)

        let dotted = FieldAddress.parse("@box.internal#jam")
        #expect(dotted?.scope == .lan)
        #expect(dotted?.isHubPublishable == false)

        for invalid in ["", "studio", "@local", "#", "@mako#", "@#studio", "mako#studio", "#a#b", " #studio", " \u{0301}#studio"] {
            #expect(FieldAddress.parse(invalid) == nil, "Expected \(invalid) to fail")
        }
    }

    @Test("club-field SSOT スキーマ (sound.{guitar,bass,drums,kbd} + vision.{camera,light} + .pulse + .cue) が正確に投影される")
    func decodeSnapshotAndProjectSSOT() throws {
        let json = """
        {
          "target": "#studio",
          "scope": "loopback",
          "hub_publishable": false,
          "endpoint": "[::1]:7879",
          "lan_invite_address": "@mito-mba.local#studio",
          "connected": true,
          "place": "local",
          "life": 1797712952796,
          "daemon_installed": true,
          "daemon_running": true,
          "slots": {
            "sound.guitar": { "rev": 3, "value": { "level": 0.45, "peak": 0.72, "muted": false, "voices": 2, "active": "Dublin" } },
            "sound.bass": { "rev": 4, "value": { "level": 0.60, "peak": 0.80, "muted": false, "voices": 1, "active": "Madrid" } },
            "sound.drums": { "rev": 5, "value": { "level": 0.85, "peak": 0.95, "muted": false, "voices": 4, "active": "FGDP-50" } },
            "sound.kbd": { "rev": 2, "value": { "level": 0.30, "peak": 0.50, "muted": true, "voices": 6, "active": "Salzburg" } },
            ".pulse": { "rev": 42, "value": { "bpm": 124.5, "playing": true, "story_beat": 16.0 } },
            "vision.camera": { "rev": 5, "value": { "rig": "orbit" } },
            "vision.light": { "rev": 2, "value": { "ceiling": 2.4, "floor": 0.55, "blackout": false, "released": false } },
            ".cue": { "rev": 7, "value": { "seq": 11, "kind": "drop", "label": "dark-night" } }
          },
          "last_error": null
        }
        """
        let snap = try JSONDecoder().decode(FieldViewSnapshot.self, from: Data(json.utf8))
        let ssot = FieldSSOTProjection.extract(from: snap.slots)

        #expect(ssot.stem(.guitar).level == 0.45)
        #expect(ssot.stem(.guitar).activeName == "Dublin")
        #expect(ssot.stem(.drums).voices == 4)
        #expect(ssot.stem(.kbd).muted == true)
        #expect(ssot.bpm == 124.5)
        #expect(ssot.isPlaying == true)
        #expect(ssot.cameraRig == "orbit")
        #expect(ssot.lightCeiling == 2.4)
        #expect(ssot.lightFloor == 0.55)
        #expect(!ssot.lightBlackout)
        #expect(ssot.latestCueKind == "drop")
        #expect(ssot.latestCueSeq == 11)
        #expect(ssot.nextCueSequence(localFloor: 0) == 12)
        #expect(ssot.nextCueSequence(localFloor: 20) == 21)
    }

    @Test("FieldFlowLayoutMath の幾何不変条件: カード非重複・全線分直交・ダクト内ねじれ交差ゼロ・平行クリアランス維持")
    func orthogonalFlowGeometricInvariants() {
        for width: CGFloat in [360, 560, 768, 1080] {
            let layout = FieldFlowLayoutMath.compute(availableWidth: width)
            #expect(layout.cables.count == 6)

            // 1. All 7 cards (6 sources + 1 SSOT destination) must be pairwise disjoint
            var allRects = Array(layout.sourceFrames.values)
            allRects.append(layout.destinationFrame)
            #expect(allRects.count == 7)
            for i in 0..<allRects.count {
                for j in (i + 1)..<allRects.count {
                    #expect(!allRects[i].intersects(allRects[j]), "Cards overlapped at width \(width)")
                }
            }

            // 2. Every cable has 4 waypoints forming H-V-H orthogonal segments strictly inside the duct
            for cable in layout.cables {
                #expect(cable.points.count == 4)
                let p0 = cable.points[0]
                let p1 = cable.points[1]
                let p2 = cable.points[2]
                let p3 = cable.points[3]
                #expect(abs(p0.y - p1.y) < 1e-5, "First segment must be horizontal")
                #expect(abs(p1.x - p2.x) < 1e-5, "Middle segment must be vertical")
                #expect(abs(p2.y - p3.y) < 1e-5, "Final segment must be horizontal")
                #expect(p1.x > p0.x + 8, "Vertical lane must clear left cards")
                #expect(p3.x > p2.x + 8, "Vertical lane must clear destination card")
            }

            // 3. Destination input ports are sorted strictly ascending by Y, and zero orthogonal segments cross!
            for i in 0..<(layout.cables.count - 1) {
                #expect(layout.cables[i].points[3].y < layout.cables[i + 1].points[3].y)
            }

            for i in 0..<layout.cables.count {
                for j in (i + 1)..<layout.cables.count {
                    let a = layout.cables[i].points
                    let b = layout.cables[j].points

                    // Parallel vertical clearance >= lanePitch
                    let ayMin = min(a[1].y, a[2].y)
                    let ayMax = max(a[1].y, a[2].y)
                    let byMin = min(b[1].y, b[2].y)
                    let byMax = max(b[1].y, b[2].y)
                    if max(ayMin, byMin) <= min(ayMax, byMax) {
                        #expect(
                            abs(a[1].x - b[1].x) >= FieldFlowLayoutMath.lanePitch - 1e-4,
                            "Overlapping vertical lanes too close"
                        )
                    }

                    // Orthogonal H-V crossing check between every horizontal segment of A/B and vertical segment of B/A
                    let aHoriz = [(a[0], a[1]), (a[2], a[3])]
                    let bHoriz = [(b[0], b[1]), (b[2], b[3])]
                    for (h0, h1) in aHoriz {
                        #expect(!orthogonalSegmentsCross(h0: h0, h1: h1, v0: b[1], v1: b[2]), "Cable \(i) H crossed Cable \(j) V")
                    }
                    for (h0, h1) in bHoriz {
                        #expect(!orthogonalSegmentsCross(h0: h0, h1: h1, v0: a[1], v1: a[2]), "Cable \(j) H crossed Cable \(i) V")
                    }
                }
            }
        }
    }

    @Test("極端な数値 (2^63 / 1e30) でもトラップせず安全にエンコード・変換する")
    func parseUserInputAndExtremeNumberSafety() {
        let twoPow63 = FieldJSONValue.parseUserInput("9223372036854775808")
        #expect(!twoPow63.compactJSONString.isEmpty)
        #expect(twoPow63.intValue == nil)
        #expect(twoPow63.uint64Value == 9_223_372_036_854_775_808)

        let huge = FieldJSONValue.number(1e30)
        #expect(huge.intValue == nil)
        #expect(huge.uint64Value == nil)

        let slots: [String: FieldSlotView] = [
            "sound.guitar": FieldSlotView(rev: 1, value: .object(["voices": huge, "level": .number(0.5)])),
            ".cue": FieldSlotView(rev: 2, value: .object(["seq": huge, "kind": .string("drop")])),
        ]
        let proj = FieldSSOTProjection.extract(from: slots)
        #expect(proj.stem(.guitar).voices == 0)
        #expect(proj.latestCueSeq == nil)
        #expect(proj.nextCueSequence(localFloor: 5) == 6)
    }

    private func orthogonalSegmentsCross(h0: CGPoint, h1: CGPoint, v0: CGPoint, v1: CGPoint) -> Bool {
        let hxMin = min(h0.x, h1.x)
        let hxMax = max(h0.x, h1.x)
        let hy = h0.y
        let vx = v0.x
        let vyMin = min(v0.y, v1.y)
        let vyMax = max(v0.y, v1.y)
        return (vx > hxMin + 1e-5 && vx < hxMax - 1e-5) && (hy > vyMin + 1e-5 && hy < vyMax - 1e-5)
    }
}
