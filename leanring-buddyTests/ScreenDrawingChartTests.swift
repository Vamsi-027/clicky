//
//  ScreenDrawingChartTests.swift
//  leanring-buddyTests
//
//  Checks charts and math on whiteboard cards: the chart, table and
//  formula lines the model writes, and the geometry Clicky works out for
//  bars, lines, pies and tables.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingChartTests {

    // MARK: - Script Lines

    @Test func parsesChartsWithTitlesAndUnits() {
        #expect(ScreenDrawingLineParser.parse(#"bars("cpu use", "mon", 3, "tue", 5)"#)
            == .command(.boardChart(
                kind: .bar, title: "cpu use",
                items: [ScreenDrawingChartItem(label: "mon", value: 3), ScreenDrawingChartItem(label: "tue", value: 5)],
                unit: nil, column: nil, row: nil
            )))
        #expect(ScreenDrawingLineParser.parse(#"pie("rent", 40, "food", 25, unit: "%")"#)
            == .command(.boardChart(
                kind: .pie, title: nil,
                items: [ScreenDrawingChartItem(label: "rent", value: 40), ScreenDrawingChartItem(label: "food", value: 25)],
                unit: "%", column: nil, row: nil
            )))
        #expect(ScreenDrawingLineParser.parse(#"trend("jan", 1, col: 2, row: 1)"#)
            == .command(.boardChart(
                kind: .line, title: nil,
                items: [ScreenDrawingChartItem(label: "jan", value: 1)],
                unit: nil, column: 2, row: 1
            )))
        if case .ignored = ScreenDrawingLineParser.parse(#"bars("no numbers")"#) {
        } else {
            Issue.record("a chart with no numbers should be ignored")
        }
    }

    @Test func parsesTablesAndFormulas() {
        #expect(ScreenDrawingLineParser.parse(#"table("plan | price", "free | $0", "  |  ")"#)
            == .command(.boardTable(rows: [["plan", "price"], ["free", "$0"]], column: nil, row: nil)))
        #expect(ScreenDrawingLineParser.parse(#"formula("E = mc^2")"#)
            == .command(.boardFormula(text: "E = mc^2", x: nil, y: nil, column: nil, row: nil)))
        #expect(ScreenDrawingLineParser.parse(#"formula(300, 120, "x = 2")"#)
            == .command(.boardFormula(text: "x = 2", x: 300, y: 120, column: nil, row: nil)))
        #expect(ScreenDrawingCommand.boardTable(rows: [["a"]], column: nil, row: nil).isMark)
    }

    // MARK: - Geometry

    @Test func chartAreaIsTheBoardOrOneCell() {
        #expect(ScreenDrawingChartLayout.areaInBoardUnits(column: nil, row: nil, columnCount: 3, rowCount: 2)
            == CGRect(x: 16, y: 12, width: 568, height: 336))
        #expect(ScreenDrawingChartLayout.areaInBoardUnits(column: 2, row: 1, columnCount: 3, rowCount: 2)
            == CGRect(x: 210, y: 10, width: 180, height: 160))
    }

    @Test func barsShareABaselineAndScaleToTheLargest() {
        let chartRect = CGRect(x: 0, y: 0, width: 300, height: 246)
        // Plot area: 22 on top for numbers, 24 below for names → y 22 to 222.
        #expect(ScreenDrawingChartLayout.barFrames(for: [50, 100, 0], in: chartRect) == [
            CGRect(x: 18.75, y: 122, width: 62.5, height: 100),
            CGRect(x: 118.75, y: 22, width: 62.5, height: 200),
            CGRect(x: 218.75, y: 222, width: 62.5, height: 0),
        ])
        #expect(ScreenDrawingChartLayout.barFrames(for: [], in: chartRect).isEmpty)
    }

    @Test func linePointsSpreadAcrossAndFillTheHeight() {
        let chartRect = CGRect(x: 0, y: 0, width: 300, height: 246)
        #expect(ScreenDrawingChartLayout.linePoints(for: [1, 3, 2], in: chartRect) == [
            CGPoint(x: 16, y: 222), CGPoint(x: 150, y: 22), CGPoint(x: 284, y: 122),
        ])
        #expect(ScreenDrawingChartLayout.linePoints(for: [5, 5], in: chartRect) == [
            CGPoint(x: 16, y: 122), CGPoint(x: 284, y: 122),
        ])
        #expect(ScreenDrawingChartLayout.linePoints(for: [7], in: chartRect) == [CGPoint(x: 150, y: 122)])
    }

    @Test func pieSlicesStartAtTwelveAndShareTheCircle() {
        let sliceAngles = ScreenDrawingChartLayout.pieSliceAngles(for: [1, 1, 2])
        let expectedAngles: [(Double, Double)] = [(-Double.pi / 2, 0), (0, Double.pi / 2), (Double.pi / 2, 3 * Double.pi / 2)]
        #expect(sliceAngles.count == 3)
        for (sliceAngle, expectedAngle) in zip(sliceAngles, expectedAngles) {
            #expect(abs(sliceAngle.start - expectedAngle.0) < 0.0001)
            #expect(abs(sliceAngle.end - expectedAngle.1) < 0.0001)
        }
        #expect(ScreenDrawingChartLayout.pieSliceAngles(for: [0, -3]).isEmpty)
    }

    @Test func manySlicesFoldIntoOther() {
        let items = ["a", "b", "c", "d", "e", "f", "g"].enumerated().map { itemIndex, itemLabel in
            ScreenDrawingChartItem(label: itemLabel, value: Double(7 - itemIndex))
        }
        let foldedItems = ScreenDrawingChartLayout.foldedPieItems(items)
        #expect(foldedItems.map(\.label) == ["a", "b", "c", "d", "e", "other"])
        #expect(foldedItems.last?.value == 3)
    }

    @Test func piecesTakeTurns() {
        #expect(ScreenDrawingChartLayout.pieceProgress(index: 1, count: 4, revealProgress: 0.5) == 1)
        #expect(abs(ScreenDrawingChartLayout.pieceProgress(index: 1, count: 4, revealProgress: 0.3) - 0.2) < 0.0001)
        #expect(ScreenDrawingChartLayout.pieceProgress(index: 1, count: 4, revealProgress: 0.1) == 0)
    }

    @Test func valuesReadWithTheirUnits() {
        #expect(ScreenDrawingChartLayout.valueText(40, unit: nil) == "40")
        #expect(ScreenDrawingChartLayout.valueText(3.14159, unit: nil) == "3.1")
        #expect(ScreenDrawingChartLayout.valueText(40, unit: "%") == "40%")
        #expect(ScreenDrawingChartLayout.valueText(12, unit: "$") == "$12")
        #expect(ScreenDrawingChartLayout.valueText(3, unit: "GB") == "3 GB")
    }

    @Test func tableRowsAreCenteredAndCapped() {
        #expect(ScreenDrawingChartLayout.tableRowFrames(rowCount: 3, in: CGRect(x: 0, y: 0, width: 300, height: 90)) == [
            CGRect(x: 0, y: 0, width: 300, height: 30),
            CGRect(x: 0, y: 30, width: 300, height: 30),
            CGRect(x: 0, y: 60, width: 300, height: 30),
        ])
        #expect(ScreenDrawingChartLayout.tableRowFrames(rowCount: 2, in: CGRect(x: 0, y: 0, width: 300, height: 200)).map(\.minY) == [60, 100])
    }

    @Test func yesAndNoCellsBecomeMarks() {
        #expect(ScreenDrawingChartLayout.yesOrNoAnswer(in: "Yes") == true)
        #expect(ScreenDrawingChartLayout.yesOrNoAnswer(in: " ✗ ") == false)
        #expect(ScreenDrawingChartLayout.yesOrNoAnswer(in: "maybe") == nil)
    }

    // MARK: - Formulas

    @Test func formulasRaiseAndLower() {
        typealias Piece = ScreenDrawingFormulaText.Piece
        #expect(ScreenDrawingFormulaText.pieces(from: "a^2 + b_1") == [
            Piece(text: "a", position: .normal), Piece(text: "2", position: .superscript),
            Piece(text: " + b", position: .normal), Piece(text: "1", position: .subscript),
        ])
        #expect(ScreenDrawingFormulaText.pieces(from: "x^{n+1}") == [
            Piece(text: "x", position: .normal), Piece(text: "n+1", position: .superscript),
        ])
        #expect(ScreenDrawingFormulaText.pieces(from: "x^") == [Piece(text: "x^", position: .normal)])
    }

    @Test func formulasUseRealSymbols() {
        #expect(ScreenDrawingFormulaText.replacingSymbols(in: "sqrt(x) >= pi") == "√(x) ≥ π")
        #expect(ScreenDrawingFormulaText.replacingSymbols(in: "2*3 != pin") == "2×3 ≠ pin")
    }
}
