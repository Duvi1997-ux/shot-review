import SwiftUI

/// Shot Review chrome tokens layered on top of BrandTheme.swift (SPEC §13).
/// BrandTheme.swift is copied verbatim from app-brand; app-specific macOS 26
/// radii, capsule/circle button styles, Liquid Glass helpers, and motion tokens live here.
enum BrandChrome {
    /// Continuous corner radii per SPEC §13.
    enum Radius {
        static let panel: CGFloat = 16
        static let field: CGFloat = 10
        static let badge: CGFloat = 6
    }

    static func panelShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
    }

    static func fieldShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
    }

    static func badgeShape() -> RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.badge, style: .continuous)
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

    /// Panel and state change animation: 200ms ease-out, fades cleanly under Reduce Motion.
    static func panel(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : easeOut(duration: panelDuration)
    }
}

/// Primary capsule button drawn with macOS 26 Liquid Glass.
/// Per SPEC §13, `.glassProminent` ignores `.buttonBorderShape(.capsule)` on macOS,
/// so primary glass buttons use `.glassEffect(..., in: Capsule())`.
struct BrandGlassPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Brand.Colors.onAccent)
            .padding(.horizontal, Brand.Space.s16)
            .padding(.vertical, Brand.Space.s8)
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

/// Secondary capsule button for surface/content areas (no glass-on-content).
struct BrandCapsuleSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Brand.Colors.text)
            .padding(.horizontal, Brand.Space.s16)
            .padding(.vertical, Brand.Space.s8)
            .background(Capsule().fill(Brand.Colors.raised))
            .overlay(Capsule().strokeBorder(Brand.Colors.line, lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.85 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Secondary capsule glass button for toolbar / overlay chrome.
struct BrandGlassCapsuleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Brand.Colors.text)
            .padding(.horizontal, Brand.Space.s12)
            .padding(.vertical, 6)
            .contentShape(Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.88 : 1.0))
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

    /// Continuous-corner branded field container (10 pt radius).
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
