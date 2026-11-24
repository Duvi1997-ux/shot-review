import Foundation
@testable import ShotReviewCore
import Testing

private let oner = "/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/ONER_final.blend"
private let endCard = "/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/S5_endcard.blend"

private func voltikSegments() -> [VideoMapSegment] {
    [
        VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 539, sources: [
            VideoMapSource(blend: oner, scene: "Scene", camera: "CAM_oner", blendStart: 1),
        ]),
        VideoMapSegment(name: "S4 split", videoStart: 540, videoEnd: 700, sources: [
            VideoMapSource(label: "S4L", blend: oner, scene: "Scene", camera: "CAM_S4L", blendStart: 540, region: [0, 0, 0.5, 1]),
            VideoMapSource(label: "S4R", blend: oner, scene: "Scene", camera: "CAM_S4R", blendStart: 540, region: [0.5, 0, 0.5, 1]),
        ]),
        VideoMapSegment(name: "End card", videoStart: 701, videoEnd: 836, sources: [
            VideoMapSource(blend: endCard, scene: "Scene", blendStart: 1),
        ]),
    ]
}

private func voltikMap(segments: [VideoMapSegment]? = nil) -> VideoMap {
    VideoMap(version: 1, video: "Voltik_test_v1.mp4", previous: nil, segments: segments ?? voltikSegments())
}

private func warningCodes(_ segments: [VideoMapSegment], frames: Int = 836, exists: Bool = true) throws -> [String] {
    try VideoMapValidator.validate(voltikMap(segments: segments), videoFrameCount: frames, fileExists: { _ in exists })
        .warnings.map(\.code)
}

@Suite("Video map")
struct VideoMapTests {
    @Test func validVoltikMapHasNoWarnings() throws {
        let result = try VideoMapValidator.validate(voltikMap(), videoFrameCount: 836, fileExists: { _ in true })
        #expect(result.warnings == [])
    }

    @Test func parseReadsTheSpecJSON() throws {
        let json = """
        {"version":1,"video":"v.mp4","previous":"../v0.mp4","segments":[
          {"name":"ONER","videoStart":1,"videoEnd":539,"sources":[
            {"blend":"/a/ONER.blend","scene":"Scene","camera":"CAM_oner","blendStart":1,"region":[0,0,0.5,1]}]}]}
        """
        let map = try VideoMapValidator.parse(Data(json.utf8))
        #expect(map.previous == "../v0.mp4")
        #expect(map.segments[0].sources[0].region == [0, 0, 0.5, 1])
    }

    /// Minor 12: a map that can't be decoded says what is wrong in plain words, not Swift's own dump.
    @Test func undecodableMapIsDescribedInPlainWords() {
        func message(_ json: String) -> String {
            do { _ = try VideoMapValidator.parse(Data(json.utf8)); return "" } catch { return error.localizedDescription }
        }
        let missingKey = message(#"{"segments":[{"name":"A","videoStart":1,"sources":[]}]}"#)
        #expect(missingKey == "the map is not valid JSON of the expected shape (segments[0].videoEnd is missing)")
        let wrongType = message(#"{"segments":[{"name":"A","videoStart":"one","videoEnd":2}]}"#)
        #expect(wrongType == "the map is not valid JSON of the expected shape (segments[0].videoStart has the wrong kind of value)")
        let broken = message("{")
        #expect(broken == "the map is not valid JSON of the expected shape (it could not be read as JSON)")
        for text in [missingKey, wrongType, broken] {
            #expect(!text.contains("CodingKeys") && !text.contains("DecodingError") && !text.contains("Context"))
        }
    }

    // MARK: Range notes (Minor 8)

    @Test func rangeListsTheSourcesOfEverySegmentItTouches() {
        // 530...710 starts in ONER, crosses the whole split and ends in the end card.
        let found = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 530, rangeEnd: 710, drawing: [])
        #expect(found.map(\.segment) == ["ONER", "S4 split", "S4 split", "End card"])
        #expect(found.map(\.label) == [nil, "S4L", "S4R", nil])
        // The first source is the note's own frame; the others say where the range enters their segment.
        #expect(found.map(\.blendFrame) == [530, 540, 540, 1])
        #expect(found.last?.blend == endCard)
    }

    @Test func rangeInsideOneSegmentNamesOnlyThatSegment() {
        let single = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 100, drawing: [])
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 100, rangeEnd: 539, drawing: []) == single)
        // A range end that isn't past the start is no range.
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 100, rangeEnd: 100, drawing: []) == single)
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 100, rangeEnd: 540, drawing: []).count == 3)
    }

    @Test func rangeKeepsTheHalfTheDrawingPicksOnItsFirstFrame() {
        // The pin picks S4L on frame 600; the end card the range reaches is listed whole.
        let pin = DrawingShape(kind: .pin, points: [NormalizedPoint(x: 0.25, y: 0.5)])
        let found = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 600, rangeEnd: 705, drawing: [pin])
        #expect(found.map(\.label) == ["S4L", nil])
        #expect(found.map(\.blendFrame) == [600, 1])
    }

    @Test func rangeSkipsGapsAndStaysUnmappedWhenItStartsInOne() {
        let gapped = voltikMap(segments: [voltikSegments()[0], voltikSegments()[2]])
        // ONER, then a gap (540-700), then the end card.
        let across = VideoSourceResolver.sources(in: gapped, videoFrame: 530, rangeEnd: 836, drawing: [])
        #expect(across.map(\.segment) == ["ONER", "End card"])
        // A note that starts on an unmapped frame says unmapped: Claude must not guess from a later segment.
        #expect(VideoSourceResolver.sources(in: gapped, videoFrame: 600, rangeEnd: 720, drawing: []).isEmpty)
    }

    @Test func unsortedSegmentsAreSorted() throws {
        let shuffled = [voltikSegments()[2], voltikSegments()[0], voltikSegments()[1]]
        let result = try VideoMapValidator.validate(voltikMap(segments: shuffled), videoFrameCount: 836, fileExists: { _ in true })
        #expect(result.map.segments.map(\.name) == ["ONER", "S4 split", "End card"])
    }

    @Test func hardErrorsRefuse() {
        #expect(throws: VideoMapError.self) { try VideoMapValidator.parse(Data("{".utf8)) }
        do { _ = try VideoMapValidator.parse(Data("{".utf8)); Issue.record("should throw") } catch {
            if case .invalidJSON = error {} else { Issue.record("wrong error \(error)") }
        }
        #expect(throws: VideoMapError.noSegments) {
            try VideoMapValidator.validate(voltikMap(segments: []), videoFrameCount: 836, fileExists: { _ in true })
        }
        let inverted = [VideoMapSegment(name: "Bad", videoStart: 10, videoEnd: 5, sources: [VideoMapSource(blend: oner, blendStart: 1)])]
        #expect(throws: VideoMapError.segmentRangeInverted("Bad")) {
            try VideoMapValidator.validate(voltikMap(segments: inverted), videoFrameCount: 836, fileExists: { _ in true })
        }
        let noBlend = [VideoMapSegment(name: "NB", videoStart: 1, videoEnd: 5, sources: [VideoMapSource(blend: "", blendStart: 1)])]
        #expect(throws: VideoMapError.sourceMissingBlend("NB")) {
            try VideoMapValidator.validate(voltikMap(segments: noBlend), videoFrameCount: 836, fileExists: { _ in true })
        }
        // parse applies the same hard checks.
        let json = #"{"version":1,"segments":[]}"#
        #expect(throws: VideoMapError.noSegments) { try VideoMapValidator.parse(Data(json.utf8)) }
    }

    @Test func softProblemsWarn() throws {
        var s = voltikSegments()
        s[0].videoEnd = 560
        #expect(try warningCodes(s).contains("overlap"))

        s = voltikSegments()
        s[2].videoEnd = 900
        #expect(try warningCodes(s).contains("pastEnd"))

        s = voltikSegments()
        s[1].videoStart = 541
        #expect(try warningCodes(s).contains("gap"))

        s = voltikSegments()
        s[0].sources[0].blend = "ONER.blend"
        #expect(try warningCodes(s).contains("relativeBlend"))

        #expect(try warningCodes(voltikSegments(), exists: false).contains("missingBlend"))

        s = voltikSegments()
        s[1].sources[0].region = nil
        #expect(try warningCodes(s).contains("multiSourceWithoutRegion"))

        s = voltikSegments()
        s[2].videoEnd = 800
        #expect(try warningCodes(s) == ["frameCountMismatch"])
    }

    @Test func sourceForSingleSegment() {
        let found = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 412, drawing: [])
        #expect(found == [VideoNoteSource(segment: "ONER", label: nil, blend: oner, scene: "Scene", camera: "CAM_oner", blendFrame: 412)])
    }

    @Test func endCardFrameOffset() {
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 701, drawing: []).first?.blendFrame == 1)
        let last = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 836, drawing: [])
        #expect(last.first?.blend == endCard)
        #expect(last.first?.blendFrame == 136)
    }

    @Test func splitPicksRegionByDrawingCentre() {
        let pin = DrawingShape(kind: .pin, points: [NormalizedPoint(x: 0.25, y: 0.5)])
        let left = VideoSourceResolver.sources(in: voltikMap(), videoFrame: 600, drawing: [pin])
        #expect(left.map(\.label) == ["S4L"])
        #expect(left.first?.blendFrame == 600)
        let box = DrawingShape(kind: .box, points: [NormalizedPoint(x: 0.6, y: 0.2), NormalizedPoint(x: 0.9, y: 0.8)])
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 600, drawing: [box]).map(\.label) == ["S4R"])
    }

    @Test func splitDrawingAcrossRegionsListsBoth() {
        let arrow = DrawingShape(kind: .arrow, points: [NormalizedPoint(x: 0.2, y: 0.5), NormalizedPoint(x: 0.8, y: 0.5)])
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 600, drawing: [arrow]).map(\.label) == ["S4L", "S4R"])
    }

    @Test func splitTextOnlyListsBoth() {
        #expect(VideoSourceResolver.sources(in: voltikMap(), videoFrame: 600, drawing: []).map(\.label) == ["S4L", "S4R"])
    }

    @Test func gapFrameHasNoSources() {
        let map = voltikMap(segments: [voltikSegments()[0], voltikSegments()[2]])
        #expect(VideoSourceResolver.sources(in: map, videoFrame: 600, drawing: []).isEmpty)
    }

    @Test func tiledShotsFillGaps() {
        let map = voltikMap(segments: [voltikSegments()[0], voltikSegments()[2]])
        let shots = VideoSourceResolver.tiledShots(map: map, videoFrameCount: 836, existing: [])
        #expect(shots.map(\.name) == ["ONER", "Unmapped", "End card"])
        #expect(shots.map(\.frameStart) == [1, 540, 701])
        #expect(shots.map(\.frameEnd) == [539, 700, 836])
        #expect(shots.map(\.order) == [0, 1, 2])
        #expect(shots[0].blendFile == oner)
        #expect(shots[0].camera == "CAM_oner")
        #expect(shots[1].blendFile == "")
    }

    @Test func tiledShotsPlainVideo() {
        let shots = VideoSourceResolver.tiledShots(map: nil, videoFrameCount: 836, existing: [])
        #expect(shots.count == 1)
        #expect(shots[0].name == "Video")
        #expect(shots[0].frameStart == 1)
        #expect(shots[0].frameEnd == 836)
    }

    @Test func tiledShotsClipOverlaps() {
        var s = voltikSegments()
        s[0].videoEnd = 560
        let shots = VideoSourceResolver.tiledShots(map: voltikMap(segments: s), videoFrameCount: 836, existing: [])
        #expect(shots.map(\.frameStart) == [1, 561, 701])
        #expect(shots.map(\.frameEnd) == [560, 700, 836])
    }

    @Test func tiledShotsKeepIdsByName() {
        let old = Shot(name: "ONER", order: 0, blendFile: "x", scene: "", frameStart: 1, frameEnd: 10)
        let shots = VideoSourceResolver.tiledShots(map: voltikMap(), videoFrameCount: 836, existing: [old])
        #expect(shots[0].id == old.id)
        #expect(shots[1].id != old.id)
    }

    @Test func videoFrameForSourceInNewMap() {
        var v2 = voltikSegments()
        v2[0].videoEnd = 700
        v2.removeSubrange(1...2)
        let map = voltikMap(segments: v2)
        let note = VideoNoteSource(segment: "ONER", label: nil, blend: oner, scene: "Scene", camera: "CAM_oner", blendFrame: 600)
        #expect(VideoSourceResolver.videoFrame(for: note, in: map) == 600)
        let other = VideoNoteSource(segment: "X", label: nil, blend: "/elsewhere/other.blend", scene: nil, camera: nil, blendFrame: 3)
        #expect(VideoSourceResolver.videoFrame(for: other, in: map) == nil)
    }

    @Test func missingBlendStartWarns() throws {
        let json = """
        {"version":1,"segments":[
          {"name":"S4 split","videoStart":540,"videoEnd":700,"sources":[
            {"label":"S4L","blend":"/a/ONER.blend","region":[0,0,0.5,1]},
            {"label":"S4R","blend":"/a/ONER.blend","blendStart":540,"region":[0.5,0,0.5,1]}]}]}
        """
        let map = try VideoMapValidator.parse(Data(json.utf8))
        let result = try VideoMapValidator.validate(map, videoFrameCount: 700, fileExists: { _ in true })
        let codes = result.warnings.map(\.code)
        #expect(codes.contains("missingBlendStart"))
        #expect(result.warnings.first { $0.code == "missingBlendStart" }?.message.contains("S4 split") == true)
        let found = VideoSourceResolver.sources(in: result.map, videoFrame: 600, drawing: [])
        #expect(found.map(\.blendFrame) == [600, 600])
    }

    /// The MCP side re-encodes Claude's map to send it to the app's hub (and the hub writes it to
    /// film.json and the sidecar): a missing `blendStart` must still warn after that.
    @Test func missingBlendStartSurvivesReencoding() throws {
        let json = """
        {"version":1,"segments":[
          {"name":"End card","videoStart":701,"videoEnd":760,"sources":[{"blend":"/a/S5_endcard.blend"}]},
          {"name":"ONER","videoStart":1,"videoEnd":700,"sources":[{"blend":"/a/ONER.blend","blendStart":1}]}]}
        """
        let parsed = try VideoMapValidator.parse(Data(json.utf8))
        let encoded = try JSONEncoder().encode(parsed)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let segments = try #require(object["segments"] as? [[String: Any]])
        let endCard = try #require(segments.first { $0["name"] as? String == "End card" })
        let oner = try #require(segments.first { $0["name"] as? String == "ONER" })
        #expect((endCard["sources"] as? [[String: Any]])?.first?["blendStart"] == nil)
        #expect((oner["sources"] as? [[String: Any]])?.first?["blendStart"] as? Int == 1)

        // Twice through JSON (MCP -> hub, then film.json or the sidecar): still flagged, still warned.
        let again = try VideoMapValidator.parse(try JSONEncoder().encode(try VideoMapValidator.parse(encoded)))
        #expect(again == parsed)
        let result = try VideoMapValidator.validate(again, videoFrameCount: 760, fileExists: { _ in true })
        #expect(result.warnings.map(\.code) == ["missingBlendStart"])
        #expect(VideoSourceResolver.sources(in: result.map, videoFrame: 701, drawing: []).map(\.blendFrame) == [701])
    }
}
