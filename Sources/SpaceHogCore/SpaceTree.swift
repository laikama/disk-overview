import Foundation

/// One box in the treemap: a retained entry, or the "everything else" bucket
/// that accounts for whatever a folder holds beyond the items worth listing.
///
/// A node is either built from the retained top-N entries (`children` stored)
/// or backed by the scan's complete `DiskTreeNode` hierarchy, in which case its
/// children are produced on demand so the full tree never has to be copied.
public struct SpaceNode: Identifiable, Hashable, @unchecked Sendable {
    public let id: String
    public let name: String
    public let allocatedSize: Int64
    public let kind: DiskItemKind
    private let storedEntry: DiskEntry?
    private let storedChildren: [SpaceNode]
    private let backing: DiskTreeNode?
    /// The full-tree item this node stands for, when it is one. Its
    /// `DiskEntry` is only built when something asks for it: layout touches
    /// thousands of nodes per pass and needs none of them.
    private let item: DiskTreeNode?

    /// The on-disk item this box represents; nil for the remainder bucket and
    /// for the scan root.
    public var entry: DiskEntry? {
        if let storedEntry { return storedEntry }
        guard let item else { return nil }
        return DiskEntry(
            url: URL(fileURLWithPath: id, isDirectory: item.isDirectory),
            allocatedSize: item.allocatedSize,
            kind: kind,
            modifiedAt: nil,
            isHidden: item.isHidden
        )
    }

    /// True when this box stands for a single on-disk item, without building
    /// its `DiskEntry`.
    public var isItem: Bool { storedEntry != nil || item != nil }

    /// Identity of the full-tree folder behind this node, if any. Two nodes
    /// with the same path from different scans differ here, which is what
    /// layout caches must key on.
    public var treeIdentity: ObjectIdentifier? { backing.map(ObjectIdentifier.init) }

    public var children: [SpaceNode] {
        guard let backing else { return storedChildren }
        return backing.children.map { SpaceNode(child: $0, parentPath: id) }
    }

    /// Cheap check that does not materialise the children.
    public var hasChildren: Bool {
        if let backing { return !backing.children.isEmpty }
        return !storedChildren.isEmpty
    }

    /// True for the synthesized bucket standing in for everything too small to
    /// have been retained. It can be drawn, but it cannot be selected or
    /// deleted, because it does not correspond to a single item on disk.
    public var isRemainder: Bool { !isItem && !hasChildren && id.hasSuffix("\u{1}remainder") }

    public init(
        id: String,
        name: String,
        allocatedSize: Int64,
        kind: DiskItemKind,
        entry: DiskEntry?,
        children: [SpaceNode]
    ) {
        self.id = id
        self.name = name
        self.allocatedSize = allocatedSize
        self.kind = kind
        self.storedEntry = entry
        self.storedChildren = children
        self.backing = nil
        self.item = nil
    }

    /// The root of a complete scan tree.
    public init(tree: DiskTreeNode, rootURL: URL) {
        let path = rootURL.standardizedFileURL.path
        self.id = path
        self.name = tree.name
        self.allocatedSize = tree.allocatedSize
        self.kind = .folder
        self.storedEntry = nil
        self.storedChildren = []
        self.backing = tree
        self.item = nil
    }

    private init(child: DiskTreeNode, parentPath: String) {
        self.storedEntry = nil
        self.storedChildren = []
        self.allocatedSize = child.allocatedSize
        if child.isAggregate {
            self.id = parentPath + "/\u{1}remainder"
            self.name = child.aggregatedFileCount == 1
                ? L("1 个较小文件")
                : L("%ld 个较小文件", child.aggregatedFileCount)
            self.kind = .file
            self.backing = nil
            self.item = nil
            return
        }
        self.id = parentPath == "/" ? "/" + child.name : parentPath + "/" + child.name
        self.name = child.name
        self.kind = child.isDirectory ? .folder : .file
        self.backing = child.isDirectory ? child : nil
        self.item = child
    }

    public static func == (lhs: SpaceNode, rhs: SpaceNode) -> Bool {
        lhs.id == rhs.id && lhs.allocatedSize == rhs.allocatedSize && lhs.backing === rhs.backing
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(allocatedSize)
    }
}

/// Rebuilds a browsable hierarchy out of the flat list of retained entries.
///
/// The scanner keeps only the largest few thousand items, so the tree it can
/// reconstruct is deliberately partial: an entry's parent is its *nearest
/// retained ancestor*, not necessarily its real one. Whatever a folder holds
/// beyond its retained children is gathered into a single remainder box rather
/// than silently dropped — a treemap whose boxes do not add up to the folder it
/// claims to describe is worse than no treemap at all.
public enum SpaceTree {
    /// Remainder boxes below this share of their parent are folded away; they
    /// would be a sliver of a pixel and only add noise.
    private static let remainderVisibilityShare = 0.005

    public static func build(rootURL: URL, rootAllocatedBytes: Int64, entries: [DiskEntry]) -> SpaceNode {
        let rootPath = rootURL.standardizedFileURL.path
        var byPath: [String: DiskEntry] = Dictionary(minimumCapacity: entries.count)
        for entry in entries where entry.id != rootPath {
            byPath[entry.id] = entry
        }

        // Attach each entry to the closest ancestor that was itself retained.
        var childIDs: [String: [String]] = Dictionary(minimumCapacity: entries.count)
        for path in byPath.keys {
            let parent = nearestRetainedAncestor(of: path, rootPath: rootPath, retained: byPath)
            childIDs[parent, default: []].append(path)
        }

        let rootName = rootURL.lastPathComponent.isEmpty ? rootPath : rootURL.lastPathComponent
        return node(
            id: rootPath,
            name: rootName,
            size: max(rootAllocatedBytes, 0),
            kind: .folder,
            entry: nil,
            byPath: byPath,
            childIDs: childIDs
        )
    }

    private static func nearestRetainedAncestor(
        of path: String,
        rootPath: String,
        retained: [String: DiskEntry]
    ) -> String {
        var candidate = (path as NSString).deletingLastPathComponent
        while candidate != rootPath, !candidate.isEmpty, candidate != "/" {
            if retained[candidate] != nil { return candidate }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        return rootPath
    }

    private static func node(
        id: String,
        name: String,
        size: Int64,
        kind: DiskItemKind,
        entry: DiskEntry?,
        byPath: [String: DiskEntry],
        childIDs: [String: [String]]
    ) -> SpaceNode {
        guard kind == .folder, let ids = childIDs[id], !ids.isEmpty else {
            return SpaceNode(id: id, name: name, allocatedSize: size, kind: kind, entry: entry, children: [])
        }

        var children: [SpaceNode] = []
        children.reserveCapacity(ids.count + 1)
        var accounted: Int64 = 0
        for childID in ids {
            guard let childEntry = byPath[childID] else { continue }
            accounted += childEntry.allocatedSize
            children.append(
                node(
                    id: childID,
                    name: childEntry.name,
                    size: childEntry.allocatedSize,
                    kind: childEntry.kind,
                    entry: childEntry,
                    byPath: byPath,
                    childIDs: childIDs
                )
            )
        }

        let remainder = size - accounted
        if remainder > 0, size > 0, Double(remainder) / Double(size) > remainderVisibilityShare {
            children.append(
                SpaceNode(
                    id: id + "\u{1}remainder",
                    name: L("其他较小项目"),
                    allocatedSize: remainder,
                    kind: .folder,
                    entry: nil,
                    children: []
                )
            )
        }

        children.sort { $0.allocatedSize > $1.allocatedSize }
        return SpaceNode(id: id, name: name, allocatedSize: size, kind: kind, entry: entry, children: children)
    }
}
