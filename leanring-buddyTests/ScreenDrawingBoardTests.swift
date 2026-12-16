//
//  ScreenDrawingBoardTests.swift
//  leanring-buddyTests
//
//  Checks whiteboard cards: the board lines the model writes, how board
//  units map onto the card, and that the card goes on calm space.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingBoardTests {

    // MARK: - Script Lines

    @Test func parsesBoardNodeAndEndBoard() {
        #expect(ScreenDrawingLineParser.parse(#"board("how dns works")"#)
            == .command(.board(title: "how dns works")))
        #expect(ScreenDrawingLineParser.parse("board()") == .command(.board(title: nil)))
        #expect(ScreenDrawingLineParser.parse(#"node(20, 150, 130, 60, "your browser")"#)
            == .command(.boardNode(x: 20, y: 150, width: 130, height: 60, text: "your browser")))
        #expect(ScreenDrawingLineParser.parse("endBoard()") == .command(.endBoard))
    }

    @Test func nodeWithoutWordsIsSkipped() {
        if case .command = ScreenDrawingLineParser.parse("node(20, 150, 130, 60)") {
            Issue.record("a node needs words")
        }
    }

    @Test func boardIsAMarkAndEndBoardIsNot() {
        #expect(ScreenDrawingCommand.board(title: nil).isMark)
        #expect(ScreenDrawingCommand.boardNode(x: 0, y: 0, width: 10, height: 10, text: "a").isMark)
        #expect(ScreenDrawingCommand.endBoard.isMark == false)
    }

    // MARK: - Layout

    @Test func boardUnitsMapOntoTheCardsDrawingArea() {
        let displayFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let layout = ScreenDrawingBoard.layout(
            cardTopLeftInDisplayPoints: CGPoint(x: 100, y: 50),
            pointsPerUnit: 1,
            displayFrame: displayFrame
        )
        // Card top edge is 50 points below the display's top (AppKit: y up).
        #expect(layout.cardFrame.maxY == 982 - 50)
        #expect(layout.cardFrame.minX == 100)

        let boardTopLeft = layout.appKitPoint(forBoardUnitPoint: .zero)
        #expect(boardTopLeft.x == layout.drawingAreaFrame.minX)
        #expect(boardTopLeft.y == layout.drawingAreaFrame.maxY)

        let boardBottomRight = layout.appKitPoint(forBoardUnitPoint: CGPoint(x: 600, y: 360))
        #expect(boardBottomRight.x == layout.drawingAreaFrame.maxX)
        #expect(boardBottomRight.y == layout.drawingAreaFrame.minY)
        // The drawing area sits under the title, inside the card.
        #expect(layout.cardFrame.contains(layout.drawingAreaFrame))
        #expect(layout.cardFrame.maxY - layout.drawingAreaFrame.maxY >= ScreenDrawingBoard.titleHeightInPoints)
    }

    @Test func pointsOffTheBoardAreKeptOnIt() {
        let layout = ScreenDrawingBoard.layout(
            cardTopLeftInDisplayPoints: CGPoint(x: 0, y: 0),
            pointsPerUnit: 1,
            displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982)
        )
        let farOffPoint = layout.appKitPoint(forBoardUnitPoint: CGPoint(x: 5_000, y: -300))
        #expect(layout.drawingAreaFrame.insetBy(dx: -0.5, dy: -0.5).contains(farOffPoint))
    }

    @Test func boardShrinksOnASmallDisplay() {
        #expect(ScreenDrawingBoard.pointsPerUnit(forDisplaySize: CGSize(width: 2560, height: 1440)) == 1)
        #expect(ScreenDrawingBoard.pointsPerUnit(forDisplaySize: CGSize(width: 1024, height: 640)) < 1)
    }

    // MARK: - Calm Space

    /// A display whose left half is busy (text) and right half plain.
    private func busyLeftHalfGrid(displaySize: CGSize) -> ScreenBusynessGrid {
        let cellSize = ScreenDrawingBoardPlacement.cellSizeInPoints
        let columnCount = Int(ceil(displaySize.width / cellSize))
        let rowCount = Int(ceil(displaySize.height / cellSize))
        var busynessValues: [Double] = []
        for _ in 0..<rowCount {
            for column in 0..<columnCount {
                busynessValues.append(column < columnCount / 2 ? 40 : 0)
            }
        }
        return ScreenBusynessGrid(columnCount: columnCount, rowCount: rowCount, cellSizeInPoints: cellSize, busynessValues: busynessValues)
    }

    @Test func cardGoesOnThePlainSideOfTheScreen() {
        let displaySize = CGSize(width: 1512, height: 982)
        let cardSize = ScreenDrawingBoard.cardSize(pointsPerUnit: 1)
        let cardTopLeft = ScreenDrawingBoardPlacement.bestCardTopLeft(
            cardSize: cardSize,
            displaySize: displaySize,
            busynessGrid: busyLeftHalfGrid(displaySize: displaySize),
            occupiedAreas: [],
            preferredCenter: CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)
        )
        #expect(cardTopLeft.x >= displaySize.width / 2 - 1)
        #expect(cardTopLeft.x + cardSize.width <= displaySize.width - ScreenDrawingBoard.displayMarginInPoints + 0.5)
    }

    @Test func cardStaysOffWhatTheReplyMarked() {
        let displaySize = CGSize(width: 1512, height: 982)
        let cardSize = ScreenDrawingBoard.cardSize(pointsPerUnit: 1)
        let ringedArea = CGRect(x: 600, y: 300, width: 300, height: 200)
        let cardTopLeft = ScreenDrawingBoardPlacement.bestCardTopLeft(
            cardSize: cardSize,
            displaySize: displaySize,
            busynessGrid: nil,
            occupiedAreas: [ringedArea],
            preferredCenter: CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)
        )
        let cardFrame = CGRect(origin: cardTopLeft, size: cardSize)
        #expect(!cardFrame.intersects(ringedArea))
    }

    @Test func withNothingToGoOnTheCardIsCentered() {
        let displaySize = CGSize(width: 1512, height: 982)
        let cardSize = ScreenDrawingBoard.cardSize(pointsPerUnit: 1)
        let cardTopLeft = ScreenDrawingBoardPlacement.bestCardTopLeft(
            cardSize: cardSize,
            displaySize: displaySize,
            busynessGrid: nil,
            occupiedAreas: [],
            preferredCenter: CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)
        )
        #expect(abs(cardTopLeft.x + cardSize.width / 2 - displaySize.width / 2) <= ScreenDrawingBoardPlacement.cellSizeInPoints)
        #expect(abs(cardTopLeft.y + cardSize.height / 2 - displaySize.height / 2) <= ScreenDrawingBoardPlacement.cellSizeInPoints)
    }

    @Test func busynessGridSeesTextureAndNotPlainBackground() {
        // 40 x 20 pixels at 4 points each: left half stripes, right half flat.
        var pixels: [Float] = []
        for _ in 0..<20 {
            for column in 0..<40 {
                pixels.append(column < 20 ? (column % 2 == 0 ? 0 : 1) : 0.5)
            }
        }
        let grayscalePicture = GrayscalePixelBuffer(width: 40, height: 20, pixels: pixels)
        let grid = ScreenDrawingBoardPlacement.busynessGrid(
            grayscalePicture: grayscalePicture,
            pointsPerPixel: 4,
            pictureRegionInDisplayPoints: CGRect(x: 0, y: 0, width: 160, height: 80),
            displaySize: CGSize(width: 160, height: 80)
        )
        #expect(grid.busyness(column: 0, row: 0) > 0.3)
        #expect(grid.busyness(column: grid.columnCount - 1, row: 0) < 0.01)
    }
}
