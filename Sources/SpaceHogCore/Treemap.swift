import CoreGraphics
import Foundation

/// Squarified treemap layout (Bruls, Huizing & van Wijk, 2000).
///
/// Slice-and-dice layout is trivial to write but produces slivers that are
/// impossible to hit with a pointer and impossible to compare by eye. The
/// squarified variant greedily packs items into rows, keeping each tile as
/// close to square as it can, which is what makes a treemap readable.
public enum Treemap {
    /// Lays out `values` — which must already be sorted largest first — inside
    /// `rect`. Returns one rect per value, in the same order. Areas are
    /// proportional to the values and the rects exactly tile `rect`.
    public static func layout(_ values: [Int64], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        guard !values.isEmpty, rect.width > 0, rect.height > 0 else { return result }

        let total = values.reduce(into: Double(0)) { $0 += Double(max($1, 0)) }
        guard total > 0 else { return result }

        let areaPerUnit = Double(rect.width) * Double(rect.height) / total
        var remaining = rect
        var index = 0

        while index < values.count {
            let shortSide = Double(min(remaining.width, remaining.height))
            guard shortSide > 0 else { break }

            // Grow the row for as long as doing so improves the worst aspect
            // ratio in it; stop at the first item that would make it worse.
            var rowEnd = index
            var rowArea = 0.0
            var rowMin = Double.infinity
            var rowMax = 0.0
            var bestRatio = Double.infinity

            while rowEnd < values.count {
                let area = Double(max(values[rowEnd], 0)) * areaPerUnit
                let nextArea = rowArea + area
                let nextMin = min(rowMin, area)
                let nextMax = max(rowMax, area)
                let ratio = worstAspectRatio(rowArea: nextArea, minArea: nextMin, maxArea: nextMax, side: shortSide)
                if ratio > bestRatio { break }
                bestRatio = ratio
                rowArea = nextArea
                rowMin = nextMin
                rowMax = nextMax
                rowEnd += 1
            }
            if rowEnd == index { rowEnd = index + 1 } // always make progress

            place(
                values[index..<rowEnd],
                areaPerUnit: areaPerUnit,
                rowArea: rowArea > 0 ? rowArea : 1,
                into: &remaining,
                shortSideIsWidth: remaining.width <= remaining.height,
                results: &result,
                offset: index
            )
            index = rowEnd
        }

        return result
    }

    private static func worstAspectRatio(
        rowArea: Double,
        minArea: Double,
        maxArea: Double,
        side: Double
    ) -> Double {
        guard rowArea > 0, minArea > 0 else { return .infinity }
        let sideSquared = side * side
        let areaSquared = rowArea * rowArea
        return max(sideSquared * maxArea / areaSquared, areaSquared / (sideSquared * minArea))
    }

    private static func place(
        _ values: ArraySlice<Int64>,
        areaPerUnit: Double,
        rowArea: Double,
        into remaining: inout CGRect,
        shortSideIsWidth: Bool,
        results: inout [CGRect],
        offset: Int
    ) {
        // The row is a strip across the shorter side; its thickness is whatever
        // makes its area come out right.
        let side = Double(shortSideIsWidth ? remaining.width : remaining.height)
        guard side > 0 else { return }
        let thickness = min(rowArea / side, Double(shortSideIsWidth ? remaining.height : remaining.width))

        var cursor = 0.0
        for (position, value) in values.enumerated() {
            let area = Double(max(value, 0)) * areaPerUnit
            let isLast = position == values.count - 1
            // The last tile absorbs the rounding so the row tiles exactly.
            let extent = isLast ? side - cursor : (thickness > 0 ? area / thickness : 0)

            if shortSideIsWidth {
                results[offset + position] = CGRect(
                    x: remaining.minX + cursor,
                    y: remaining.minY,
                    width: max(extent, 0),
                    height: max(thickness, 0)
                )
            } else {
                results[offset + position] = CGRect(
                    x: remaining.minX,
                    y: remaining.minY + cursor,
                    width: max(thickness, 0),
                    height: max(extent, 0)
                )
            }
            cursor += extent
        }

        if shortSideIsWidth {
            remaining = CGRect(
                x: remaining.minX,
                y: remaining.minY + thickness,
                width: remaining.width,
                height: max(Double(remaining.height) - thickness, 0)
            )
        } else {
            remaining = CGRect(
                x: remaining.minX + thickness,
                y: remaining.minY,
                width: max(Double(remaining.width) - thickness, 0),
                height: remaining.height
            )
        }
    }
}
