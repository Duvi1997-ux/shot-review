import ShotReviewCore
import SwiftUI

/// Shot Review chrome tokens layered on top of BrandTheme.swift (SPEC §13).
/// BrandTheme.swift is copied verbatim from app-brand (brand 1.1.0); radii come from
/// `Brand.Radius` there. App-specific shapes, status colors, capsule/circle button styles,
/// Liquid Glass helpers and motion tokens live here.
enum BrandChrome {
    /// Continuous corner radii. Values live in `Brand.Radius` (app-brand 1.1.0); these are the
    /// names Shot Review's views use.
    enum Radius {
        /// Panels, sheets, popovers and video frames.
        static let panel: CGFloat = Brand.Radius.panel
        /// Rows and cards inside a panel; never sharper-looking than the panel.
        static let row: CGFloat = Brand.Radius.card
        /// Text fields, small thumbnails and selection highlights.
        static let field: CGFloat = Brand.Radius.control
        /// Badges and small overlay labels.
        static let badge: CGFloat = Brand.Radius.small
    }

    /// Inner padding of small labels. Off the 4 pt scale on purpose: badges hug their text
    /// the way macOS' own count badges do.
    enum Inset {
        /// Text badges (status, version, "Selected").
        static let badge = EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
        /// Badges drawn over a picture (shot strip, before/after labels).
        static let overlayBadge = EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6)
        /// Count inside a button label ("Check Fixes 3").
        static let countBadge = EdgeInsets(top: 1, leading: 5, bottom: 1, trailing: 5)
        /// Vertical padding of regular capsule buttons, text fields and toggle chips (one height).
        static let controlVertical: CGFloat = 6
        /// Larger info chips (frame range, compare labels).
        static let chip = EdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8)
    }

    /// Status colors. Brand green and amber come from the shared palette (never system green);
    /// errors and destructive actions use system red (app-brand rule).
    enum Status {
        static let success = Color(nsColor: .brandDynamic(dark: BrandAccent.green.dark, light: BrandAccent.green.light))
        static let warning = Color(nsColor: .brandDynamic(dark: BrandAccent.amber.dark, light: BrandAccent.amber.light))
        static let destructive = Color.red

        /// The one color per note status (badges and timeline pins): orange while Claude has it,
        /// green once fixed, amber for a question, secondary text for drafts and won't fix.
        static func note(_ status: NoteStatus) -> Color {
            switch status {
            case .draft, .wontfix: Brand.Colors.text2
            case .sent, .working, .reopened: Brand.Colors.accent
            case .fixed, .approved, .noted: success
            case .question: warning
            }
        }
    }

    /// Video letterbox behind the player and the before/after frames. Darker than `Brand.Colors.bg`
    /// in both appearances, so footage edges read like a monitor.
    static let videoBackdrop = NSColor(hex: 0x050507, alpha: 1)

    /// Note drawing colors. Fixed (not appearance-dependent) because they are baked into the
    /// annotated PNGs Claude sees; they must match `NoteImageCompositor` in ShotReviewCore.
    enum Drawing {
        /// Brand orange, dark-theme solid (#FFA35C), same as the compositor.
        static let accent = Color(nsColor: BrandAccent.orange.dark)
        static let white = Color.white
        /// sRGB system red (#FF3B30), same as the compositor.
        static let red = Color(nsColor: NSColor(hex: 0xFF3B30, alpha: 1))
        /// Dark outline under every stroke so it reads on bright footage.
        static let backing = Color.black.opacity(0.62)
        /// Pin-number label backing.
        static let labelBacking = Color.black.opacity(0.75)
    }

    /// Lines drawn straight over video (the before/after wipe divider): neutral, readable on any frame.
    enum OnVideo {
        static let line = Color.white.opacity(0.95)
        static let lineShadow = Color.black.opacity(0.45)
        /// Dark ring around timeline note pins so brand colors read on any track fill.
        static let pinOutline = Color.black.opacity(0.7)
    }

    static func panelShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
    }

    static func rowShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
    }

    static func fieldShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
    }

    static func badgeShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.badge, style: .continuous)
    }
}

/// Button metrics per `controlSize`, shared by every capsule style so a primary and a
/// secondary button side by side are the same height and shape.
struct BrandButtonMetrics {
    let font: Font
    let horizontal: CGFloat
    let vertical: CGFloat

    init(_ size: ControlSize) {
        switch size {
        case .mini:
            font = .caption
            horizontal = Brand.Space.s8
            vertical = 2
        case .small:
            font = .callout
            horizontal = Brand.Space.s12
            vertical = Brand.Space.s4
        case .large, .extraLarge:
            font = .title3
            horizontal = Brand.Space.s24
            vertical = Brand.Space.s8
        default:
            font = .body
            horizontal = Brand.Space.s16
            vertical = BrandChrome.Inset.controlVertical
        }
    }
}

/// Motion tokens governed by icons8:motion (transform/opacity only, Reduce Motion honored).
enum BrandMotion {
    static let pressDuration: TimeInterval = 0.16
    static let panelDuration: TimeInterval = 0.20
    static let pressScale: CGFloat = 0.97

    /// --ease-out: cubic-bezier(0.23, 1, 0.32, 1)
    static func easeOut(duration: TimeInterval) -> Animation {
        .timingCurve(0.23, 1.0, 0.32, 1.0, duration: duration)
    }

    /// --ease-in-out: cubic-bezier(0.77, 0, 0.175, 1)
    static func easeInOut(duration: TimeInterval) -> Animation {
        .timingCurve(0.77, 0.0, 0.175, 1.0, duration: duration)
    }

    /// Press feedback animation: crisp 160ms ease-out, gentler opacity-only under Reduce Motion.
    static func press(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.10) : easeOut(duration: pressDuration)
    }

    /// The "microphone is open" ring fades between full and this opacity.
    static let listeningPulseLowOpacity: Double = 0.3
    /// The listening ring's slow fade (opacity only, 1 s each way, ease-in-out). Not used under
    /// Reduce Motion, where the ring is steady.
    static let listeningPulse: Animation = easeInOut(duration: 1.0).repeatForever(autoreverses: true)

    /// Panel and state change animation: 200ms ease-out, fades cleanly under Reduce Motion.
    static func panel(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : easeOut(duration: panelDuration)
    }
}

/// Primary capsule button drawn with macOS 26 Liquid Glass.
/// Per SPEC §13, `.glassProminent` ignores `.buttonBorderShape(.capsule)` on macOS,
/// so primary glass buttons use `.glassEffect(..., in: Capsule())`. Follows `.controlSize`.
struct BrandGlassPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let metrics = BrandButtonMetrics(controlSize)
        configuration.label
            .font(metrics.font.weight(.semibold))
            .foregroundStyle(Brand.Colors.onAccent)
            .padding(.horizontal, metrics.horizontal)
            .padding(.vertical, metrics.vertical)
            .contentShape(Capsule())
            .glassEffect(
                .regular.tint(Brand.Colors.accent).interactive(),
                in: Capsule()
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.88 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Secondary capsule button for surface/content areas (no glass-on-content). Follows `.controlSize`.
struct BrandCapsuleSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let metrics = BrandButtonMetrics(controlSize)
        configuration.label
            .font(metrics.font.weight(.medium))
            .foregroundStyle(Brand.Colors.text)
            .padding(.horizontal, metrics.horizontal)
            .padding(.vertical, metrics.vertical)
            .background(Capsule().fill(Brand.Colors.raised))
            .overlay(Capsule().strokeBorder(Brand.Colors.line, lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.85 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Secondary capsule glass button. Use it beside a `BrandGlassPrimaryButtonStyle` button so the
/// pair shares one material, shape and height (same metrics). Follows `.controlSize`.
struct BrandGlassCapsuleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let metrics = BrandButtonMetrics(controlSize)
        configuration.label
            .font(metrics.font.weight(.medium))
            .foregroundStyle(Brand.Colors.text)
            .padding(.horizontal, metrics.horizontal)
            .padding(.vertical, metrics.vertical)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.88 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Destructive capsule (Stop, Move to Trash): system red text on a light red tint, never the accent.
/// Follows `.controlSize`.
struct BrandDestructiveCapsuleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let metrics = BrandButtonMetrics(controlSize)
        let red = BrandChrome.Status.destructive
        configuration.label
            .font(metrics.font.weight(.medium))
            .foregroundStyle(red)
            .padding(.horizontal, metrics.horizontal)
            .padding(.vertical, metrics.vertical)
            .background(Capsule().fill(red.opacity(0.14)))
            .overlay(Capsule().strokeBorder(red.opacity(0.4), lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.85 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Circle icon button style (SPEC §13). Supports surface or Liquid Glass chrome.
struct BrandCircleIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var size: CGFloat = 32
    var useGlass: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let base = configuration.label
            .frame(width: size, height: size)
            .foregroundStyle(Brand.Colors.text)
            .contentShape(Circle())

        Group {
            if useGlass {
                base.glassEffect(.regular.interactive(), in: Circle())
            } else {
                base
                    .background(Circle().fill(Brand.Colors.raised))
                    .overlay(Circle().strokeBorder(Brand.Colors.line, lineWidth: 1))
            }
        }
        .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
        .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.85 : 1.0))
        .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

extension View {
    /// Continuous-corner branded panel container (16 pt radius, subtle 1 pt border).
    func brandPanel(fill: Color = Brand.Colors.surface) -> some View {
        background(BrandChrome.panelShape().fill(fill))
            .overlay(BrandChrome.panelShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
    }

    /// Continuous-corner branded row or card inside a panel (16 pt radius, brand 1.1.0).
    func brandRow(fill: Color = Brand.Colors.raised) -> some View {
        background(BrandChrome.rowShape().fill(fill))
            .overlay(BrandChrome.rowShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
    }

    /// Continuous-corner branded text field container (10 pt radius). Rows use `brandRow()`.
    func brandField(fill: Color = Brand.Colors.raised) -> some View {
        background(BrandChrome.fieldShape().fill(fill))
            .overlay(BrandChrome.fieldShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
    }

    /// Continuous-corner branded badge pill (6 pt radius).
    func brandBadge(fill: Color = Brand.Colors.raised) -> some View {
        background(BrandChrome.badgeShape().fill(fill))
            .overlay(BrandChrome.badgeShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
    }
}
