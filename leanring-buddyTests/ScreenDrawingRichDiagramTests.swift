//
//  ScreenDrawingRichDiagramTests.swift
//  leanring-buddyTests
//
//  Checks richer whiteboard diagrams: box shapes and icons the model
//  names, groups around boxes, and links that bend around boxes in the way.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingRichDiagramTests {

    // MARK: - Script Lines

    @Test func parsesShapeAndIconOnANamedBox() {
        #expect(ScreenDrawingLineParser.parse(#"node("db", "orders", shape: "database", icon: "lock")"#)
            == .command(.boardBox(name: "db", text: "orders", column: nil, row: nil, style: "database", iconWord: "lock")))
        // "kind" means the shape too, and bare words work.
        #expect(ScreenDrawingLineParser.parse(#"node("web", "the internet", col: 2, row: 1, kind: cloud)"#)
            == .command(.boardBox(name: "web", text: "the internet", column: 2, row: 1, style: "cloud", iconWord: nil)))
    }

    @Test func parsesGroups() {
        #expect(ScreenDrawingLineParser.parse(#"group("your mac", "browser", "dns")"#)
            == .command(.boardGroup(label: "your mac", memberNames: ["browser", "dns"])))
        #expect(ScreenDrawingCommand.boardGroup(label: nil, memberNames: ["a"]).isMark)
        // A group needs at least one box.
        if case .ignored = ScreenDrawingLineParser.parse(#"group("lonely")"#) {
        } else {
            Issue.record("a group with no boxes should be ignored")
        }
    }

    // MARK: - Shapes And Icons

    @Test func boxStylesByNameAndSynonym() {
        #expect(ScreenDrawingBoardBoxStyle.named("Database") == .database)
        #expect(ScreenDrawingBoardBoxStyle.named("db") == .database)
        #expect(ScreenDrawingBoardBoxStyle.named("internet") == .cloud)
        #expect(ScreenDrawingBoardBoxStyle.named("decision") == .diamond)
        #expect(ScreenDrawingBoardBoxStyle.named("user") == .person)
        #expect(ScreenDrawingBoardBoxStyle.named("banana") == .box)
        #expect(ScreenDrawingBoardBoxStyle.named(nil) == .box)
        #expect(ScreenDrawingBoardBoxStyle.person.defaultIconWord == "person")
        #expect(ScreenDrawingBoardBoxStyle.cloud.defaultIconWord == nil)
    }

    @Test func iconWordsBecomeSymbolNames() {
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: "server") == "server.rack")
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: "the Servers") == "server.rack")
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: "tray.full") == "tray.full")
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: "banana") == nil)
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: " ") == nil)
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: nil) == nil)
    }

    @Test func diamondsGrowToFitTheirWords() {
        let cell = ScreenDrawingBoardGridCell(column: 1, row: 1)
        let plainBox = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(text: "a", cell: cell, columnCount: 3, rowCount: 2)
        let diamond = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(text: "a", cell: cell, columnCount: 3, rowCount: 2, style: .diamond)
        // 96 x 44 for a plain box; a diamond is 1.4 x as wide, 1.7 x as tall.
        #expect(plainBox.width == 96)
        #expect(plainBox.height == 44)
        #expect(abs(diamond.width - 134.4) < 0.01)
        #expect(abs(diamond.height - 74.8) < 0.01)
        // Still centered in the cell (200 x 180 units).
        #expect(abs(diamond.midX - 100) < 0.01)
        #expect(abs(diamond.midY - 90) < 0.01)
    }

    @Test func anIconLeavesLessRoomForWords() {
        let cell = ScreenDrawingBoardGridCell(column: 1, row: 1)
        // 15 letters fit on one line without an icon, 12 with one.
        let withoutIcon = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(text: "dns server here", cell: cell, columnCount: 3, rowCount: 2)
        let withIcon = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(text: "dns server here", cell: cell, columnCount: 3, rowCount: 2, hasIcon: true)
        #expect(withoutIcon.height == 44)
        #expect(withIcon.height == 64)
    }

    // MARK: - Groups

    @Test func groupFrameWrapsItsBoxesWithRoomForItsName() {
        let boxFrames = [CGRect(x: 0, y: 0, width: 100, height: 40), CGRect(x: 200, y: 0, width: 100, height: 40)]
        #expect(ScreenDrawingBoardDiagramLayout.groupFrame(aroundBoxFrames: boxFrames, isTopEdgeAtMaxY: true)
            == CGRect(x: -14, y: -14, width: 328, height: 88))
        #expect(ScreenDrawingBoardDiagramLayout.groupFrame(aroundBoxFrames: boxFrames, isTopEdgeAtMaxY: false)
            == CGRect(x: -14, y: -34, width: 328, height: 88))
        #expect(ScreenDrawingBoardDiagramLayout.groupFrame(aroundBoxFrames: [], isTopEdgeAtMaxY: true) == nil)
    }

    // MARK: - Routes

    @Test func linkIsStraightWhenNothingIsInTheWay() {
        let route = ScreenDrawingBoardDiagramLayout.linkRoute(
            from: CGRect(x: 0, y: 0, width: 100, height: 40),
            to: CGRect(x: 300, y: 0, width: 100, height: 40),
            avoiding: [CGRect(x: 150, y: 200, width: 100, height: 40)]
        )
        #expect(route.count == 2)
    }

    @Test func linkBendsOnceAroundABoxOnTheDiagonal() {
        // From bottom-left to top-right (y up), with a box in the middle.
        let route = ScreenDrawingBoardDiagramLayout.linkRoute(
            from: CGRect(x: 0, y: 0, width: 100, height: 40),
            to: CGRect(x: 300, y: 200, width: 100, height: 40),
            avoiding: [CGRect(x: 150, y: 100, width: 100, height: 40)]
        )
        #expect(route == [CGPoint(x: 106, y: 20), CGPoint(x: 350, y: 20), CGPoint(x: 350, y: 194)])
    }

    @Test func linkGoesAroundABoxBetweenTwoInARow() {
        let route = ScreenDrawingBoardDiagramLayout.linkRoute(
            from: CGRect(x: 0, y: 0, width: 100, height: 40),
            to: CGRect(x: 300, y: 0, width: 100, height: 40),
            avoiding: [CGRect(x: 150, y: 0, width: 100, height: 40)]
        )
        // Up out of the first box, along a lane above every box, down into
        // the second.
        #expect(route == [
            CGPoint(x: 50, y: 46), CGPoint(x: 50, y: 56),
            CGPoint(x: 350, y: 56), CGPoint(x: 350, y: 46),
        ])
    }

    @Test func pointsAlongARouteGoByLength() {
        let route = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]
        #expect(ScreenDrawingBoardDiagramLayout.point(atFraction: 0, along: route) == CGPoint(x: 0, y: 0))
        #expect(ScreenDrawingBoardDiagramLayout.point(atFraction: 0.5, along: route) == CGPoint(x: 10, y: 0))
        #expect(ScreenDrawingBoardDiagramLayout.point(atFraction: 0.75, along: route) == CGPoint(x: 10, y: 5))
        #expect(ScreenDrawingBoardDiagramLayout.point(atFraction: 1, along: route) == CGPoint(x: 10, y: 10))
        #expect(ScreenDrawingBoardDiagramLayout.point(atFraction: 0.5, along: []) == .zero)
    }
}
