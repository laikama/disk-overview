import AppKit
import SwiftUI

/// The app's design tokens.
///
/// Surfaces are explicit colours rather than `windowBackgroundColor` and
/// friends, so the two appearances stay under the app's control. Light mode is
/// deliberately pure white everywhere — cards separate from the page by their
/// hairline border and shadow, not by a grey canvas; dark mode keeps the
/// canvas a shade darker than the cards.
enum Palette {
    /// The page background the cards sit on.
    static let canvas = adaptive(light: .hex(0xFFFFFF), dark: .hex(0x161719))
    /// Card and panel fill.
    static let surface = adaptive(light: .hex(0xFFFFFF), dark: .hex(0x202126))
    /// Table headers, inset wells, and other quiet fills inside a card.
    static let surfaceMuted = adaptive(light: .hex(0xF7F8FA), dark: .hex(0x26272D))
    /// Hairline that separates a card from the canvas.
    static let border = adaptive(light: .hex(0x000000, alpha: 0.09), dark: .hex(0xFFFFFF, alpha: 0.10))
    /// Divider between rows inside a card.
    static let separator = adaptive(light: .hex(0x000000, alpha: 0.06), dark: .hex(0xFFFFFF, alpha: 0.07))

    /// Brand accent — DeepSeek's blue, exactly (#4D6BFE), by explicit request.
    /// Deliberately not the system accent colour: the app ships one identity,
    /// and the icon, the size bars and the primary buttons all have to agree
    /// with each other. White on this fill measures ≈4.3:1, a hair under AA
    /// for small text, so filled buttons compensate with semibold labels.
    static let brand = adaptive(light: .hex(0x4D6BFE), dark: .hex(0x7E96FF))
    static let brandHover = adaptive(light: .hex(0x3D5BEE), dark: .hex(0x8FA5FF))
    /// Text sitting on a `brand` fill. White reads correctly on the deep
    /// light-mode brand; the brighter dark-mode brand flips to near-black ink.
    static let onBrand = adaptive(light: .hex(0xFFFFFF), dark: .hex(0x10173A))
    static let brandSoft = adaptive(light: .hex(0x4D6BFE, alpha: 0.10), dark: .hex(0x7E96FF, alpha: 0.16))
    static let brandTrack = adaptive(light: .hex(0x4D6BFE, alpha: 0.13), dark: .hex(0x7E96FF, alpha: 0.18))

    static let hoverFill = adaptive(light: .hex(0x000000, alpha: 0.04), dark: .hex(0xFFFFFF, alpha: 0.05))
    /// The "worth a look" advisory tint — a calm teal, deliberately apart from
    /// both the brand (selection, data) and amber (warnings): a suggestion is
    /// neither of those.
    static let notable = adaptive(light: .hex(0x0F766E), dark: .hex(0x5EEAD4))
    static let notableSoft = adaptive(light: .hex(0x14B8A6, alpha: 0.12), dark: .hex(0x5EEAD4, alpha: 0.14))
    static let warning = adaptive(light: .hex(0xB25E09), dark: .hex(0xF0A33C))
    static let warningSoft = adaptive(light: .hex(0xF59E0B, alpha: 0.13), dark: .hex(0xF0A33C, alpha: 0.16))
    static let danger = adaptive(light: .hex(0xC0392B), dark: .hex(0xFF6B5B))
    static let success = adaptive(light: .hex(0x1F8A4C), dark: .hex(0x4ADE80))

    // MARK: Treemap
    //
    // Adjacent boxes have to be told apart at a glance, so the fills cycle
    // through a categorical hue set rather than shading one colour. Saturation
    // stays low and lightness flips with the appearance, so the label colour
    // below stays legible on every tile in both themes.
    static let treemapStroke = adaptive(light: .hex(0x000000, alpha: 0.08), dark: .hex(0x000000, alpha: 0.34))
    static let treemapLabel = adaptive(light: .hex(0x1B1B22), dark: .hex(0xF2F2F6))

    /// Laid over the hovered tile, so hovering never redraws the tiles.
    static let treemapHover = adaptive(light: .hex(0xFFFFFF, alpha: 0.28), dark: .hex(0xFFFFFF, alpha: 0.12))

    /// A nested treemap draws thousands of tiles, each asking for its fill:
    /// building a fresh dynamic `NSColor` per tile per redraw showed up, so the
    /// handful of distinct fills is cached.
    @MainActor private static var treemapFillCache: [Int: Color] = [:]

    @MainActor
    static func treemapFill(depth: Int, index: Int, isRemainder: Bool) -> Color {
        let hues: [CGFloat] = [0.63, 0.505, 0.083, 0.945, 0.355, 0.775, 0.575]
        let hueIndex = abs(index) % hues.count
        let level = min(depth, 6)
        let cacheKey = isRemainder ? -1 : level * 16 + hueIndex
        if let cached = treemapFillCache[cacheKey] { return cached }
        let color = makeTreemapFill(level: level, hue: hues[hueIndex], isRemainder: isRemainder)
        treemapFillCache[cacheKey] = color
        return color
    }

    private static func makeTreemapFill(level: Int, hue: CGFloat, isRemainder: Bool) -> Color {
        // The remainder box is deliberately grey: it is not a thing you can
        // act on, and colouring it would invite clicking.
        if isRemainder {
            return adaptive(light: .hex(0xE7E8ED), dark: .hex(0x303138))
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // Alternate shades by nesting depth so each level stands out
            // against the folder it is drawn inside.
            let brightness: CGFloat = isDark
                ? (level.isMultiple(of: 2) ? 0.40 + CGFloat(level) * 0.02 : 0.54 + CGFloat(level) * 0.02)
                : (level.isMultiple(of: 2) ? 0.84 + CGFloat(level) * 0.015 : 0.94 + CGFloat(level) * 0.006)
            let saturation: CGFloat = isDark ? 0.44 : 0.28
            return NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        })
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

enum Metrics {
    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
    static let rowRadius: CGFloat = 7
    /// Result rows are a fixed height on purpose: variable-height rows in a
    /// streaming `LazyVStack` make the scroll offset jump as results arrive.
    static let rowHeight: CGFloat = 52
    static let gutter: CGFloat = 20
    static let cardPadding: CGFloat = 16
}

private extension NSColor {
    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Surfaces

extension View {
    /// The standard floating card: surface fill, hairline border, soft shadow.
    ///
    /// The shadow is cast by the background *shape*, never by the composed
    /// view: a shadow on the whole card would include its content, and Core
    /// Animation re-renders a content-casting shadow offscreen on every frame
    /// — which is exactly what made scrolling the result list stutter. The
    /// shape's layer is static, so its shadow is rasterised once.
    func card(radius: CGFloat = Metrics.cardRadius, elevated: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius)
                .fill(Palette.surface)
                .shadow(
                    color: .black.opacity(elevated ? 0.10 : 0.045),
                    radius: elevated ? 10 : 4,
                    y: elevated ? 4 : 1
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Palette.border, lineWidth: 1)
        }
    }
}

// MARK: - Button styles

/// Filled brand button used for the one primary action on a screen.
struct BrandButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Semibold, not medium: white on the exact DeepSeek blue sits a
            // hair under AA, and the heavier stroke buys the legibility back.
            .font(.callout.weight(.semibold))
            .foregroundStyle(Palette.onBrand)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .background(
                isHovered && isEnabled ? Palette.brandHover : Palette.brand,
                in: .rect(cornerRadius: Metrics.controlRadius)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

/// Quiet bordered button used for everything that is not the primary action.
struct SubtleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var role: ButtonRole?
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(role == .destructive ? Palette.danger : Color.primary)
            .padding(.horizontal, 13)
            .frame(height: 28)
            .background(
                isHovered && isEnabled ? Palette.hoverFill : Color.clear,
                in: .rect(cornerRadius: Metrics.controlRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.controlRadius)
                    .strokeBorder(Palette.border, lineWidth: 1)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .onHover { isHovered = $0 }
    }
}

extension ButtonStyle where Self == BrandButtonStyle {
    static var brand: BrandButtonStyle { BrandButtonStyle() }
}

extension ButtonStyle where Self == SubtleButtonStyle {
    static var subtle: SubtleButtonStyle { SubtleButtonStyle() }
    static func subtle(role: ButtonRole?) -> SubtleButtonStyle { SubtleButtonStyle(role: role) }
}

// MARK: - Formatting

extension Int64 {
    /// One shared formatter, not the class method: `ByteCountFormatter.string`
    /// builds a formatter per call, and this runs for every realised row while
    /// the list scrolls. Isolated to the main actor with the UI that reads it.
    @MainActor var storageText: String {
        Formatters.byteCount.string(fromByteCount: self)
    }
}

@MainActor
enum Formatters {
    static let byteCount: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// Reused `FormatStyle` for the 修改日期 column; building the style per
    /// row costs more than formatting with it.
    static let numericDate = Date.FormatStyle(date: .numeric, time: .omitted)
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// True when the app was launched with the `--snapshot` debug flag; used to
/// swap translucent materials (which offscreen captures render as black) for
/// solid backgrounds during UI verification.
#if SNAPSHOT_DIAGNOSTICS
enum SnapshotDiagnostics {
    static let isActive = ProcessInfo.processInfo.arguments.contains("--snapshot")
}
#else
enum SnapshotDiagnostics {
    static let isActive = false
}
#endif
