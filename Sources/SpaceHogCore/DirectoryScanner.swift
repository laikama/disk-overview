import Foundation

public struct DirectoryScanner: Sendable {
    public init() {}

    public func events(
        for rootURL: URL,
        options: ScanOptions = ScanOptions()
    ) -> AsyncThrowingStream<ScanEvent, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(12)) { continuation in
            let workerTask = Task.detached(priority: .userInitiated) {
                do {
                    let report: ScanReport
                    if options.parallelDepth > 0 {
                        let worker = ParallelScanWorker(
                            rootURL: rootURL,
                            options: options,
                            emit: { event in continuation.yield(event) }
                        )
                        report = try worker.run()
                    } else {
                        var worker = ScanWorker(
                            rootURL: rootURL,
                            options: options,
                            emit: { event in continuation.yield(event) }
                        )
                        report = try worker.run()
                    }
                    continuation.yield(.finished(report))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                workerTask.cancel()
            }
        }
    }

    public func scan(
        _ rootURL: URL,
        options: ScanOptions = ScanOptions()
    ) async throws -> ScanReport {
        for try await event in events(for: rootURL, options: options) {
            if case let .finished(report) = event {
                return report
            }
        }
        throw CancellationError()
    }
}

private struct ScanWorker {
    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .contentModificationDateKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .fileSizeKey,
        .linkCountKey
    ]
    private static let prefetchedKeys = Array(resourceKeys)

    // Minimum wall-clock spacing between emitted events, so a fast worker
    // cannot flood the main actor no matter how small the item interval is.
    private static let progressEmitInterval: TimeInterval = 0.1
    private static let previewEmitInterval: TimeInterval = 0.5

    let rootURL: URL
    let options: ScanOptions
    let emit: @Sendable (ScanEvent) -> Void

    private let fileManager = FileManager()
    private let errors = EnumerationErrorCounter()
    private let skippedSubtreePaths: Set<String>
    /// Deepest enumerator level any skipped subtree sits at, so the containment
    /// check (and its `url.path` String) is paid only near the top of the tree.
    private let skippedSubtreeMaxLevel: Int
    /// Identities of multi-link files already counted once. Only files with
    /// `st_nlink > 1` enter this set, so it stays tiny on ordinary trees.
    private var seenHardlinkIdentities: Set<FileIdentity> = []
    private var candidates: CandidateHeap
    private var candidateFloorBytes: Int64
    private var visitedItemCount = 0
    private var discoveredAllocatedBytes: Int64 = 0
    private var inaccessibleItemCount = 0
    private var skippedSymbolicLinkCount = 0
    private var lastProgressEmittedAt = Date.distantPast
    private var lastPreviewEmittedAt = Date.distantPast
    private var treeRoot: DiskTreeNode?

    init(
        rootURL: URL,
        options: ScanOptions,
        emit: @escaping @Sendable (ScanEvent) -> Void
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.options = options
        self.emit = emit
        self.candidates = CandidateHeap(capacity: options.maximumResultCount)
        self.candidateFloorBytes = options.candidateFloorBytes
        self.skippedSubtreePaths = Self.skippedSubtreePaths(forRoot: self.rootURL)
        let rootComponentCount = self.rootURL.pathComponents.count
        self.skippedSubtreeMaxLevel = self.skippedSubtreePaths
            .map { URL(fileURLWithPath: $0).pathComponents.count - rootComponentCount }
            .max() ?? 0
    }

    mutating func run() throws -> ScanReport {
        let startedAt = Date()
        try Task.checkCancellation()

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DirectoryScannerError.notDirectory(rootURL.path)
        }
        guard fileManager.isReadableFile(atPath: rootURL.path) else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }
        guard let rootValues = try? rootURL.resourceValues(forKeys: Self.resourceKeys),
              rootValues.isDirectory == true,
              rootValues.isSymbolicLink != true else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }

        let volume = loadVolumeSnapshot()
        guard let rootIdentity = FileTreeSafety.identity(at: rootURL) else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }
        let rootSize = try scanTree(rootValues: rootValues)
        let finalProgress = progress(currentPath: rootURL.path)
        let entries = candidates.largest(options.maximumResultCount)

        return ScanReport(
            rootURL: rootURL,
            entries: entries,
            rootAllocatedBytes: rootSize,
            progress: finalProgress,
            volume: volume,
            rootIdentity: rootIdentity,
            duration: Date().timeIntervalSince(startedAt),
            tree: treeRoot
        )
    }

    private mutating func scanTree(rootValues: URLResourceValues) throws -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Self.prefetchedKeys,
            options: [],
            errorHandler: { [errors] _, _ in
                errors.record()
                return true
            }
        ) else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }

        let rootNode: DiskTreeNode? = options.buildsFullTree
            ? DiskTreeNode(
                name: rootURL.lastPathComponent.isEmpty ? rootURL.path : rootURL.lastPathComponent,
                allocatedSize: 0,
                isDirectory: true,
                isHidden: rootValues.isHidden ?? false
            )
            : nil
        var frames = [
            DirectoryFrame(
                url: rootURL,
                modifiedAt: rootValues.contentModificationDate,
                isHidden: rootValues.isHidden ?? false,
                node: rootNode
            )
        ]
        recordVisit(rootURL)

        // Foundation autoreleases NSURL and resource-value objects for every
        // visited item; without an explicit pool on this detached-task thread
        // they accumulate for the whole scan and a full-disk pass gets the
        // process killed for memory growth. Drain once per item.
        while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            try Task.checkCancellation()
            autoreleasepool {
                visit(url, enumerator: enumerator, frames: &frames)
            }
        }

        while frames.count > 1 {
            finalizeLastDirectory(in: &frames)
        }
        inaccessibleItemCount = errors.count
        if let rootNode {
            rootNode.allocatedSize = frames[0].allocatedSize
            rootNode.finalize()
            treeRoot = rootNode
        }
        return frames[0].allocatedSize
    }

    private mutating func visit(
        _ url: URL,
        enumerator: FileManager.DirectoryEnumerator,
        frames: inout [DirectoryFrame]
    ) {
        let level = max(enumerator.level, 1)
        while frames.count > level {
            finalizeLastDirectory(in: &frames)
        }

        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: Self.resourceKeys)
        } catch {
            errors.record()
            recordVisit(url)
            return
        }

        if values.isSymbolicLink == true {
            skippedSymbolicLinkCount += 1
            recordVisit(url)
            return
        }

        if values.isDirectory == true {
            // The level gate keeps the containment check — and the `url.path`
            // String it materialises — off the millions of directories deeper
            // than any skipped subtree can sit. Enumerator URLs are built from
            // the already-standardised root, so plain `path` is canonical here.
            if level <= skippedSubtreeMaxLevel,
               skippedSubtreePaths.contains(url.path) {
                enumerator.skipDescendants()
                recordVisit(url)
                return
            }
            frames.append(
                DirectoryFrame(
                    url: url,
                    modifiedAt: values.contentModificationDate,
                    isHidden: values.isHidden ?? false,
                    node: options.buildsFullTree
                        ? DiskTreeNode(
                            name: url.lastPathComponent,
                            allocatedSize: 0,
                            isDirectory: true,
                            isHidden: values.isHidden ?? false
                        )
                        : nil
                )
            )
            recordVisit(url)
            return
        }

        guard values.isRegularFile != false else {
            recordVisit(url)
            return
        }

        // Hardlinked files must be counted once, not once per link: pnpm's
        // store and local git clones hardlink aggressively, and counting every
        // link inflates totals past what the disk actually holds — and past
        // what removing one link could ever free. The link count comes
        // prefetched with the other attributes; the extra `lstat` for the
        // identity is paid only by the rare multi-link file.
        if (values.linkCount ?? 1) > 1,
           let identity = FileTreeSafety.identity(at: url),
           !seenHardlinkIdentities.insert(identity).inserted {
            recordVisit(url)
            return
        }

        let allocatedSize = Int64(
            values.totalFileAllocatedSize
                ?? values.fileAllocatedSize
                ?? values.fileSize
                ?? 0
        )
        discoveredAllocatedBytes = addingWithoutOverflow(discoveredAllocatedBytes, allocatedSize)
        frames[frames.count - 1].allocatedSize = addingWithoutOverflow(
            frames[frames.count - 1].allocatedSize,
            allocatedSize
        )
        if let parentNode = frames[frames.count - 1].node {
            parentNode.children.append(
                DiskTreeNode(
                    name: url.lastPathComponent,
                    allocatedSize: allocatedSize,
                    isDirectory: false,
                    isHidden: values.isHidden ?? false
                )
            )
        }
        retainCandidate(
            url: url,
            allocatedSize: allocatedSize,
            kind: .file,
            modifiedAt: values.contentModificationDate,
            isHidden: values.isHidden ?? false
        )
        recordVisit(url)
    }

    private mutating func finalizeLastDirectory(in frames: inout [DirectoryFrame]) {
        guard frames.count > 1 else { return }
        let completed = frames.removeLast()
        if let node = completed.node {
            node.allocatedSize = completed.allocatedSize
            node.finalize()
            frames[frames.count - 1].node?.children.append(node)
        }
        retainCandidate(
            url: completed.url,
            allocatedSize: completed.allocatedSize,
            kind: .folder,
            modifiedAt: completed.modifiedAt,
            isHidden: completed.isHidden
        )
        frames[frames.count - 1].allocatedSize = addingWithoutOverflow(
            frames[frames.count - 1].allocatedSize,
            completed.allocatedSize
        )
    }

    /// Called once per visited item, so it must stay allocation-free on the
    /// common path: no `url.path` (that materialises a String for every one of
    /// millions of items) and no lock acquisition unless an event is due.
    private mutating func recordVisit(_ url: URL) {
        visitedItemCount += 1
        guard visitedItemCount.isMultiple(of: options.progressEveryItemCount) else { return }

        let now = Date()
        let progressIsDue = now.timeIntervalSince(lastProgressEmittedAt) >= Self.progressEmitInterval
        let previewIsDue = now.timeIntervalSince(lastPreviewEmittedAt) >= Self.previewEmitInterval
        guard progressIsDue || previewIsDue else { return }

        inaccessibleItemCount = errors.count
        if progressIsDue {
            lastProgressEmittedAt = now
            emit(.progress(progress(currentPath: url.path)))
        }
        if previewIsDue {
            lastPreviewEmittedAt = now
            emit(.preview(candidates.largest(options.previewResultCount)))
        }
    }

    private mutating func retainCandidate(
        url: URL,
        allocatedSize: Int64,
        kind: DiskItemKind,
        modifiedAt: Date?,
        isHidden: Bool
    ) {
        // The floor check comes first on purpose: everything below it — the
        // standardised URL, the path String, the `lstat` for the file identity —
        // is work we get to skip entirely for the overwhelming majority of items.
        guard allocatedSize >= candidateFloorBytes else { return }
        candidates.insert(
            DiskEntry(
                url: url,
                allocatedSize: allocatedSize,
                kind: kind,
                modifiedAt: modifiedAt,
                isHidden: isHidden,
                fileIdentity: FileTreeSafety.identity(at: url)
            )
        )
        candidateFloorBytes = max(candidateFloorBytes, candidates.smallestRetainedSize)
    }

    private func progress(currentPath: String) -> ScanProgress {
        ScanProgress(
            visitedItemCount: visitedItemCount,
            discoveredAllocatedBytes: discoveredAllocatedBytes,
            inaccessibleItemCount: inaccessibleItemCount,
            skippedSymbolicLinkCount: skippedSymbolicLinkCount,
            currentPath: currentPath
        )
    }

    private func loadVolumeSnapshot() -> VolumeSnapshot {
        let attributes = try? fileManager.attributesOfFileSystem(forPath: rootURL.path)
        let total = (attributes?[.systemSize] as? NSNumber)?.int64Value
        let available = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        return VolumeSnapshot(totalBytes: total, availableBytes: available)
    }

    private func addingWithoutOverflow(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }

    // Scanning "/" would otherwise descend into the data volume twice (the
    // firmlinked user folders at "/" and the raw mount at /System/Volumes/Data),
    // walk device files under /dev, and pull in every other mounted disk under
    // /Volumes. Skip those subtrees so a full-disk scan counts each byte once.
    private static func skippedSubtreePaths(forRoot root: URL) -> Set<String> {
        guard root.path == "/" else { return [] }
        return [
            "/System/Volumes/Data",
            "/dev",
            "/Volumes",
            "/Network"
        ]
    }
}

private struct DirectoryFrame {
    let url: URL
    let modifiedAt: Date?
    let isHidden: Bool
    let node: DiskTreeNode?
    var allocatedSize: Int64 = 0
}

private final class EnumerationErrorCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var errorCount = 0

    var count: Int {
        lock.withLock { errorCount }
    }

    func record() {
        lock.withLock { errorCount += 1 }
    }
}
