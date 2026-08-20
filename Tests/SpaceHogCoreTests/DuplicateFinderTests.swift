import CryptoKit
import Foundation
import XCTest
@testable import SpaceHogCore

final class DuplicateFinderTests: XCTestCase {
    func testIdenticalPairIsGroupedWithStableIdentifier() async throws {
        try await withTemporaryDirectory { root in
            // 100 KiB > the 64 KiB prefix, so this pair exercises the full
            // streaming-hash stage, not just the prefix shortcut.
            let payload = makePayload(count: 100 * 1_024, seed: 7)
            let first = root.appendingPathComponent("copy-a.bin")
            let second = root.appendingPathComponent("copy-b.bin")
            let unrelated = root.appendingPathComponent("other.bin")
            try payload.write(to: first)
            try payload.write(to: second)
            try Data(repeating: 0x55, count: 40 * 1_024).write(to: unrelated)

            var entries = try [first, second, unrelated].map(entry(for:))
            // Non-file entries must be ignored, not hashed.
            entries.append(
                DiskEntry(
                    url: root,
                    allocatedSize: 1,
                    kind: .folder,
                    modifiedAt: nil,
                    isHidden: false,
                    fileIdentity: FileTreeSafety.identity(at: root)
                )
            )

            let log = ProgressLog()
            let firstRun = try await DuplicateFinder.findDuplicates(in: entries) { log.append($0) }
            let secondRun = try await DuplicateFinder.findDuplicates(in: entries) { _ in }

            XCTAssertEqual(firstRun.count, 1)
            let group = try XCTUnwrap(firstRun.first)
            XCTAssertEqual(group.id, sha256Hex(of: payload))
            XCTAssertEqual(group.fileSize, Int64(payload.count))
            XCTAssertEqual(
                group.wastedBytes,
                group.entries.reduce(into: Int64(0)) { $0 += $1.allocatedSize }
                    - group.entries.map(\.allocatedSize).min()!
            )
            XCTAssertEqual(group.entries.map(\.name), ["copy-a.bin", "copy-b.bin"])
            // Same bytes on disk ⇒ same groups and the same id on a re-run.
            XCTAssertEqual(firstRun, secondRun)

            // Everything that tied got fully hashed, so the terminal progress
            // report must have reached its own upper bound.
            let finalProgress = try XCTUnwrap(log.all.last)
            XCTAssertGreaterThan(finalProgress.totalBytes, 0)
            XCTAssertEqual(finalProgress.comparedBytes, finalProgress.totalBytes)
        }
    }

    func testThreeWayGroupCollectsAllCopies() async throws {
        try await withTemporaryDirectory { root in
            let payload = makePayload(count: 8 * 1_024, seed: 21)
            let nested = root.appendingPathComponent("nested", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let first = root.appendingPathComponent("copy-1.bin")
            let second = nested.appendingPathComponent("copy-2.bin")
            let third = root.appendingPathComponent("copy-3.bin")
            for url in [first, second, third] {
                try payload.write(to: url)
            }

            let groups = try await DuplicateFinder.findDuplicates(
                in: try [first, second, third].map(entry(for:))
            ) { _ in }

            XCTAssertEqual(groups.count, 1)
            let group = try XCTUnwrap(groups.first)
            XCTAssertEqual(group.id, sha256Hex(of: payload))
            XCTAssertEqual(group.wastedBytes, 2 * Int64(payload.count))
            // Sorted by full path: both root-level copies precede nested/.
            XCTAssertEqual(group.entries.map(\.name), ["copy-1.bin", "copy-3.bin", "copy-2.bin"])
        }
    }

    func testSharedPrefixAloneDoesNotMakeADuplicate() async throws {
        try await withTemporaryDirectory { root in
            // Same size, identical first 64 KiB (identical first 1 MiB, even),
            // then one byte flipped at the 1 MiB mark: the prefix stage ties,
            // and only the full streaming hash can tell them apart.
            let size = 1_048_576 + 4_096
            let original = makePayload(count: size, seed: 3)
            var mutated = original
            mutated[1_048_576] ^= 0xFF
            let first = root.appendingPathComponent("prefix-twin-a.bin")
            let second = root.appendingPathComponent("prefix-twin-b.bin")
            try original.write(to: first)
            try mutated.write(to: second)

            let groups = try await DuplicateFinder.findDuplicates(
                in: try [first, second].map(entry(for:))
            ) { _ in }

            XCTAssertEqual(groups, [])
        }
    }

    func testHardlinkedPairIsNotReported() async throws {
        try await withTemporaryDirectory { root in
            let original = root.appendingPathComponent("payload.bin")
            let link = root.appendingPathComponent("payload-link.bin")
            try makePayload(count: 32 * 1_024, seed: 9).write(to: original)
            try FileManager.default.linkItem(at: original, to: link)

            let groups = try await DuplicateFinder.findDuplicates(
                in: try [original, link].map(entry(for:))
            ) { _ in }

            // Two names, one inode, one set of bytes: nothing to reclaim.
            XCTAssertEqual(groups, [])
        }
    }

    func testHardlinkPairPlusRealCopyGroupsRepresentativeAndCopy() async throws {
        try await withTemporaryDirectory { root in
            let payload = makePayload(count: 48 * 1_024, seed: 5)
            let linkedFirst = root.appendingPathComponent("linked-a.bin")
            let linkedSecond = root.appendingPathComponent("linked-b.bin")
            let separateCopy = root.appendingPathComponent("separate.bin")
            try payload.write(to: linkedFirst)
            try FileManager.default.linkItem(at: linkedFirst, to: linkedSecond)
            try payload.write(to: separateCopy)

            let groups = try await DuplicateFinder.findDuplicates(
                in: try [linkedFirst, linkedSecond, separateCopy].map(entry(for:))
            ) { _ in }

            XCTAssertEqual(groups.count, 1)
            let group = try XCTUnwrap(groups.first)
            // The linked pair collapses to its first-sorted path; the real
            // copy stands alone — so exactly one copy's worth is reclaimable.
            XCTAssertEqual(group.entries.map(\.name), ["linked-a.bin", "separate.bin"])
            XCTAssertEqual(group.wastedBytes, Int64(payload.count))
        }
    }

    func testEmptyAndSingletonInputsProduceNoGroups() async throws {
        try await withTemporaryDirectory { root in
            let emptyInput = try await DuplicateFinder.findDuplicates(in: []) { _ in }
            XCTAssertEqual(emptyInput, [])

            let lonely = root.appendingPathComponent("lonely.bin")
            try makePayload(count: 16 * 1_024, seed: 11).write(to: lonely)
            let singleton = try await DuplicateFinder.findDuplicates(
                in: [try entry(for: lonely)]
            ) { _ in }
            XCTAssertEqual(singleton, [])
        }
    }

    func testCancellationThrowsCancellationError() async throws {
        try await withTemporaryDirectory { root in
            // Four identical multi-megabyte files force the full-hash stage,
            // so an uncancelled run would have real work left to do.
            let payload = Data(repeating: 0xAB, count: 3 * 1_024 * 1_024)
            var entries: [DiskEntry] = []
            for index in 0..<4 {
                let url = root.appendingPathComponent("large-\(index).bin")
                try payload.write(to: url)
                entries.append(try entry(for: url))
            }

            let task = Task {
                try await DuplicateFinder.findDuplicates(in: entries) { _ in }
            }
            task.cancel()

            do {
                _ = try await task.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {
                // Expected.
            }
        }
    }

    func testPathReplacedBySymlinkIsNeverHashed() async throws {
        try await withTemporaryDirectory { root in
            let first = root.appendingPathComponent("first.bin")
            let second = root.appendingPathComponent("second.bin")
            let outside = root.appendingPathComponent("outside.bin")
            let held = root.appendingPathComponent("held.bin")
            let payload = makePayload(count: 96 * 1_024, seed: 13)
            try payload.write(to: first)
            try payload.write(to: second)
            try payload.write(to: outside)
            let entries = try [first, second].map(entry(for:))

            // Keep the original inode alive so replacement cannot reuse it,
            // then point the scanned path at bytes the scan never approved.
            try FileManager.default.moveItem(at: second, to: held)
            try FileManager.default.createSymbolicLink(at: second, withDestinationURL: outside)

            let groups = try await DuplicateFinder.findDuplicates(in: entries) { _ in }
            XCTAssertEqual(groups, [])
        }
    }

    // MARK: - Fixtures

    /// Builds the DiskEntry the way the scanner would: standardized URL plus
    /// the lstat-based identity that hardlink collapsing relies on.
    private func entry(for url: URL) throws -> DiskEntry {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
        return DiskEntry(
            url: url,
            allocatedSize: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0),
            kind: .file,
            modifiedAt: nil,
            isHidden: false,
            fileIdentity: FileTreeSafety.identity(at: url)
        )
    }

    /// Deterministic non-repeating-looking bytes, so two fixtures never share
    /// content by accident the way `Data(repeating:)` fixtures can.
    private func makePayload(count: Int, seed: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var value = seed
        for index in bytes.indices {
            bytes[index] = value
            value = value &* 31 &+ 17
        }
        return Data(bytes)
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func withTemporaryDirectory(
        _ body: (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogDuplicateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }
}

/// Progress arrives from the finder's working thread while assertions run on
/// the test's task, so the sightings go through a lock, mirroring the
/// scanner's EnumerationErrorCounter.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DuplicateScanProgress] = []

    var all: [DuplicateScanProgress] {
        lock.withLock { values }
    }

    func append(_ value: DuplicateScanProgress) {
        lock.withLock { values.append(value) }
    }
}
