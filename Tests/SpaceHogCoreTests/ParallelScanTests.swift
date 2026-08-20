import Foundation
import XCTest
@testable import SpaceHogCore

/// The parallel scanner must be indistinguishable from the sequential one on
/// a static tree: same entries, same totals, same counters. These tests build
/// trees that exercise the merge paths specifically — ties everywhere (the
/// heap's (size, path) rule is what makes merge order irrelevant), hardlinks
/// within and across fanned-out subtrees, symlinks, hidden directories, and
/// trees shallower than the fan depth.
final class ParallelScanTests: XCTestCase {
    private func sequentialOptions(maximumResultCount: Int = 100) -> ScanOptions {
        ScanOptions(
            candidateFloorBytes: 1,
            maximumResultCount: maximumResultCount,
            progressEveryItemCount: 1
        )
    }

    private func parallelOptions(maximumResultCount: Int = 100, depth: Int = 2, workers: Int = 4) -> ScanOptions {
        ScanOptions(
            candidateFloorBytes: 1,
            maximumResultCount: maximumResultCount,
            progressEveryItemCount: 1,
            parallelDepth: depth,
            parallelWorkers: workers
        )
    }

    private func assertReportsMatch(
        _ sequential: ScanReport,
        _ parallel: ScanReport,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(sequential.entries.map(\.id), parallel.entries.map(\.id), file: file, line: line)
        XCTAssertEqual(
            sequential.entries.map(\.allocatedSize),
            parallel.entries.map(\.allocatedSize),
            file: file,
            line: line
        )
        XCTAssertEqual(sequential.rootAllocatedBytes, parallel.rootAllocatedBytes, file: file, line: line)
        XCTAssertEqual(
            sequential.progress.visitedItemCount,
            parallel.progress.visitedItemCount,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sequential.progress.discoveredAllocatedBytes,
            parallel.progress.discoveredAllocatedBytes,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sequential.progress.skippedSymbolicLinkCount,
            parallel.progress.skippedSymbolicLinkCount,
            file: file,
            line: line
        )
        XCTAssertEqual(
            sequential.progress.inaccessibleItemCount,
            parallel.progress.inaccessibleItemCount,
            file: file,
            line: line
        )
    }

    func testParallelScanMatchesSequentialScanExactly() async throws {
        try await withTemporaryDirectory { root in
            let fileManager = FileManager.default
            // Three top-level branches, each with subtrees at depth 2 (the fan
            // boundary) and nesting below it. Every file is 16 KB so every
            // comparison is a tie and ordering depends only on the (size,
            // path) rule.
            let payload = Data(repeating: 0x42, count: 16_384)
            for branch in 0..<3 {
                let top = root.appendingPathComponent("branch-\(branch)", isDirectory: true)
                try fileManager.createDirectory(at: top, withIntermediateDirectories: true)
                try payload.write(to: top.appendingPathComponent("shallow-\(branch).bin"))
                for sub in 0..<3 {
                    let subtree = top.appendingPathComponent("subtree-\(sub)", isDirectory: true)
                    let deep = subtree.appendingPathComponent("deep", isDirectory: true)
                    try fileManager.createDirectory(at: deep, withIntermediateDirectories: true)
                    try payload.write(to: subtree.appendingPathComponent("direct.bin"))
                    try payload.write(to: deep.appendingPathComponent("nested.bin"))
                }
            }
            try payload.write(to: root.appendingPathComponent("at-root.bin"))

            let hidden = root.appendingPathComponent(".hidden-cache", isDirectory: true)
            try fileManager.createDirectory(at: hidden, withIntermediateDirectories: true)
            try payload.write(to: hidden.appendingPathComponent("cache.bin"))

            let linkTarget = root.appendingPathComponent("branch-0/subtree-0/direct.bin")
            try fileManager.createSymbolicLink(
                at: root.appendingPathComponent("branch-1/loop-link"),
                withDestinationURL: root
            )

            // Hardlinks in the same subtree: dedup happens inside one worker.
            try fileManager.linkItem(
                at: linkTarget,
                to: root.appendingPathComponent("branch-0/subtree-0/direct-link.bin")
            )
            // Hardlinks across subtrees, placed directly at the fan boundary:
            // dedup crosses workers and resolves by traversal order.
            try fileManager.linkItem(
                at: linkTarget,
                to: root.appendingPathComponent("branch-2/subtree-1/cross-link.bin")
            )

            let sequential = try await DirectoryScanner().scan(root, options: sequentialOptions())
            let parallel = try await DirectoryScanner().scan(root, options: parallelOptions())

            assertReportsMatch(sequential, parallel)
            XCTAssertEqual(parallel.progress.skippedSymbolicLinkCount, 1)
            // The hardlinked bytes must appear exactly once in both totals.
            XCTAssertEqual(
                sequential.entries.filter { $0.name.contains("link") && $0.kind == .file }.count,
                parallel.entries.filter { $0.name.contains("link") && $0.kind == .file }.count
            )
        }
    }

    /// The parallel counterpart of testRepeatedScansOfTheSameTreeAgreeExactly:
    /// job interleaving must never leak into the results.
    func testParallelRepeatedScansAgreeExactly() async throws {
        try await withTemporaryDirectory { root in
            for branch in 0..<6 {
                let folder = root.appendingPathComponent("branch-\(branch)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for leaf in 0..<5 {
                    let nested = folder.appendingPathComponent("leaf-\(leaf)", isDirectory: true)
                    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
                    try Data(repeating: 0x7, count: 16_384)
                        .write(to: nested.appendingPathComponent("payload.bin"))
                }
            }

            let options = parallelOptions(maximumResultCount: 20)
            let first = try await DirectoryScanner().scan(root, options: options)
            let second = try await DirectoryScanner().scan(root, options: options)

            XCTAssertEqual(first.entries.map(\.id), second.entries.map(\.id))
            XCTAssertEqual(first.entries.map(\.allocatedSize), second.entries.map(\.allocatedSize))
            XCTAssertEqual(first.rootAllocatedBytes, second.rootAllocatedBytes)
            XCTAssertEqual(first.progress.visitedItemCount, second.progress.visitedItemCount)
            XCTAssertEqual(first.entries.count, 20, "the result cap must still hold")
        }
    }

    /// A tree shallower than the fan depth produces zero jobs; the shallow
    /// phase must carry the whole scan on its own.
    func testParallelScanHandlesTreesShallowerThanFanDepth() async throws {
        try await withTemporaryDirectory { root in
            try Data(repeating: 0x1, count: 8_192).write(to: root.appendingPathComponent("a.bin"))
            try Data(repeating: 0x2, count: 8_192).write(to: root.appendingPathComponent("b.bin"))

            let sequential = try await DirectoryScanner().scan(root, options: sequentialOptions())
            let parallel = try await DirectoryScanner().scan(
                root,
                options: parallelOptions(depth: 5)
            )

            assertReportsMatch(sequential, parallel)
        }
    }

    func testParallelScanCanBeCancelled() async throws {
        try await withTemporaryDirectory { root in
            for index in 0..<200 {
                let folder = root.appendingPathComponent("folder-\(index)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(repeating: 0x09, count: 1_024)
                    .write(to: folder.appendingPathComponent("payload.bin"))
            }

            let options = parallelOptions()
            let task = Task {
                try await DirectoryScanner().scan(root, options: options)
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

    private func withTemporaryDirectory(
        _ body: (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogParallel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }
}
