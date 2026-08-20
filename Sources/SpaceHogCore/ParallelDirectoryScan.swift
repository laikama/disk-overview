import Foundation

/// Concurrent variant of `ScanWorker`, selected by `ScanOptions.parallelDepth > 0`.
///
/// Levels 1...parallelDepth are walked inline on the scan thread (that part is
/// a few thousand items at most); every directory sitting exactly at
/// `parallelDepth` becomes a job for a pool of workers. Each worker owns its
/// FileManager, enumerator, frame stack, candidate heap and counters — nothing
/// is shared per item. Workers merge into the shared state exactly once per
/// completed subtree (plus a counter flush every `progressEveryItemCount`
/// items so progress stays live), which is what makes the fan-out actually
/// pay: the microbenchmark in scripts/walkbench.swift measured per-item shared
/// counters alone costing a third of the win.
///
/// Determinism: the retained top-K is insertion-order independent because
/// `CandidateHeap` orders by the strict (size, path) rule, so merge order does
/// not matter. Hardlink first-seen-wins is kept deterministic by recording
/// every multi-link occurrence with its (job, in-job sequence) position and
/// resolving winners in traversal order after the walk — the same file wins no
/// matter how jobs interleave.
///
/// Known deviation from the sequential scanner, accepted for hardlinked files
/// only: when links to one file land in *different* subtrees, each subtree's
/// interior folder totals include the file once (the sequential walk credits
/// only the first-traversed ancestor chain). Grand totals, the root total, and
/// the fanned-out subtree totals are corrected at resolution; only folders
/// *inside* a losing subtree over-report, bounded by the duplicated bytes.
struct ParallelScanWorker {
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

    private static let progressEmitInterval: TimeInterval = 0.1
    private static let previewEmitInterval: TimeInterval = 0.5

    let rootURL: URL
    let options: ScanOptions
    let emit: @Sendable (ScanEvent) -> Void

    private let fileManager = FileManager()

    init(
        rootURL: URL,
        options: ScanOptions,
        emit: @escaping @Sendable (ScanEvent) -> Void
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.options = options
        self.emit = emit
    }

    func run() throws -> ScanReport {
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

        let attributes = try? fileManager.attributesOfFileSystem(forPath: rootURL.path)
        let volume = VolumeSnapshot(
            totalBytes: (attributes?[.systemSize] as? NSNumber)?.int64Value,
            availableBytes: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        )
        guard let rootIdentity = FileTreeSafety.identity(at: rootURL) else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }

        let context = ParallelWalkContext(
            options: options,
            fanDepth: max(1, options.parallelDepth),
            skippedSubtreePaths: Self.skippedSubtreePaths(forRoot: rootURL),
            rootComponentCount: rootURL.pathComponents.count
        )

        let shallow = try walkShallowLevels(rootValues: rootValues, context: context)
        try Task.checkCancellation()

        let state = ParallelMergeState(
            shallow: shallow,
            options: options,
            emit: emit
        )
        runWorkers(state: state, context: context)
        if state.cancel.isSet {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let resolved = state.resolve(previewLimit: options.maximumResultCount)
        let finalProgress = ScanProgress(
            visitedItemCount: resolved.visitedItemCount,
            discoveredAllocatedBytes: resolved.discoveredAllocatedBytes,
            inaccessibleItemCount: resolved.inaccessibleItemCount,
            skippedSymbolicLinkCount: resolved.skippedSymbolicLinkCount,
            currentPath: rootURL.path
        )

        return ScanReport(
            rootURL: rootURL,
            entries: resolved.entries,
            rootAllocatedBytes: resolved.rootAllocatedBytes,
            progress: finalProgress,
            volume: volume,
            rootIdentity: rootIdentity,
            duration: Date().timeIntervalSince(startedAt)
        )
    }

    // MARK: - Shallow phase (single-threaded)

    private func walkShallowLevels(
        rootValues: URLResourceValues,
        context: ParallelWalkContext
    ) throws -> ShallowResult {
        var result = ShallowResult(options: options)
        result.nodes.append(
            ShallowNode(
                url: rootURL,
                modifiedAt: rootValues.contentModificationDate,
                isHidden: rootValues.isHidden ?? false,
                parentIndex: -1
            )
        )
        var nodePath = [0]
        result.recordVisit(rootURL, emit: emit)

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Self.prefetchedKeys,
            options: [],
            errorHandler: { _, _ in
                // The counter is mutated from this thread only; the class
                // wrapper just lets the escaping handler reach it.
                result.errorBox.count += 1
                return true
            }
        ) else {
            throw DirectoryScannerError.cannotReadRoot(rootURL.path)
        }

        while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            try Task.checkCancellation()
            autoreleasepool {
                let level = max(enumerator.level, 1)
                while nodePath.count > level {
                    nodePath.removeLast()
                }
                let parentIndex = nodePath[nodePath.count - 1]
                result.recordVisit(url, emit: emit)

                guard let values = try? url.resourceValues(forKeys: Self.resourceKeys) else {
                    result.errorBox.count += 1
                    return
                }
                if values.isSymbolicLink == true {
                    result.skippedSymbolicLinkCount += 1
                    return
                }
                if values.isDirectory == true {
                    if level <= context.skippedSubtreeMaxLevel,
                       context.skippedSubtreePaths.contains(url.path) {
                        enumerator.skipDescendants()
                        return
                    }
                    if level >= context.fanDepth {
                        enumerator.skipDescendants()
                        result.jobs.append(
                            SubtreeJob(
                                url: url,
                                modifiedAt: values.contentModificationDate,
                                isHidden: values.isHidden ?? false,
                                parentNodeIndex: parentIndex
                            )
                        )
                        return
                    }
                    result.nodes.append(
                        ShallowNode(
                            url: url,
                            modifiedAt: values.contentModificationDate,
                            isHidden: values.isHidden ?? false,
                            parentIndex: parentIndex
                        )
                    )
                    nodePath.append(result.nodes.count - 1)
                    return
                }
                guard values.isRegularFile != false else { return }

                if (values.linkCount ?? 1) > 1,
                   let identity = FileTreeSafety.identity(at: url),
                   !result.shallowHardlinkIdentities.insert(identity).inserted {
                    return
                }

                let allocatedSize = Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.fileSize
                        ?? 0
                )
                result.discoveredAllocatedBytes = addingWithoutOverflow(result.discoveredAllocatedBytes, allocatedSize)
                result.nodes[parentIndex].directBytes = addingWithoutOverflow(
                    result.nodes[parentIndex].directBytes,
                    allocatedSize
                )
                result.retainCandidate(
                    url: url,
                    allocatedSize: allocatedSize,
                    kind: .file,
                    modifiedAt: values.contentModificationDate,
                    isHidden: values.isHidden ?? false
                )
            }
        }
        result.inaccessibleItemCount = result.errorBox.count
        return result
    }

    // MARK: - Worker phase

    private func runWorkers(state: ParallelMergeState, context: ParallelWalkContext) {
        guard !state.jobs.isEmpty else { return }
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        for _ in 0..<min(options.parallelWorkers, max(1, state.jobs.count)) {
            queue.async(group: group) {
                while !state.cancel.isSet, let taken = state.takeJob() {
                    let result = Self.walkSubtree(
                        taken.job,
                        jobIndex: taken.index,
                        context: context,
                        state: state
                    )
                    state.mergeJob(index: taken.index, result: result)
                }
            }
        }
        // The scan task must keep observing cancellation while the workers
        // run; a blocking wait would delay stop-scan until the walk finishes.
        while group.wait(timeout: .now() + 0.05) == .timedOut {
            if Task.isCancelled {
                state.cancel.set()
            }
        }
    }

    private static func walkSubtree(
        _ job: SubtreeJob,
        jobIndex: Int,
        context: ParallelWalkContext,
        state: ParallelMergeState
    ) -> SubtreeWalkResult {
        var result = SubtreeWalkResult(
            candidates: CandidateHeap(capacity: context.options.maximumResultCount),
            candidateFloorBytes: state.currentCandidateFloor()
        )
        let fileManager = FileManager()
        let errors = ErrorCounterBox()
        guard let enumerator = fileManager.enumerator(
            at: job.url,
            includingPropertiesForKeys: prefetchedKeys,
            options: [],
            errorHandler: { _, _ in
                errors.count += 1
                return true
            }
        ) else {
            result.errors = 1
            result.subtreeBytes = 0
            return result
        }

        var frames = [
            SubtreeFrame(url: job.url, modifiedAt: job.modifiedAt, isHidden: job.isHidden)
        ]
        var seenIdentities: Set<FileIdentity> = []
        var sequence = 0
        var sinceFlush = 0
        // Checked per item; refreshed from the shared flag only at the flush
        // cadence so cancellation costs no per-item lock.
        var cancelled = false

        while !cancelled, let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            autoreleasepool {
                let level = max(enumerator.level, 1)
                while frames.count > level {
                    finalizeFrame(&frames, into: &result)
                }
                result.visitedItems += 1
                sinceFlush += 1
                if sinceFlush >= context.options.progressEveryItemCount {
                    sinceFlush = 0
                    state.flushProgress(from: &result, currentURL: url)
                    if state.cancel.isSet {
                        cancelled = true
                        return
                    }
                }

                guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                    errors.count += 1
                    return
                }
                if values.isSymbolicLink == true {
                    result.symlinks += 1
                    return
                }
                if values.isDirectory == true {
                    let absoluteLevel = context.fanDepth + level
                    if absoluteLevel <= context.skippedSubtreeMaxLevel,
                       context.skippedSubtreePaths.contains(url.path) {
                        enumerator.skipDescendants()
                        return
                    }
                    frames.append(
                        SubtreeFrame(
                            url: url,
                            modifiedAt: values.contentModificationDate,
                            isHidden: values.isHidden ?? false
                        )
                    )
                    return
                }
                guard values.isRegularFile != false else { return }

                let allocatedSize = Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.fileSize
                        ?? 0
                )
                if (values.linkCount ?? 1) > 1,
                   let identity = FileTreeSafety.identity(at: url) {
                    guard seenIdentities.insert(identity).inserted else { return }
                    result.hardlinks.append(
                        HardlinkOccurrence(
                            identity: identity,
                            path: url.standardizedFileURL.path,
                            size: allocatedSize,
                            jobIndex: jobIndex,
                            sequence: sequence
                        )
                    )
                    sequence += 1
                }

                result.bytes = addingWithoutOverflow(result.bytes, allocatedSize)
                frames[frames.count - 1].allocatedSize = addingWithoutOverflow(
                    frames[frames.count - 1].allocatedSize,
                    allocatedSize
                )
                retain(
                    url: url,
                    allocatedSize: allocatedSize,
                    kind: .file,
                    modifiedAt: values.contentModificationDate,
                    isHidden: values.isHidden ?? false,
                    into: &result
                )
            }
        }

        while frames.count > 1 {
            finalizeFrame(&frames, into: &result)
        }
        result.subtreeBytes = frames[0].allocatedSize
        result.errors += errors.count
        return result
    }

    private static func finalizeFrame(_ frames: inout [SubtreeFrame], into result: inout SubtreeWalkResult) {
        guard frames.count > 1 else { return }
        let completed = frames.removeLast()
        retain(
            url: completed.url,
            allocatedSize: completed.allocatedSize,
            kind: .folder,
            modifiedAt: completed.modifiedAt,
            isHidden: completed.isHidden,
            into: &result
        )
        frames[frames.count - 1].allocatedSize = addingWithoutOverflow(
            frames[frames.count - 1].allocatedSize,
            completed.allocatedSize
        )
    }

    private static func retain(
        url: URL,
        allocatedSize: Int64,
        kind: DiskItemKind,
        modifiedAt: Date?,
        isHidden: Bool,
        into result: inout SubtreeWalkResult
    ) {
        guard allocatedSize >= result.candidateFloorBytes else { return }
        result.candidates.insert(
            DiskEntry(
                url: url,
                allocatedSize: allocatedSize,
                kind: kind,
                modifiedAt: modifiedAt,
                isHidden: isHidden,
                fileIdentity: FileTreeSafety.identity(at: url)
            )
        )
        result.candidateFloorBytes = max(result.candidateFloorBytes, result.candidates.smallestRetainedSize)
    }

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

// MARK: - Supporting types

private func addingWithoutOverflow(_ lhs: Int64, _ rhs: Int64) -> Int64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? Int64.max : sum
}

struct ParallelWalkContext: Sendable {
    let options: ScanOptions
    let fanDepth: Int
    let skippedSubtreePaths: Set<String>
    let skippedSubtreeMaxLevel: Int

    init(options: ScanOptions, fanDepth: Int, skippedSubtreePaths: Set<String>, rootComponentCount: Int) {
        self.options = options
        self.fanDepth = fanDepth
        self.skippedSubtreePaths = skippedSubtreePaths
        self.skippedSubtreeMaxLevel = skippedSubtreePaths
            .map { URL(fileURLWithPath: $0).pathComponents.count - rootComponentCount }
            .max() ?? 0
    }
}

struct SubtreeJob: Sendable {
    let url: URL
    let modifiedAt: Date?
    let isHidden: Bool
    let parentNodeIndex: Int
}

struct ShallowNode {
    let url: URL
    let modifiedAt: Date?
    let isHidden: Bool
    let parentIndex: Int
    var directBytes: Int64 = 0
}

private struct SubtreeFrame {
    let url: URL
    let modifiedAt: Date?
    let isHidden: Bool
    var allocatedSize: Int64 = 0
}

struct HardlinkOccurrence: Sendable {
    let identity: FileIdentity
    let path: String
    let size: Int64
    let jobIndex: Int
    let sequence: Int
}

struct SubtreeWalkResult {
    var visitedItems = 0
    var bytes: Int64 = 0
    var symlinks = 0
    var errors = 0
    var candidates: CandidateHeap
    var candidateFloorBytes: Int64
    var hardlinks: [HardlinkOccurrence] = []
    var subtreeBytes: Int64 = 0
    /// Counters already handed to the merge state by a mid-walk progress
    /// flush, so the final merge only adds the remainder.
    var flushedItems = 0
    var flushedBytes: Int64 = 0
}

final class ErrorCounterBox: @unchecked Sendable {
    var count = 0
}

/// Everything the single-threaded shallow phase produced, which then seeds the
/// shared merge state.
struct ShallowResult {
    let options: ScanOptions
    var nodes: [ShallowNode] = []
    var jobs: [SubtreeJob] = []
    var candidates: CandidateHeap
    var candidateFloorBytes: Int64
    var shallowHardlinkIdentities: Set<FileIdentity> = []
    var visitedItemCount = 0
    var discoveredAllocatedBytes: Int64 = 0
    var inaccessibleItemCount = 0
    var skippedSymbolicLinkCount = 0
    var lastProgressEmittedAt = Date.distantPast
    var lastPreviewEmittedAt = Date.distantPast
    let errorBox = ErrorCounterBox()

    init(options: ScanOptions) {
        self.options = options
        self.candidates = CandidateHeap(capacity: options.maximumResultCount)
        self.candidateFloorBytes = options.candidateFloorBytes
    }

    mutating func recordVisit(_ url: URL, emit: (ScanEvent) -> Void) {
        visitedItemCount += 1
        guard visitedItemCount.isMultiple(of: options.progressEveryItemCount) else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProgressEmittedAt) >= 0.1 else { return }
        lastProgressEmittedAt = now
        inaccessibleItemCount = errorBox.count
        emit(.progress(ScanProgress(
            visitedItemCount: visitedItemCount,
            discoveredAllocatedBytes: discoveredAllocatedBytes,
            inaccessibleItemCount: inaccessibleItemCount,
            skippedSymbolicLinkCount: skippedSymbolicLinkCount,
            currentPath: url.path
        )))
    }

    mutating func retainCandidate(
        url: URL,
        allocatedSize: Int64,
        kind: DiskItemKind,
        modifiedAt: Date?,
        isHidden: Bool
    ) {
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
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Shared state the workers merge into. One lock; taken once per completed
/// subtree plus once per `progressEveryItemCount` items for the counter flush.
final class ParallelMergeState: @unchecked Sendable {
    private let lock = NSLock()
    private var nextJobIndex = 0
    private var candidates: CandidateHeap
    private var candidateFloorBytes: Int64
    private var visitedItemCount: Int
    private var discoveredAllocatedBytes: Int64
    private var inaccessibleItemCount: Int
    private var skippedSymbolicLinkCount: Int
    private var jobBytes: [Int64]
    private var hardlinkOccurrences: [HardlinkOccurrence]
    private var lastProgressEmittedAt: Date
    private var lastPreviewEmittedAt: Date
    private var nodes: [ShallowNode]
    private let shallowHardlinkIdentities: Set<FileIdentity>
    let jobs: [SubtreeJob]
    let cancel = CancelFlag()
    private let options: ScanOptions
    private let emit: @Sendable (ScanEvent) -> Void

    init(shallow: ShallowResult, options: ScanOptions, emit: @escaping @Sendable (ScanEvent) -> Void) {
        self.candidates = shallow.candidates
        self.candidateFloorBytes = shallow.candidateFloorBytes
        self.visitedItemCount = shallow.visitedItemCount
        self.discoveredAllocatedBytes = shallow.discoveredAllocatedBytes
        self.inaccessibleItemCount = shallow.inaccessibleItemCount
        self.skippedSymbolicLinkCount = shallow.skippedSymbolicLinkCount
        self.jobs = shallow.jobs
        self.jobBytes = Array(repeating: 0, count: shallow.jobs.count)
        self.hardlinkOccurrences = []
        self.nodes = shallow.nodes
        self.shallowHardlinkIdentities = shallow.shallowHardlinkIdentities
        self.lastProgressEmittedAt = shallow.lastProgressEmittedAt
        self.lastPreviewEmittedAt = shallow.lastPreviewEmittedAt
        self.options = options
        self.emit = emit
    }

    func takeJob() -> (index: Int, job: SubtreeJob)? {
        lock.lock()
        defer { lock.unlock() }
        guard nextJobIndex < jobs.count else { return nil }
        let index = nextJobIndex
        nextJobIndex += 1
        return (index, jobs[index])
    }

    func currentCandidateFloor() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return candidateFloorBytes
    }

    /// Hand accumulated per-item counters to the shared state and emit a
    /// throttled progress event. Called every `progressEveryItemCount` items,
    /// not per item — the difference is a measured third of the fan-out win.
    func flushProgress(from result: inout SubtreeWalkResult, currentURL: URL) {
        let deltaItems = result.visitedItems - result.flushedItems
        let deltaBytes = result.bytes - result.flushedBytes
        result.flushedItems = result.visitedItems
        result.flushedBytes = result.bytes

        lock.lock()
        visitedItemCount += deltaItems
        discoveredAllocatedBytes = addingWithoutOverflow(discoveredAllocatedBytes, deltaBytes)
        let now = Date()
        let progressIsDue = now.timeIntervalSince(lastProgressEmittedAt) >= 0.1
        if progressIsDue {
            lastProgressEmittedAt = now
        }
        let snapshot = progressSnapshot(currentPath: currentURL.path)
        lock.unlock()
        if progressIsDue {
            emit(.progress(snapshot))
        }
    }

    func mergeJob(index: Int, result: SubtreeWalkResult) {
        lock.lock()
        visitedItemCount += result.visitedItems - result.flushedItems
        discoveredAllocatedBytes = addingWithoutOverflow(
            discoveredAllocatedBytes,
            result.bytes - result.flushedBytes
        )
        skippedSymbolicLinkCount += result.symlinks
        inaccessibleItemCount += result.errors
        jobBytes[index] = result.subtreeBytes
        hardlinkOccurrences.append(contentsOf: result.hardlinks)
        for entry in result.candidates.storage where entry.allocatedSize >= candidateFloorBytes {
            candidates.insert(entry)
            candidateFloorBytes = max(candidateFloorBytes, candidates.smallestRetainedSize)
        }
        let now = Date()
        let progressIsDue = now.timeIntervalSince(lastProgressEmittedAt) >= 0.1
        let previewIsDue = now.timeIntervalSince(lastPreviewEmittedAt) >= 0.5
        if progressIsDue { lastProgressEmittedAt = now }
        if previewIsDue { lastPreviewEmittedAt = now }
        let snapshot = progressIsDue ? progressSnapshot(currentPath: jobs[index].url.path) : nil
        let preview = previewIsDue ? candidates.largest(options.previewResultCount) : nil
        lock.unlock()

        if let snapshot {
            emit(.progress(snapshot))
        }
        if let preview {
            emit(.preview(preview))
        }
    }

    private func progressSnapshot(currentPath: String) -> ScanProgress {
        ScanProgress(
            visitedItemCount: visitedItemCount,
            discoveredAllocatedBytes: discoveredAllocatedBytes,
            inaccessibleItemCount: inaccessibleItemCount,
            skippedSymbolicLinkCount: skippedSymbolicLinkCount,
            currentPath: currentPath
        )
    }

    struct Resolved {
        let entries: [DiskEntry]
        let rootAllocatedBytes: Int64
        let visitedItemCount: Int
        let discoveredAllocatedBytes: Int64
        let inaccessibleItemCount: Int
        let skippedSymbolicLinkCount: Int
    }

    /// Single-threaded finish, after all workers have drained: settle hardlink
    /// winners deterministically, aggregate subtree totals up the shallow
    /// scaffold, and retain the shallow directories whose sizes are only now
    /// known.
    func resolve(previewLimit: Int) -> Resolved {
        // Multi-link files counted by more than one job: traversal order picks
        // the winner (shallow phase first, then job order, then in-job order),
        // so repeated scans agree no matter how the jobs interleaved.
        var losers: Set<String> = []
        var byIdentity: [FileIdentity: [HardlinkOccurrence]] = [:]
        for occurrence in hardlinkOccurrences {
            byIdentity[occurrence.identity, default: []].append(occurrence)
        }
        for (identity, occurrences) in byIdentity {
            let shallowWon = shallowHardlinkIdentities.contains(identity)
            let ordered = occurrences.sorted {
                ($0.jobIndex, $0.sequence) < ($1.jobIndex, $1.sequence)
            }
            for (position, occurrence) in ordered.enumerated() {
                guard shallowWon || position > 0 else { continue }
                discoveredAllocatedBytes -= occurrence.size
                jobBytes[occurrence.jobIndex] -= occurrence.size
                losers.insert(occurrence.path)
            }
        }

        // Attach every job's total to its parent shallow node, then aggregate
        // child nodes into parents (children always have higher indices).
        for (index, job) in jobs.enumerated() {
            nodes[job.parentNodeIndex].directBytes = addingWithoutOverflow(
                nodes[job.parentNodeIndex].directBytes,
                jobBytes[index]
            )
            retainResolved(
                url: job.url,
                allocatedSize: jobBytes[index],
                kind: .folder,
                modifiedAt: job.modifiedAt,
                isHidden: job.isHidden
            )
        }
        for index in stride(from: nodes.count - 1, through: 1, by: -1) {
            let parent = nodes[index].parentIndex
            nodes[parent].directBytes = addingWithoutOverflow(
                nodes[parent].directBytes,
                nodes[index].directBytes
            )
            retainResolved(
                url: nodes[index].url,
                allocatedSize: nodes[index].directBytes,
                kind: .folder,
                modifiedAt: nodes[index].modifiedAt,
                isHidden: nodes[index].isHidden
            )
        }

        // A losing link may have been retained as a candidate before the
        // resolution knew it was a duplicate; it is filtered here rather than
        // removed from the heap (heaps do not support removal, and losers are
        // rare enough that the result staying `capacity - dropped` entries
        // deep is acceptable).
        let entries = candidates.largest(previewLimit).filter { !losers.contains($0.id) }
        return Resolved(
            entries: entries,
            rootAllocatedBytes: nodes[0].directBytes,
            visitedItemCount: visitedItemCount,
            discoveredAllocatedBytes: discoveredAllocatedBytes,
            inaccessibleItemCount: inaccessibleItemCount,
            skippedSymbolicLinkCount: skippedSymbolicLinkCount
        )
    }

    private func retainResolved(
        url: URL,
        allocatedSize: Int64,
        kind: DiskItemKind,
        modifiedAt: Date?,
        isHidden: Bool
    ) {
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
}
