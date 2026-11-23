import CoreGraphics
import Foundation
import ImageIO
import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// MARK: - Helpers

private struct M3StubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private func writeSolidPNG(
    width: Int,
    height: Int,
    rgb: (UInt8, UInt8, UInt8),
    to url: URL
) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        throw NoteImageCompositorError.graphicsContextFailed
    }
    ctx.setFillColor(
        red: CGFloat(rgb.0) / 255.0,
        green: CGFloat(rgb.1) / 255.0,
        blue: CGFloat(rgb.2) / 255.0,
        alpha: 1.0
    )
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw NoteImageCompositorError.encodingFailed("Failed creating test PNG")
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NoteImageCompositorError.encodingFailed("Failed finalizing test PNG")
    }
}

private func loadTestCGImage(from url: URL) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else {
        throw NoteImageCompositorError.unreadableImage(url)
    }
    return img
}

private func readRGBABytes(of image: CGImage) throws -> [UInt8] {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        throw NoteImageCompositorError.graphicsContextFailed
    }
    // Draw normally; row 0 in bitmap buffer corresponds to the TOP of the image.
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return bytes
}

/// Samples a pixel at normalized top-left coordinates `(nx, ny)` in `0...1`.
private func samplePixel(
    in rgba: [UInt8],
    width: Int,
    height: Int,
    nx: Double,
    ny: Double
) -> (r: Int, g: Int, b: Int) {
    let px = max(0, min(width - 1, Int((nx * Double(width)).rounded())))
    let py = max(0, min(height - 1, Int((ny * Double(height)).rounded())))
    let idx = (py * width + px) * 4
    return (Int(rgba[idx]), Int(rgba[idx + 1]), Int(rgba[idx + 2]))
}

/// Checks whether any pixel in a small neighborhood around `(nx, ny)` satisfies `predicate`.
private func hasPixelNear(
    in rgba: [UInt8],
    width: Int,
    height: Int,
    nx: Double,
    ny: Double,
    radius: Int = 5,
    matching predicate: ((r: Int, g: Int, b: Int)) -> Bool
) -> Bool {
    let cx = max(0, min(width - 1, Int((nx * Double(width)).rounded())))
    let cy = max(0, min(height - 1, Int((ny * Double(height)).rounded())))
    for dy in -radius...radius {
        for dx in -radius...radius {
            let x = max(0, min(width - 1, cx + dx))
            let y = max(0, min(height - 1, cy + dy))
            let idx = (y * width + x) * 4
            let rgb = (Int(rgba[idx]), Int(rgba[idx + 1]), Int(rgba[idx + 2]))
            if predicate(rgb) {
                return true
            }
        }
    }
    return false
}

private func isOrangeAccent(_ rgb: (r: Int, g: Int, b: Int)) -> Bool {
    // Brand orange #FFA35C = (255, 163, 92)
    rgb.r > 210 && rgb.g > 130 && rgb.g < 200 && rgb.b > 60 && rgb.b < 130
}

private func isBrightWhite(_ rgb: (r: Int, g: Int, b: Int)) -> Bool {
    rgb.r > 225 && rgb.g > 225 && rgb.b > 225
}

private func isSystemRed(_ rgb: (r: Int, g: Int, b: Int)) -> Bool {
    // System red #FF3B30 = (255, 59, 48)
    rgb.r > 210 && rgb.g < 95 && rgb.b < 90
}

private func makeTempFilmFixture() throws -> (tempRoot: URL, appPaths: AppPaths, blendURL: URL, detector: M3StubDetector) {
    let tempRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("shotreview-m3-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

    let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
    let filmDir = tempRoot.appendingPathComponent("FilmProject", isDirectory: true)
    try FileManager.default.createDirectory(at: filmDir, withIntermediateDirectories: true)

    let blendURL = filmDir.appendingPathComponent("M3TestFilm.blend")
    try Data("BLENDER-TEST".utf8).write(to: blendURL)

    let info = DetectedFilmInfo(
        blendFile: blendURL.path,
        fps: 24,
        fpsBase: 1.001,
        resolutionWidth: 1920,
        resolutionHeight: 1080,
        strategy: "camera_markers",
        blenderVersion: "5.2.2",
        shots: [
            DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 24),
            DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 25, frameEnd: 48),
            DetectedShot(name: "sh030", scene: "Scene", camera: "Cam3", frameStart: 49, frameEnd: 72),
        ]
    )

    return (tempRoot, AppPaths(appSupportDir: appSupport), blendURL, M3StubDetector(info: info))
}

// MARK: - M3 Test Suite

@Suite("ShotReviewCore M3 Notes + Send Tests")
struct M3NotesTests {

    @Test("Note lifecycle, validation, fixed dirty-marking, approved, reopened, and REST routes")
    func noteLifecycleAndValidation() async throws {
        let fixture = try makeTempFilmFixture()
        defer { try? FileManager.default.removeItem(at: fixture.tempRoot) }

        let hub = HubService(
            paths: fixture.appPaths,
            detector: fixture.detector,
            portRange: 17810...17829
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        let client = HubClient(paths: fixture.appPaths)
        let film = try await client.openFilm(path: fixture.blendURL.path)
        #expect(film.shots.count == 3)
        let sh010 = film.shots[0]
        let sh020 = film.shots[1]
        let sh030 = film.shots[2]

        // Mark shots clean first so we can verify `.fixed` marks touched shots dirty.
        for shot in film.shots {
            _ = try await hub.patchShot(
                filmId: film.id,
                shotId: shot.id,
                patch: PatchShotRequest(dirtyPreview: false, dirtyFinal: false)
            )
        }

        // Create two draft notes via REST
        let draft1 = try await client.createNote(
            filmId: film.id,
            request: CreateNoteRequest(
                shotId: sh020.id,
                blendFrame: 30,
                filmFrame: 29,
                rangeEnd: 36,
                text: "Light too flat on logo",
                drawing: [
                    DrawingShape(kind: .pin, points: [NormalizedPoint(x: 0.5, y: 0.5)], color: .accent)
                ]
            )
        )
        #expect(draft1.status == .draft)
        #expect(draft1.rangeEnd == 36)

        let draft2 = try await client.createNote(
            filmId: film.id,
            request: CreateNoteRequest(
                shotId: sh010.id,
                blendFrame: 5,
                filmFrame: 4,
                text: "Temporary draft to delete"
            )
        )

        // Delete draft2 succeeds
        try await client.deleteNote(filmId: film.id, noteId: draft2.id)
        let remainingAfterDelete = try await client.listNotes(filmId: film.id)
        #expect(remainingAfterDelete.count == 1)
        #expect(remainingAfterDelete[0].id == draft1.id)

        // Edit draft1 fields
        let edited = try await client.updateNote(
            filmId: film.id,
            noteId: draft1.id,
            request: UpdateNoteRequest(text: "Raise rim light on logo")
        )
        #expect(edited.text == "Raise rim light on logo")

        // Send notes: draft -> sent
        let sendResp = try await client.sendNotes(filmId: film.id)
        #expect(sendResp.sentNotes.count == 1)
        #expect(sendResp.sentNotes[0].status == .sent)
        #expect(sendResp.sentNotes[0].sentAt != nil)
        #expect(sendResp.imagePaths[draft1.id.uuidString] != nil)

        // Deleting a non-draft note must fail with HTTP 400
        do {
            try await client.deleteNote(filmId: film.id, noteId: draft1.id)
            Issue.record("Expected deleting a sent note to fail")
        } catch let error as HubClientError {
            if case .httpError(let code, _) = error {
                #expect(code == 400)
            } else {
                Issue.record("Expected HTTP 400 error, got \(error)")
            }
        }

        // Transition to working via convenience route PATCH /api/notes/:noteId
        let workingNote = try await client.updateNote(
            noteId: draft1.id,
            request: UpdateNoteRequest(status: .working)
        )
        #expect(workingNote.status == .working)

        // Marking fixed with empty/whitespace reply MUST be rejected with HTTP 400
        do {
            _ = try await client.updateNote(
                noteId: draft1.id,
                request: UpdateNoteRequest(status: .fixed, reply: "   ")
            )
            Issue.record("Expected empty reply on .fixed to be rejected")
        } catch let error as HubClientError {
            if case .httpError(let code, _) = error {
                #expect(code == 400)
            } else {
                Issue.record("Expected HTTP 400, got \(error)")
            }
        }

        // Marking fixed with valid reply marks shotsTouched (by name & default) dirtyPreview & dirtyFinal
        let fixedNote = try await client.updateNote(
            noteId: draft1.id,
            request: UpdateNoteRequest(
                status: .fixed,
                reply: "Increased key rim intensity by +1.5 stops and tightened roughness.",
                shotsTouched: [sh020.name, sh030.name],
                changedDatablocks: ["Light \"Rim_Key\"", "Material \"Logo_Alum\""]
            )
        )
        #expect(fixedNote.status == .fixed)
        #expect(fixedNote.fixedAt != nil)
        // The fix lands in the next preview of the note's shot; its revision is stamped when that render finishes.
        #expect(fixedNote.fixedInRev == nil)
        #expect(fixedNote.replies.last?.from == .claude)
        #expect(fixedNote.changedDatablocks?.count == 2)

        let updatedFilm = try await client.getFilm(id: film.id).film
        let updatedSh010 = try #require(updatedFilm.shots.first { $0.id == sh010.id })
        let updatedSh020 = try #require(updatedFilm.shots.first { $0.id == sh020.id })
        let updatedSh030 = try #require(updatedFilm.shots.first { $0.id == sh030.id })
        #expect(updatedSh010.dirtyPreview == false)
        #expect(updatedSh010.dirtyFinal == false)
        #expect(updatedSh020.dirtyPreview == true)
        #expect(updatedSh020.dirtyFinal == true)
        #expect(updatedSh020.dirtyReason?.hasPrefix("Fixed:") == true)
        #expect(updatedSh030.dirtyPreview == true)
        #expect(updatedSh030.dirtyFinal == true)

        // Filter query GET /api/films/:id/notes?status=fixed
        let fixedOnly = try await client.listNotes(filmId: film.id, status: .fixed)
        #expect(fixedOnly.count == 1)
        let draftsOnly = try await client.listNotes(filmId: film.id, status: .draft)
        #expect(draftsOnly.isEmpty)

        // Reopen with Duvan reply -> queued for next send
        let reopened = try await client.updateNote(
            filmId: film.id,
            noteId: draft1.id,
            request: UpdateNoteRequest(status: .reopened, reply: "Still slightly soft on the left edge.")
        )
        #expect(reopened.status == .reopened)
        #expect(reopened.replies.last?.from == .duvan)

        let resendResp = try await client.sendNotes(filmId: film.id)
        #expect(resendResp.sentNotes.count == 1)
        #expect(resendResp.sentNotes[0].id == draft1.id)
        #expect(resendResp.sentNotes[0].status == .sent)

        // Approve note
        let approved = try await client.updateNote(
            filmId: film.id,
            noteId: draft1.id,
            request: UpdateNoteRequest(status: .approved)
        )
        #expect(approved.status == .approved)

        // Verify persisted notes.json on disk
        let persistedNotes = FilmStore(paths: fixture.appPaths).loadNotes(mainBlendPath: film.mainBlendPath)
        #expect(persistedNotes.count == 1)
        #expect(persistedNotes[0].status == .approved)
    }

    @Test("NoteImageCompositor renders all 5 shapes accurately with Y-flip, preserves clean PNG, and downscales MCP images")
    func noteImageCompositorPixelAccuracyAndMCPResize() async throws {
        let fixture = try makeTempFilmFixture()
        defer { try? FileManager.default.removeItem(at: fixture.tempRoot) }

        let shot = Shot(
            name: "sh010",
            order: 0,
            blendFile: "M3TestFilm.blend",
            scene: "Scene",
            camera: "Cam1",
            frameStart: 1,
            frameEnd: 24,
            previewRev: 1
        )
        let film = Film(
            name: "M3TestFilm",
            mainBlendPath: fixture.blendURL.path,
            folder: fixture.blendURL.deletingLastPathComponent().path,
            resolution: Resolution(width: 1280, height: 720),
            shots: [shot]
        )

        // Create a pure dark 640x360 source preview frame PNG (#121418)
        let bgRGB: (UInt8, UInt8, UInt8) = (18, 20, 24)
        let framePNG = AppPaths.shotFramePNGURL(
            forMainBlendPath: film.mainBlendPath,
            shotId: shot.id,
            kind: .preview,
            revision: 1,
            blendFrame: 5
        )
        try writeSolidPNG(width: 640, height: 360, rgb: bgRGB, to: framePNG)

        let note = Note(
            shotId: shot.id,
            blendFrame: 5,
            filmFrame: 4,
            text: "Check all 5 drawing tools",
            drawing: [
                // 1. Pin at exact center (0.5, 0.5) in accent orange
                DrawingShape(kind: .pin, points: [NormalizedPoint(x: 0.50, y: 0.50)], color: .accent),
                // 2. Horizontal arrow near TOP (y = 0.20) in accent orange
                DrawingShape(
                    kind: .arrow,
                    points: [NormalizedPoint(x: 0.10, y: 0.20), NormalizedPoint(x: 0.35, y: 0.20)],
                    color: .accent
                ),
                // 3. Box in TOP-RIGHT (0.65..0.90, 0.12..0.35) in white
                DrawingShape(
                    kind: .box,
                    points: [NormalizedPoint(x: 0.65, y: 0.12), NormalizedPoint(x: 0.90, y: 0.35)],
                    color: .white
                ),
                // 4. Ellipse in BOTTOM-LEFT (0.10..0.35, 0.65..0.90) in system red
                DrawingShape(
                    kind: .ellipse,
                    points: [NormalizedPoint(x: 0.10, y: 0.65), NormalizedPoint(x: 0.35, y: 0.90)],
                    color: .red
                ),
                // 5. Pen stroke in BOTTOM-RIGHT in accent orange
                DrawingShape(
                    kind: .pen,
                    points: [
                        NormalizedPoint(x: 0.65, y: 0.72),
                        NormalizedPoint(x: 0.75, y: 0.82),
                        NormalizedPoint(x: 0.88, y: 0.74),
                    ],
                    color: .accent
                ),
            ],
            madeOnRev: 1
        )

        let result = try await NoteImageCompositor.composite(note: note, film: film, shot: shot)
        let cleanURL = URL(fileURLWithPath: result.cleanPath)
        let annotatedURL = URL(fileURLWithPath: result.annotatedPath)
        #expect(FileManager.default.fileExists(atPath: cleanURL.path))
        #expect(FileManager.default.fileExists(atPath: annotatedURL.path))

        let origBytes = try readRGBABytes(of: try loadTestCGImage(from: framePNG))
        let cleanImage = try loadTestCGImage(from: cleanURL)
        let cleanBytes = try readRGBABytes(of: cleanImage)
        #expect(cleanImage.width == 640)
        #expect(cleanImage.height == 360)
        // Clean PNG must match the original dark frame pixel-for-pixel.
        #expect(cleanBytes == origBytes)

        let annotatedImage = try loadTestCGImage(from: annotatedURL)
        let annotatedBytes = try readRGBABytes(of: annotatedImage)
        #expect(annotatedImage.width == 640)
        #expect(annotatedImage.height == 360)

        // 1. Pin at (0.5, 0.5): bright white center dot + bright orange ring immediately adjacent
        let pinCenter = samplePixel(in: annotatedBytes, width: 640, height: 360, nx: 0.50, ny: 0.50)
        #expect(isBrightWhite(pinCenter), "Expected white inner dot at pin center, got \(pinCenter)")
        let hasOrangePinRing = hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.50 + (6.0 / 640.0), ny: 0.50, radius: 4, matching: isOrangeAccent)
        #expect(hasOrangePinRing, "Expected orange pin ring around (0.5, 0.5)")

        // 2. Arrow near TOP (y = 0.20, x = 0.22 shaft & x = 0.34 head) — proves Y-flip is correct!
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.22, ny: 0.20, radius: 4, matching: isOrangeAccent))
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.34, ny: 0.20, radius: 4, matching: isOrangeAccent))

        // 3. White Box top edge (x = 0.775, y = 0.12) & right edge (x = 0.90, y = 0.235)
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.775, ny: 0.12, radius: 4, matching: isBrightWhite))
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.90, ny: 0.235, radius: 4, matching: isBrightWhite))

        // 4. Red Ellipse near BOTTOM (top crest at x = 0.225, y = 0.65; bottom crest at x = 0.225, y = 0.90)
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.225, ny: 0.65, radius: 4, matching: isSystemRed))
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.225, ny: 0.90, radius: 4, matching: isSystemRed))

        // 5. Orange Pen stroke in bottom-right
        #expect(hasPixelNear(in: annotatedBytes, width: 640, height: 360, nx: 0.75, ny: 0.80, radius: 8, matching: isOrangeAccent))

        // Untouched background corners & margins remain pure dark (#121418)
        for (ux, uy) in [(0.03, 0.03), (0.97, 0.97), (0.50, 0.08), (0.50, 0.92)] {
            let p = samplePixel(in: annotatedBytes, width: 640, height: 360, nx: ux, ny: uy)
            #expect(p.r == Int(bgRGB.0) && p.g == Int(bgRGB.1) && p.b == Int(bgRGB.2), "Expected untouched bg at (\(ux),\(uy)), got \(p)")
        }

        // Verify prepareMCPImage downscales a 3840x2160 PNG to long edge <= 1568 and <= 1.5 MB
        let uhdURL = fixture.tempRoot.appendingPathComponent("uhd_4k.png")
        try writeSolidPNG(width: 3840, height: 2160, rgb: (40, 80, 120), to: uhdURL)
        let prepared = try NoteImageCompositor.prepareMCPImage(from: uhdURL, maxLongEdge: 1568, maxBytes: 1_500_000)
        #expect(prepared.data.count <= 1_500_000)
        #expect(prepared.mimeType == "image/png" || prepared.mimeType == "image/jpeg")

        guard let preparedSrc = CGImageSourceCreateWithData(prepared.data as CFData, nil),
              let preparedImg = CGImageSourceCreateImageAtIndex(preparedSrc, 0, nil)
        else {
            Issue.record("Prepared MCP image data could not be decoded")
            return
        }
        #expect(max(preparedImg.width, preparedImg.height) == 1568)
        #expect(preparedImg.width == 1568)
        #expect(preparedImg.height == 882)
    }

    @Test("Hub Send wakes long-poll waiter immediately, transitions sent->working, handles questions, and formats Copy as message")
    func sendLongPollWaitQuestionsAndMessageFormat() async throws {
        let fixture = try makeTempFilmFixture()
        defer { try? FileManager.default.removeItem(at: fixture.tempRoot) }

        let hub = HubService(
            paths: fixture.appPaths,
            detector: fixture.detector,
            portRange: 17830...17849
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        let client = HubClient(paths: fixture.appPaths)
        let film = try await client.openFilm(path: fixture.blendURL.path)
        let sh030 = film.shots[2]

        // Initially disconnected
        let initialState = await hub.claudeConnectionState(for: film.id)
        #expect(initialState == .disconnected)

        // Create a draft note on sh030
        let draft = try await hub.createNote(
            filmId: film.id,
            shotId: sh030.id,
            blendFrame: 52,
            filmFrame: 51,
            rangeEnd: 60,
            text: "Camera stops here, keep it drifting",
            drawing: [
                DrawingShape(
                    kind: .arrow,
                    points: [NormalizedPoint(x: 0.2, y: 0.3), NormalizedPoint(x: 0.6, y: 0.4)],
                    color: .accent
                )
            ]
        )

        // Verify Copy as message formatting
        let formatted = NoteMessageFormatter.formatCopyAsMessage(film: film, notes: [draft])
        #expect(formatted.contains(film.mainBlendPath))
        #expect(formatted.contains("sh030 · f 52–60: \"Camera stops here, keep it drifting\""))

        // Launch concurrent long-poll wait (10 s timeout)
        let waitStarted = Date()
        let waitTask = Task {
            await hub.waitForEvents(filmId: film.id, seconds: 10)
        }

        // Wait briefly for waiter to register, verify state == .waiting
        try await Task.sleep(for: .milliseconds(60))
        let stateWhileWaiting = await hub.claudeConnectionState(for: film.id)
        #expect(stateWhileWaiting == .waiting)

        // Trigger sendNotes while waiter is active
        let sendResult = try await hub.sendNotes(filmId: film.id)
        #expect(sendResult.sentNotes.count == 1)

        // Waiter must wake up almost immediately (< 1.5 s, well under 10 s timeout)
        let waitResponse = await waitTask.value
        let elapsed = Date().timeIntervalSince(waitStarted)
        #expect(elapsed < 2.0, "Expected long-poll waiter to wake immediately, took \(elapsed)s")
        #expect(waitResponse.hasEvents == true)
        #expect(waitResponse.filmId == film.id)
        #expect(waitResponse.events.contains { $0.kind == .notesSent })
        #expect(waitResponse.notes.count == 1)
        #expect(waitResponse.notes[0].id == draft.id)
        #expect(waitResponse.notes[0].status == .working)

        let deliveredImages = try #require(waitResponse.noteImagePaths[draft.id.uuidString])
        #expect(FileManager.default.fileExists(atPath: deliveredImages.annotatedPath))
        #expect(FileManager.default.fileExists(atPath: deliveredImages.cleanPath))

        // Claude connection state transitions from waiting -> working immediately on delivery
        let stateAfterDelivery = await hub.claudeConnectionState(for: film.id)
        #expect(stateAfterDelivery == .working)

        // Verify notes.json and channel.json updated on disk
        let store = FilmStore(paths: fixture.appPaths)
        let diskNotes = store.loadNotes(mainBlendPath: film.mainBlendPath)
        #expect(diskNotes.first?.status == .working)
        let diskChannel = store.loadChannel(mainBlendPath: film.mainBlendPath)
        #expect(diskChannel.inbox.isEmpty)
        #expect(diskChannel.lastDeliveredAt != nil)

        // Test askQuestion + answerQuestion waking a waiter over HTTP
        let question = try await client.askQuestion(
            filmId: film.id,
            request: AskQuestionRequest(
                question: "Warmer or cooler rim light?",
                options: [
                    QuestionOption(id: "cooler", label: "Cooler (6500K)"),
                    QuestionOption(id: "warmer", label: "Warmer (4200K)"),
                ],
                multi: false
            )
        )
        #expect(question.isAnswered == false)

        let questionWaitStarted = Date()
        let questionWaitTask = Task {
            try await client.waitForEvents(filmId: film.id, seconds: 10)
        }
        try await Task.sleep(for: .milliseconds(80))

        let answered = try await client.answerQuestion(
            filmId: film.id,
            questionId: question.id,
            selectedOptionIds: ["warmer"]
        )
        #expect(answered.isAnswered == true)
        #expect(answered.selectedOptionIds == ["warmer"])

        let questionWaitResp = try await questionWaitTask.value
        let qElapsed = Date().timeIntervalSince(questionWaitStarted)
        #expect(qElapsed < 2.0)
        #expect(questionWaitResp.hasEvents == true)
        #expect(questionWaitResp.events.contains { $0.kind == .questionAnswered && $0.questionId == question.id })
        #expect(questionWaitResp.questions.count == 1)
        #expect(questionWaitResp.questions[0].selectedOptionIds == ["warmer"])

        // Verify wait timeout message and 3-second grace period keeping pill in `.waiting`
        let timeoutResp = await hub.waitForEvents(filmId: film.id, seconds: 1)
        #expect(timeoutResp.hasEvents == false)
        #expect(timeoutResp.message == "Nothing from Duvan yet; call shot_wait again.")
        let stateDuringGrace = await hub.claudeConnectionState(for: film.id)
        #expect(stateDuringGrace == .waiting)
    }
}
