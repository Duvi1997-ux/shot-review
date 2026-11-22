// The brand's app-icon formula (from the Grit Guides Pro and Render in Place icons, 2026-11-07).
// Copy this file into the app's Branding folder, then edit ONLY drawSymbol() at the bottom.
// Run from the app's folder:  swift Branding/make-icon.swift <hue> Branding     e.g. ... teal Branding
// Writes <out>/AppIcon.iconset (all ten sizes) and <out>/AppIcon.icns.
// Fixed by the formula: near-black tile (lighter at the top), faint white edge, Apple's macOS grid, soft shadows
// under accent shapes, and 16/32/64 px drawn on their pixel grid. The block below (hues and grid) is generated from
// tokens.json by tools/build.mjs.
import AppKit

// BEGIN HUES
// Generated from tokens.json (brand-version: 1.0.0). Don't edit by hand.
let iconCanvas: CGFloat = 1024
let iconBody = CGRect(x: 100, y: 100, width: 824, height: 824)
let iconCorner: CGFloat = 185
let iconEdgeOpacity: CGFloat = 0.14
let tileTop: UInt32 = 0x1E1E22, tileBottom: UInt32 = 0x050506
let hues: [String: (top: UInt32, bottom: UInt32)] = [
    "cyan": (top: 0x7AD6FF, bottom: 0x1F8FE0),
    "indigo": (top: 0x8A9BFF, bottom: 0x4A5BE0),
    "violet": (top: 0xB79CFF, bottom: 0x7A4DE8),
    "magenta": (top: 0xFF8AD8, bottom: 0xD0369E),
    "red": (top: 0xFF8A80, bottom: 0xE0383A),
    "orange": (top: 0xFFB36B, bottom: 0xF06A1F),
    "amber": (top: 0xFFD866, bottom: 0xE8A317),
    "green": (top: 0x8EEA8A, bottom: 0x2FAE4E),
    "teal": (top: 0x6FF0D2, bottom: 0x12A88F),
    "silver": (top: 0xD6DCE6, bottom: 0x7D8796),
]
// END HUES

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func gradient(_ c: CGContext, _ top: UInt32, _ bottom: UInt32, in rect: CGRect) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(bottom), color(top)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
}


/// What changes with the size. Coordinates are in the 1024 canvas, y up (CoreGraphics).
struct Detail {
    let pixels: Int
    /// 16, 32 and 64 px: draw fewer, thicker parts and keep edges on whole pixels.
    var simple: Bool { pixels <= 64 }
    /// One pixel, in canvas units.
    var unit: CGFloat { iconCanvas / CGFloat(pixels) }
    /// Snaps a canvas coordinate to a whole pixel at the small sizes.
    func snap(_ v: CGFloat) -> CGFloat { simple ? (v / unit).rounded() * unit : v }
    /// A soft drop shadow, sized in pixels so it scales with the icon; none at the small sizes.
    func shadow(_ c: CGContext, offset: CGFloat = 14, blur: CGFloat = 30, alpha: CGFloat = 0.5) {
        guard !simple else { return }
        c.setShadow(offset: CGSize(width: 0, height: -offset / unit), blur: blur / unit, color: color(0x000000, alpha))
    }
}

/// The app's accent: fills any shape with the hue's top-to-bottom gradient and a soft shadow under it.
struct Accent {
    let top: UInt32, bottom: UInt32
    func fill(_ c: CGContext, _ path: CGPath, detail: Detail) {
        let box = path.boundingBoxOfPath
        c.saveGState(); detail.shadow(c); c.addPath(path); c.setFillColor(color(bottom)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(path); c.clip(); gradient(c, top, bottom, in: box); c.restoreGState()
    }
}

/// White at the three brand steps: primary 100%, secondary 65%, tertiary 35%.
enum Step: CGFloat { case primary = 1, secondary = 0.65, tertiary = 0.35 }
func white(_ step: Step = .primary) -> CGColor { color(0xFFFFFF, step.rawValue) }

func drawTile(_ c: CGContext, detail d: Detail) {
    // Snap both edges (not origin and size separately) so the tile stays centred at 16 px.
    let x0 = d.snap(iconBody.minX), x1 = d.snap(iconBody.maxX), y0 = d.snap(iconBody.minY), y1 = d.snap(iconBody.maxY)
    let tile = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    let corner = iconCorner * tile.width / iconBody.width
    c.saveGState(); c.addPath(rounded(tile, corner)); c.clip(); gradient(c, tileTop, tileBottom, in: tile); c.restoreGState()
    let edge = max(4, d.unit)                         // at least one pixel
    c.addPath(rounded(tile.insetBy(dx: edge / 2, dy: edge / 2), corner - edge / 2))
    c.setStrokeColor(color(0xFFFFFF, iconEdgeOpacity)); c.setLineWidth(edge); c.strokePath()
}

func png(_ pixels: Int, accent: Accent) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(pixels) / iconCanvas, y: CGFloat(pixels) / iconCanvas)
    let detail = Detail(pixels: pixels)
    drawTile(c, detail: detail)
    drawSymbol(c, accent: accent, detail: detail)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

func main() {
    let args = CommandLine.arguments
    guard args.count == 3 else {
        FileHandle.standardError.write("usage: swift make-icon.swift <hue> <out folder>\n".data(using: .utf8)!); exit(2)
    }
    guard let hue = hues[args[1]] else {
        FileHandle.standardError.write("unknown hue \(args[1]); one of: \(hues.keys.sorted().joined(separator: ", "))\n".data(using: .utf8)!); exit(2)
    }
    let out = URL(fileURLWithPath: args[2])
    let iconset = out.appendingPathComponent("AppIcon.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    let accent = Accent(top: hue.top, bottom: hue.bottom)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
            try! png(points * scale, accent: accent).write(to: iconset.appendingPathComponent(name))
        }
    }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
    try! tool.run(); tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { print("iconutil failed"); exit(1) }
    print("wrote", out.appendingPathComponent("AppIcon.icns").path)
}

// MARK: - The app's symbol. Edit only this function.
// Rules: white shapes with rounded ends, secondary parts at .secondary / .tertiary, ONE accent shape via accent.fill.
// At detail.simple sizes draw fewer, thicker parts and snap edges with detail.snap.
// This sample (three stepped bars over an accent bar) is a placeholder: replace it with the app's own symbol.
func drawSymbol(_ c: CGContext, accent: Accent, detail d: Detail) {
    c.setLineCap(.round)
    c.setLineJoin(.round)

    // Helper for the review note-pin: three circular corners + pointed-rounded bottom-left tip.
    func notePinPath(_ rect: CGRect, tipRadius: CGFloat) -> CGPath {
        let r = min(rect.width, rect.height) * 0.5
        let tr = min(tipRadius, r * 0.5)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.maxY - r), radius: r)
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX + r, y: rect.maxY), radius: r)
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                 tangent2End: CGPoint(x: rect.minX, y: rect.minY + tr), radius: r)
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.minX + tr, y: rect.minY), radius: tr)
        p.closeSubpath()
        return p
    }

    if d.simple {
        // Keep stroke an exact integer pixel width so insetBy(stroke/2) aligns to whole pixels.
        let stroke = max(1, (64 / d.unit).rounded()) * d.unit
        let fx0 = d.snap(224), fx1 = d.snap(756)
        let fy0 = d.snap(264), fy1 = d.snap(672)
        let outer = CGRect(x: fx0, y: fy0, width: fx1 - fx0, height: fy1 - fy0)
        let strokeRect = outer.insetBy(dx: stroke / 2, dy: stroke / 2)

        // Inner horizontal film-strip rail bar (subtle secondary cue at 32/64 px)
        if d.pixels >= 32 {
            let railW = max(1, (24 / d.unit).rounded()) * d.unit
            let railY = d.snap(fy0 + (fy1 - fy0) * 0.25) + railW / 2
            c.setStrokeColor(white(.tertiary))
            c.setLineWidth(railW)
            c.move(to: CGPoint(x: fx0 + stroke, y: railY))
            c.addLine(to: CGPoint(x: fx1 - stroke, y: railY))
            c.strokePath()
        }

        // Primary pixel-aligned rounded film frame
        let frameCorner = d.pixels <= 16 ? stroke * 0.5 : max(36, d.unit * 1.2)
        c.addPath(rounded(strokeRect, frameCorner))
        c.setStrokeColor(white(.primary))
        c.setLineWidth(stroke)
        c.strokePath()

        // Orange review note-pin overlapping the top-right corner
        let px0 = d.snap(576), px1 = d.snap(816)
        let py0 = d.snap(512), py1 = d.snap(752)
        let pinRect = CGRect(x: px0, y: py0, width: px1 - px0, height: py1 - py0)
        accent.fill(c, notePinPath(pinRect, tipRadius: max(20, d.unit * 0.35)), detail: d)
        return
    }

    // Full-detail film frame geometry (centered visually with the overlapping top-right pin)
    let frame = CGRect(x: 242, y: 298, width: 500, height: 368)
    let frameCorner: CGFloat = 46
    let frameStroke: CGFloat = 36

    // Inner aperture rails (top & bottom horizontal dividers at tertiary 35%)
    let bottomRailY: CGFloat = 374
    let topRailY: CGFloat = 590
    c.setStrokeColor(white(.tertiary))
    c.setLineWidth(14)
    c.move(to: CGPoint(x: frame.minX + 18, y: bottomRailY))
    c.addLine(to: CGPoint(x: frame.maxX - 18, y: bottomRailY))
    c.move(to: CGPoint(x: frame.minX + 18, y: topRailY))
    c.addLine(to: CGPoint(x: frame.maxX - 18, y: topRailY))
    c.strokePath()

    // Subtle inner viewfinder corner ticks inside the 16:9 shot aperture (tertiary 35%)
    let vf = CGRect(x: 312, y: 416, width: 360, height: 132)
    let tick: CGFloat = 32
    c.setStrokeColor(white(.tertiary))
    c.setLineWidth(12)
    // Bottom-left tick
    c.move(to: CGPoint(x: vf.minX, y: vf.minY + tick))
    c.addLine(to: CGPoint(x: vf.minX, y: vf.minY))
    c.addLine(to: CGPoint(x: vf.minX + tick, y: vf.minY))
    // Top-left tick
    c.move(to: CGPoint(x: vf.minX, y: vf.maxY - tick))
    c.addLine(to: CGPoint(x: vf.minX, y: vf.maxY))
    c.addLine(to: CGPoint(x: vf.minX + tick, y: vf.maxY))
    // Bottom-right tick
    c.move(to: CGPoint(x: vf.maxX - tick, y: vf.minY))
    c.addLine(to: CGPoint(x: vf.maxX, y: vf.minY))
    c.addLine(to: CGPoint(x: vf.maxX, y: vf.minY + tick))
    c.strokePath()

    // Film sprocket pills along top & bottom strips (secondary 65%), symmetric inside frame
    let sprocketW: CGFloat = 44
    let sprocketH: CGFloat = 22
    let sprocketXs: [CGFloat] = [320, 420, 520, 620]
    c.setFillColor(white(.secondary))
    for sx in sprocketXs {
        // Bottom sprocket row
        let bottomSprocket = CGRect(x: sx, y: 325, width: sprocketW, height: sprocketH)
        c.addPath(rounded(bottomSprocket, sprocketH / 2))
        c.fillPath()
        // Top sprocket row (omit rightmost where the orange pin overlaps cleanly)
        if sx < 580 {
            let topSprocket = CGRect(x: sx, y: 617, width: sprocketW, height: sprocketH)
            c.addPath(rounded(topSprocket, sprocketH / 2))
            c.fillPath()
        }
    }

    // Outer rounded film frame (primary 100%)
    c.addPath(rounded(frame, frameCorner))
    c.setStrokeColor(white(.primary))
    c.setLineWidth(frameStroke)
    c.strokePath()

    // ONE orange accent shape: clean rounded review note-pin overlapping the top-right corner
    let pinRect = CGRect(x: 616, y: 556, width: 184, height: 184)
    accent.fill(c, notePinPath(pinRect, tipRadius: 24), detail: d)
}

main()
