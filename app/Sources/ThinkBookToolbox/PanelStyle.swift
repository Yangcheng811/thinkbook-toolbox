import SwiftUI
import AppKit

// The menu bar panel's look, after QuotaView's Liquid Glass design:
//   - Shell: the system panel's own Liquid Glass under a progressive tint: solid near the top,
//     then easing (quintic smoothstep) to a light veil, so the lower part turns into clear glass
//     with the wallpaper glowing through. Black tint in dark mode, white in light mode.
//   - Cards: translucent wash backed by real `.clear` Liquid Glass (`glassEffect`), 16 pt
//     continuous corners, with native specular edge refraction.
//   - Options: interactive `.clear` Liquid Glass tiles (`glassEffect(.clear.tint(...).interactive())`),
//     the selected one lifted with a brighter glass tint.
//   - Buttons (footer Drivers, Settings, Quit/Exit, and in-card pills): interactive `.clear`
//     Liquid Glass capsules and circles, matching QuotaView's utility chrome.
// Appearance: Dark, Light or Auto (follows macOS), set in Settings → General.
// Reduce Transparency, and macOS before 26, fall back to translucent/solid fills.

let panelCornerRadius: CGFloat = 24

enum PanelAppearance: String, CaseIterable, Identifiable {
    case auto, dark, light
    var id: String { rawValue }
    static let key = "panelAppearance"

    var title: LocalizedStringKey {
        switch self {
        case .auto: return "Auto"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

extension View {
    /// Applies the chosen panel appearance (Auto leaves the system's).
    @ViewBuilder
    func panelAppearance(_ a: PanelAppearance) -> some View {
        if let s = a.scheme { environment(\.colorScheme, s) } else { self }
    }
}

/// White on dark, black on light: the colour panel fills, edges and text are mixed from.
struct PanelInk {
    let scheme: ColorScheme
    var color: Color { scheme == .dark ? .white : .black }
    func callAsFunction(_ opacity: Double) -> Color { color.opacity(opacity) }
}

/// The panel's outer Liquid Glass shell, hosted in its own sibling NSHostingView behind the
/// content (matching QuotaView's `IslandLiquidGlassShell`): real `.clear` Liquid Glass for the
/// entire rounded panel, with a progressive smoothstep gradient clipped to the same shape so the
/// header is crisp and the lower half stays crystal-clear glass over the wallpaper.
struct PanelShellBackdrop: View {
    let cornerRadius: CGFloat
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue
    private var appearance: PanelAppearance { PanelAppearance(rawValue: appearanceRaw) ?? .auto }

    var body: some View {
        PanelShellBackdropBody(cornerRadius: cornerRadius, appearance: appearance)
            .panelAppearance(appearance)
    }
}

private struct PanelShellBackdropBody: View {
    let cornerRadius: CGFloat
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(macOS 26.0, *), !reduceTransparency {
                // `.regular` Liquid Glass keeps the large panel crisp and smooth without
                // smearing wallpaper lines behind cards/text, while preserving the native
                // Liquid Glass rim and refraction.
                Color.clear
                    .glassEffect(.regular, in: shape)
                    .overlay {
                        shape.fill(PanelGlassBackground.gradient(scheme))
                            .allowsHitTesting(false)
                    }
            } else {
                shape.fill(scheme == .dark ? Color(white: 0.08).opacity(0.96) : Color(white: 0.96).opacity(0.96))
                    .overlay(shape.strokeBorder(PanelInk(scheme: scheme)(0.14), lineWidth: 0.5))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background(WindowAppearance(appearance: appearance.nsAppearance))
    }
}

/// Progressive tint gradient helper (also used for `--snapshot-menu`).
struct PanelGlassBackground: View {
    let cornerRadius: CGFloat
    let appearance: PanelAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if #available(macOS 26.0, *), !reduceTransparency {
                shape.fill(Self.gradient(scheme))
            } else {
                shape.fill(scheme == .dark ? Color(white: 0.08).opacity(0.97) : Color(white: 0.96).opacity(0.97))
            }
        }
        .ignoresSafeArea()
        .background(WindowAppearance(appearance: appearance.nsAppearance))
    }

    /// Progressive tint over the `.regular` Liquid Glass shell: deeper near the header, fading
    /// smoothly to luminous glass at the bottom (lighter veil in light mode so top cards never
    /// wash out to flat white).
    static func gradient(_ scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        let tint: Color = dark ? .black : .white
        let top = dark ? 0.62 : 0.14, bottom = dark ? 0.12 : 0.0
        let start = dark ? 0.18 : 0.06, end = dark ? 0.80 : 0.55, steps = 24
        var stops: [Gradient.Stop] = [.init(color: tint.opacity(top), location: 0)]
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let e = t * t * t * (t * (t * 6 - 15) + 10)
            stops.append(.init(color: tint.opacity(top + (bottom - top) * e), location: start + (end - start) * t))
        }
        stops.append(.init(color: tint.opacity(bottom), location: 1))
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

/// Sets the hosting window's appearance (the menu bar panel's glass follows it); nil = system.
private struct WindowAppearance: NSViewRepresentable {
    let appearance: NSAppearance?
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.appearanceToSet = appearance }
    final class Probe: NSView {
        var appearanceToSet: NSAppearance? { didSet { window?.appearance = appearanceToSet } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = appearanceToSet
        }
    }
}

/// A Liquid Glass card: translucent wash backed by real `.clear` Liquid Glass on macOS 26
/// (in a separate background leaf so interactive glass tiles inside the card render independently,
/// matching QuotaView's `IslandCardSurface`). Falls back to a translucent fill before macOS 26
/// or with Reduce Transparency.
struct PanelCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let useGlass: Bool = {
            if #available(macOS 26.0, *), !reduceTransparency { return true }
            return false
        }()
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if #available(macOS 26.0, *), !reduceTransparency {
                    shape.fill(dark ? Color(white: 0.06, opacity: 0.48) : Color.black.opacity(0.05))
                        .glassEffect(.clear, in: shape)
                        .allowsHitTesting(false)
                } else {
                    shape.fill(dark ? ink(0.075) : Color.white.opacity(0.55))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if !useGlass || contrast == .increased {
                    shape.strokeBorder(ink(contrast == .increased ? 0.28 : 0.08), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Wraps neighboring Liquid Glass controls in `GlassEffectContainer` on macOS 26+ so their
/// optical lensing and specular rims composite cleanly.
struct PanelGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Shared interactive `.clear` Liquid Glass surface for tiles and buttons, after QuotaView's
/// `IslandGlassSurface` / `IslandUtilityButtonStyle`.
private struct PanelControlGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color
    let fallbackFill: Color
    let fallbackBorder: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .glassEffect(.clear.tint(tint).interactive(), in: shape)
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(fallbackBorder, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
                .background(shape.fill(fallbackFill))
                .overlay(shape.strokeBorder(fallbackBorder, lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

/// Accent-tinted Liquid Glass pill (used for the header Update button).
struct PanelAccentPillStyle: ButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let tint = Color.accentColor.opacity(configuration.isPressed ? 0.95 : 0.80)
        configuration.label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(.white)
            .modifier(AccentGlass(shape: shape, tint: tint, plain: reduceTransparency))
            .contentShape(shape)
    }

    private struct AccentGlass: ViewModifier {
        let shape: Capsule
        let tint: Color
        let plain: Bool
        func body(content: Content) -> some View {
            if #available(macOS 26.0, *), !plain {
                content.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                content.background(shape.fill(tint))
            }
        }
    }
}

struct PanelDivider: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(PanelInk(scheme: scheme)(0.08)).frame(height: 0.5)
    }
}

/// Coloured icon, title (+ subtitle) on the left, an optional control or value on the right.
struct PanelRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    let symbol: String
    let color: Color
    var bold = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(bold ? .semibold : .regular)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension PanelRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, symbol: String, color: Color, bold: Bool = true) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, color: color, bold: bold) { EmptyView() }
    }
}

/// QuotaView-style option tile on real `.clear` Liquid Glass (macOS 26): each tile is its own
/// interactive glass shape, so it refracts what is behind it (the card, the panel's tint near
/// the top, the wallpaper lower down) with the native specular rim and press lensing. Selected
/// is lifted with a brighter glass tint and a subtle edge highlight. Same size either way.
/// Before macOS 26 and with Reduce Transparency: plain translucent fills.
struct OptionButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let tint: Color = dark
            ? (selected ? .white.opacity(pressed ? 0.30 : hovered ? 0.26 : 0.22)
                        : .white.opacity(pressed ? 0.14 : hovered ? 0.10 : 0.05))
            : (selected ? .white.opacity(pressed ? 0.82 : hovered ? 0.76 : 0.68)
                        : .white.opacity(pressed ? 0.44 : hovered ? 0.34 : 0.22))
        let fallbackFill: Color = selected
            ? ink(dark ? 0.20 : 0.10)
            : ink(pressed ? 0.14 : hovered ? 0.08 : 0.04)
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .foregroundStyle(ink(selected ? 1 : 0.84))
            .modifier(PanelControlGlass(shape: shape, tint: tint,
                                        fallbackFill: fallbackFill,
                                        fallbackBorder: ink(selected ? (dark ? 0.45 : 0.30) : 0.14)))
            .overlay {
                if dark {
                    shape.strokeBorder(ink(selected ? 0.32 : 0.10), lineWidth: selected ? 0.75 : 0.5)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(!dark && selected ? 0.10 : 0), radius: 4, y: 1.5)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

/// Round Liquid Glass icon button (footer Settings and Quit/Exit buttons), after QuotaView's
/// `IslandUtilityButtonStyle`.
struct PanelCircleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let pressed = configuration.isPressed
        let tint: Color = dark
            ? .white.opacity(pressed ? 0.16 : hovered ? 0.10 : 0.04)
            : .white.opacity(pressed ? 0.42 : hovered ? 0.32 : 0.22)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.90))
            .frame(width: 28, height: 28)
            .modifier(PanelControlGlass(shape: Circle(), tint: tint,
                                        fallbackFill: ink(pressed ? 0.20 : hovered ? 0.14 : 0.08),
                                        fallbackBorder: ink(0.14)))
            .contentShape(Circle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

/// Small Liquid Glass pill button for in-card actions (Ask Again, Open Settings).
struct PanelPillButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let pressed = configuration.isPressed
        let tint: Color = dark
            ? .white.opacity(pressed ? 0.18 : hovered ? 0.12 : 0.06)
            : .white.opacity(pressed ? 0.44 : hovered ? 0.34 : 0.24)
        configuration.label
            .font(.caption.weight(.medium))
            .foregroundStyle(ink(0.90))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .modifier(PanelControlGlass(shape: Capsule(), tint: tint,
                                        fallbackFill: ink(pressed ? 0.20 : hovered ? 0.14 : 0.10),
                                        fallbackBorder: ink(0.14)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}

/// A 28 pt Liquid Glass capsule with an icon and a label (footer Drivers button), matching the
/// round footer buttons.
struct PanelCapsuleButtonStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = PanelInk(scheme: scheme)
        let dark = scheme == .dark
        let pressed = configuration.isPressed
        let tint: Color = dark
            ? .white.opacity(pressed ? 0.16 : hovered ? 0.10 : 0.04)
            : .white.opacity(pressed ? 0.42 : hovered ? 0.32 : 0.22)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink(0.90))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .modifier(PanelControlGlass(shape: Capsule(), tint: tint,
                                        fallbackFill: ink(pressed ? 0.20 : hovered ? 0.14 : 0.08),
                                        fallbackBorder: ink(0.14)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovered = $0 }
    }
}
