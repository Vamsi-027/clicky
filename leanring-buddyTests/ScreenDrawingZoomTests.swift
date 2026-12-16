//
//  ScreenDrawingZoomTests.swift
//  leanring-buddyTests
//
//  Checks zoom and callouts: the script lines, how much a lens enlarges,
//  where the lens goes, which pixels it shows, and the legend's rows.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingZoomTests {

    // MARK: - Script Lines

    @Test func parsesZoomAndItsAliases() {
        #expect(ScreenDrawingLineParser.parse(#"zoom(100, 40, 30, 20, "the wi-fi icon")"#)
            == .command(.zoom(x: 100, y: 40, width: 30, height: 20, label: "the wi-fi icon")))
        #expect(ScreenDrawingLineParser.parse("magnify(10, 10, 50, 50)")
            == .command(.zoom(x: 10, y: 10, width: 50, height: 50, label: nil)))
        if case .ignored = ScreenDrawingLineParser.parse("zoom(10, 10, 0, 50)") {
        } else {
            Issue.record("a zoom with no width should be ignored")
        }
        #expect(ScreenDrawingCommand.zoom(x: 0, y: 0, width: 1, height: 1, label: nil).isMark)
    }

    @Test func parsesCalloutsWhichNeedWords() {
        #expect(ScreenDrawingLineParser.parse(#"callout(200, 10, 80, 24, "your open tabs")"#)
            == .command(.callout(x: 200, y: 10, width: 80, height: 24, text: "your open tabs")))
        #expect(ScreenDrawingLineParser.parse(#"annotate(1, 2, 3, 4, "sidebar")"#)
            == .command(.callout(x: 1, y: 2, width: 3, height: 4, text: "sidebar")))
        if case .ignored = ScreenDrawingLineParser.parse("callout(200, 10, 80, 24)") {
        } else {
            Issue.record("a callout without words should be ignored")
        }
        #expect(ScreenDrawingCommand.callout(x: 0, y: 0, width: 1, height: 1, text: "a").isMark)
    }

    // MARK: - How Much A Lens Enlarges

    @Test func smallThingsAreEnlargedThreeTimes() {
        #expect(ScreenDrawingZoomLayout.magnification(forSourceSize: CGSize(width: 40, height: 30)) == 3)
        #expect(ScreenDrawingZoomLayout.lensSize(forSourceSize: CGSize(width: 40, height: 30)) == CGSize(width: 120, height: 90))
    }

    @Test func widerThingsAreEnlargedAsMuchAsTheLensAllows() {
        // 340 / 200 = 1.7 across, 240 / 100 = 2.4 down: the smaller wins.
        let lensSize = ScreenDrawingZoomLayout.lensSize(forSourceSize: CGSize(width: 200, height: 100))
        #expect(abs(lensSize.width - 340) < 0.001)
        #expect(abs(lensSize.height - 170) < 0.001)
    }

    @Test func tooBigAnAreaIsCutDownAroundItsMiddle() {
        let clampedRect = ScreenDrawingZoomLayout.clampedSourceRect(CGRect(x: 0, y: 0, width: 500, height: 300))
        #expect(abs(clampedRect.width - 340 / 1.5) < 0.001)
        #expect(abs(clampedRect.height - 160) < 0.001)
        #expect(abs(clampedRect.midX - 250) < 0.001)
        #expect(abs(clampedRect.midY - 150) < 0.001)
        #expect(ScreenDrawingZoomLayout.magnification(forSourceSize: clampedRect.size) >= 1.5 - 0.001)

        let smallRect = CGRect(x: 10, y: 20, width: 40, height: 30)
        #expect(ScreenDrawingZoomLayout.clampedSourceRect(smallRect) == smallRect)
    }

    // MARK: - Where The Lens Goes

    private let displayFrame = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func lensGoesRightOfTheThingWhenThereIsRoom() {
        let lensFrame = ScreenDrawingZoomLayout.lensFrame(
            sourceRect: CGRect(x: 100, y: 100, width: 50, height: 40),
            lensSize: CGSize(width: 150, height: 120),
            displayFrame: displayFrame,
            occupiedFrames: []
        )
        // 150 + 36 across; centered on the thing's middle (120) down.
        #expect(lensFrame == CGRect(x: 186, y: 60, width: 150, height: 120))
    }

    @Test func lensGoesLeftAtTheRightEdgeOfTheScreen() {
        // The right spot would be pushed back over the thing itself.
        let lensFrame = ScreenDrawingZoomLayout.lensFrame(
            sourceRect: CGRect(x: 900, y: 400, width: 50, height: 40),
            lensSize: CGSize(width: 150, height: 120),
            displayFrame: displayFrame,
            occupiedFrames: []
        )
        #expect(lensFrame == CGRect(x: 714, y: 360, width: 150, height: 120))
    }

    @Test func lensGoesBelowWhenBothSidesAreTaken() {
        let lensFrame = ScreenDrawingZoomLayout.lensFrame(
            sourceRect: CGRect(x: 480, y: 380, width: 40, height: 40),
            lensSize: CGSize(width: 120, height: 90),
            displayFrame: displayFrame,
            occupiedFrames: [
                CGRect(x: 570, y: 340, width: 200, height: 120),
                CGRect(x: 300, y: 340, width: 100, height: 120),
            ]
        )
        // Below in AppKit is a smaller y: 380 - 36 - 90 = 254.
        #expect(lensFrame == CGRect(x: 440, y: 254, width: 120, height: 90))
    }

    // MARK: - Which Pixels The Lens Shows

    @Test func pixelRectScalesDisplayPointsIntoThePicture() {
        let pixelRect = ScreenDrawingZoomLayout.pixelRect(
            forDisplayPointsRect: CGRect(x: 100, y: 50, width: 40, height: 20),
            pictureRegion: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: CGSize(width: 2000, height: 1600)
        )
        #expect(pixelRect == CGRect(x: 200, y: 100, width: 80, height: 40))
    }

    @Test func pixelRectKeepsOnlyThePartThePictureShows() {
        // A window crop that starts 100 points in: the box's left 20 points
        // aren't in the picture.
        let pixelRect = ScreenDrawingZoomLayout.pixelRect(
            forDisplayPointsRect: CGRect(x: 80, y: 10, width: 40, height: 20),
            pictureRegion: CGRect(x: 100, y: 0, width: 500, height: 400),
            pictureSize: CGSize(width: 1000, height: 800)
        )
        #expect(pixelRect == CGRect(x: 0, y: 20, width: 40, height: 40))
        #expect(ScreenDrawingZoomLayout.pixelRect(
            forDisplayPointsRect: CGRect(x: 700, y: 10, width: 40, height: 20),
            pictureRegion: CGRect(x: 100, y: 0, width: 500, height: 400),
            pictureSize: CGSize(width: 1000, height: 800)
        ) == nil)
    }

    // MARK: - The Callouts' Legend

    @Test func legendReservesRoomForSixRows() {
        // 6 rows of 34 and 5 gaps of 6.
        #expect(ScreenDrawingZoomLayout.legendColumnSize == CGSize(width: 280, height: 234))
    }

    @Test func legendRowsGoDownFromTheColumnsTop() {
        let columnFrame = CGRect(x: 100, y: 100, width: 280, height: 234)
        #expect(ScreenDrawingZoomLayout.legendRowFrame(index: 0, columnFrame: columnFrame) == CGRect(x: 100, y: 300, width: 280, height: 34))
        // 334 - 3 rows - 2 gaps = 220.
        #expect(ScreenDrawingZoomLayout.legendRowFrame(index: 2, columnFrame: columnFrame) == CGRect(x: 100, y: 220, width: 280, height: 34))
        // The last of six rows ends at the column's bottom.
        #expect(ScreenDrawingZoomLayout.legendRowFrame(index: 5, columnFrame: columnFrame).minY == columnFrame.minY)
    }
}
