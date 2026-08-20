import Foundation
import XCTest
@testable import SpaceHogCore

final class DiskEntryTests: XCTestCase {
    private func entry(path: String, size: Int64 = 1_000, kind: DiskItemKind = .file) -> DiskEntry {
        DiskEntry(
            url: URL(fileURLWithPath: path),
            allocatedSize: size,
            kind: kind,
            modifiedAt: nil,
            isHidden: false
        )
    }

    func testNameAndParentPathAreDerivedFromTheStandardizedURL() {
        let subject = entry(path: "/Users/someone/Movies/../Documents/report.pdf")

        XCTAssertEqual(subject.name, "report.pdf")
        XCTAssertEqual(subject.parentPath, "/Users/someone/Documents")
        XCTAssertEqual(subject.id, "/Users/someone/Documents/report.pdf")
        XCTAssertEqual(subject.url.path, subject.id)
    }

    func testTrailingSlashesDoNotProduceAnEmptyName() {
        let subject = entry(path: "/Users/someone/Archive/", kind: .folder)

        XCTAssertEqual(subject.name, "Archive")
        XCTAssertEqual(subject.parentPath, "/Users/someone")
    }

    /// The root has no last path component; the name must not come out empty.
    func testRootFallsBackToItsPath() {
        let subject = entry(path: "/", kind: .folder)

        XCTAssertEqual(subject.name, "/")
        XCTAssertFalse(subject.name.isEmpty)
    }

    func testNegativeSizesAreClampedToZero() {
        XCTAssertEqual(entry(path: "/tmp/odd", size: -50).allocatedSize, 0)
    }

    /// Two scans of the same tree must agree exactly, including among items of
    /// identical size — which is what the heap's (size, path) tie-break is for.
    /// Sizes are deliberately repeated here so ties are the common case rather
    /// than a rarity.
    func testRepeatedScansOfTheSameTreeAgreeExactly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogDeterminism-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for branch in 0..<6 {
            let folder = root.appendingPathComponent("branch-\(branch)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for leaf in 0..<5 {
                let nested = folder.appendingPathComponent("leaf-\(leaf)", isDirectory: true)
                try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
                // Same size everywhere: every comparison is a tie.
                try Data(repeating: 0x7, count: 16_384)
                    .write(to: nested.appendingPathComponent("payload.bin"))
            }
        }

        let options = ScanOptions(candidateFloorBytes: 1, maximumResultCount: 20)
        let first = try await DirectoryScanner().scan(root, options: options)
        let second = try await DirectoryScanner().scan(root, options: options)

        XCTAssertEqual(first.entries.map(\.id), second.entries.map(\.id))
        XCTAssertEqual(first.entries.map(\.allocatedSize), second.entries.map(\.allocatedSize))
        XCTAssertEqual(first.rootAllocatedBytes, second.rootAllocatedBytes)
        XCTAssertEqual(first.progress.visitedItemCount, second.progress.visitedItemCount)
        XCTAssertEqual(first.entries.count, 20, "the result cap must still hold")
    }

    /// Folder totals are aggregated post-order up the frame stack; a lost or
    /// double-counted subtree would show up here.
    func testAggregationSumsEverySubtreeExactlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogAggregate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Four levels deep, so the frame stack has to unwind more than once.
        var cursor = root
        var expectedFiles = 0
        for level in 0..<4 {
            cursor = cursor.appendingPathComponent("level-\(level)", isDirectory: true)
            try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)
            for index in 0..<3 {
                try Data(repeating: 0x1, count: 8_192)
                    .write(to: cursor.appendingPathComponent("file-\(index).bin"))
                expectedFiles += 1
            }
        }

        let report = try await DirectoryScanner().scan(
            root,
            options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 200)
        )

        let files = report.entries.filter { $0.kind == .file }
        XCTAssertEqual(files.count, expectedFiles)

        // The outermost folder must account for every file beneath it.
        let outermost = try XCTUnwrap(report.entries.first { $0.name == "level-0" })
        XCTAssertEqual(outermost.allocatedSize, files.reduce(into: Int64(0)) { $0 += $1.allocatedSize })
        XCTAssertEqual(report.rootAllocatedBytes, outermost.allocatedSize)
    }

    /// `refreshVisibleEntries` in the app layer stops filtering at the first
    /// entry below the size threshold, which is only sound because everything
    /// the scanner hands over is already ordered largest-first.
    func testScannerResultsAreOrderedLargestFirst() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogOrder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for index in 0..<8 {
            let folder = root.appendingPathComponent("folder-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: UInt8(index), count: (index + 1) * 8_192)
                .write(to: folder.appendingPathComponent("payload-\(index).bin"))
        }

        let report = try await DirectoryScanner().scan(
            root,
            options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 100)
        )

        XCTAssertGreaterThan(report.entries.count, 8, "Both the files and their folders should be retained")
        let sizes = report.entries.map(\.allocatedSize)
        XCTAssertEqual(sizes, sizes.sorted(by: >))
    }
}
