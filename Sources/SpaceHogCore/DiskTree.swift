import Foundation

/// The complete folder hierarchy of a scan, kept the way SpaceSniffer keeps it:
/// every folder, and every file worth seeing, so any box in the treemap can be
/// opened all the way down instead of only the few thousand largest items.
///
/// Memory is the cost of completeness, so a node is deliberately small — a
/// name, a size and a child list; full paths are rebuilt on demand while
/// browsing. Inside one folder only the largest `filesKeptPerFolder` files are
/// kept as separate nodes; the long tail of tiny files is folded into a single
/// "N smaller files" node. Folders are never folded.
public final class DiskTreeNode: @unchecked Sendable, Hashable {
    public let name: String
    public internal(set) var allocatedSize: Int64
    public let isDirectory: Bool
    public let isHidden: Bool
    /// Number of files folded into this node; 0 for a real item.
    public let aggregatedFileCount: Int
    public internal(set) var children: [DiskTreeNode]

    public var isAggregate: Bool { aggregatedFileCount > 0 }

    init(name: String, allocatedSize: Int64, isDirectory: Bool, isHidden: Bool, aggregatedFileCount: Int = 0) {
        self.name = name
        self.allocatedSize = allocatedSize
        self.isDirectory = isDirectory
        self.isHidden = isHidden
        self.aggregatedFileCount = aggregatedFileCount
        self.children = []
    }

    public static func == (lhs: DiskTreeNode, rhs: DiskTreeNode) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    static let filesKeptPerFolder = 200

    /// Called once the scanner has left this folder: sorts children largest
    /// first and folds the tail of small files.
    func finalize() {
        children.sort { $0.allocatedSize > $1.allocatedSize }
        var fileCount = 0
        var keptFiles = 0
        for child in children where !child.isDirectory { fileCount += 1 }
        guard fileCount > Self.filesKeptPerFolder else { return }

        var kept: [DiskTreeNode] = []
        kept.reserveCapacity(children.count - fileCount + Self.filesKeptPerFolder + 1)
        var foldedSize: Int64 = 0
        var foldedCount = 0
        for child in children {
            if child.isDirectory {
                kept.append(child)
            } else if keptFiles < Self.filesKeptPerFolder {
                kept.append(child)
                keptFiles += 1
            } else {
                foldedSize &+= child.allocatedSize
                foldedCount += 1
            }
        }
        if foldedCount > 0 {
            kept.append(
                DiskTreeNode(
                    name: "",
                    allocatedSize: foldedSize,
                    isDirectory: false,
                    isHidden: false,
                    aggregatedFileCount: foldedCount
                )
            )
            kept.sort { $0.allocatedSize > $1.allocatedSize }
        }
        children = kept
    }
}
