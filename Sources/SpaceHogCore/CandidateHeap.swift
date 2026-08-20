import Foundation

/// A bounded min-heap that retains the `capacity` largest entries it is shown.
///
/// The scanner sees millions of items but only ever displays a few thousand, so
/// the interesting operation is "keep the top K" rather than "sort everything".
/// A heap gives that in O(log K) per candidate and — more valuable still —
/// exposes the smallest retained size, which becomes a floor the scanner can
/// reject future candidates against without touching the filesystem at all.
struct CandidateHeap {
    let capacity: Int
    private(set) var storage: [DiskEntry] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage.reserveCapacity(self.capacity)
    }

    var isFull: Bool { storage.count >= capacity }

    /// Size of the smallest entry currently retained, or 0 while the heap has
    /// room. Once full, nothing smaller than this can ever enter the top set.
    var smallestRetainedSize: Int64 {
        isFull ? storage[0].allocatedSize : 0
    }

    mutating func insert(_ entry: DiskEntry) {
        if storage.count < capacity {
            storage.append(entry)
            siftUp(from: storage.count - 1)
        } else if Self.isOrderedBefore(entry, storage[0]) {
            // Compared under the *full* ordering, not size alone: with a size
            // comparison two equally large items were resolved by whichever the
            // scan happened to reach first, so a full result set and the top-K
            // could disagree about which of them to keep.
            storage[0] = entry
            siftDown(from: 0)
        }
    }

    /// The `limit` largest entries, largest first, ties broken by path so the
    /// order a user sees is stable between two scans of the same tree.
    func largest(_ limit: Int) -> [DiskEntry] {
        let limit = max(0, limit)
        guard limit > 0 else { return [] }
        guard limit < storage.count else { return storage.sorted(by: Self.isOrderedBefore) }

        // Selecting into a second, smaller heap beats sorting the whole backing
        // array: previews ask for ~120 of ~5,000 several times a second.
        var selection = CandidateHeap(capacity: limit)
        for entry in storage {
            selection.insert(entry)
        }
        return selection.storage.sorted(by: Self.isOrderedBefore)
    }

    static func isOrderedBefore(_ lhs: DiskEntry, _ rhs: DiskEntry) -> Bool {
        if lhs.allocatedSize != rhs.allocatedSize {
            return lhs.allocatedSize > rhs.allocatedSize
        }
        return lhs.id < rhs.id
    }

    /// The heap is ordered by the same rule `largest(_:)` sorts by, inverted:
    /// the root is whichever retained entry would come *last*, and is therefore
    /// the one to drop.
    private static func isWorse(_ lhs: DiskEntry, _ rhs: DiskEntry) -> Bool {
        isOrderedBefore(rhs, lhs)
    }

    private mutating func siftUp(from start: Int) {
        var child = start
        while child > 0 {
            let parent = (child - 1) / 2
            guard Self.isWorse(storage[child], storage[parent]) else { return }
            storage.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from start: Int) {
        var parent = start
        while true {
            let left = parent * 2 + 1
            let right = left + 1
            var worst = parent
            if left < storage.count, Self.isWorse(storage[left], storage[worst]) {
                worst = left
            }
            if right < storage.count, Self.isWorse(storage[right], storage[worst]) {
                worst = right
            }
            guard worst != parent else { return }
            storage.swapAt(parent, worst)
            parent = worst
        }
    }
}
