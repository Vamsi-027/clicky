//
//  ScreenDrawingLessonTests.swift
//  leanring-buddyTests
//
//  Checks longer lessons on whiteboard cards: page, step list, tick and
//  recap lines, the page note in the corner, and where step rows and
//  their badges go.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingLessonTests {

    // MARK: - Script Lines

    @Test func parsesLessonPages() {
        #expect(ScreenDrawingLineParser.parse(#"board("how dns works", pages: 3)"#)
            == .command(.board(title: "how dns works", columnCount: nil, rowCount: nil, pageCount: 3)))
        #expect(ScreenDrawingLineParser.parse(#"page("finding the address", cols: 2, rows: 1)"#)
            == .command(.boardPage(title: "finding the address", columnCount: 2, rowCount: 1)))
        #expect(ScreenDrawingLineParser.parse("nextPage()")
            == .command(.boardPage(title: nil, columnCount: nil, rowCount: nil)))
    }

    @Test func parsesStepsTicksAndRecaps() {
        #expect(ScreenDrawingLineParser.parse(#"steps("open settings", "click wi-fi")"#)
            == .command(.boardSteps(items: ["open settings", "click wi-fi"], column: nil, row: nil)))
        #expect(ScreenDrawingLineParser.parse("tick(2)") == .command(.boardTick(stepNumber: 2)))
        #expect(ScreenDrawingLineParser.parse(#"recap("dns finds the address", "the server sends the page")"#)
            == .command(.boardRecap(items: ["dns finds the address", "the server sends the page"])))
        for brokenLine in ["steps()", "tick(0)", #"tick("two")"#, "recap()"] {
            if case .ignored = ScreenDrawingLineParser.parse(brokenLine) {
            } else {
                Issue.record("\(brokenLine) should be ignored")
            }
        }
        #expect(ScreenDrawingCommand.boardTick(stepNumber: 1).isMark)
    }

    @Test func stepListsKeepSevenSteps() {
        let nineArguments = (1...9).map { ScreenDrawingArgument.text("step \($0)") }
        #expect(ScreenDrawingLessonLayout.stepTexts(from: nineArguments).count == 7)
    }

    // MARK: - Layout

    @Test func pageNotes() {
        #expect(ScreenDrawingLessonLayout.pageLabel(pageNumber: 1, pageCount: nil) == nil)
        #expect(ScreenDrawingLessonLayout.pageLabel(pageNumber: 2, pageCount: nil) == "page 2")
        #expect(ScreenDrawingLessonLayout.pageLabel(pageNumber: 1, pageCount: 3) == "1 of 3")
        // A lesson that runs past its count still reads sensibly.
        #expect(ScreenDrawingLessonLayout.pageLabel(pageNumber: 4, pageCount: 3) == "4 of 4")
    }

    @Test func stepRowsAreCenteredAndCapped() {
        let rowFrames = ScreenDrawingLessonLayout.stepRowFrames(count: 3, in: CGRect(x: 16, y: 12, width: 568, height: 336))
        // 44 units a row; 132 tall in all, centered in 336 → starts 102 down.
        #expect(rowFrames == [
            CGRect(x: 16, y: 114, width: 568, height: 44),
            CGRect(x: 16, y: 158, width: 568, height: 44),
            CGRect(x: 16, y: 202, width: 568, height: 44),
        ])
        #expect(ScreenDrawingLessonLayout.stepRowFrames(count: 0, in: .zero).isEmpty)
    }

    @Test func badgesScaleWithTheirRow() {
        // A tick is placed from board units, the badge drawn from the row
        // on screen: both must agree after scaling.
        let smallRowBadge = ScreenDrawingLessonLayout.badgeCenter(inStepRow: CGRect(x: 0, y: 0, width: 100, height: 40))
        let doubledRowBadge = ScreenDrawingLessonLayout.badgeCenter(inStepRow: CGRect(x: 0, y: 0, width: 200, height: 80))
        #expect(abs(smallRowBadge.x - 18) < 0.0001)
        #expect(smallRowBadge.y == 20)
        #expect(abs(doubledRowBadge.x - smallRowBadge.x * 2) < 0.0001)
        #expect(doubledRowBadge.y == smallRowBadge.y * 2)
        let textRect = ScreenDrawingLessonLayout.textRect(inStepRow: CGRect(x: 0, y: 0, width: 100, height: 40))
        #expect(abs(textRect.minX - 38) < 0.0001)
    }
}
