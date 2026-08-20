import CoreGraphics
import Foundation
import XCTest
@testable import SpaceHogCore

final class TreemapTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 800, height: 500)

    func testTilesStayInsideTheCanvas() {
        let values: [Int64] = [500, 300, 180, 120, 90, 60, 40, 25, 12, 6, 3, 1]
        let rects = Treemap.layout(values, in: canvas)

        XCTAssertEqual(rects.count, values.count)
        for rect in rects {
            XCTAssertGreaterThanOrEqual(rect.minX, canvas.minX - 0.001)
            XCTAssertGreaterThanOrEqual(rect.minY, canvas.minY - 0.001)
            XCTAssertLessThanOrEqual(rect.maxX, canvas.maxX + 0.001)
            XCTAssertLessThanOrEqual(rect.maxY, canvas.maxY + 0.001)
            XCTAssertGreaterThanOrEqual(rect.width, 0)
            XCTAssertGreaterThanOrEqual(rect.height, 0)
        }
    }

    func testTilesDoNotOverlap() {
        let values: [Int64] = [900, 620, 410, 260, 200, 150, 110, 70, 44, 20]
        let rects = Treemap.layout(values, in: canvas)

        for outer in rects.indices {
            for inner in (outer + 1)..<rects.count {
                let overlap = rects[outer].intersection(rects[inner])
                // Shared edges are expected; genuine area overlap is not.
                XCTAssertLessThan(
                    overlap.width * overlap.height, 0.5,
                    "tiles \(outer) and \(inner) overlap: \(rects[outer]) vs \(rects[inner])"
                )
            }
        }
    }

    func testTilesFillTheCanvasAndAreProportional() {
        let values: [Int64] = [400, 300, 200, 100]
        let rects = Treemap.layout(values, in: canvas)

        let totalArea = rects.reduce(into: 0.0) { $0 += $1.width * $1.height }
        XCTAssertEqual(totalArea, canvas.width * canvas.height, accuracy: 1.0)

        // Each tile's share of the canvas should match its share of the total.
        let totalValue = Double(values.reduce(0, +))
        for (index, value) in values.enumerated() {
            let share = (rects[index].width * rects[index].height) / (canvas.width * canvas.height)
            XCTAssertEqual(share, Double(value) / totalValue, accuracy: 0.005)
        }
    }

    /// The whole point of squarifying: tiles should be roughly square rather
    /// than the unusable slivers a naive slice-and-dice layout produces.
    func testAspectRatiosStayReasonable() {
        let values: [Int64] = (1...40).map { Int64(41 - $0) * 10 }
        let rects = Treemap.layout(values, in: canvas)

        var worst = 1.0
        for rect in rects where rect.width > 1 && rect.height > 1 {
            worst = max(worst, max(rect.width / rect.height, rect.height / rect.width))
        }
        XCTAssertLessThan(worst, 12, "squarified layout should not produce extreme slivers")
    }

    func testDegenerateInputsDoNotCrash() {
        XCTAssertTrue(Treemap.layout([], in: canvas).isEmpty)
        XCTAssertEqual(Treemap.layout([0, 0], in: canvas).count, 2)
        XCTAssertEqual(Treemap.layout([10], in: .zero).count, 1)
        XCTAssertEqual(Treemap.layout([-5, 10], in: canvas).count, 2)
    }

    func testSingleValueFillsEverything() {
        let rects = Treemap.layout([42], in: canvas)
        XCTAssertEqual(rects[0].width, canvas.width, accuracy: 0.001)
        XCTAssertEqual(rects[0].height, canvas.height, accuracy: 0.001)
    }
}

final class SpaceTreeTests: XCTestCase {
    private func entry(_ path: String, _ size: Int64, _ kind: DiskItemKind) -> DiskEntry {
        DiskEntry(
            url: URL(fileURLWithPath: path),
            allocatedSize: size,
            kind: kind,
            modifiedAt: nil,
            isHidden: false
        )
    }

    func testNestsEntriesUnderTheirRetainedAncestor() {
        let root = URL(fileURLWithPath: "/scan")
        let entries = [
            entry("/scan/Library", 900, .folder),
            entry("/scan/Library/Caches", 700, .folder),
            entry("/scan/Library/Caches/big.bin", 650, .file)
        ]

        let tree = SpaceTree.build(rootURL: root, rootAllocatedBytes: 1_000, entries: entries)

        XCTAssertEqual(tree.name, "scan")
        let library = try? XCTUnwrap(tree.children.first { $0.name == "Library" })
        XCTAssertEqual(library?.allocatedSize, 900)
        let caches = library?.children.first { $0.name == "Caches" }
        XCTAssertEqual(caches?.allocatedSize, 700)
        XCTAssertEqual(caches?.children.first { $0.name == "big.bin" }?.allocatedSize, 650)
    }

    /// The interesting case: the scanner kept a deep file but not the folders
    /// above it, so the file has to attach to the nearest ancestor it does have.
    func testEntriesWhoseRealParentWasNotRetainedAttachToTheNearestOneThatWas() {
        let root = URL(fileURLWithPath: "/scan")
        let entries = [
            entry("/scan/a", 900, .folder),
            entry("/scan/a/b/c/deep.bin", 800, .file)
        ]

        let tree = SpaceTree.build(rootURL: root, rootAllocatedBytes: 1_000, entries: entries)
        let a = tree.children.first { $0.name == "a" }

        XCTAssertEqual(a?.children.first { $0.name == "deep.bin" }?.allocatedSize, 800)
    }

    /// Boxes must add up to the folder they describe, so whatever was not
    /// retained gets an explicit box rather than quietly vanishing.
    func testUnretainedSpaceBecomesARemainderBox() {
        let root = URL(fileURLWithPath: "/scan")
        let entries = [entry("/scan/known.bin", 400, .file)]

        let tree = SpaceTree.build(rootURL: root, rootAllocatedBytes: 1_000, entries: entries)

        XCTAssertEqual(tree.children.count, 2)
        let remainder = try? XCTUnwrap(tree.children.first { $0.isRemainder })
        XCTAssertEqual(remainder?.allocatedSize, 600)
        XCTAssertNil(remainder?.entry, "a remainder box is not a real item and must not be deletable")
        XCTAssertEqual(tree.children.reduce(into: Int64(0)) { $0 += $1.allocatedSize }, 1_000)
    }

    func testFullyAccountedFolderHasNoRemainderBox() {
        let root = URL(fileURLWithPath: "/scan")
        let entries = [entry("/scan/all.bin", 1_000, .file)]

        let tree = SpaceTree.build(rootURL: root, rootAllocatedBytes: 1_000, entries: entries)

        XCTAssertEqual(tree.children.count, 1)
        XCTAssertFalse(tree.children[0].isRemainder)
    }

    func testChildrenAreOrderedLargestFirst() {
        let root = URL(fileURLWithPath: "/scan")
        let entries = [
            entry("/scan/small.bin", 100, .file),
            entry("/scan/large.bin", 500, .file),
            entry("/scan/medium.bin", 300, .file)
        ]

        let tree = SpaceTree.build(rootURL: root, rootAllocatedBytes: 900, entries: entries)
        XCTAssertEqual(tree.children.map(\.allocatedSize), [500, 300, 100])
    }
}
