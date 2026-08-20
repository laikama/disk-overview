import AppKit
import SpaceHogCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Text

/// The small, quiet heading that introduces a group of controls or rows.
struct SectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A small pill used for kinds, counts, and inline states.
struct Chip: View {
    enum Tone { case neutral, brand, warning, notable }

    let text: String
    var tone: Tone = .neutral

    private var foreground: Color {
        switch tone {
        case .neutral: .secondary
        case .brand: Palette.brand
        case .warning: Palette.warning
        case .notable: Palette.notable
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: Palette.surfaceMuted
        case .brand: Palette.brandSoft
        case .warning: Palette.warningSoft
        case .notable: Palette.notableSoft
        }
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(background, in: .capsule)
            .overlay {
                Capsule().strokeBorder(
                    tone == .neutral ? Palette.separator : .clear,
                    lineWidth: 1
                )
            }
    }
}

// MARK: - Identity

/// The app's mark: a miniature treemap — one big block and its smaller
/// neighbours, a compact picture of disk usage. Drawn in code so it stays crisp
/// at every size; `scripts/make-icon.swift` renders the app icon from the same
/// geometry, which is what keeps the Dock icon, the sidebar badge and the
/// empty-state illustrations recognisably one identity.
enum TreemapMarkGeometry {
    /// (frame in unit coordinates, y down; emphasis 0…1 — the big chunk is 1).
    static let blocks: [(rect: CGRect, emphasis: Double)] = [
        (CGRect(x: 0, y: 0, width: 0.615, height: 0.655), 1.0),
        (CGRect(x: 0.655, y: 0, width: 0.345, height: 0.415), 0.34),
        (CGRect(x: 0.655, y: 0.455, width: 0.345, height: 0.545), 0.72),
        (CGRect(x: 0, y: 0.695, width: 0.615, height: 0.305), 0.52)
    ]

    static func blockPath(_ rect: CGRect, in area: CGRect, cornerRadius: CGFloat) -> Path {
        Path(
            roundedRect: CGRect(
                x: area.minX + rect.minX * area.width,
                y: area.minY + rect.minY * area.height,
                width: rect.width * area.width,
                height: rect.height * area.height
            ),
            cornerRadius: cornerRadius
        )
    }
}

/// The mark on its gradient plate — a miniature of the app icon, used where
/// the app identifies itself (sidebar header, launch hero).
struct AppMark: View {
    var size: CGFloat = 32

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let plate = CGRect(x: 0, y: 0, width: side, height: side)
            context.fill(
                Path(roundedRect: plate, cornerRadius: side * 0.245),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.424, green: 0.537, blue: 1.0),   // #6C89FF
                        Color(red: 0.239, green: 0.357, blue: 0.933)  // #3D5BEE
                    ]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: side, y: side)
                )
            )
            let area = plate.insetBy(dx: side * 0.21, dy: side * 0.21)
            for block in TreemapMarkGeometry.blocks {
                context.fill(
                    TreemapMarkGeometry.blockPath(block.rect, in: area, cornerRadius: side * 0.045),
                    with: .color(.white.opacity(0.30 + block.emphasis * 0.70))
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The mark in quiet, plateless form for empty states — replaces the stock
/// SF-Symbol placeholders, which read as an afterthought.
struct TreemapGlyph: View {
    enum Style {
        /// One block lit brand-blue: "pick one of these".
        case select
        /// Everything muted: "nothing of size here".
        case empty
    }

    var style: Style
    var size: CGFloat = 56

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let area = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 1, dy: 1)
            for (index, block) in TreemapMarkGeometry.blocks.enumerated() {
                let path = TreemapMarkGeometry.blockPath(block.rect, in: area, cornerRadius: side * 0.08)
                if style == .select, index == 0 {
                    context.fill(path, with: .color(Palette.brand))
                } else {
                    context.fill(path, with: .color(Palette.brandSoft))
                    context.stroke(path, with: .color(Palette.brand.opacity(0.25)), lineWidth: 1)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Icons

/// A tinted rounded square holding an SF Symbol — the launch cards and the
/// inspector header use it to give a location or state a recognisable shape.
struct IconBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 32
    var symbolSize: CGFloat = 15

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28)
            .fill(tint.opacity(0.14))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }
}

/// Small file icons for result rows.
///
/// Rows read this synchronously while they lay out, so it must be cheap.
/// Measured on this machine: `NSWorkspace.icon(forFile:)` costs ~1 ms per call,
/// while `icon(for: UTType)` costs ~6 µs — 180× less. At ~20 rows realised per
/// frame, resolving every row by path would blow a 16 ms frame budget on its
/// own. So only the entries whose artwork is genuinely their own go through the
/// path lookup:
///
/// - regular files → keyed by type, so every `.zip` in the list shares one icon;
/// - plain folders → the one generic folder icon;
/// - bundles (`.app`, `.photoslibrary`) and the handful of system folders that
///   have custom artwork (Downloads, Applications, …) → by path, and cached, so
///   each distinct one is paid for once.
@MainActor
enum FileIconCache {
    private static var cache: [String: NSImage] = [:]
    private static var insertionOrder: [String] = []
    private static let limit = 800

    /// Folders macOS gives custom artwork. Everything else gets the generic one.
    private static let decoratedFolders: Set<String> = {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path
        var paths: Set<String> = ["/", "/Applications", "/System/Applications", "/Library", "/Users", home]
        for name in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Library"] {
            paths.insert(home + "/" + name)
        }
        return paths
    }()

    static func icon(for entry: DiskEntry) -> NSImage {
        let key = cacheKey(for: entry)
        if let hit = cache[key] { return hit }

        let icon: NSImage
        switch key.prefix(5) {
        case "path:":
            icon = NSWorkspace.shared.icon(forFile: entry.url.path)
        case "fold:":
            icon = NSWorkspace.shared.icon(for: .folder)
        default:
            icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: entry.url.pathExtension) ?? .data)
        }
        icon.size = NSSize(width: 32, height: 32)
        store(icon, for: key)
        return icon
    }

    /// Never pays the ~1 ms path lookup: returns the cached icon, or the cheap
    /// shared artwork for the entry's type as a stand-in. Rows draw this
    /// immediately and swap in `resolvedIcon(for:)` when it lands, so the
    /// first scroll through a list of `.app` bundles cannot hitch on icons.
    static func quickIcon(for entry: DiskEntry) -> NSImage {
        let key = cacheKey(for: entry)
        if let hit = cache[key] { return hit }
        guard key.hasPrefix("path:") else { return icon(for: entry) }

        let type = UTType(filenameExtension: entry.url.pathExtension) ?? .folder
        let placeholder = NSWorkspace.shared.icon(for: type)
        placeholder.size = NSSize(width: 32, height: 32)
        return placeholder
    }

    /// The exact per-path icon for entries whose artwork is their own, fetched
    /// off the main thread. Returns nil when `quickIcon` was already final.
    static func resolvedIcon(for entry: DiskEntry) async -> NSImage? {
        let key = cacheKey(for: entry)
        if let hit = cache[key] { return hit }
        guard key.hasPrefix("path:") else { return nil }

        let path = entry.url.path
        let fetched = await Task.detached(priority: .userInitiated) { () -> TransferredIcon in
            // Backed by IconServices, which is safe to call off the main
            // thread; NSImage merely lacks a formal Sendable mark, hence the
            // unchecked wrapper. The image is not mutated after this.
            let image = NSWorkspace.shared.icon(forFile: path)
            image.size = NSSize(width: 32, height: 32)
            return TransferredIcon(image: image)
        }.value
        store(fetched.image, for: key)
        return fetched.image
    }

    private static func cacheKey(for entry: DiskEntry) -> String {
        guard entry.kind == .folder else {
            return "type:" + entry.url.pathExtension.lowercased()
        }
        // A folder with an extension is a bundle and carries its own icon.
        if !entry.url.pathExtension.isEmpty || decoratedFolders.contains(entry.id) {
            return "path:" + entry.id
        }
        return "fold:"
    }

    private struct TransferredIcon: @unchecked Sendable {
        let image: NSImage
    }

    private static func store(_ icon: NSImage, for key: String) {
        if insertionOrder.count >= limit {
            // Drop the oldest half in one pass rather than evicting on every
            // insert; the cache is a convenience, not a correctness guarantee.
            let evicted = insertionOrder.prefix(limit / 2)
            for staleKey in evicted { cache.removeValue(forKey: staleKey) }
            insertionOrder.removeFirst(limit / 2)
        }
        cache[key] = icon
        insertionOrder.append(key)
    }
}

// MARK: - Data display

/// One number in the dashboard strip above the results.
struct StatTile: View {
    let label: String
    let value: String
    var caption: String?
    var tone: Chip.Tone = .neutral

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tone == .warning ? Palette.warning : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// A horizontal proportion bar. Deliberately `GeometryReader`-free: a
/// `GeometryReader` inside a streaming result row re-invalidates layout on
/// every data change and can wedge AppKit's constraint solver.
struct MeterBar: View {
    let fraction: Double
    var width: CGFloat = 110
    var height: CGFloat = 4
    var tint: Color = Palette.brand

    var body: some View {
        Capsule()
            .fill(Palette.brandTrack)
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(tint)
                    .frame(width: max(height, width * min(max(fraction, 0), 1)))
            }
            .accessibilityHidden(true)
    }
}

/// Pure-SwiftUI indeterminate bar. The AppKit `NSProgressIndicator` that backs
/// SwiftUI's `ProgressView` invalidates layout from inside layout passes when
/// the surrounding header updates rapidly during a scan, which crashes the
/// window with a constraint-loop exception. Drawing our own avoids the host.
struct IndeterminateBar: View {
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(Palette.brandTrack)
            .frame(height: 3)
            .overlay {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Palette.brand)
                        .frame(width: proxy.size.width * 0.28)
                        .offset(x: animate ? proxy.size.width * 0.72 : 0)
                }
            }
            .clipShape(.capsule)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    animate = true
                }
            }
    }
}

// MARK: - Controls

struct SearchField: View {
    @Binding var text: String
    var placeholder: String = L("搜索名称或路径")
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused(focus)
                .accessibilityLabel(L("搜索扫描结果"))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("清除搜索"))
            }
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Palette.surfaceMuted, in: .rect(cornerRadius: Metrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.controlRadius)
                .strokeBorder(focus.wrappedValue ? Palette.brand : Palette.border, lineWidth: 1)
        }
    }
}

/// A compact pop-up styled to sit next to the search field without the heavy
/// chrome of the stock macOS pull-down.
struct InlineMenuPicker<Value: Hashable & Identifiable, Label: View>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String
    @ViewBuilder let trigger: (Value) -> Label

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            trigger(selection)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
    }
}

/// The shared look for the menu triggers in the filter bar.
struct FilterTrigger: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Palette.surfaceMuted, in: .rect(cornerRadius: Metrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.controlRadius)
                .strokeBorder(Palette.border, lineWidth: 1)
        }
    }
}

/// Segmented control matching the filter bar's height and radius.
struct SegmentedFilter<Value: Hashable & Identifiable>: View {
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.callout)
                        .foregroundStyle(isSelected ? Palette.brand : Color.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(
                            isSelected ? Palette.surface : Color.clear,
                            in: .rect(cornerRadius: 6)
                        )
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Palette.border, lineWidth: 1)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Palette.surfaceMuted, in: .rect(cornerRadius: Metrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.controlRadius)
                .strokeBorder(Palette.border, lineWidth: 1)
        }
        // A segment reading "树…" is worse than no segment: the control keeps
        // its natural width and the *bar* decides what folds away instead.
        .fixedSize()
    }
}

/// Icon-only button used for row hover actions and panel affordances.
struct IconActionButton: View {
    let symbol: String
    let help: String
    var role: ButtonRole?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(role == .destructive ? Palette.danger : Color.secondary)
                .frame(width: 24, height: 22)
                .background(
                    isHovered ? Palette.hoverFill : Color.clear,
                    in: .rect(cornerRadius: 5)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
