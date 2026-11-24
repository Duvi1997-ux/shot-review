import Foundation

/// Where a note on a video frame comes from in Blender.
public struct VideoNoteSource: Codable, Equatable, Hashable, Sendable {
    public var segment: String
    public var label: String?
    public var blend: String
    public var scene: String?
    public var camera: String?
    public var blendFrame: Int

    public init(segment: String, label: String?, blend: String, scene: String?, camera: String?, blendFrame: Int) {
        self.segment = segment
        self.label = label
        self.blend = blend
        self.scene = scene
        self.camera = camera
        self.blendFrame = blendFrame
    }
}

public enum VideoSourceResolver {
    /// The source(s) behind `videoFrame`. Empty when the frame is unmapped. In a split segment the source
    /// whose region holds every drawing's centre wins; otherwise all sources of the segment are listed.
    ///
    /// A range note (`rangeEnd` past `videoFrame`) also lists every source of each later segment the range
    /// reaches, at the Blender frame where the range enters that segment: the drawing was made on the
    /// first frame, so it only picks a half there. A range that starts on an unmapped frame stays unmapped.
    public static func sources(
        in map: VideoMap,
        videoFrame: Int,
        rangeEnd: Int? = nil,
        drawing: [DrawingShape]
    ) -> [VideoNoteSource] {
        var result = startSources(in: map, videoFrame: videoFrame, drawing: drawing)
        guard !result.isEmpty, let rangeEnd, rangeEnd > videoFrame else { return result }
        // The same order and clipping as the shots Duvan sees (an overlapped segment starts after the earlier one).
        var cursor = videoFrame + 1
        for segment in map.segments.sorted(by: { $0.videoStart < $1.videoStart }) where segment.videoEnd >= cursor {
            let entry = max(segment.videoStart, cursor)
            guard entry <= rangeEnd else { break }
            if segment.videoStart > videoFrame {
                result += segment.sources.map { note(for: $0, in: segment, videoFrame: entry) }
            }
            cursor = segment.videoEnd + 1
        }
        return result
    }

    private static func startSources(in map: VideoMap, videoFrame: Int, drawing: [DrawingShape]) -> [VideoNoteSource] {
        guard let segment = map.segments.first(where: { $0.videoStart <= videoFrame && videoFrame <= $0.videoEnd })
        else { return [] }

        var chosen = segment.sources
        if segment.sources.count > 1, !drawing.isEmpty {
            // A shape belongs to a source when its centre and all its points fall in that source's region;
            // a shape that reaches into several regions (or none) leaves every source listed.
            let hits = drawing.filter { !$0.points.isEmpty }.map { shape in
                (shape.points + [centre(of: shape)].compactMap { $0 }).map { point in
                    segment.sources.firstIndex { contains($0.region, point) }
                }
            }.flatMap { $0 }
            if let first = hits.first, let index = first, hits.allSatisfy({ $0 == index }) {
                chosen = [segment.sources[index]]
            }
        }
        return chosen.map { note(for: $0, in: segment, videoFrame: videoFrame) }
    }

    private static func note(for source: VideoMapSource, in segment: VideoMapSegment, videoFrame: Int) -> VideoNoteSource {
        VideoNoteSource(
            segment: segment.name,
            label: source.label,
            blend: source.blend,
            scene: source.scene,
            camera: source.camera,
            blendFrame: source.blendStart + (videoFrame - segment.videoStart)
        )
    }

    /// One `Shot` per stretch of the video, tiling `1...videoFrameCount` with no overlap and no hole.
    /// Overlaps are clipped (the later segment starts after the earlier one ends); holes become "Unmapped".
    /// A shot keeps the id of an existing shot with the same name.
    public static func tiledShots(map: VideoMap?, videoFrameCount: Int, existing: [Shot]) -> [Shot] {
        var available = existing
        var shots: [Shot] = []

        func add(name: String, start: Int, end: Int, source: VideoMapSource?) {
            let id = available.firstIndex { $0.name == name }.map { available.remove(at: $0).id } ?? UUID()
            shots.append(Shot(
                id: id,
                name: name,
                order: shots.count,
                blendFile: source?.blend ?? "",
                scene: source?.scene ?? "",
                camera: source?.camera,
                frameStart: start,
                frameEnd: end,
                previewRev: nil,
                finalRev: nil,
                dirtyPreview: false,
                dirtyFinal: false
            ))
        }

        guard videoFrameCount >= 1 else { return [] }
        guard let map else {
            add(name: "Video", start: 1, end: videoFrameCount, source: nil)
            return shots
        }

        var cursor = 1
        for segment in map.segments.sorted(by: { $0.videoStart < $1.videoStart }) {
            let start = max(segment.videoStart, cursor)
            let end = min(segment.videoEnd, videoFrameCount)
            guard start <= end else { continue }
            if start > cursor { add(name: "Unmapped", start: cursor, end: start - 1, source: nil) }
            add(name: segment.name, start: start, end: end, source: segment.sources.first)
            cursor = end + 1
        }
        if cursor <= videoFrameCount { add(name: "Unmapped", start: cursor, end: videoFrameCount, source: nil) }
        return shots
    }

    /// The video frame in `map` that shows what `source` showed (same `.blend`, and camera when both have one).
    /// Nil when the new map has no segment for it.
    public static func videoFrame(for source: VideoNoteSource, in map: VideoMap) -> Int? {
        let wanted = standardized(source.blend)
        for segment in map.segments {
            for candidate in segment.sources where standardized(candidate.blend) == wanted {
                if let a = candidate.camera, let b = source.camera, a != b { continue }
                let span = segment.videoEnd - segment.videoStart
                let offset = source.blendFrame - candidate.blendStart
                if offset >= 0, offset <= span { return segment.videoStart + offset }
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Pin: its point. Other kinds: centre of the bounding box of their points.
    private static func centre(of shape: DrawingShape) -> NormalizedPoint? {
        guard !shape.points.isEmpty else { return nil }
        if shape.kind == .pin { return shape.points[0] }
        let xs = shape.points.map(\.x), ys = shape.points.map(\.y)
        return NormalizedPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2)
    }

    /// Half-open so a point on a shared edge belongs to one region; the picture's far edge (1.0) is included.
    private static func contains(_ region: [Double]?, _ p: NormalizedPoint) -> Bool {
        guard let region, region.count == 4 else { return false }
        let (x, y, w, h) = (region[0], region[1], region[2], region[3])
        let inX = p.x >= x && (p.x < x + w || (x + w >= 1 && p.x <= 1))
        let inY = p.y >= y && (p.y < y + h || (y + h >= 1 && p.y <= 1))
        return inX && inY
    }
}
