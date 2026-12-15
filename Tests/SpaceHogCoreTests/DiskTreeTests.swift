import Foundation
import XCTest
@testable import SpaceHogCore

final class DiskTreeTests: XCTestCase {
    /// Even with room for a single top-N entry, the full tree keeps every
    /// folder, so a deep small folder can still be opened.
    func testFullTreeKeepsItemsTheTopNDrops() async throws {
        try await withTemporaryDirectory { root in
            let deep = root.appendingPathComponent("a/b/c", isDirectory: true)
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8 * 1_024).write(to: deep.appendingPathComponent("tiny.bin"))
            try Data(repeating: 2, count: 512 * 1_024).write(to: root.appendingPathComponent("big.bin"))

            let report = try await DirectoryScanner().scan(
                root,
                options: ScanOptions(candidateFloorBytes: 1, maximumResultCount: 1)
            )
            XCTAssertEqual(report.entries.count, 1)

            let tree = try XCTUnwrap(report.tree)
            XCTAssertEqual(tree.allocatedSize, report.rootAllocatedBytes)
            let node = SpaceNode(tree: tree, rootURL: report.rootURL)
            let a = try XCTUnwrap(node.children.first { $0.name == "a" })
            let b = try XCTUnwrap(a.children.first { $0.name == "b" })
            let c = try XCTUnwrap(b.children.first { $0.name == "c" })
            let tiny = try XCTUnwrap(c.children.first { $0.name == "tiny.bin" })
            XCTAssertEqual(tiny.kind, .file)
            XCTAssertEqual(tiny.entry?.url.lastPathComponent, "tiny.bin")
            XCTAssertTrue(tiny.id.hasSuffix("/a/b/c/tiny.bin"))
            XCTAssertEqual(node.children.first?.name, "big.bin", "children are sorted largest first")
        }
    }

    func testSmallFilesBeyondTheLimitAreFoldedButSizesAddUp() {
        let folder = DiskTreeNode(name: "f", allocatedSize: 0, isDirectory: true, isHidden: false)
        let count = DiskTreeNode.filesKeptPerFolder + 50
        var total: Int64 = 0
        for i in 0..<count {
            let size = Int64(i + 1)
            total += size
            folder.children.append(DiskTreeNode(name: "\(i)", allocatedSize: size, isDirectory: false, isHidden: false))
        }
        folder.children.append(DiskTreeNode(name: "sub", allocatedSize: 1, isDirectory: true, isHidden: false))
        total += 1
        folder.allocatedSize = total
        folder.finalize()

        XCTAssertEqual(folder.children.count, DiskTreeNode.filesKeptPerFolder + 2)
        XCTAssertEqual(folder.children.filter(\.isAggregate).first?.aggregatedFileCount, 50)
        XCTAssertTrue(folder.children.contains { $0.name == "sub" }, "folders are never folded")
        XCTAssertEqual(folder.children.reduce(Int64(0)) { $0 + $1.allocatedSize }, total)

        let node = SpaceNode(tree: folder, rootURL: URL(fileURLWithPath: "/tmp/f"))
        XCTAssertTrue(node.children.contains { $0.isRemainder })
    }

    func testTreeCanBeTurnedOff() async throws {
        try await withTemporaryDirectory { root in
            try Data(repeating: 1, count: 4_096).write(to: root.appendingPathComponent("x.bin"))
            let report = try await DirectoryScanner().scan(root, options: ScanOptions(buildsFullTree: false))
            XCTAssertNil(report.tree)
        }
    }

    private func withTemporaryDirectory(
        _ body: (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceHogTree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }
}
