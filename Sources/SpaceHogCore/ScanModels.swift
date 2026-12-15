import Foundation

public enum DiskItemKind: String, CaseIterable, Codable, Sendable {
    case file
    case folder

    public var localizedName: String {
        switch self {
        case .file: L("文件")
        case .folder: L("文件夹")
        }
    }
}

public struct DiskEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    /// Stored, not derived on demand. `name` and `parentPath` used to be
    /// computed properties that re-ran `URL.lastPathComponent` and
    /// `URL.deletingLastPathComponent().path` on every access — and they are
    /// accessed by every rendered row, by both sort comparators, and by every
    /// entry on every keystroke in the search field. Deriving them once, here,
    /// where the URL has just been standardised anyway, removed the single
    /// largest cost in the browsing path.
    public let name: String
    public let parentPath: String
    public let allocatedSize: Int64
    public let kind: DiskItemKind
    public let modifiedAt: Date?
    public let isHidden: Bool
    public let fileIdentity: FileIdentity?

    public init(
        url: URL,
        allocatedSize: Int64,
        kind: DiskItemKind,
        modifiedAt: Date?,
        isHidden: Bool,
        fileIdentity: FileIdentity? = nil
    ) {
        let standardizedURL = url.standardizedFileURL
        let lastComponent = standardizedURL.lastPathComponent
        self.id = standardizedURL.path
        self.url = standardizedURL
        self.name = lastComponent.isEmpty ? standardizedURL.path : lastComponent
        self.parentPath = standardizedURL.deletingLastPathComponent().path
        self.allocatedSize = max(0, allocatedSize)
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.isHidden = isHidden
        self.fileIdentity = fileIdentity
    }
}

public struct ScanOptions: Hashable, Sendable {
    public var candidateFloorBytes: Int64
    public var maximumResultCount: Int
    public var progressEveryItemCount: Int
    public var previewResultCount: Int
    /// 0 scans sequentially and is the only correctness-supported mode.
    /// Positive values enable an experimental worker pool measured at ~1.9x,
    /// but cross-worker hard links can still inflate interior folder totals and
    /// loser filtering can under-fill the retained top-K. Library clients that
    /// require exact folder rankings must leave this at 0.
    public var parallelDepth: Int
    /// Worker pool width when `parallelDepth > 0`; ignored otherwise.
    public var parallelWorkers: Int
    /// Keep the complete folder hierarchy (SpaceSniffer style) in the report,
    /// so the treemap can open any folder. Sequential scans only.
    public var buildsFullTree: Bool

    public init(
        candidateFloorBytes: Int64 = 1_000_000,
        maximumResultCount: Int = 5_000,
        // 50, not 250: the wall-clock throttles already cap the *maximum* event
        // rate, but the item-count gate sets the *minimum* — on a slow network
        // volume at ~100 items/s, a 250-item gate froze progress for seconds
        // at a time. Checking the clock every 50 items costs nanoseconds.
        progressEveryItemCount: Int = 50,
        previewResultCount: Int = 120,
        parallelDepth: Int = 0,
        parallelWorkers: Int = ProcessInfo.processInfo.activeProcessorCount,
        buildsFullTree: Bool = true
    ) {
        self.candidateFloorBytes = max(0, candidateFloorBytes)
        self.maximumResultCount = max(1, maximumResultCount)
        self.progressEveryItemCount = max(1, progressEveryItemCount)
        self.previewResultCount = max(1, previewResultCount)
        self.parallelDepth = max(0, parallelDepth)
        self.parallelWorkers = max(1, parallelWorkers)
        self.buildsFullTree = buildsFullTree
    }
}

public struct VolumeSnapshot: Hashable, Sendable {
    public let totalBytes: Int64?
    public let availableBytes: Int64?

    public init(totalBytes: Int64?, availableBytes: Int64?) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }

    public var usedBytes: Int64? {
        guard let totalBytes, let availableBytes else { return nil }
        return max(0, totalBytes - availableBytes)
    }
}

public struct ScanProgress: Hashable, Sendable {
    public let visitedItemCount: Int
    public let discoveredAllocatedBytes: Int64
    public let inaccessibleItemCount: Int
    public let skippedSymbolicLinkCount: Int
    public let currentPath: String

    public init(
        visitedItemCount: Int,
        discoveredAllocatedBytes: Int64,
        inaccessibleItemCount: Int,
        skippedSymbolicLinkCount: Int,
        currentPath: String
    ) {
        self.visitedItemCount = visitedItemCount
        self.discoveredAllocatedBytes = discoveredAllocatedBytes
        self.inaccessibleItemCount = inaccessibleItemCount
        self.skippedSymbolicLinkCount = skippedSymbolicLinkCount
        self.currentPath = currentPath
    }

    public static let zero = ScanProgress(
        visitedItemCount: 0,
        discoveredAllocatedBytes: 0,
        inaccessibleItemCount: 0,
        skippedSymbolicLinkCount: 0,
        currentPath: ""
    )
}

public struct ScanReport: Hashable, Sendable {
    public let rootURL: URL
    public let entries: [DiskEntry]
    public let rootAllocatedBytes: Int64
    public let progress: ScanProgress
    public let volume: VolumeSnapshot
    public let rootIdentity: FileIdentity?
    public let duration: TimeInterval
    /// The complete hierarchy, when the scan was asked to keep it.
    public let tree: DiskTreeNode?

    public init(
        rootURL: URL,
        entries: [DiskEntry],
        rootAllocatedBytes: Int64,
        progress: ScanProgress,
        volume: VolumeSnapshot,
        rootIdentity: FileIdentity?,
        duration: TimeInterval,
        tree: DiskTreeNode? = nil
    ) {
        self.tree = tree
        self.rootURL = rootURL
        self.entries = entries
        self.rootAllocatedBytes = rootAllocatedBytes
        self.progress = progress
        self.volume = volume
        self.rootIdentity = rootIdentity
        self.duration = duration
    }
}

public enum ScanEvent: Sendable {
    case progress(ScanProgress)
    case preview([DiskEntry])
    case finished(ScanReport)
}

public enum DirectoryScannerError: LocalizedError, Sendable {
    case notDirectory(String)
    case cannotReadRoot(String)

    public var errorDescription: String? {
        switch self {
        case let .notDirectory(path):
            L("所选位置不是文件夹：%@", path)
        case let .cannotReadRoot(path):
            L("无法读取所选文件夹：%@", path)
        }
    }
}
