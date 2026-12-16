//
//  ScreenDrawingLessons.swift
//  leanring-buddy
//
//  Longer lessons on whiteboard cards: several pages in the same spot
//  ("2 of 3" in the corner), a numbered step list whose steps tick off as
//  Clicky talks, and a recap page at the end. Plain layout rules, tested
//  without a screen; board units here (top-left origin, y down).
//

import CoreGraphics
import Foundation

nonisolated enum ScreenDrawingLessonLayout {

    /// More steps than this don't fit a card with readable words.
    static let largestStepCount = 7

    /// The rows of a step list inside its area: equal heights up to 44
    /// units, the list centered top to bottom.
    static func stepRowFrames(count stepCount: Int, in stepListArea: CGRect) -> [CGRect] {
        guard stepCount > 0 else { return [] }
        let rowHeight = min(44, stepListArea.height / CGFloat(stepCount))
        let listTop = stepListArea.minY + max(0, (stepListArea.height - rowHeight * CGFloat(stepCount)) / 2)
        return (0..<stepCount).map { stepIndex in
            CGRect(x: stepListArea.minX, y: listTop + rowHeight * CGFloat(stepIndex), width: stepListArea.width, height: rowHeight)
        }
    }

    /// The center of a step's number badge. Measured from the row's own
    /// height, so it lands in the same place after the row is scaled onto
    /// the screen (where a tick is drawn on it).
    static func badgeCenter(inStepRow stepRow: CGRect) -> CGPoint {
        CGPoint(x: stepRow.minX + stepRow.height * 0.45, y: stepRow.midY)
    }

    static func badgeRadius(inStepRow stepRow: CGRect) -> CGFloat {
        stepRow.height * 0.3
    }

    /// Where a step's words go: right of the badge.
    static func textRect(inStepRow stepRow: CGRect) -> CGRect {
        let textLeft = stepRow.minX + stepRow.height * 0.95
        return CGRect(x: textLeft, y: stepRow.minY, width: max(10, stepRow.maxX - textLeft), height: stepRow.height)
    }

    /// The corner note of a page: "2 of 3" when the lesson said how many
    /// pages it has, "page 2" when it didn't, nothing on a lone first page.
    static func pageLabel(pageNumber: Int, pageCount: Int?) -> String? {
        if let pageCount, pageCount > 1 {
            return "\(pageNumber) of \(max(pageCount, pageNumber))"
        }
        return pageNumber > 1 ? "page \(pageNumber)" : nil
    }

    /// The words of a step list or recap line: every non-empty argument,
    /// at most `largestStepCount`.
    static func stepTexts(from arguments: [ScreenDrawingArgument]) -> [String] {
        let stepTexts = arguments
            .map { $0.textValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(stepTexts.prefix(largestStepCount))
    }
}
