import AppKit
import SpaceHogCore
import SwiftUI

/// A squarified treemap of the scan, nested as deep as the space allows, with
/// drill-down into any folder (SpaceSniffer style).
///
/// Drawn into a single `Canvas` rather than as a view per tile: a treemap of a
/// real home folder is hundreds of rectangles that all move together on every
/// resize, and one draw pass costs far less than hundreds of SwiftUI views.
/// That also keeps the result rows' stability rules intact — there is no view
/// hierarchy here to invalidate.
struct TreemapView: View {
    @Bindable var model: ScanViewModel

    /// Drill-down stack, as folder ids below the root. Ids rather than nodes:
    /// the tree is rebuilt when a scan finishes, and every view of the stack is
    /// resolved against the current root, so a stale node can never be shown.
    @State private var drillIDs: [String] = []
    @State private var hoveredID: String?
    @State private var hoverPoint: CGPoint?
    /// Plain reference types, deliberately not `@Observable`: hover updates
    /// re-evaluate this body on every pointer move, and without these caches
    /// each of those re-ran the drill resolution and the full layout. Mutating
    /// them during body evaluation is safe precisely because nothing observes them.
    @State private var layoutCache = TreemapLayoutCache()
    @State private var drillResolver = DrillPathResolver()

    private var root: SpaceNode { model.spaceTree }

    private var drillPath: [SpaceNode] {
        drillResolver.resolve(drillIDs, from: root, version: model.entriesVersion)
    }

    private var current: SpaceNode { drillPath.last ?? root }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            Rectangle().fill(Palette.separator).frame(height: 1)
            canvas
        }
        .onChange(of: model.entriesVersion) {
            // Keep the drill path only as deep as the new tree still supports.
            let resolved = drillPath.map(\.id)
            if resolved != drillIDs { drillIDs = resolved }
        }
    }

    // MARK: Breadcrumb

    private var breadcrumb: some View {
        let path = drillPath
        return HStack(spacing: 4) {
            crumb(title: root.name, isLast: path.isEmpty) { drillIDs = [] }
            ForEach(Array(path.enumerated()), id: \.element.id) { index, node in
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                crumb(title: node.name, isLast: index == path.count - 1) {
                    drillIDs = Array(path.prefix(index + 1).map(\.id))
                }
            }
            Spacer(minLength: 8)
            if !path.isEmpty {
                Button(L("返回上一层")) { drillIDs = Array(path.dropLast().map(\.id)) }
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
            let layout = layoutCache.layout(
                for: current,
                in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: 8, dy: 8),
                version: model.entriesVersion
            )
            let tiles = layout.tiles
            // The tile canvas is its own equatable view: hover changes state
            // here on every pointer move, and redrawing thousands of tiles for
            // that would be the dominant cost. Only the highlight redraws.
            TreemapTilesCanvas(layoutID: layout.id, tiles: tiles, selectedIDs: model.selectedEntryIDs)
                .equatable()
                .overlay {
                    Canvas { context, _ in
                        guard let hoveredID, let tile = tiles.last(where: { $0.node.id == hoveredID }) else { return }
                        let shape = Path(roundedRect: tile.rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: tile.depth == 0 ? 5 : 2)
                        context.fill(shape, with: .color(Palette.treemapHover))
                        context.stroke(shape, with: .color(Palette.brand.opacity(0.7)), lineWidth: 1.5)
                    }
                    .allowsHitTesting(false)
                }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    hoverPoint = point
                    let id = TreemapLayout.hitTest(point, in: tiles)?.node.id
                    if id != hoveredID { hoveredID = id }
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
                drillIn(tile)
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                guard let tile = TreemapLayout.hitTest(value.location, in: tiles),
                      let entry = entry(for: tile.node) else { return }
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
                   let tile = tiles.last(where: { $0.node.id == hoveredID }),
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
            // user can read, select and open the same boxes a sighted user sees.
            .accessibilityChildren {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(tiles.filter { $0.depth == 0 }.enumerated()), id: \.element.node.id) { _, tile in
                        Color.clear
                            .frame(width: max(tile.rect.width, 1), height: max(tile.rect.height, 1))
                            .offset(x: tile.rect.minX, y: tile.rect.minY)
                            .accessibilityElement()
                            .accessibilityLabel(L("%@，%@", tile.node.name, tile.node.allocatedSize.storageText))
                            .accessibilityAddTraits(tile.node.isItem ? .isButton : [])
                            .accessibilityAction {
                                if let entry = entry(for: tile.node) { model.select(entry) }
                            }
                            .accessibilityAction(named: L("打开")) {
                                drillIn(tile)
                            }
                    }
                }
            }
        }
        .background(Palette.surface)
    }

    /// The list's own entry for this item when it has one — it carries the
    /// modification date and file identity the full tree does not keep — and
    /// otherwise the tree's.
    private func entry(for node: SpaceNode) -> DiskEntry? {
        guard node.isItem else { return nil }
        return model.entries.first { $0.id == node.id } ?? node.entry
    }

    private func hoveredEntry(in tiles: [TreemapLayout.Tile]) -> DiskEntry? {
        guard let hoveredID, let tile = tiles.last(where: { $0.node.id == hoveredID }) else { return nil }
        return entry(for: tile.node)
    }

    /// SpaceSniffer-style zoom: double-clicking a folder opens it; double-
    /// clicking a file (or a folded bucket) opens the folder it sits in. A file
    /// directly in the current folder has nowhere further to zoom, so it is
    /// shown in the Finder instead.
    private func drillIn(_ tile: TreemapLayout.Tile) {
        let base = drillPath.map(\.id)
        if tile.node.hasChildren {
            drillIDs = base + tile.ancestors.map(\.id) + [tile.node.id]
        } else if !tile.ancestors.isEmpty {
            drillIDs = base + tile.ancestors.map(\.id)
        } else if let entry = entry(for: tile.node) {
            model.reveal(entry)
        }
    }
}

/// Draws the tiles. Equatable on the layout and the selection only, so pointer
/// movement over the treemap never redraws it.
private struct TreemapTilesCanvas: View, Equatable {
    let layoutID: Int
    let tiles: [TreemapLayout.Tile]
    let selectedIDs: Set<String>

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layoutID == rhs.layoutID && lhs.selectedIDs == rhs.selectedIDs
    }

    var body: some View {
        Canvas { context, _ in
            for tile in tiles {
                draw(tile, in: &context)
            }
        }
    }

    private func draw(_ tile: TreemapLayout.Tile, in context: inout GraphicsContext) {
        let rect = tile.rect.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 1, rect.height > 1 else { return }

        let isSelected = selectedIDs.contains(tile.node.id)
        let fill = isSelected
            ? Palette.brand
            : Palette.treemapFill(depth: tile.depth, index: tile.colorIndex, isRemainder: tile.node.isRemainder)

        let shape = Path(roundedRect: rect, cornerRadius: tile.depth == 0 ? 5 : 2)
        context.fill(shape, with: .color(fill))
        context.stroke(shape, with: .color(Palette.treemapStroke), lineWidth: tile.depth == 0 ? 1.5 : 0.5)

        let labelColor = isSelected ? Palette.onBrand : Palette.treemapLabel
        let inset = rect.insetBy(dx: tile.depth == 0 ? 6 : 4, dy: tile.depth == 0 ? 4 : 2)

        // Two lines (name, then size) where there is room; otherwise a single
        // "name  size" line, the way nested folder headers are drawn.
        if rect.width > TreemapLayout.labelMinimumWidth,
           rect.height > TreemapLayout.labelMinimumHeight,
           tile.headerHeight == 0 || tile.headerHeight >= TreemapLayout.labelStripHeight {
            let name = context.resolve(
                Text(tile.node.name)
                    .font(.system(size: tile.depth == 0 ? 11 : 10, weight: .semibold))
                    .foregroundStyle(labelColor)
            )
            let size = context.resolve(
                Text(tile.node.allocatedSize.storageText)
                    .font(.system(size: tile.depth == 0 ? 10 : 9))
                    .foregroundStyle(labelColor.opacity(0.75))
            )
            context.draw(name, in: CGRect(x: inset.minX, y: inset.minY, width: inset.width, height: 14))
            context.draw(size, in: CGRect(x: inset.minX, y: inset.minY + 14, width: inset.width, height: 13))
        } else if rect.width > TreemapLayout.singleLineMinimumWidth,
                  rect.height > TreemapLayout.singleLineHeight {
            let line = context.resolve(
                Text("\(tile.node.name)  \(tile.node.allocatedSize.storageText)")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(labelColor)
            )
            context.draw(line, in: CGRect(x: inset.minX, y: inset.minY, width: inset.width, height: 12))
        }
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

/// Resolves the drill-down ids against the current root, memoised per (ids,
/// data version) so pointer movement does not walk the tree again.
final class DrillPathResolver {
    private var key: (ids: [String], version: Int, root: String)?
    private var cached: [SpaceNode] = []

    func resolve(_ ids: [String], from root: SpaceNode, version: Int) -> [SpaceNode] {
        if let key, key.ids == ids, key.version == version, key.root == root.id { return cached }
        var node = root
        var resolved: [SpaceNode] = []
        for id in ids {
            guard let match = node.children.first(where: { $0.id == id }), match.hasChildren else { break }
            resolved.append(match)
            node = match
        }
        key = (ids, version, root.id)
        cached = resolved
        return resolved
    }
}

/// Memoises the flattened tile layout for one (node, canvas size, data
/// version) triple. Hover highlighting re-evaluates the treemap body on every
/// pointer move; re-running the squarified layout for thousands of tiles per
/// mouse event is not affordable.
final class TreemapLayoutCache {
    struct Layout {
        /// Changes whenever the tiles do, so the drawing view can compare cheaply.
        let id: Int
        let tiles: [TreemapLayout.Tile]
    }

    private struct Key: Equatable {
        let nodeID: String
        /// The full-tree folder behind the node: a rescan produces a new one
        /// under the same path, and must not be served the old tiles.
        let tree: ObjectIdentifier?
        let size: CGSize
        let version: Int
    }

    private var key: Key?
    private var cached = Layout(id: 0, tiles: [])

    func layout(for node: SpaceNode, in rect: CGRect, version: Int) -> Layout {
        let newKey = Key(nodeID: node.id, tree: node.treeIdentity, size: rect.size, version: version)
        if newKey == key { return cached }
        cached = Layout(id: cached.id &+ 1, tiles: TreemapLayout.tiles(for: node, in: rect))
        key = newKey
        return cached
    }
}

/// Flattens a node into drawable tiles, nested as deep as the space allows
/// (SpaceSniffer style): every folder big enough gets a header strip with its
/// name and its contents drawn inside it, recursively.
enum TreemapLayout {
    struct Tile {
        let node: SpaceNode
        let rect: CGRect
        let depth: Int
        let colorIndex: Int
        /// Folders between the current view and this tile, outermost first.
        let ancestors: [SpaceNode]
        /// Height of the strip reserved for this folder's label; 0 if its
        /// contents are not drawn inside it.
        let headerHeight: CGFloat
    }

    /// Nested tiles below this are drawn as a plain block instead of being
    /// subdivided — the detail would be smaller than a pixel.
    private static let minimumSubdivisionSize: CGFloat = 36
    private static let maximumDepth = 8
    /// Upper bound on tiles per layout so a huge folder cannot stall drawing.
    private static let tileBudget = 12_000
    /// Shared with the drawing code so the reserved strip and the text agree.
    static let labelMinimumWidth: CGFloat = 74
    static let labelMinimumHeight: CGFloat = 34
    static let labelStripHeight: CGFloat = 32
    static let singleLineHeight: CGFloat = 15
    static let singleLineMinimumWidth: CGFloat = 46

    static func tiles(for node: SpaceNode, in rect: CGRect) -> [Tile] {
        guard rect.width > 0, rect.height > 0, node.hasChildren else { return [] }
        var tiles: [Tile] = []
        tiles.reserveCapacity(1024)

        // Breadth first: every tile of a level is placed before anything
        // inside it, so when the budget runs out it is the deepest detail
        // that is dropped, never a sibling box. A parent is also always
        // earlier in the array than its contents, which drawing and hit
        // testing rely on.
        struct Pending {
            let children: [SpaceNode]
            let rect: CGRect
            let depth: Int
            let colorIndex: Int?
            let ancestors: [SpaceNode]
        }
        var queue = [Pending(children: node.children, rect: rect, depth: 0, colorIndex: nil, ancestors: [])]
        var head = 0
        while head < queue.count {
            let pending = queue[head]
            head += 1
            let rects = Treemap.layout(pending.children.map(\.allocatedSize), in: pending.rect)
            for (index, child) in pending.children.enumerated() {
                guard pending.depth == 0 || tiles.count < tileBudget else { return tiles }
                let childRect = rects[index]
                guard childRect.width > 2, childRect.height > 2 else { continue }
                let color = pending.colorIndex ?? index
                let depth = pending.depth

                let canNest = child.hasChildren
                    && depth < maximumDepth
                    && childRect.width > minimumSubdivisionSize
                    && childRect.height > minimumSubdivisionSize
                var header: CGFloat = 0
                if canNest {
                    if depth == 0, childRect.width > labelMinimumWidth, childRect.height > labelMinimumHeight + 20 {
                        header = labelStripHeight
                    } else if childRect.width > singleLineMinimumWidth, childRect.height > singleLineHeight + 20 {
                        header = singleLineHeight
                    } else {
                        header = 3
                    }
                }

                tiles.append(
                    Tile(node: child, rect: childRect, depth: depth, colorIndex: color, ancestors: pending.ancestors, headerHeight: header)
                )
                guard canNest else { continue }

                let pad: CGFloat = depth == 0 ? 3 : 2
                let inner = CGRect(
                    x: childRect.minX + pad,
                    y: childRect.minY + header,
                    width: childRect.width - pad * 2,
                    height: childRect.height - header - pad
                )
                guard inner.width > 6, inner.height > 6 else { continue }
                queue.append(
                    Pending(
                        children: child.children,
                        rect: inner,
                        depth: depth + 1,
                        colorIndex: color,
                        ancestors: pending.ancestors + [child]
                    )
                )
            }
        }
        return tiles
    }

    /// Later tiles are drawn on top, so hit testing walks back to front and
    /// finds the deepest tile under the point.
    static func hitTest(_ point: CGPoint, in tiles: [Tile]) -> Tile? {
        tiles.last { $0.rect.contains(point) }
    }
}
