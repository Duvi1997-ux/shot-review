import CoreMedia
import Foundation
import ShotReviewCore
import Testing

// MARK: - Test Helper Detector

private struct StubShotDetector: ShotDetecting {
    let handler: @Sendable (String) async throws -> DetectedFilmInfo

    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        try await handler(blendPath)
    }
}

// MARK: - M0 + M1 Core Tests

@Suite("ShotReviewCore M1 Tests")
struct ShotReviewCoreTests {
    @Test("Metadata constants match Shot Review specification")
    func metadataConstants() {
        #expect(ShotReviewInfo.version == "1.0.0")
        #expect(ShotReviewInfo.bundleID == "com.duvanprieto.shotreview")
        #expect(ShotReviewInfo.appName == "Shot Review")
        #expect(ShotReviewInfo.urlScheme == "shotreview")
    }

    @Test("RationalFrameRate computes exact CMTime durations and SMPTE timecodes")
    func rationalFrameRateMath() {
        let ntsc24 = RationalFrameRate(fps: 24, fpsBase: 1.001)
        let dur24 = ntsc24.frameDuration
        #expect(dur24.value == 1001)
        #expect(dur24.timescale == 24_000)
        #expect(abs(ntsc24.framesPerSecond - (24.0 / 1.001)) < 1e-9)
        #expect(ntsc24.displayLabel == "23.976 (24/1.001)")

        let video30 = RationalFrameRate(fps: 30, fpsBase: 1.0)
        #expect(video30.frameDuration == CMTime(value: 1, timescale: 30))
        #expect(video30.framesPerSecond == 30.0)
        #expect(video30.displayLabel == "30 fps")

        let ntsc30 = RationalFrameRate(fps: 30, fpsBase: 1.001)
        #expect(ntsc30.frameDuration == CMTime(value: 1001, timescale: 30_000))

        #expect(ntsc24.smpteTimecode(forFrameIndex: 0) == "00:00:00:00")
        #expect(ntsc24.smpteTimecode(forFrameIndex: 24) == "00:00:01:00")
        #expect(ntsc24.smpteTimecode(forFrameIndex: 144) == "00:00:06:00")
        #expect(ntsc24.smpteTimecode(forFrameIndex: 3661) == "00:02:32:13")
    }

    @Test("Shot detection JSON parsing, natural sort, and UUID-preserving merge")
    func shotDetectionParsingAndMerge() throws {
        let json = """
        {
          "blendFile": "/tmp/TestFilm.blend",
          "fps": 24,
          "fpsBase": 1.001,
          "resolutionWidth": 1920,
          "resolutionHeight": 1080,
          "strategy": "camera_markers",
          "blenderVersion": "5.2.2 LTS",
          "shots": [
            {"name": "sh010", "scene": "Scene", "camera": "Cam_sh010", "frameStart": 1, "frameEnd": 48},
            {"name": "sh020", "scene": "Scene", "camera": "Cam_sh020", "frameStart": 49, "frameEnd": 96},
            {"name": "sh030", "scene": "Scene", "camera": "Cam_sh030", "frameStart": 97, "frameEnd": 144}
          ]
        }
        """
        let info = try ShotDetector.parseDetectionJSON(Data(json.utf8))
        #expect(info.fps == 24)
        #expect(info.fpsBase == 1.001)
        #expect(info.resolutionWidth == 1920)
        #expect(info.resolutionHeight == 1080)
        #expect(info.strategy == "camera_markers")
        #expect(info.shots.count == 3)
        #expect(info.shots[0].name == "sh010")
        #expect(info.shots[0].frameStart == 1)
        #expect(info.shots[0].frameEnd == 48)

        // Natural sort puts 2_ before 10_ (the app's only use was this check; detection sorts in shot_detection.py)
        let sorted = ["10_hero", "2_intro", "1_opening", "13_end"].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(sorted == ["1_opening", "2_intro", "10_hero", "13_end"])

        // Re-detection preserves UUIDs & render revisions, marks dirty only when range/camera changes
        let existing1 = Shot(
            name: "sh010",
            order: 0,
            blendFile: "TestFilm.blend",
            scene: "Scene",
            camera: "Cam_sh010",
            frameStart: 1,
            frameEnd: 48,
            enabled: true,
            previewRev: 2,
            finalRev: 1,
            dirtyPreview: false,
            dirtyFinal: false
        )
        let existing2 = Shot(
            name: "sh020",
            order: 1,
            blendFile: "TestFilm.blend",
            scene: "Scene",
            camera: "Cam_sh020",
            frameStart: 49,
            frameEnd: 96,
            enabled: false,
            previewRev: 2,
            finalRev: nil,
            dirtyPreview: false,
            dirtyFinal: true
        )

        let updatedDetected = [
            DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 48),
            DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 49, frameEnd: 100),
            DetectedShot(name: "sh030", scene: "Scene", camera: "Cam_sh030", frameStart: 101, frameEnd: 144),
        ]

        let merged = FilmStore.mergeDetectedShots(
            existing: [existing1, existing2],
            detectedByFile: [(blendFile: "TestFilm.blend", shots: updatedDetected)]
        )
        #expect(merged.count == 3)
        #expect(merged[0].id == existing1.id)
        #expect(merged[0].previewRev == 2)
        #expect(merged[0].dirtyPreview == false)
        #expect(merged[0].dirtyFinal == false)

        #expect(merged[1].id == existing2.id)
        #expect(merged[1].enabled == false)
        #expect(merged[1].frameEnd == 100)
        #expect(merged[1].dirtyPreview == true)
        #expect(merged[1].dirtyFinal == true)

        #expect(merged[2].id != existing1.id && merged[2].id != existing2.id)
        #expect(merged[2].frameCount == 44)
    }

    @Test("HubAuth generates 64-char hex tokens and performs constant-time comparison")
    func hubTokenGenerationAndVerification() throws {
        let token1 = try HubAuth.generateToken()
        let token2 = try HubAuth.generateToken()

        #expect(token1.count == 64)
        #expect(token2.count == 64)
        #expect(token1 != token2)

        let hexChars = Set("0123456789abcdef")
        #expect(token1.allSatisfy { hexChars.contains($0) })

        #expect(HubAuth.verifyToken(token1, expected: token1))
        #expect(!HubAuth.verifyToken(token2, expected: token1))
        #expect(!HubAuth.verifyToken(String(token1.dropLast()), expected: token1))
        #expect(!HubAuth.verifyToken(token1 + "a", expected: token1))
        #expect(!HubAuth.verifyToken("", expected: token1))
        #expect(!HubAuth.verifyToken("", expected: ""))

        #expect(HubAuth.extractBearerToken(fromAuthorizationHeader: "Bearer \(token1)") == token1)
        #expect(HubAuth.extractBearerToken(fromAuthorizationHeader: "bearer \(token1)") == token1)
        #expect(HubAuth.extractBearerToken(fromAuthorizationHeader: "Basic abc") == nil)
        #expect(HubAuth.extractBearerToken(fromAuthorizationHeader: nil) == nil)
    }

    @Test("HTTPServer parses split HTTP/1.1 bodies, query strings, and serializes responses")
    func httpWireParsingAndSerialization() throws {
        let body = #"{"path":"/tmp/TestFilm.blend"}"#
        let partial = "POST /api/films/open?focus=true HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer abc123\r\nContent-Length: \(body.utf8.count)\r\n\r\n{\"path\":"

        if case .incomplete = HTTPServer.parseRequest(from: Data(partial.utf8)) {
            // expected
        } else {
            Issue.record("Expected .incomplete for truncated body")
        }

        let completeWire = "POST /api/films/open?focus=true HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer abc123\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        switch HTTPServer.parseRequest(from: Data(completeWire.utf8)) {
        case .complete(let req):
            #expect(req.method == "POST")
            #expect(req.path == "/api/films/open")
            #expect(req.queryItems["focus"] == "true")
            #expect(req.header("authorization") == "Bearer abc123")
            #expect(String(data: req.body, encoding: .utf8) == body)
        default:
            Issue.record("Expected .complete for full HTTP request")
        }

        let resp = HTTPResponse.json(status: 200, value: PingResponse())
        let serialized = String(data: resp.serialize(), encoding: .utf8) ?? ""
        #expect(serialized.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(serialized.contains("Content-Type: application/json; charset=utf-8\r\n"))
        #expect(serialized.contains("Connection: close\r\n"))
        #expect(serialized.contains("\"ok\":true"))
    }

    @Test("Live Hub enforces bearer auth, manages hub.json permissions, opens films and persists JSON")
    func liveHubHTTPAndPersistence() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("shotreview-m1-test-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("TestFilm", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let mainBlendURL = filmDir.appendingPathComponent("TestFilm.blend")
        let extraBlendURL = filmDir.appendingPathComponent("S5_endcard.blend")
        try Data("BLENDER_PLACEHOLDER".utf8).write(to: mainBlendURL)
        try Data("BLENDER_EXTRA_PLACEHOLDER".utf8).write(to: extraBlendURL)

        let stubDetector = StubShotDetector { blendPath in
            if blendPath.hasSuffix("S5_endcard.blend") {
                return DetectedFilmInfo(
                    blendFile: blendPath,
                    fps: 24,
                    fpsBase: 1.001,
                    resolutionWidth: 1920,
                    resolutionHeight: 1080,
                    strategy: "single_scene",
                    blenderVersion: "5.2.2 LTS",
                    shots: [
                        DetectedShot(name: "S5_endcard", scene: "Endcard", camera: "Cam_Endcard", frameStart: 1, frameEnd: 48)
                    ]
                )
            }
            return DetectedFilmInfo(
                blendFile: blendPath,
                fps: 24,
                fpsBase: 1.001,
                resolutionWidth: 1920,
                resolutionHeight: 1080,
                strategy: "camera_markers",
                blenderVersion: "5.2.2 LTS",
                shots: [
                    DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 48),
                    DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 49, frameEnd: 96),
                    DetectedShot(name: "sh030", scene: "Scene", camera: "Cam_sh030", frameStart: 97, frameEnd: 144),
                ]
            )
        }

        let paths = AppPaths(appSupportDir: dataDir)
        let hub = HubService(paths: paths, detector: stubDetector, portRange: 0...0)
        let discovery = try await hub.start()

        // Verify hub.json exists with mode 0600
        #expect(fm.fileExists(atPath: paths.hubJSONURL.path))
        let attrs = try fm.attributesOfItem(atPath: paths.hubJSONURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        #expect(discovery.port > 0)
        #expect(discovery.token.count == 64)

        let decoder = ShotReviewJSON.makeDecoder()
        let encoder = ShotReviewJSON.makeEncoder(prettyPrinted: false)

        func makeReq(method: String, path: String, token: String? = discovery.token, body: Data = Data()) -> HTTPRequest {
            var headers: [String: String] = [:]
            if let token {
                headers["authorization"] = "Bearer \(token)"
            }
            return HTTPRequest(method: method, path: path, rawTarget: path, queryItems: [:], headers: headers, body: body)
        }

        // 1. No token -> 401
        let noAuthResp = await hub.handleHTTPRequest(makeReq(method: "GET", path: "/api/ping", token: nil))
        #expect(noAuthResp.statusCode == 401)

        // 2. Wrong token -> 401
        let wrongAuthResp = await hub.handleHTTPRequest(
            makeReq(method: "GET", path: "/api/ping", token: String(repeating: "0", count: 64))
        )
        #expect(wrongAuthResp.statusCode == 401)

        // 3. Valid token -> 200
        let pingResp = await hub.handleHTTPRequest(makeReq(method: "GET", path: "/api/ping"))
        #expect(pingResp.statusCode == 200)
        let ping = try decoder.decode(PingResponse.self, from: pingResp.body)
        #expect(ping.ok == true)
        #expect(ping.version == ShotReviewInfo.version)

        // 4. POST /api/films/open
        let openBody = try encoder.encode(OpenFilmRequest(path: mainBlendURL.path))
        let openResp = await hub.handleHTTPRequest(makeReq(method: "POST", path: "/api/films/open", body: openBody))
        #expect(openResp.statusCode == 200)
        let opened = try decoder.decode(OpenVideoResult.self, from: openResp.body).film
        #expect(opened.name == "TestFilm")
        #expect(opened.fps == 24)
        #expect(opened.fpsBase == 1.001)
        #expect(opened.shots.count == 3)
        #expect(opened.shots[0].name == "sh010")
        #expect(opened.shots[0].frameStart == 1 && opened.shots[0].frameEnd == 48)
        #expect(opened.shots[1].name == "sh020")
        #expect(opened.shots[1].frameStart == 49 && opened.shots[1].frameEnd == 96)
        #expect(opened.shots[2].name == "sh030")
        #expect(opened.shots[2].frameStart == 97 && opened.shots[2].frameEnd == 144)

        // Verify films.json and .shotreview/TestFilm/film.json exist on disk
        #expect(fm.fileExists(atPath: paths.filmsJSONURL.path))
        let filmJSONURL = AppPaths.filmJSONURL(forMainBlendPath: mainBlendURL.path)
        #expect(fm.fileExists(atPath: filmJSONURL.path))

        let persistedFilm = try AtomicStore.readJSON(Film.self, from: filmJSONURL)
        #expect(persistedFilm.id == opened.id)
        #expect(persistedFilm.shots.count == 3)

        // 5. GET /api/films/:id
        let detailResp = await hub.handleHTTPRequest(makeReq(method: "GET", path: "/api/films/\(opened.id.uuidString)"))
        #expect(detailResp.statusCode == 200)
        let detail = try decoder.decode(FilmDetailResponse.self, from: detailResp.body)
        #expect(detail.film.id == opened.id)
        #expect(detail.claudeState == .disconnected)

        // 6. POST /api/films/:id/add-blend
        let addBody = try encoder.encode(AddBlendRequest(path: extraBlendURL.path))
        let addResp = await hub.handleHTTPRequest(
            makeReq(method: "POST", path: "/api/films/\(opened.id.uuidString)/add-blend", body: addBody)
        )
        #expect(addResp.statusCode == 200)
        let withExtra = try decoder.decode(Film.self, from: addResp.body)
        #expect(withExtra.shots.count == 4)
        #expect(withExtra.shots.last?.name == "S5_endcard")
        #expect(withExtra.shots.last?.blendFile == "S5_endcard.blend")

        // 7. POST /api/films/:id/redetect preserves UUIDs
        let originalIDs = withExtra.shots.map(\.id)
        let redetectResp = await hub.handleHTTPRequest(
            makeReq(method: "POST", path: "/api/films/\(opened.id.uuidString)/redetect")
        )
        #expect(redetectResp.statusCode == 200)
        let redetected = try decoder.decode(Film.self, from: redetectResp.body)
        #expect(redetected.shots.map(\.id) == originalIDs)

        // 8. PATCH /api/films/:id/shots/:shotId (rename + disable + split)
        let renameBody = try encoder.encode(PatchShotRequest(name: "sh010_hero", enabled: false))
        let renameResp = await hub.handleHTTPRequest(
            makeReq(
                method: "PATCH",
                path: "/api/films/\(opened.id.uuidString)/shots/\(redetected.shots[0].id.uuidString)",
                body: renameBody
            )
        )
        #expect(renameResp.statusCode == 200)
        let renamed = try decoder.decode(Film.self, from: renameResp.body)
        #expect(renamed.shots[0].name == "sh010_hero")
        #expect(renamed.shots[0].enabled == false)

        let splitBody = try encoder.encode(PatchShotRequest(splitAtFrame: 73))
        let splitResp = await hub.handleHTTPRequest(
            makeReq(
                method: "PATCH",
                path: "/api/films/\(opened.id.uuidString)/shots/\(renamed.shots[1].id.uuidString)",
                body: splitBody
            )
        )
        #expect(splitResp.statusCode == 200)
        let split = try decoder.decode(Film.self, from: splitResp.body)
        #expect(split.shots.count == 5)
        #expect(split.shots[1].frameStart == 49 && split.shots[1].frameEnd == 72)
        #expect(split.shots[2].frameStart == 73 && split.shots[2].frameEnd == 96)

        // 9. GET /api/status & GET/PATCH /api/settings
        let statusResp = await hub.handleHTTPRequest(makeReq(method: "GET", path: "/api/status"))
        #expect(statusResp.statusCode == 200)
        let status = try decoder.decode(HubStatusResponse.self, from: statusResp.body)
        #expect(status.ok == true)
        #expect(status.films.count == 1)

        let settingsPatch = try encoder.encode(PatchSettingsRequest(previewPriority: .background))
        let settingsResp = await hub.handleHTTPRequest(makeReq(method: "PATCH", path: "/api/settings", body: settingsPatch))
        #expect(settingsResp.statusCode == 200)
        let updatedSettings = try decoder.decode(AppSettings.self, from: settingsResp.body)
        #expect(updatedSettings.previewPriority == .background)

        // 10. Optional live TCP round-trip via HubClient (runs whenever OS sandbox allows loopback connect)
        let client = HubClient(paths: paths)
        do {
            let livePing = try await client.ping()
            #expect(livePing.ok == true)

            do {
                _ = try await client.rawRequest(method: "GET", path: "/api/ping", includeAuthHeader: false)
                Issue.record("Expected 401 over TCP when Authorization header omitted")
            } catch let HubClientError.httpError(code, _) {
                #expect(code == 401)
            }
        } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(EPERM) {
            // Loopback TCP connect is disallowed in restricted test sandbox; NWListener bind + router verified above.
        }

        // 11. Shutdown removes hub.json
        await hub.stop()
        #expect(!fm.fileExists(atPath: paths.hubJSONURL.path))
    }
}
