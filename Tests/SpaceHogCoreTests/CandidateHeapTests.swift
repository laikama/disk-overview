import Foundation
import XCTest
@testable import SpaceHogCore

final class CandidateHeapTests: XCTestCase {
    private func entry(_ size: Int64, _ name: String = "item") -> DiskEntry {
        DiskEntry(
            url: URL(fileURLWithPath: "/tmp/\(name)-\(size)"),
            allocatedSize: size,
            kind: .file,
            modifiedAt: nil,
            isHidden: false
        )
    }

    func testKeepsOnlyTheLargestEntries() {
        var heap = CandidateHeap(capacity: 3)
        for size in [10, 50, 20, 90, 30, 70].map(Int64.init) {
            heap.insert(entry(size))
        }

        XCTAssertEqual(heap.largest(3).map(\.allocatedSize), [90, 70, 50])
        XCTAssertEqual(heap.storage.count, 3)
    }

    func testFloorStaysAtZeroUntilFullThenTracksTheSmallestKeeper() {
        var heap = CandidateHeap(capacity: 3)
        XCTAssertEqual(heap.smallestRetainedSize, 0)

        heap.insert(entry(10))
        heap.insert(entry(30))
        XCTAssertFalse(heap.isFull)
        XCTAssertEqual(heap.smallestRetainedSize, 0, "A heap with room must not reject anything")

        heap.insert(entry(20))
        XCTAssertTrue(heap.isFull)
        XCTAssertEqual(heap.smallestRetainedSize, 10)

        // Displacing the smallest keeper must raise the floor to the new one.
        heap.insert(entry(40))
        XCTAssertEqual(heap.smallestRetainedSize, 20)
    }

    func testLargestReturnsFewerThanRequestedWithoutPadding() {
        var heap = CandidateHeap(capacity: 10)
        heap.insert(entry(5))
        heap.insert(entry(7))

        XCTAssertEqual(heap.largest(10).map(\.allocatedSize), [7, 5])
        XCTAssertEqual(heap.largest(0), [])
    }

    /// The preview path asks for far fewer entries than the heap holds, which
    /// takes the separate selection branch rather than sorting the whole array.
    func testPartialSelectionMatchesAFullSort() {
        var heap = CandidateHeap(capacity: 500)
        var sizes: [Int64] = []
        var seed: UInt64 = 0x5EED
        for index in 0..<500 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let size = Int64(seed >> 40)
            sizes.append(size)
            heap.insert(entry(size, "n\(index)"))
        }

        let expected = Array(sizes.sorted(by: >).prefix(25))
        XCTAssertEqual(heap.largest(25).map(\.allocatedSize), expected)
    }

    func testTiesAreBrokenByPathSoRepeatScansAgree() {
        var heap = CandidateHeap(capacity: 4)
        for name in ["delta", "alpha", "charlie", "bravo"] {
            heap.insert(
                DiskEntry(
                    url: URL(fileURLWithPath: "/tmp/\(name)"),
                    allocatedSize: 100,
                    kind: .file,
                    modifiedAt: nil,
                    isHidden: false
                )
            )
        }

        XCTAssertEqual(heap.largest(4).map(\.name), ["alpha", "bravo", "charlie", "delta"])
    }

    /// Equal-size candidates that arrive after the heap is full must still be
    /// able to displace a worse-sorting one, or the top-K disagrees with a full
    /// sort of the same data purely because of traversal order.
    func testEquallySizedCandidatesStillDisplaceByPath() {
        var heap = CandidateHeap(capacity: 2)
        for name in ["delta", "charlie", "bravo", "alpha"] {
            heap.insert(
                DiskEntry(
                    url: URL(fileURLWithPath: "/tmp/\(name)"),
                    allocatedSize: 100,
                    kind: .file,
                    modifiedAt: nil,
                    isHidden: false
                )
            )
        }

        XCTAssertEqual(heap.largest(2).map(\.name), ["alpha", "bravo"])
    }

    func testCapacityIsClampedToAtLeastOne() {
        var heap = CandidateHeap(capacity: 0)
        heap.insert(entry(42))
        XCTAssertEqual(heap.largest(5).map(\.allocatedSize), [42])
    }
}
