//
//  ScreenDrawingDiagramTests.swift
//  leanring-buddyTests
//
//  Checks living diagrams on whiteboard cards: the named-box lines the
//  model writes, how Clicky lays boxes and links out itself, and the
//  timing of a flowing dot and a lit-up box.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingDiagramTests {

    // MARK: - Script Lines

    @Test func parsesNamedBoxesWithAndWithoutACell() {
        #expect(ScreenDrawingLineParser.parse(#"node("dns", "DNS server", col: 2, row: 1)"#)
            == .command(.boardBox(name: "dns", text: "DNS server", column: 2, row: 1)))
        #expect(ScreenDrawingLineParser.parse(#"node("browser")"#)
            == .command(.boardBox(name: "browser", text: "browser", column: nil, row: nil)))
        #expect(ScreenDrawingLineParser.parse(#"box("cache", "a cache")"#)
            == .command(.boardBox(name: "cache", text: "a cache", column: nil, row: nil)))
    }

    @Test func boxWithNumbersIsStillAFrame() {
        #expect(ScreenDrawingLineParser.parse("box(1, 2, 3, 4)")
            == .command(.frame(x: 1, y: 2, width: 3, height: 4, label: nil)))
    }

    @Test func parsesBoardGrid() {
        #expect(ScreenDrawingLineParser.parse(#"board("loading", cols: 4, rows: 1)"#)
            == .command(.board(title: "loading", columnCount: 4, rowCount: 1)))
    }

    @Test func parsesLinksFlowsFocusAndTies() {
        #expect(ScreenDrawingLineParser.parse(#"link("a", "b", "asks")"#)
            == .command(.boardLink(fromName: "a", toName: "b", label: "asks")))
        #expect(ScreenDrawingLineParser.parse(#"connect("a", "b")"#)
            == .command(.boardLink(fromName: "a", toName: "b", label: nil)))
        #expect(ScreenDrawingLineParser.parse(#"flow("a", "b", "request")"#)
            == .command(.boardFlow(fromName: "a", toName: "b", label: "request")))
        #expect(ScreenDrawingLineParser.parse(#"focus("a")"#)
            == .command(.boardFocus(name: "a")))
        #expect(ScreenDrawingLineParser.parse(#"tie("dns", 10, 20, 80, 30, "Wi-Fi")"#)
            == .command(.boardTie(name: "dns", x: 10, y: 20, width: 80, height: 30, label: "Wi-Fi")))
    }

    @Test func numberFormsKeepTheirOldMeaning() {
        #expect(ScreenDrawingLineParser.parse("connect(1, 2, 3, 4)")
            == .command(.arrow(fromX: 1, fromY: 2, toX: 3, toY: 4, label: nil)))
        #expect(ScreenDrawingLineParser.parse("focus(1, 2, 3, 4)")
            == .command(.spotlight(x: 1, y: 2, width: 3, height: 4)))
    }

    @Test func diagramLinesAreMarks() {
        #expect(ScreenDrawingCommand.boardBox(name: "a", text: "a", column: nil, row: nil).isMark)
        #expect(ScreenDrawingCommand.boardFlow(fromName: "a", toName: "b", label: nil).isMark)
        #expect(ScreenDrawingCommand.boardFocus(name: "a").isMark)
    }

    // MARK: - Grid And Boxes

    @Test func gridDefaultsAndLimits() {
        let defaultGrid = ScreenDrawingBoardDiagramLayout.gridSize(columnCount: nil, rowCount: nil)
        #expect(defaultGrid.columnCount == 3)
        #expect(defaultGrid.rowCount == 2)
        let clampedGrid = ScreenDrawingBoardDiagramLayout.gridSize(columnCount: 9, rowCount: 0)
        #expect(clampedGrid.columnCount == 6)
        #expect(clampedGrid.rowCount == 1)
    }

    @Test func boxesWithoutACellFillTheGridInReadingOrder() {
        let firstCell = ScreenDrawingBoardDiagramLayout.cell(
            requestedColumn: nil, requestedRow: nil, usedCells: [], columnCount: 3, rowCount: 2
        )
        #expect(firstCell == ScreenDrawingBoardGridCell(column: 1, row: 1))
        let secondCell = ScreenDrawingBoardDiagramLayout.cell(
            requestedColumn: nil, requestedRow: nil, usedCells: [firstCell], columnCount: 3, rowCount: 2
        )
        #expect(secondCell == ScreenDrawingBoardGridCell(column: 2, row: 1))
        let cellWhenFull = ScreenDrawingBoardDiagramLayout.cell(
            requestedColumn: nil,
            requestedRow: nil,
            usedCells: [ScreenDrawingBoardGridCell(column: 1, row: 1), ScreenDrawingBoardGridCell(column: 2, row: 1)],
            columnCount: 2,
            rowCount: 1
        )
        #expect(cellWhenFull == ScreenDrawingBoardGridCell(column: 2, row: 1))
    }

    @Test func requestedCellIsKeptOnTheGrid() {
        let requestedCell = ScreenDrawingBoardDiagramLayout.cell(
            requestedColumn: 5, requestedRow: nil, usedCells: [], columnCount: 3, rowCount: 2
        )
        #expect(requestedCell == ScreenDrawingBoardGridCell(column: 3, row: 1))
    }

    @Test func shortBoxIsCenteredInItsCell() {
        // 3 x 2 grid: cells are 200 x 180 units; "dns" gets the smallest box.
        let boxFrame = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(
            text: "dns", cell: ScreenDrawingBoardGridCell(column: 1, row: 1), columnCount: 3, rowCount: 2
        )
        #expect(boxFrame == CGRect(x: 52, y: 68, width: 96, height: 44))
    }

    @Test func longBoxWrapsAndStaysInsideItsCell() {
        let longText = String(repeating: "a", count: 40)
        let boxFrame = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(
            text: longText, cell: ScreenDrawingBoardGridCell(column: 2, row: 2), columnCount: 3, rowCount: 2
        )
        // 15 letters a line → 3 lines.
        #expect(boxFrame.width == 163)
        #expect(boxFrame.height == 85)
        #expect(boxFrame.midX == 300)
        #expect(boxFrame.midY == 270)
        #expect(CGRect(x: 200, y: 180, width: 200, height: 180).contains(boxFrame))
    }

    // MARK: - Links

    @Test func linkRunsFromEdgeToEdge() {
        let leftBox = CGRect(x: 0, y: 0, width: 100, height: 50)
        let rightBox = CGRect(x: 200, y: 0, width: 100, height: 50)
        let linkEnds = ScreenDrawingBoardDiagramLayout.linkEndpoints(from: leftBox, to: rightBox, gap: 6)
        #expect(abs(linkEnds.start.x - 106) < 0.001)
        #expect(abs(linkEnds.start.y - 25) < 0.001)
        #expect(abs(linkEnds.end.x - 194) < 0.001)
        #expect(abs(linkEnds.end.y - 25) < 0.001)
    }

    @Test func linkLeavesThroughTheTopOrBottomForABoxAbove() {
        let lowerBox = CGRect(x: 0, y: 100, width: 100, height: 50)
        let point = ScreenDrawingBoardDiagramLayout.pointOnEdge(of: lowerBox, toward: CGPoint(x: 50, y: 0), gap: 0)
        #expect(abs(point.x - 50) < 0.001)
        #expect(abs(point.y - 100) < 0.001)
    }

    @Test func boxNamesMatchLooselyOrByTheirWords() {
        let namesInOrder = ["browser", "dns"]
        let textsByName = ["browser": "your browser", "dns": "DNS server"]
        #expect(ScreenDrawingBoardDiagramLayout.boxName(matching: "DNS", namesInOrder: namesInOrder, textsByName: textsByName) == "dns")
        #expect(ScreenDrawingBoardDiagramLayout.boxName(matching: "Your Browser", namesInOrder: namesInOrder, textsByName: textsByName) == "browser")
        #expect(ScreenDrawingBoardDiagramLayout.boxName(matching: "web", namesInOrder: namesInOrder, textsByName: textsByName) == nil)
        #expect(ScreenDrawingBoardDiagramLayout.boxName(matching: " ", namesInOrder: namesInOrder, textsByName: textsByName) == nil)
    }

    // MARK: - Flow Timing

    private func revealProgress(afterSeconds elapsedSeconds: Double, of durationInSeconds: Double) -> Double {
        elapsedSeconds / durationInSeconds
    }

    @Test func dotTravelsEachTripThenStops() {
        let flowDuration = ScreenDrawingFlowTiming.flowDurationInSeconds
        #expect(ScreenDrawingFlowTiming.dotTravelFraction(atRevealProgress: 0) == 0)
        let halfwayThroughFirstTrip = ScreenDrawingFlowTiming.dotTravelFraction(
            atRevealProgress: revealProgress(afterSeconds: 0.55, of: flowDuration)
        )
        #expect(halfwayThroughFirstTrip.map { abs($0 - 0.5) < 0.01 } == true)
        #expect(ScreenDrawingFlowTiming.dotTravelFraction(
            atRevealProgress: revealProgress(afterSeconds: 2.5, of: flowDuration)
        ) == nil)
    }

    @Test func destinationLightsUpOnArrival() {
        let flowDuration = ScreenDrawingFlowTiming.flowDurationInSeconds
        #expect(ScreenDrawingFlowTiming.destinationGlowStrength(
            atRevealProgress: revealProgress(afterSeconds: 1.1, of: flowDuration)
        ) > 0.99)
        #expect(ScreenDrawingFlowTiming.destinationGlowStrength(
            atRevealProgress: revealProgress(afterSeconds: 0.5, of: flowDuration)
        ) == 0)
        #expect(ScreenDrawingFlowTiming.destinationGlowStrength(atRevealProgress: 1) == 0)
    }

    @Test func focusRisesHoldsAndFades() {
        let glowDuration = ScreenDrawingFlowTiming.boxGlowDurationInSeconds
        #expect(ScreenDrawingFlowTiming.boxGlowStrength(atRevealProgress: 0) == 0)
        #expect(abs(ScreenDrawingFlowTiming.boxGlowStrength(
            atRevealProgress: revealProgress(afterSeconds: 0.125, of: glowDuration)
        ) - 0.5) < 0.01)
        #expect(ScreenDrawingFlowTiming.boxGlowStrength(atRevealProgress: 0.5) == 1)
        #expect(ScreenDrawingFlowTiming.boxGlowStrength(atRevealProgress: 1) == 0)
    }
}
