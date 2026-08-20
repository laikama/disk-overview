import AppKit
import SpaceHogCore
import SwiftUI

/// A squarified treemap of the scan, with drill-down.
///
/// Drawn into a single `Canvas` rather than as a view per tile: a treemap of a
/// real home folder is hundreds of rectangles that all move together on every
/// resize, and one draw pass costs far less than hundreds of SwiftUI views.
/// That also keeps the result rows' stability rules intact — there is no view
/// hierarchy here to invalidate.
struct TreemapView: View {
    @Bindable var model: ScanViewModel

    /// Drill-down stack. The root is implicit at the bottom.
    @State private var drillPath: [SpaceNode] = []
    @State private var hoveredID: String?
    @State private var hoverPoint: CGPoint?
    /// A plain reference type, deliberately not `@Observable`: hover updates
    /// re-evaluate this body on every pointer move, and without the cache each
    /// of those re-ran the full squarified layout. Mutating it during body
    /// evaluation is safe precisely because nothing observes it.
    @State private var layoutCache = TreemapLayoutCache()

    private var root: SpaceNode { model.spaceTree }

    private var current: SpaceNode {
        // Rebuilt trees produce new nodes, so the stack is re-resolved by id
        // rather than held by value — otherwise drilling in and then letting a
        // scan finish would leave stale boxes on screen.
        var node = root
        for step in drillPath {
            guard let match = node.children.first(where: { $0.id == step.id }) else { break }
            node = match
        }
        return node
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            Rectangle().fill(Palette.separator).frame(height: 1)
            canvas
        }
        .onChange(of: model.entries.count) {
            // Keep the drill path only as deep as the new tree still supports.
            drillPath = validDrillPath()
        }
    }

    // MARK: Breadcrumb

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            crumb(title: root.name, isLast: drillPath.isEmpty) { drillPath = [] }
            ForEach(Array(drillPath.enumerated()), id: \.element.id) { index, node in
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                crumb(title: node.name, isLast: index == drillPath.count - 1) {
                    drillPath = Array(drillPath.prefix(index + 1))
                }
            }
            Spacer(minLength: 8)
            if !drillPath.isEmpty {
                Button(L("返回上一层")) { drillPath.removeLast() }
                    .buttonStyle(.subtle)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            Text(current.allocatedSize.storageText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
    }

    private func crumb(title: String, isLast: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? Color.primary : Palette.brand)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .disabled(isLast)
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { proxy in
            let tiles = layoutCache.tiles(
                for: current,
                in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: 8, dy: 8),
                version: model.entriesVersion
            )
            Canvas { context, _ in
                for tile in tiles {
                    draw(tile, in: &context)
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    hoverPoint = point
                    hoveredID = TreemapLayout.hitTest(point, in: tiles)?.node.id
                case .ended:
                    hoverPoint = nil
                    hoveredID = nil
                }
            }
            // Selection must not wait out the double-click interval (see the
            // result rows): the simultaneous single-tap fires immediately, and
            // a double-click selects on its first click, then drills in.
            .gesture(SpatialTapGesture(count: 2).onEnded { value in
                guard let tile = TreemapLayout.hitTest(value.location, in: tiles) else { return }
                drillIn(tile.node)
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                guard let tile = TreemapLayout.hitTest(value.location, in: tiles),
                      let entry = tile.node.entry else { return }
                model.select(entry)
            })
            .contextMenu {
                // The hover tracking already knows which tile the pointer is
                // on, which is the tile a right-click lands on too.
                if let entry = hoveredEntry(in: tiles) {
                    Button(L("在访达中显示")) { model.reveal(entry) }
                    Button(L("快速查看")) { model.quickLook(entry) }
                    Button(L("拷贝路径")) { model.copyPath(entry) }
                    Divider()
                }
            }
            .overlay(alignment: .topLeading) {
                if let hoveredID,
                   let tile = tiles.first(where: { $0.node.id == hoveredID }),
                   let hoverPoint {
                    TreemapTooltip(node: tile.node)
                        .offset(
                            x: min(max(hoverPoint.x + 12, 0), max(proxy.size.width - 240, 0)),
                            y: min(max(hoverPoint.y + 14, 0), max(proxy.size.height - 60, 0))
                        )
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(L("空间树状图，%@，%@", current.name, current.allocatedSize.storageText))
            // The Canvas is one opaque blob to VoiceOver; expose the top-level
            // tiles as elements positioned where they are drawn, so a VoiceOver
            // user can read and act on the same boxes a sighted user sees.
            .accessibilityChildren {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(tiles.filter { $0.depth == 0 }.enumerated()), id: \.element.node.id) { _, tile in
                        Color.clear
                            .frame(width: max(tile.rect.width, 1), height: max(tile.rect.height, 1))
                            .offset(x: tile.rect.minX, y: tile.rect.minY)
                            .accessibilityElement()
                            .accessibilityLabel(L("%@，%@", tile.node.name, tile.node.allocatedSize.storageText))
                            .accessibilityAddTraits(tile.node.entry == nil ? [] : .isButton)
                            .accessibilityAction {
                                if let entry = tile.node.entry { model.select(entry) }
                            }
                    }
                }
            }
        }
        .background(Palette.surface)
    }

    private func hoveredEntry(in tiles: [TreemapLayout.Tile]) -> DiskEntry? {
        guard let hoveredID else { return nil }
        return tiles.first { $0.node.id == hoveredID }?.node.entry
    }

    private func draw(_ tile: TreemapLayout.Tile, in context: inout GraphicsContext) {
        let rect = tile.rect.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 1, rect.height > 1 else { return }

        let isSelected = tile.node.entry.map { model.selectedEntryIDs.contains($0.id) } ?? false
        let isHovered = tile.node.id == hoveredID
        var fill = Palette.treemapFill(depth: tile.depth, index: tile.colorIndex, isRemainder: tile.node.isRemainder)
        if isSelected { fill = Palette.brand }
        else if isHovered { fill = fill.opacity(0.82) }

        let shape = Path(roundedRect: rect, cornerRadius: tile.depth == 0 ? 5 : 2)
        context.fill(shape, with: .color(fill))
        context.stroke(shape, with: .color(Palette.treemapStroke), lineWidth: tile.depth == 0 ? 1.5 : 0.5)

        // Only top-level tiles are labelled, and only when the label fits;
        // anything smaller becomes unreadable clutter.
        guard tile.depth == 0,
              rect.width > TreemapLayout.labelMinimumWidth,
              rect.height > TreemapLayout.labelMinimumHeight else { return }
        let name = context.resolve(
            Text(tile.node.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isSelected ? Palette.onBrand : Palette.treemapLabel)
        )
        let size = context.resolve(
            Text(tile.node.allocatedSize.storageText)
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? Palette.onBrand.opacity(0.85) : Palette.treemapLabel.opacity(0.75))
        )
        let inset = rect.insetBy(dx: 6, dy: 4)
        context.draw(name, in: CGRect(x: inset.minX, y: inset.minY, width: inset.width, height: 14))
        context.draw(size, in: CGRect(x: inset.minX, y: inset.minY + 14, width: inset.width, height: 13))
    }

    private func drillIn(_ node: SpaceNode) {
        guard !node.children.isEmpty else {
            if let entry = node.entry { model.reveal(entry) }
            return
        }
        drillPath.append(node)
    }

    private func validDrillPath() -> [SpaceNode] {
        var node = root
        var kept: [SpaceNode] = []
        for step in drillPath {
            guard let match = node.children.first(where: { $0.id == step.id }), !match.children.isEmpty else { break }
            kept.append(match)
            node = match
        }
        return kept
    }
}

private struct TreemapTooltip: View {
    let node: SpaceNode

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(node.name)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text(node.allocatedSize.storageText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Palette.surface, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        .frame(maxWidth: 240, alignment: .leading)
    }
}

/// Memoises the flattened tile layout for one (node, canvas size, data
/// version) triple. Hover highlighting re-evaluates the treemap body on every
/// pointer move; the Canvas redraw that needs is cheap, but re-running the
/// squarified layout for hundreds of tiles per mouse event is not.
final class TreemapLayoutCache {
    private struct Key: Equatable {
        let nodeID: String
        let size: CGSize
        let version: Int
    }

    private var key: Key?
    private var cached: [TreemapLayout.Tile] = []

    func tiles(for node: SpaceNode, in rect: CGRect, version: Int) -> [TreemapLayout.Tile] {
        let newKey = Key(nodeID: node.id, size: rect.size, version: version)
        if newKey == key { return cached }
        cached = TreemapLayout.tiles(for: node, in: rect)
        key = newKey
        return cached
    }
}

/// Flattens a node into drawable tiles, one level of nesting deep.
enum TreemapLayout {
    struct Tile {
        let node: SpaceNode
        let rect: CGRect
        let depth: Int
        let colorIndex: Int
    }

    /// Nested tiles below this are drawn as a plain block instead of being
    /// subdivided — the detail would be smaller than a pixel.
    private static let minimumSubdivisionSize: CGFloat = 44
    /// Shared with the drawing code so the reserved strip and the text agree.
    static let labelMinimumWidth: CGFloat = 74
    static let labelMinimumHeight: CGFloat = 34
    static let labelStripHeight: CGFloat = 32

    static func tiles(for node: SpaceNode, in rect: CGRect) -> [Tile] {
        guard rect.width > 0, rect.height > 0, !node.children.isEmpty else { return [] }
        let rects = Treemap.layout(node.children.map(\.allocatedSize), in: rect)

        var tiles: [Tile] = []
        tiles.reserveCapacity(node.children.count * 2)
        for (index, child) in node.children.enumerated() {
            let childRect = rects[index]
            tiles.append(Tile(node: child, rect: childRect, depth: 0, colorIndex: index))

            guard !child.children.isEmpty,
                  childRect.width > minimumSubdivisionSize,
                  childRect.height > minimumSubdivisionSize else { continue }

            // Reserve a strip at the top for the parent's own label, otherwise
            // the nested tiles are drawn straight over it and every subdivided
            // box ends up anonymous.
            let headerHeight: CGFloat = childRect.width > labelMinimumWidth && childRect.height > labelMinimumHeight
                ? labelStripHeight
                : 3
            let inner = CGRect(
                x: childRect.minX + 3,
                y: childRect.minY + headerHeight,
                width: childRect.width - 6,
                height: childRect.height - headerHeight - 3
            )
            guard inner.width > 6, inner.height > 6 else { continue }
            let innerRects = Treemap.layout(child.children.map(\.allocatedSize), in: inner)
            for (innerIndex, grandchild) in child.children.enumerated()
            where innerRects[innerIndex].width > 3 && innerRects[innerIndex].height > 3 {
                tiles.append(
                    Tile(node: grandchild, rect: innerRects[innerIndex], depth: 1, colorIndex: index)
                )
            }
        }
        return tiles
    }

    /// Later tiles are drawn on top, so hit testing walks back to front.
    static func hitTest(_ point: CGPoint, in tiles: [Tile]) -> Tile? {
        tiles.last { $0.rect.contains(point) }
    }
}
