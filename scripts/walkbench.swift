// Microbenchmark for the concurrency question in DECISIONS.md (2026-08-18,
// "Concurrent subtree walking"): does fanning subtree walks out at depth 2
// beat one sequential FileManager.enumerator pass, once cache warmth is
// controlled for?
//
// The walk mirrors what the original microbenchmark measured — directory
// listing plus summing totalFileAllocatedSize — and deliberately nothing the
// real scanner adds on top (no candidate heap, no emit throttle, no hardlink
// dedup). Both arms do identical per-item work; the fan-out is the single
// variable.
//
// Modes:
//   walkbench gen <root> [topDirs] [subDirs] [baseFilesPerSubtree]
//       Create a deterministic synthetic tree: <topDirs> directories at depth
//       1, each with <subDirs> subtrees at depth 2, each subtree holding a
//       4-ary directory tree with a seeded-random file population (subtree
//       sizes vary 0.25x-4x so the fan-out sees realistic imbalance).
//   walkbench walk-seq <root>
//       One enumerator over the whole tree.
//   walkbench walk-fan <root> [depth] [workers]
//       Enumerate inline down to <depth> (default 2), then walk each
//       depth-<depth> directory with its own FileManager and enumerator on a
//       pool of <workers> threads (default: active core count). Per-worker
//       totals merge under a lock once per completed subtree.
//   walkbench walk-fan-shared <root> [depth] [workers]
//       Same fan-out, but every worker updates one lock-protected shared
//       counter pair per item and runs the emit-throttle clock check every
//       50th item — the sharing pattern the reverted integrated scanner is
//       suspected of. The delta against walk-fan is the price of per-item
//       shared state.
//
// Each mode prints a single JSON line on stdout. Run protocol (cold cache,
// randomized arm order, 3 reps) lives in scripts/walkbench.sh.

import Foundation

let resourceKeys: Set<URLResourceKey> = [
    .isDirectoryKey,
    .isRegularFileKey,
    .isSymbolicLinkKey,
    .totalFileAllocatedSizeKey,
    .fileAllocatedSizeKey,
    .fileSizeKey
]
let prefetchedKeys = Array(resourceKeys)

struct Totals {
    var items = 0
    var bytes: Int64 = 0
    var errors = 0
    var symlinks = 0

    mutating func add(_ other: Totals) {
        items += other.items
        bytes += other.bytes
        errors += other.errors
        symlinks += other.symlinks
    }
}

final class ErrorCounter {
    var count = 0
}

/// Walk one subtree to the bottom with a private FileManager and enumerator,
/// touching no shared state. Identical per-item work to the sequential arm.
func deepWalk(_ root: URL) -> Totals {
    var totals = Totals()
    let fileManager = FileManager()
    let errors = ErrorCounter()
    guard let enumerator = fileManager.enumerator(
        at: root,
        includingPropertiesForKeys: prefetchedKeys,
        options: [],
        errorHandler: { _, _ in
            errors.count += 1
            return true
        }
    ) else {
        totals.errors = 1
        return totals
    }
    while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
        autoreleasepool {
            totals.items += 1
            guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                errors.count += 1
                return
            }
            if values.isSymbolicLink == true {
                totals.symlinks += 1
                return
            }
            if values.isDirectory == true { return }
            guard values.isRegularFile != false else { return }
            totals.bytes += Int64(
                values.totalFileAllocatedSize
                    ?? values.fileAllocatedSize
                    ?? values.fileSize
                    ?? 0
            )
        }
    }
    totals.errors += errors.count
    return totals
}

/// Shared work queue: workers pull subtree indices and merge their private
/// totals once per completed subtree — the merge pattern the integrated
/// prototype would use.
final class SubtreePool: @unchecked Sendable {
    private let lock = NSLock()
    private var nextIndex = 0
    private(set) var merged = Totals()
    let subtrees: [URL]

    init(_ subtrees: [URL]) {
        self.subtrees = subtrees
    }

    func take() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard nextIndex < subtrees.count else { return nil }
        let url = subtrees[nextIndex]
        nextIndex += 1
        return url
    }

    func merge(_ totals: Totals) {
        lock.lock()
        merged.add(totals)
        lock.unlock()
    }
}

/// Shared per-item state emulating the reverted integration's suspected
/// serialization: visited/byte counters and the emit-throttle clock all live
/// behind one lock that every worker takes for every item.
final class SharedVisitState: @unchecked Sendable {
    let lock = NSLock()
    var totals = Totals()
    var lastEmittedAt = Date.distantPast

    func recordItem(bytes: Int64, isSymlink: Bool, isError: Bool) {
        lock.lock()
        totals.items += 1
        totals.bytes += bytes
        if isSymlink { totals.symlinks += 1 }
        if isError { totals.errors += 1 }
        if totals.items.isMultiple(of: 50) {
            let now = Date()
            if now.timeIntervalSince(lastEmittedAt) >= 0.1 {
                lastEmittedAt = now
            }
        }
        lock.unlock()
    }
}

/// deepWalk, but accumulating into the shared per-item state instead of
/// worker-local totals. Identical filesystem work.
func deepWalkShared(_ root: URL, shared: SharedVisitState) {
    let fileManager = FileManager()
    guard let enumerator = fileManager.enumerator(
        at: root,
        includingPropertiesForKeys: prefetchedKeys,
        options: [],
        errorHandler: { _, _ in
            shared.recordItem(bytes: 0, isSymlink: false, isError: true)
            return true
        }
    ) else {
        shared.recordItem(bytes: 0, isSymlink: false, isError: true)
        return
    }
    while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
        autoreleasepool {
            guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                shared.recordItem(bytes: 0, isSymlink: false, isError: true)
                return
            }
            if values.isSymbolicLink == true {
                shared.recordItem(bytes: 0, isSymlink: true, isError: false)
                return
            }
            if values.isDirectory == true || values.isRegularFile == false {
                shared.recordItem(bytes: 0, isSymlink: false, isError: false)
                return
            }
            shared.recordItem(
                bytes: Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.fileSize
                        ?? 0
                ),
                isSymlink: false,
                isError: false
            )
        }
    }
}

func fanWalk(_ root: URL, depth: Int, workers: Int) -> (totals: Totals, subtreeCount: Int) {
    var totals = Totals()
    var subtrees: [URL] = []
    let fileManager = FileManager()
    let errors = ErrorCounter()
    guard let enumerator = fileManager.enumerator(
        at: root,
        includingPropertiesForKeys: prefetchedKeys,
        options: [],
        errorHandler: { _, _ in
            errors.count += 1
            return true
        }
    ) else {
        totals.errors = 1
        return (totals, 0)
    }
    while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
        autoreleasepool {
            totals.items += 1
            guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                errors.count += 1
                return
            }
            if values.isSymbolicLink == true {
                totals.symlinks += 1
                return
            }
            if values.isDirectory == true {
                if enumerator.level >= depth {
                    enumerator.skipDescendants()
                    subtrees.append(url)
                }
                return
            }
            guard values.isRegularFile != false else { return }
            totals.bytes += Int64(
                values.totalFileAllocatedSize
                    ?? values.fileAllocatedSize
                    ?? values.fileSize
                    ?? 0
            )
        }
    }
    totals.errors += errors.count

    let pool = SubtreePool(subtrees)
    let group = DispatchGroup()
    let queue = DispatchQueue.global(qos: .userInitiated)
    for _ in 0..<max(1, workers) {
        queue.async(group: group) {
            while let subtree = pool.take() {
                pool.merge(deepWalk(subtree))
            }
        }
    }
    group.wait()
    totals.add(pool.merged)
    return (totals, subtrees.count)
}

// MARK: - Tree generation

struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E3779B97F4A7C15 &+ 1
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}

let payloadBySizeClass: [Data] = [
    Data(count: 1 << 10),   // 1 KB - 70%
    Data(count: 8 << 10),   // 8 KB - 25%
    Data(count: 32 << 10),  // 32 KB - 4.9%
    Data(count: 512 << 10)  // 512 KB - 0.1%
]

func pickPayload(_ rng: inout SeededGenerator) -> Data {
    let roll = rng.next() % 1000
    if roll < 700 { return payloadBySizeClass[0] }
    if roll < 950 { return payloadBySizeClass[1] }
    if roll < 999 { return payloadBySizeClass[2] }
    return payloadBySizeClass[3]
}

/// Populate one depth-2 subtree: a 4-ary directory tree with files spread
/// round-robin across its directories. Everything derives from the seed, so
/// the tree is identical across regenerations.
func generateSubtree(at subtreeRoot: URL, seed: UInt64, baseFiles: Int) -> (items: Int, bytes: Int64) {
    var rng = SeededGenerator(seed: seed)
    let fileManager = FileManager()
    let scale = [0.25, 0.5, 1.0, 2.0, 4.0][Int(rng.next() % 5)]
    let fileCount = max(1, Int(Double(baseFiles) * scale))
    let dirCount = max(1, fileCount / 25)

    var dirs: [URL] = [subtreeRoot]
    try? fileManager.createDirectory(at: subtreeRoot, withIntermediateDirectories: true)
    for index in 1...dirCount {
        let parent = dirs[(index - 1) / 4]
        let child = parent.appendingPathComponent("d\(index)", isDirectory: true)
        try? fileManager.createDirectory(at: child, withIntermediateDirectories: true)
        dirs.append(child)
    }

    var bytes: Int64 = 0
    for index in 0..<fileCount {
        autoreleasepool {
            let payload = pickPayload(&rng)
            let target = dirs[index % dirs.count].appendingPathComponent("f\(index).bin")
            fileManager.createFile(atPath: target.path, contents: payload)
            bytes += Int64(payload.count)
        }
    }
    // +1 counts the subtree root itself; dirCount counts the dirs inside it.
    return (items: 1 + dirCount + fileCount, bytes: bytes)
}

func generateTree(root: URL, topDirs: Int, subDirs: Int, baseFiles: Int) -> (items: Int, bytes: Int64) {
    let fileManager = FileManager()
    try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    for top in 0..<topDirs {
        try? fileManager.createDirectory(
            at: root.appendingPathComponent("t\(top)", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    var summaries = [(items: Int, bytes: Int64)](repeating: (0, 0), count: topDirs * subDirs)
    summaries.withUnsafeMutableBufferPointer { buffer in
        let base = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: topDirs * subDirs) { index in
            let top = index / subDirs
            let sub = index % subDirs
            let subtreeRoot = root
                .appendingPathComponent("t\(top)", isDirectory: true)
                .appendingPathComponent("s\(sub)", isDirectory: true)
            base[index] = generateSubtree(
                at: subtreeRoot,
                seed: UInt64(index) &+ 0xC0FFEE,
                baseFiles: baseFiles
            )
        }
    }

    var items = topDirs // the t<N> directories
    var bytes: Int64 = 0
    for summary in summaries {
        items += summary.items
        bytes += summary.bytes
    }
    return (items, bytes)
}

// MARK: - Entry point

func jsonLine(_ fields: [(String, String)]) -> String {
    "{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
}

func quoted(_ value: String) -> String {
    "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("""
    usage: walkbench gen <root> [topDirs] [subDirs] [baseFilesPerSubtree]
           walkbench walk-seq <root>
           walkbench walk-fan <root> [depth] [workers]\n
    """.utf8))
    exit(2)
}

let mode = arguments[1]
let root = URL(fileURLWithPath: arguments[2])
let clock = DispatchTime.now()

func elapsedSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - clock.uptimeNanoseconds) / 1_000_000_000
}

switch mode {
case "gen":
    let topDirs = arguments.count > 3 ? Int(arguments[3]) ?? 24 : 24
    let subDirs = arguments.count > 4 ? Int(arguments[4]) ?? 24 : 24
    let baseFiles = arguments.count > 5 ? Int(arguments[5]) ?? 700 : 700
    let result = generateTree(root: root, topDirs: topDirs, subDirs: subDirs, baseFiles: baseFiles)
    print(jsonLine([
        ("mode", quoted("gen")),
        ("root", quoted(root.path)),
        ("topDirs", "\(topDirs)"),
        ("subDirs", "\(subDirs)"),
        ("items", "\(result.items)"),
        ("logicalBytes", "\(result.bytes)"),
        ("seconds", String(format: "%.3f", elapsedSeconds()))
    ]))

case "walk-seq":
    let totals = deepWalk(root)
    let seconds = elapsedSeconds()
    print(jsonLine([
        ("mode", quoted("seq")),
        ("root", quoted(root.path)),
        ("items", "\(totals.items)"),
        ("bytes", "\(totals.bytes)"),
        ("errors", "\(totals.errors)"),
        ("symlinks", "\(totals.symlinks)"),
        ("seconds", String(format: "%.3f", seconds)),
        ("itemsPerSec", String(format: "%.0f", Double(totals.items) / max(seconds, 0.001)))
    ]))

case "walk-fan":
    let depth = arguments.count > 3 ? Int(arguments[3]) ?? 2 : 2
    let workers = arguments.count > 4
        ? Int(arguments[4]) ?? ProcessInfo.processInfo.activeProcessorCount
        : ProcessInfo.processInfo.activeProcessorCount
    let result = fanWalk(root, depth: depth, workers: workers)
    let seconds = elapsedSeconds()
    print(jsonLine([
        ("mode", quoted("fan")),
        ("root", quoted(root.path)),
        ("depth", "\(depth)"),
        ("workers", "\(workers)"),
        ("subtrees", "\(result.subtreeCount)"),
        ("items", "\(result.totals.items)"),
        ("bytes", "\(result.totals.bytes)"),
        ("errors", "\(result.totals.errors)"),
        ("symlinks", "\(result.totals.symlinks)"),
        ("seconds", String(format: "%.3f", seconds)),
        ("itemsPerSec", String(format: "%.0f", Double(result.totals.items) / max(seconds, 0.001)))
    ]))

case "walk-fan-shared":
    let depth = arguments.count > 3 ? Int(arguments[3]) ?? 2 : 2
    let workers = arguments.count > 4
        ? Int(arguments[4]) ?? ProcessInfo.processInfo.activeProcessorCount
        : ProcessInfo.processInfo.activeProcessorCount
    let shared = SharedVisitState()
    var shallow = Totals()
    var subtrees: [URL] = []
    let fileManager = FileManager()
    let shallowErrors = ErrorCounter()
    if let enumerator = fileManager.enumerator(
        at: root,
        includingPropertiesForKeys: prefetchedKeys,
        options: [],
        errorHandler: { _, _ in
            shallowErrors.count += 1
            return true
        }
    ) {
        while let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) {
            autoreleasepool {
                shallow.items += 1
                guard let values = try? url.resourceValues(forKeys: resourceKeys) else {
                    shallowErrors.count += 1
                    return
                }
                if values.isSymbolicLink == true {
                    shallow.symlinks += 1
                    return
                }
                if values.isDirectory == true {
                    if enumerator.level >= depth {
                        enumerator.skipDescendants()
                        subtrees.append(url)
                    }
                    return
                }
                guard values.isRegularFile != false else { return }
                shallow.bytes += Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.fileSize
                        ?? 0
                )
            }
        }
    }
    shallow.errors += shallowErrors.count

    let pool = SubtreePool(subtrees)
    let group = DispatchGroup()
    let queue = DispatchQueue.global(qos: .userInitiated)
    for _ in 0..<max(1, workers) {
        queue.async(group: group) {
            while let subtree = pool.take() {
                deepWalkShared(subtree, shared: shared)
            }
        }
    }
    group.wait()
    var totals = shallow
    totals.add(shared.totals)
    let seconds = elapsedSeconds()
    print(jsonLine([
        ("mode", quoted("fan-shared")),
        ("root", quoted(root.path)),
        ("depth", "\(depth)"),
        ("workers", "\(workers)"),
        ("subtrees", "\(subtrees.count)"),
        ("items", "\(totals.items)"),
        ("bytes", "\(totals.bytes)"),
        ("errors", "\(totals.errors)"),
        ("symlinks", "\(totals.symlinks)"),
        ("seconds", String(format: "%.3f", seconds)),
        ("itemsPerSec", String(format: "%.0f", Double(totals.items) / max(seconds, 0.001)))
    ]))

default:
    FileHandle.standardError.write(Data("unknown mode: \(mode)\n".utf8))
    exit(2)
}
