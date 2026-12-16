//
//  ScreenDrawingPlacementTests.swift
//  leanring-buddyTests
//
//  Checks that marks hug and land on what they're about: ring loop shapes,
//  highlight and underline snapping onto text lines, notes moving off
//  marked things, and fading when the screen changes under a drawing.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingPlacementTests {

    // MARK: - Ring Loops

    private func isInsideLoop(_ point: CGPoint, _ geometry: ScreenDrawingMarkPathBuilder.RingLoopGeometry) -> Bool {
        let normalizedX = abs(Double((point.x - geometry.center.x) / geometry.radiusX))
        let normalizedY = abs(Double((point.y - geometry.center.y) / geometry.radiusY))
        return pow(normalizedX, geometry.roundnessExponent) + pow(normalizedY, geometry.roundnessExponent) <= 1.0001
    }

    @Test func wideRowGetsAPillThatHoldsItsCornersWithoutBallooning() {
        let fileRow = CGRect(x: 100, y: 200, width: 530, height: 18)
        let geometry = ScreenDrawingMarkPathBuilder.ringLoopGeometry(hugging: fileRow)
        #expect(geometry.roundnessExponent > 2)
        for corner in [
            CGPoint(x: fileRow.minX, y: fileRow.minY), CGPoint(x: fileRow.maxX, y: fileRow.minY),
            CGPoint(x: fileRow.minX, y: fileRow.maxY), CGPoint(x: fileRow.maxX, y: fileRow.maxY),
        ] {
            #expect(isInsideLoop(corner, geometry))
        }
        // An oval around the corners would reach about 1.4x past the row's
        // ends; the pill stays within a few dozen points.
        #expect(geometry.radiusX - fileRow.width / 2 < 40)
        #expect(geometry.radiusY < 25)
    }

    @Test func compactButtonGetsARounderLoopAroundItsCorners() {
        let button = CGRect(x: 10, y: 10, width: 60, height: 30)
        let geometry = ScreenDrawingMarkPathBuilder.ringLoopGeometry(hugging: button)
        #expect(geometry.roundnessExponent < 4)
        #expect(isInsideLoop(CGPoint(x: button.maxX, y: button.maxY), geometry))
        #expect(isInsideLoop(CGPoint(x: button.minX, y: button.minY), geometry))
    }

    // MARK: - Highlight Snapping

    // Three lines of text (AppKit: higher y is higher on screen).
    private let firstLine = CGRect(x: 100, y: 500, width: 400, height: 16)
    private let secondLine = CGRect(x: 100, y: 480, width: 380, height: 16)
    private let thirdLine = CGRect(x: 100, y: 460, width: 300, height: 16)

    @Test func highlightALineTooHighMovesOntoTheLineMeant() {
        // The model's box sits between the first and second line, closer
        // to the second.
        let modelRect = CGRect(x: 96, y: 486, width: 390, height: 16)
        let snappedRect = ScreenDrawingTextSnapping.snappedHighlightRect(
            modelRect: modelRect,
            textLineFrames: [firstLine, secondLine, thirdLine]
        )
        #expect(snappedRect != nil)
        #expect(abs((snappedRect?.midY ?? 0) - secondLine.midY) < 1)
        #expect(snappedRect?.minX == secondLine.minX)
        #expect(snappedRect?.maxX == secondLine.maxX)
    }

    @Test func highlightOfAFewWordsMidLineKeepsItsEnds() {
        let modelRect = CGRect(x: 220, y: 499, width: 120, height: 18)
        let snappedRect = ScreenDrawingTextSnapping.snappedHighlightRect(modelRect: modelRect, textLineFrames: [firstLine])
        #expect(snappedRect?.minX == 220)
        #expect(snappedRect?.maxX == 340)
        #expect(abs((snappedRect?.midY ?? 0) - firstLine.midY) < 1)
    }

    @Test func highlightOfAPassageCoversEachLineInIt() {
        let modelRect = CGRect(x: 90, y: 458, width: 420, height: 60)
        let snappedRect = ScreenDrawingTextSnapping.snappedHighlightRect(
            modelRect: modelRect,
            textLineFrames: [firstLine, secondLine, thirdLine]
        )
        #expect(snappedRect?.minY ?? 0 <= thirdLine.minY)
        #expect(snappedRect?.maxY ?? 0 >= firstLine.maxY)
    }

    @Test func highlightWithNoTextNearbyKeepsTheModelsBox() {
        let modelRect = CGRect(x: 900, y: 100, width: 100, height: 16)
        #expect(ScreenDrawingTextSnapping.snappedHighlightRect(modelRect: modelRect, textLineFrames: [firstLine]) == nil)
    }

    // MARK: - Underline Snapping

    @Test func underlineMovesUnderTheTextAndToItsEnds() {
        // Model's line starts a little early and sits 8 pt too low.
        let snappedUnderline = ScreenDrawingTextSnapping.snappedUnderline(
            modelStart: CGPoint(x: 92, y: 472),
            modelWidth: 400,
            textLineFrames: [firstLine, secondLine, thirdLine]
        )
        #expect(snappedUnderline?.start.y == secondLine.minY)
        #expect(snappedUnderline?.start.x == secondLine.minX)
        #expect(snappedUnderline?.width == secondLine.width)
    }

    // MARK: - Notes

    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func stickyOverARingedButtonMovesBesideIt() {
        let ringedButton = CGRect(x: 600, y: 400, width: 80, height: 30)
        let proposedFrame = CGRect(x: 590, y: 330, width: 220, height: 100)
        let placedFrame = ScreenDrawingNotePlacement.placedNoteFrame(
            proposedFrame: proposedFrame,
            avoiding: [ringedButton],
            within: display
        )
        #expect(!placedFrame.intersects(ringedButton))
        #expect(display.contains(placedFrame))
    }

    @Test func noteInCalmSpaceStaysPut() {
        let proposedFrame = CGRect(x: 100, y: 100, width: 220, height: 100)
        let placedFrame = ScreenDrawingNotePlacement.placedNoteFrame(
            proposedFrame: proposedFrame,
            avoiding: [CGRect(x: 800, y: 600, width: 50, height: 20)],
            within: display
        )
        #expect(placedFrame == proposedFrame)
    }

    @Test func noteRunningOffTheScreenIsPulledBackOn() {
        let proposedFrame = CGRect(x: 1350, y: -40, width: 220, height: 100)
        let placedFrame = ScreenDrawingNotePlacement.placedNoteFrame(proposedFrame: proposedFrame, avoiding: [], within: display)
        #expect(display.contains(placedFrame))
    }

    // MARK: - Screen Changes

    private func window(_ windowNumber: CGWindowID, _ frame: CGRect, layer: Int = 0) -> OnScreenWindowSummary {
        OnScreenWindowSummary(
            windowNumber: windowNumber,
            owningProcessIdentifier: 42,
            owningApplicationName: "Finder",
            windowTitle: "",
            windowLayer: layer,
            frameOnScreen: frame
        )
    }

    @Test func contextMenuOpeningOverARingCountsAsAChange() {
        let finderWindow = window(1, CGRect(x: 100, y: 100, width: 800, height: 500))
        let contextMenu = window(2, CGRect(x: 300, y: 180, width: 220, height: 300), layer: OnScreenWindowList.popUpMenuWindowLayer)
        let ringedRow = CGRect(x: 120, y: 190, width: 700, height: 20)
        #expect(ScreenDrawingScreenChangeRules.screenChangedUnderMarks(
            markFramesInCoreGraphicsCoordinates: [ringedRow],
            windowsWhenDrawn: [finderWindow],
            windowsNow: [contextMenu, finderWindow]
        ))
    }

    @Test func movingTheWindowUnderAMarkCountsAsAChange() {
        let windowWhenDrawn = window(1, CGRect(x: 100, y: 100, width: 800, height: 500))
        let windowNow = window(1, CGRect(x: 160, y: 100, width: 800, height: 500))
        #expect(ScreenDrawingScreenChangeRules.screenChangedUnderMarks(
            markFramesInCoreGraphicsCoordinates: [CGRect(x: 200, y: 200, width: 60, height: 20)],
            windowsWhenDrawn: [windowWhenDrawn],
            windowsNow: [windowNow]
        ))
    }

    @Test func tooltipsAndFarAwayWindowsDontCount() {
        let finderWindow = window(1, CGRect(x: 100, y: 100, width: 800, height: 500))
        let tooltip = window(3, CGRect(x: 210, y: 205, width: 30, height: 16), layer: 3)
        let windowElsewhere = window(4, CGRect(x: 1000, y: 600, width: 300, height: 200))
        #expect(!ScreenDrawingScreenChangeRules.screenChangedUnderMarks(
            markFramesInCoreGraphicsCoordinates: [CGRect(x: 200, y: 200, width: 60, height: 20)],
            windowsWhenDrawn: [finderWindow],
            windowsNow: [tooltip, finderWindow, windowElsewhere]
        ))
    }
}
