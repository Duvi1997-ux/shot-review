import AppKit
import ShotReviewCore
import SwiftUI

/// Interactive normalized-coordinate annotation canvas overlaid directly onto `displayedVideoRect`.
struct DrawingCanvasView: View {
    let existingNotesAtFrame: [Note]
    let selectedNoteId: UUID?
    let draftShapes: [DrawingShape]
    let activeTool: DrawingShapeKind
    let activeColor: DrawingColor
    let onInteractionStarted: () -> Void
    let onCommitShape: (DrawingShape) -> Void

    @State private var dragStart: NormalizedPoint?
    @State private var inProgressShape: DrawingShape?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size

            Canvas { context, canvasSize in
                guard canvasSize.width > 1, canvasSize.height > 1 else { return }

                // 1. Existing notes on this frame (subtle unless selected)
                for note in existingNotesAtFrame where !note.drawing.isEmpty {
                    let opacity: Double = (note.id == selectedNoteId) ? 0.98 : 0.48
                    var noteContext = context
                    noteContext.opacity = opacity
                    for shape in note.drawing {
                        Self.draw(shape: shape, in: &noteContext, size: canvasSize)
                    }
                }

                // 2. Active draft shapes being composed for the next note
                for shape in draftShapes {
                    Self.draw(shape: shape, in: &context, size: canvasSize)
                }

                // 3. Live in-progress shape during current pointer drag
                if let live = inProgressShape {
                    Self.draw(shape: live, in: &context, size: canvasSize)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard size.width > 1, size.height > 1 else { return }
                        let current = normalizedPoint(from: value.location, in: size)

                        if dragStart == nil {
                            onInteractionStarted()
                            dragStart = normalizedPoint(from: value.startLocation, in: size)
                        }

                        guard let start = dragStart else { return }

                        switch activeTool {
                        case .pin:
                            inProgressShape = DrawingShape(kind: .pin, points: [current], color: activeColor)
                        case .arrow, .box, .ellipse:
                            inProgressShape = DrawingShape(kind: activeTool, points: [start, current], color: activeColor)
                        case .pen:
                            var pts = inProgressShape?.points ?? [start]
                            if let last = pts.last {
                                let dist = hypot(current.x - last.x, current.y - last.y)
                                if dist >= 0.004 {
                                    pts.append(current)
                                }
                            } else {
                                pts.append(current)
                            }
                            inProgressShape = DrawingShape(kind: .pen, points: pts, color: activeColor)
                        }
                    }
                    .onEnded { value in
                        defer {
                            dragStart = nil
                            inProgressShape = nil
                        }
                        guard size.width > 1, size.height > 1 else { return }
                        let endPt = normalizedPoint(from: value.location, in: size)
                        let startPt = dragStart ?? normalizedPoint(from: value.startLocation, in: size)

                        switch activeTool {
                        case .pin:
                            onCommitShape(DrawingShape(kind: .pin, points: [endPt], color: activeColor))
                        case .arrow, .box, .ellipse:
                            let dist = hypot(endPt.x - startPt.x, endPt.y - startPt.y)
                            if dist >= 0.008 {
                                onCommitShape(DrawingShape(kind: activeTool, points: [startPt, endPt], color: activeColor))
                            }
                        case .pen:
                            var pts = inProgressShape?.points ?? [startPt]
                            if let last = pts.last {
                                if hypot(endPt.x - last.x, endPt.y - last.y) >= 0.002 {
                                    pts.append(endPt)
                                }
                            }
                            if !pts.isEmpty {
                                onCommitShape(DrawingShape(kind: .pen, points: pts, color: activeColor))
                            }
                        }
                    }
            )
            .accessibilityLabel("Frame annotation canvas")
        }
    }

    private func normalizedPoint(from location: CGPoint, in size: CGSize) -> NormalizedPoint {
        let nx = min(1.0, max(0.0, Double(location.x / size.width)))
        let ny = min(1.0, max(0.0, Double(location.y / size.height)))
        return NormalizedPoint(x: nx, y: ny)
    }

    // MARK: - SwiftUI Canvas Shape Drawing (Matches NoteImageCompositor)

    static func swiftUIColor(for color: DrawingColor) -> Color {
        switch color {
        case .accent:
            Color(nsColor: NSColor(hex: 0xFFA35C, alpha: 1))
        case .white:
            Color.white
        case .red:
            Color(nsColor: NSColor(hex: 0xFF3B30, alpha: 1))
        }
    }

    private static func canvasPoint(from pt: NormalizedPoint, size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(pt.x) * size.width, y: CGFloat(pt.y) * size.height)
    }

    private static func draw(shape: DrawingShape, in context: inout GraphicsContext, size: CGSize) {
        let lineWidth = max(2.5, min(size.width, size.height) * 0.0055)
        let backingWidth = lineWidth + max(2.0, lineWidth * 0.75)
        let color = swiftUIColor(for: shape.color)
        let backing = Color.black.opacity(0.62)

        switch shape.kind {
        case .pin:
            guard let first = shape.points.first else { return }
            let center = canvasPoint(from: first, size: size)
            let radius = max(8.0, lineWidth * 3.0)
            let tailTip = CGPoint(x: center.x, y: center.y + radius * 1.55)
            let tailSpread = radius * 0.62

            var tail = Path()
            tail.move(to: CGPoint(x: center.x - tailSpread, y: center.y + radius * 0.45))
            tail.addLine(to: tailTip)
            tail.addLine(to: CGPoint(x: center.x + tailSpread, y: center.y + radius * 0.45))
            tail.closeSubpath()

            let haloRadius = radius + max(1.8, lineWidth * 0.5)
            let haloCircle = Path(ellipseIn: CGRect(
                x: center.x - haloRadius,
                y: center.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            ))
            context.stroke(tail, with: .color(backing), style: StrokeStyle(lineWidth: max(2.5, lineWidth * 0.8), lineJoin: .round))
            context.fill(tail, with: .color(backing))
            context.fill(haloCircle, with: .color(backing))

            let markerCircle = Path(ellipseIn: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            context.fill(tail, with: .color(color))
            context.fill(markerCircle, with: .color(color))

            let innerRadius = max(2.4, radius * 0.34)
            let innerRect = CGRect(
                x: center.x - innerRadius,
                y: center.y - innerRadius,
                width: innerRadius * 2,
                height: innerRadius * 2
            )
            if shape.color == .white {
                context.stroke(
                    Path(ellipseIn: innerRect.insetBy(dx: -1.0, dy: -1.0)),
                    with: .color(Color.black.opacity(0.75)),
                    lineWidth: max(1.2, lineWidth * 0.35)
                )
            }
            context.fill(Path(ellipseIn: innerRect), with: .color(.white))

        case .arrow:
            guard shape.points.count >= 2 else { return }
            let start = canvasPoint(from: shape.points[0], size: size)
            let end = canvasPoint(from: shape.points[1], size: size)
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0.5 else { return }

            let angle = atan2(dy, dx)
            let headLength = min(length * 0.45, max(12.0, lineWidth * 4.4))
            let halfAngle: CGFloat = .pi / 6.2

            let wing1 = CGPoint(
                x: end.x - headLength * cos(angle - halfAngle),
                y: end.y - headLength * sin(angle - halfAngle)
            )
            let wing2 = CGPoint(
                x: end.x - headLength * cos(angle + halfAngle),
                y: end.y - headLength * sin(angle + halfAngle)
            )
            let shaftEnd = CGPoint(
                x: end.x - (headLength * 0.65) * cos(angle),
                y: end.y - (headLength * 0.65) * sin(angle)
            )

            var shaft = Path()
            shaft.move(to: start)
            shaft.addLine(to: shaftEnd)

            var head = Path()
            head.move(to: end)
            head.addLine(to: wing1)
            head.addLine(to: wing2)
            head.closeSubpath()

            context.stroke(shaft, with: .color(backing), style: StrokeStyle(lineWidth: backingWidth, lineCap: .round, lineJoin: .round))
            context.stroke(head, with: .color(backing), style: StrokeStyle(lineWidth: max(2.2, lineWidth * 0.8), lineJoin: .round))
            context.fill(head, with: .color(backing))

            context.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            context.fill(head, with: .color(color))
            context.stroke(head, with: .color(color), style: StrokeStyle(lineWidth: max(1.2, lineWidth * 0.3), lineJoin: .round))

        case .box:
            guard shape.points.count >= 2 else { return }
            let p0 = canvasPoint(from: shape.points[0], size: size)
            let p1 = canvasPoint(from: shape.points[1], size: size)
            let rect = CGRect(
                x: min(p0.x, p1.x),
                y: min(p0.y, p1.y),
                width: abs(p1.x - p0.x),
                height: abs(p1.y - p0.y)
            )
            guard rect.width >= 1 || rect.height >= 1 else { return }
            let corner = min(10.0, min(rect.width, rect.height) * 0.16)
            let path = Path(roundedRect: rect, cornerRadius: corner, style: .continuous)
            context.stroke(path, with: .color(backing), style: StrokeStyle(lineWidth: backingWidth, lineJoin: .round))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

        case .ellipse:
            guard shape.points.count >= 2 else { return }
            let p0 = canvasPoint(from: shape.points[0], size: size)
            let p1 = canvasPoint(from: shape.points[1], size: size)
            let rect = CGRect(
                x: min(p0.x, p1.x),
                y: min(p0.y, p1.y),
                width: abs(p1.x - p0.x),
                height: abs(p1.y - p0.y)
            )
            guard rect.width >= 1 || rect.height >= 1 else { return }
            let path = Path(ellipseIn: rect)
            context.stroke(path, with: .color(backing), lineWidth: backingWidth)
            context.stroke(path, with: .color(color), lineWidth: lineWidth)

        case .pen:
            guard !shape.points.isEmpty else { return }
            let pts = shape.points.map { canvasPoint(from: $0, size: size) }
            if pts.count == 1 {
                let r = lineWidth * 0.65
                let backingR = backingWidth * 0.65
                context.fill(Path(ellipseIn: CGRect(x: pts[0].x - backingR, y: pts[0].y - backingR, width: backingR * 2, height: backingR * 2)), with: .color(backing))
                context.fill(Path(ellipseIn: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2)), with: .color(color))
                return
            }

            var path = Path()
            path.move(to: pts[0])
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    path.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last {
                    path.addLine(to: last)
                }
            }
            context.stroke(path, with: .color(backing), style: StrokeStyle(lineWidth: backingWidth, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}
