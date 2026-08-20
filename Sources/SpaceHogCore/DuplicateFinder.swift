import CryptoKit
import Darwin
import Foundation

/// One set of on-disk files whose content is byte-for-byte identical.
public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    /// Stable across re-runs on unchanged data: the lowercase hex of the full
    /// content hash.
    public let id: String
    /// Size of one copy in bytes.
    public let fileSize: Int64
    /// All distinct on-disk copies, ≥2, sorted by path. Hardlinks to one inode
    /// are ONE copy (represented by the first-sorted path), never duplicates.
    public let entries: [DiskEntry]

    /// Upper bound on allocated bytes reclaimable by keeping the least-
    /// allocated copy. Allocation, rather than logical length, keeps sparse
    /// and compressed files from claiming terabytes they do not occupy.
    /// APFS clones may still share extents, so the UI deliberately says
    /// "up to" rather than promising this amount.
    public var wastedBytes: Int64 {
        guard let leastAllocated = entries.map(\.allocatedSize).min() else { return 0 }
        return max(0, entries.reduce(into: Int64(0)) { $0 += $1.allocatedSize } - leastAllocated)
    }

    public init(id: String, fileSize: Int64, entries: [DiskEntry]) {
        self.id = id
        self.fileSize = fileSize
        self.entries = entries
    }
}

public struct DuplicateScanProgress: Hashable, Sendable {
    public let comparedBytes: Int64
    /// Upper bound: bytes that may need hashing. The prefix stage usually
    /// disambiguates, so `comparedBytes` routinely finishes well below this.
    public let totalBytes: Int64

    public init(comparedBytes: Int64, totalBytes: Int64) {
        self.comparedBytes = comparedBytes
        self.totalBytes = totalBytes
    }
}

/// Content-identical duplicate detection over the entries a scan retained.
///
/// The scope is deliberately "retained entries" — the top-N large files the
/// scanner kept — and never the whole tree. Hashing every file on a disk turns
/// a seconds-long analyzer into an hours-long one, and the retained entries
/// are exactly where the bytes worth reclaiming live; a duplicate below the
/// scanner's candidate floor could not free meaningful space anyway.
///
/// Within that scope the cost funnel keeps typical runs near zero I/O: files
/// with a unique size are dismissed without opening them, a 64 KiB prefix hash
/// dismisses same-size-different-content files after one small read, and the
/// full streaming hash — the only expensive stage — runs solely for files that
/// are still tied on both size and prefix, which on real disks is almost
/// always an actual duplicate set.
///
/// One honesty caveat: two APFS clones (Finder "Duplicate", `cp -c`) are
/// byte-identical yet share their extents, so deleting one frees almost
/// nothing. Detecting clone-sharing needs per-extent fcntl spelunking; instead
/// `wastedBytes` documents the assumption and UI copy should hedge ("up to").
public enum DuplicateFinder {
    /// First-stage hash length. 64 KiB is past every container format's header
    /// noise (media files with identical metadata blocks diverge within the
    /// first frames) while still costing a single read per candidate.
    private static let prefixHashLength = 64 * 1_024
    /// Full-hash streaming chunk. 1 MiB keeps peak memory flat for
    /// tens-of-GB files while staying large enough that syscall overhead
    /// disappears into hash time.
    private static let fullHashChunkLength = 1_024 * 1_024
    /// Minimum bytes hashed between progress callbacks, so a fast SSD cannot
    /// flood the main actor with updates.
    private static let progressByteInterval: Int64 = 32 * 1_024 * 1_024

    /// Finds groups of files with byte-identical content among `entries`
    /// (non-file entries are ignored). Strategy: group by fileSize (singleton
    /// sizes exit free) → collapse hardlinks via fileIdentity (nil identity ⇒
    /// treat path as unique identity) → hash the first 64 KiB (SHA-256) →
    /// groups still tied get a full streaming SHA-256 (1 MiB chunks inside
    /// autoreleasepool). A file that fails to open, or whose size changed
    /// since the scan, silently leaves the pool — stale results must not
    /// invent duplicates. Cooperatively cancellable via Task cancellation
    /// (throws CancellationError). `progress` is called from the working
    /// thread at most ~every 32 MiB hashed.
    /// Runs the hashing off the calling thread; safe to call from the main actor.
    public static func findDuplicates(
        in entries: [DiskEntry],
        progress: @escaping @Sendable (DuplicateScanProgress) -> Void
    ) async throws -> [DuplicateGroup] {
        // A detached task does not inherit the caller's cancellation, so the
        // handler forwards it explicitly — otherwise cancelling the UI-side
        // task would leave a worker grinding through gigabytes of hashing.
        let worker = Task.detached(priority: .userInitiated) {
            try findDuplicatesSync(in: entries, progress: progress)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func findDuplicatesSync(
        in entries: [DiskEntry],
        progress: @escaping @Sendable (DuplicateScanProgress) -> Void
    ) throws -> [DuplicateGroup] {
        try Task.checkCancellation()

        // Stage 1: group by current on-disk size. The size comes from a fresh
        // lstat rather than the entry's recorded allocatedSize: allocation is
        // block-rounded (and shrunk by transparent compression), so two
        // byte-identical files can disagree on allocated bytes while agreeing
        // — necessarily — on logical size. The fresh stat doubles as the
        // staleness check: a file that vanished or stopped being a regular
        // file since the scan silently leaves the pool here.
        var entriesBySize: [Int64: [DiskEntry]] = [:]
        for entry in entries where entry.kind == .file {
            try Task.checkCancellation()
            guard let size = currentFileSize(of: entry) else { continue }
            entriesBySize[size, default: []].append(entry)
        }

        // Stage 2: collapse hardlinks. Links to one inode are the same bytes
        // once on disk — "deduplicating" them would delete the user's only
        // copy — so each identity keeps a single representative, the
        // first-sorted path. A nil identity means the path is all we can
        // trust, which also folds accidental repeats of one entry.
        var pools: [(size: Int64, files: [DiskEntry])] = []
        for (size, group) in entriesBySize where group.count >= 2 {
            var representativeByIdentity: [IdentityKey: DiskEntry] = [:]
            for entry in group {
                let key = identityKey(for: entry)
                if let existing = representativeByIdentity[key] {
                    if entry.url.path < existing.url.path {
                        representativeByIdentity[key] = entry
                    }
                } else {
                    representativeByIdentity[key] = entry
                }
            }
            guard representativeByIdentity.count >= 2 else { continue }
            pools.append((size: size, files: Array(representativeByIdentity.values)))
        }

        var totalBytes: Int64 = 0
        for pool in pools {
            let prefixCost = min(pool.size, Int64(prefixHashLength))
            let fullCost = pool.size > Int64(prefixHashLength) ? pool.size : 0
            totalBytes += (prefixCost + fullCost) * Int64(pool.files.count)
        }
        var reporter = ProgressReporter(totalBytes: totalBytes, report: progress)

        var groups: [DuplicateGroup] = []
        for pool in pools {
            try Task.checkCancellation()

            // Stage 3: prefix hash. One cheap read separates same-size files
            // that differ early — the common case for logs, databases, and
            // anything with a growing tail.
            var entriesByPrefixDigest: [String: [DiskEntry]] = [:]
            for entry in pool.files {
                guard let digest = try hashPrefix(
                    of: entry,
                    expectedSize: pool.size,
                    reporter: &reporter
                ) else { continue }
                entriesByPrefixDigest[digest, default: []].append(entry)
            }

            for (prefixDigest, tied) in entriesByPrefixDigest where tied.count >= 2 {
                // A file that fits inside the prefix was hashed in full
                // already — the prefix digest IS the content digest, so the
                // streaming stage (and a second read of the same bytes) is
                // skipped.
                if pool.size <= Int64(prefixHashLength) {
                    groups.append(makeGroup(id: prefixDigest, fileSize: pool.size, entries: tied))
                    continue
                }

                // Stage 4: full streaming hash, only for size+prefix ties.
                var entriesByFullDigest: [String: [DiskEntry]] = [:]
                for entry in tied {
                    guard let digest = try hashFull(
                        of: entry,
                        expectedSize: pool.size,
                        reporter: &reporter
                    ) else { continue }
                    entriesByFullDigest[digest, default: []].append(entry)
                }
                for (fullDigest, copies) in entriesByFullDigest where copies.count >= 2 {
                    groups.append(makeGroup(id: fullDigest, fileSize: pool.size, entries: copies))
                }
            }
        }

        reporter.reportFinal()

        groups.sort {
            if $0.wastedBytes != $1.wastedBytes {
                return $0.wastedBytes > $1.wastedBytes
            }
            return $0.id < $1.id
        }
        return groups
    }

    // MARK: - Hashing

    /// SHA-256 of the first `prefixHashLength` bytes (or the whole file when
    /// smaller). Returns nil — silently dropping the file from the pool —
    /// when the file cannot be opened or is no longer the size it was grouped
    /// under, because a changed file must not be matched on stale bytes.
    private static func hashPrefix(
        of entry: DiskEntry,
        expectedSize: Int64,
        reporter: inout ProgressReporter
    ) throws -> String? {
        try Task.checkCancellation()
        guard let handle = verifiedHandle(for: entry, expectedSize: expectedSize) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var remaining = Int(min(expectedSize, Int64(prefixHashLength)))
        while remaining > 0 {
            try Task.checkCancellation()
            let bytesRead = autoreleasepool { () -> Int in
                guard let chunk = try? handle.read(upToCount: remaining), !chunk.isEmpty else {
                    return 0
                }
                chunk.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                return chunk.count
            }
            // Short read: the file shrank between the size check and here.
            guard bytesRead > 0 else { return nil }
            remaining -= bytesRead
            reporter.add(Int64(bytesRead))
        }
        return hexString(hasher.finalize())
    }

    /// SHA-256 of the whole file, streamed in `fullHashChunkLength` chunks.
    /// Each chunk is read and hashed inside an autoreleasepool: FileHandle
    /// reads come back as autoreleased NSData, and without a per-chunk drain a
    /// multi-GB file would pin its entire contents in the pool until the run
    /// ends. Returns nil when the byte count read disagrees with the size the
    /// file was grouped under — a file mutating mid-hash must leave the pool,
    /// not land in a group on a half-old digest.
    private static func hashFull(
        of entry: DiskEntry,
        expectedSize: Int64,
        reporter: inout ProgressReporter
    ) throws -> String? {
        try Task.checkCancellation()
        guard let handle = verifiedHandle(for: entry, expectedSize: expectedSize) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var hashedBytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            let bytesRead = autoreleasepool { () -> Int in
                guard let chunk = try? handle.read(upToCount: fullHashChunkLength),
                      !chunk.isEmpty else {
                    return 0
                }
                chunk.withUnsafeBytes { hasher.update(bufferPointer: $0) }
                return chunk.count
            }
            guard bytesRead > 0 else { break }
            hashedBytes += Int64(bytesRead)
            reporter.add(Int64(bytesRead))
        }
        guard hashedBytes == expectedSize else { return nil }
        return hexString(hasher.finalize())
    }

    // MARK: - Helpers

    private enum IdentityKey: Hashable {
        case identity(FileIdentity)
        case path(String)
    }

    private static func identityKey(for entry: DiskEntry) -> IdentityKey {
        if let identity = entry.fileIdentity {
            return .identity(identity)
        }
        return .path(entry.url.path)
    }

    private static func makeGroup(
        id: String,
        fileSize: Int64,
        entries: [DiskEntry]
    ) -> DuplicateGroup {
        DuplicateGroup(
            id: id,
            fileSize: fileSize,
            entries: entries.sorted { $0.url.path < $1.url.path }
        )
    }

    /// Logical size via lstat, nil unless the path is (still) a regular file.
    /// lstat, not stat: an entry whose path has been replaced by a symlink
    /// since the scan points at bytes the scan never saw, so it must drop out
    /// rather than resolve.
    private static func currentFileSize(of entry: DiskEntry) -> Int64? {
        guard let expectedIdentity = entry.fileIdentity else { return nil }
        var information = stat()
        let result: Int32 = entry.url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return lstat(path, &information)
        }
        guard result == 0,
              information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              identity(from: information) == expectedIdentity else {
            return nil
        }
        return Int64(information.st_size)
    }

    /// Opens without following a final symlink, then binds every read to the
    /// device/inode recorded by the scan. The path may change after `open`, but
    /// the descriptor cannot be redirected to protected bytes outside the
    /// scan root.
    private static func verifiedHandle(
        for entry: DiskEntry,
        expectedSize: Int64
    ) -> FileHandle? {
        guard let expectedIdentity = entry.fileIdentity else { return nil }
        let descriptor: Int32 = entry.url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return nil }

        var information = stat()
        guard fstat(descriptor, &information) == 0,
              information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              Int64(information.st_size) == expectedSize,
              identity(from: information) == expectedIdentity else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func identity(from information: stat) -> FileIdentity {
        FileIdentity(
            deviceID: UInt64(bitPattern: Int64(information.st_dev)),
            inode: UInt64(information.st_ino)
        )
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Byte-count based throttle. Wall-clock throttles (as the scanner uses)
    /// need a Date per call; here every call site already knows how many bytes
    /// it just hashed, and 32 MiB of SHA-256 takes long enough that the byte
    /// gate alone keeps the callback rate humane.
    private struct ProgressReporter {
        let totalBytes: Int64
        let report: @Sendable (DuplicateScanProgress) -> Void
        private var comparedBytes: Int64 = 0
        private var bytesSinceLastReport: Int64 = 0

        init(totalBytes: Int64, report: @escaping @Sendable (DuplicateScanProgress) -> Void) {
            self.totalBytes = totalBytes
            self.report = report
        }

        mutating func add(_ bytes: Int64) {
            comparedBytes += bytes
            bytesSinceLastReport += bytes
            guard bytesSinceLastReport >= DuplicateFinder.progressByteInterval else { return }
            bytesSinceLastReport = 0
            report(DuplicateScanProgress(comparedBytes: comparedBytes, totalBytes: totalBytes))
        }

        /// One terminal report so a progress bar can land on its final value;
        /// skipped when nothing needed hashing so trivial runs stay silent.
        func reportFinal() {
            guard totalBytes > 0 else { return }
            report(DuplicateScanProgress(comparedBytes: comparedBytes, totalBytes: totalBytes))
        }
    }
}
