import Foundation
import XCTest
@testable import SpaceHogCore

final class DirectoryScannerTests: XCTestCase {
    func testScanFindsFilesAndAggregatesFolderSize() async throws {
        try await withTemporaryDirectory { root in
            let nested = root.appendingPathComponent("Archive", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data(repeating: 0x2A, count: 96 * 1_024).write(to: nested.appendingPathComponent("large.bin"))
            try Data(repeating: 0x17, count: 32 * 1_024).write(to: root.appendingPathComponent("small.bin"))

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20, progressEveryItemCount: 1)
            )

            let file = try XCTUnwrap(report.entries.first { $0.name == "large.bin" })
            let folder = try XCTUnwrap(report.entries.first { $0.name == "Archive" })
            XCTAssertEqual(file.kind, .file)
            XCTAssertEqual(folder.kind, .folder)
            XCTAssertGreaterThan(file.allocatedSize, 0)
            XCTAssertNotNil(file.fileIdentity)
            XCTAssertNotNil(report.rootIdentity)
            XCTAssertGreaterThanOrEqual(folder.allocatedSize, file.allocatedSize)
            XCTAssertGreaterThanOrEqual(report.rootAllocatedBytes, folder.allocatedSize)
            XCTAssertEqual(report.progress.inaccessibleItemCount, 0)
        }
    }

    func testScanSkipsSymbolicLinks() async throws {
        try await withTemporaryDirectory { root in
            let target = root.appendingPathComponent("target.bin")
            let link = root.appendingPathComponent("target-link")
            let laterFolder = root.appendingPathComponent("later", isDirectory: true)
            try Data(repeating: 0x01, count: 16 * 1_024).write(to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            try FileManager.default.createDirectory(at: laterFolder, withIntermediateDirectories: true)
            try Data(repeating: 0x02, count: 12 * 1_024)
                .write(to: laterFolder.appendingPathComponent("later.bin"))

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20, progressEveryItemCount: 1)
            )

            XCTAssertEqual(report.progress.skippedSymbolicLinkCount, 1)
            XCTAssertFalse(report.entries.contains { $0.url == link })
            XCTAssertNotNil(report.entries.first { $0.name == "later.bin" })
            XCTAssertEqual(report.entries.filter { $0.kind == .file }.count, 2)
        }
    }

    func testHardlinkedFilesAreCountedOnce() async throws {
        try await withTemporaryDirectory { root in
            let original = root.appendingPathComponent("payload.bin")
            let link = root.appendingPathComponent("payload-link.bin")
            let sibling = root.appendingPathComponent("other", isDirectory: true)
            let nestedLink = sibling.appendingPathComponent("payload-link-2.bin")
            try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
            try Data(repeating: 0x2A, count: 64 * 1_024).write(to: original)
            try FileManager.default.linkItem(at: original, to: link)
            try FileManager.default.linkItem(at: original, to: nestedLink)

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20, progressEveryItemCount: 1)
            )

            let singleSize = try XCTUnwrap(
                report.entries.first { $0.kind == .file }?.allocatedSize
            )
            // All three names point at one file: the bytes must appear exactly
            // once in the total, and only one of the links may be listed.
            XCTAssertEqual(report.rootAllocatedBytes, singleSize)
            XCTAssertEqual(report.entries.filter { $0.kind == .file }.count, 1)
            XCTAssertEqual(report.progress.discoveredAllocatedBytes, singleSize)
        }
    }

    func testScanIncludesHiddenDirectories() async throws {
        try await withTemporaryDirectory { root in
            let hidden = root.appendingPathComponent(".hidden-cache", isDirectory: true)
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
            try Data(repeating: 0x05, count: 20 * 1_024)
                .write(to: hidden.appendingPathComponent("cache.bin"))

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20)
            )

            let hiddenEntry = try XCTUnwrap(report.entries.first { $0.url == hidden })
            XCTAssertTrue(hiddenEntry.isHidden)
            XCTAssertGreaterThan(hiddenEntry.allocatedSize, 0)
        }
    }

    func testResultCountIsBoundedAndSorted() async throws {
        try await withTemporaryDirectory { root in
            for index in 0..<12 {
                let bytes = (index + 1) * 4_096
                try Data(repeating: UInt8(index), count: bytes)
                    .write(to: root.appendingPathComponent("file-\(index).bin"))
            }

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 5, progressEveryItemCount: 2)
            )

            XCTAssertEqual(report.entries.count, 5)
            XCTAssertEqual(report.entries, report.entries.sorted { $0.allocatedSize > $1.allocatedSize })
        }
    }

    func testScanningAFileFailsWithUsefulError() async throws {
        try await withTemporaryDirectory { root in
            let file = root.appendingPathComponent("not-a-folder")
            try Data("hello".utf8).write(to: file)

            do {
                _ = try await DirectoryScanner().scan(file)
                XCTFail("Expected a not-directory error")
            } catch let error as DirectoryScannerError {
                guard case .notDirectory = error else {
                    return XCTFail("Unexpected scanner error: \(error)")
                }
            }
        }
    }

    func testScanCanBeCancelled() async throws {
        try await withTemporaryDirectory { root in
            for index in 0..<200 {
                let folder = root.appendingPathComponent("folder-\(index)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(repeating: 0x09, count: 1_024)
                    .write(to: folder.appendingPathComponent("payload.bin"))
            }

            let task = Task {
                try await DirectoryScanner().scan(
                    root,
                    options: ScanOptions(candidateFloorBytes: 1, progressEveryItemCount: 1)
                )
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

    func testCurrentEntryValidationRejectsReplacedIntermediateSymlink() async throws {
        try await withTemporaryDirectory { root in
            let inside = root.appendingPathComponent("inside", isDirectory: true)
            let outside = root.deletingLastPathComponent()
                .appendingPathComponent("SpaceHogOutside-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: outside) }

            let original = inside.appendingPathComponent("payload.bin")
            try Data(repeating: 0x03, count: 8_192).write(to: original)
            try Data(repeating: 0x07, count: 8_192).write(to: outside.appendingPathComponent("payload.bin"))

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20)
            )
            let entry = try XCTUnwrap(report.entries.first { $0.url == original })
            let rootIdentity = try XCTUnwrap(report.rootIdentity)
            XCTAssertTrue(FileTreeSafety.isCurrentEntry(entry, under: root, rootIdentity: rootIdentity))

            try FileManager.default.removeItem(at: inside)
            try FileManager.default.createSymbolicLink(at: inside, withDestinationURL: outside)

            XCTAssertFalse(FileTreeSafety.isCurrentEntry(entry, under: root, rootIdentity: rootIdentity))
        }
    }

    private func withTemporaryDirectory(
        _ body: (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }
}
