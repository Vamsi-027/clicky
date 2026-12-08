//
//  SentScreenImageEditingTests.swift
//  leanring-buddyTests
//
//  Checks the geometry behind the strip's image editor: a crop must keep
//  [POINT:x,y] landing on the right spot of the display.
//

import CoreGraphics
import Testing
@testable import leanring_buddy

@MainActor
struct SentScreenImageEditingTests {

    @Test func cropOfWholeDisplayMapsToTheMatchingDisplayRegion() {
        let wholeDisplayRegion = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let rightHalfOfImage = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)

        let croppedRegion = SentScreenImageEditing.regionInDisplayPoints(
            ofNormalizedArea: rightHalfOfImage,
            withinSourceRegionInDisplayPoints: wholeDisplayRegion
        )

        #expect(croppedRegion == CGRect(x: 756, y: 0, width: 756, height: 982))
    }

    @Test func cropOfWindowImageIsOffsetByWhereTheWindowSits() {
        // A window crop that already sits at (100, 50) on the display.
        let windowRegion = CGRect(x: 100, y: 50, width: 800, height: 600)
        let bottomQuarterOfWindow = CGRect(x: 0.25, y: 0.75, width: 0.5, height: 0.25)

        let croppedRegion = SentScreenImageEditing.regionInDisplayPoints(
            ofNormalizedArea: bottomQuarterOfWindow,
            withinSourceRegionInDisplayPoints: windowRegion
        )

        #expect(croppedRegion == CGRect(x: 300, y: 500, width: 400, height: 150))
    }

    @Test func pixelRectIsWholePixelsAndStaysInsideTheImage() {
        let areaReachingPastTheEdge = CGRect(x: 0.9, y: 0.9, width: 0.3, height: 0.3)

        let pixelRect = SentScreenImageEditing.pixelRect(
            forNormalizedArea: areaReachingPastTheEdge,
            imageWidthInPixels: 1000,
            imageHeightInPixels: 500
        )

        #expect(pixelRect == CGRect(x: 900, y: 450, width: 100, height: 50))
    }

    @Test func normalizedAreaRoundTripsThroughPixels() {
        let pixelRect = CGRect(x: 200, y: 100, width: 400, height: 250)

        let normalizedArea = SentScreenImageEditing.normalizedArea(
            forPixelRect: pixelRect,
            imageWidthInPixels: 800,
            imageHeightInPixels: 500
        )

        #expect(normalizedArea == CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.5))
    }

    @Test func dragInAnyDirectionGivesTheSameArea() {
        let pictureSize = CGSize(width: 400, height: 200)

        let dragDownRight = SentScreenImageEditing.normalizedArea(
            fromDragStart: CGPoint(x: 100, y: 50),
            to: CGPoint(x: 300, y: 150),
            inPictureOfSize: pictureSize
        )
        let dragUpLeft = SentScreenImageEditing.normalizedArea(
            fromDragStart: CGPoint(x: 300, y: 150),
            to: CGPoint(x: 100, y: 50),
            inPictureOfSize: pictureSize
        )

        #expect(dragDownRight == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        #expect(dragUpLeft == dragDownRight)
    }

    @Test func dragOutsideThePictureIsClampedToIt() {
        let draggedArea = SentScreenImageEditing.normalizedArea(
            fromDragStart: CGPoint(x: -50, y: -20),
            to: CGPoint(x: 200, y: 100),
            inPictureOfSize: CGSize(width: 400, height: 200)
        )

        #expect(draggedArea == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
    }

    @Test func tinyDragIsIgnored() {
        let draggedArea = SentScreenImageEditing.normalizedArea(
            fromDragStart: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 102, y: 140),
            inPictureOfSize: CGSize(width: 400, height: 200)
        )

        #expect(draggedArea == nil)
    }

    @Test func labelNoteIsReplacedNotRepeatedAndRemovedWithoutEdits() {
        let originalLabel = "screen 1 of 2 — cursor is on this screen (primary focus)"
        var userEdits = SentScreenImageEdits()
        userEdits.hiddenAreasInNormalizedImageCoordinates = [CGRect(x: 0, y: 0, width: 0.1, height: 0.1)]

        let labelAfterFirstEdit = SentScreenImageEditing.labelForModel(originalLabel, describing: userEdits)
        userEdits.cropAreaInNormalizedImageCoordinates = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let labelAfterSecondEdit = SentScreenImageEditing.labelForModel(labelAfterFirstEdit, describing: userEdits)
        let labelWithoutEdits = SentScreenImageEditing.labelForModel(labelAfterSecondEdit, describing: SentScreenImageEdits())

        #expect(labelAfterFirstEdit.hasPrefix(originalLabel))
        #expect(labelAfterFirstEdit.contains("1 area"))
        #expect(labelAfterSecondEdit.components(separatedBy: SentScreenImageEditing.userEditsLabelMarker).count == 2)
        #expect(labelAfterSecondEdit.contains("cropped"))
        #expect(labelWithoutEdits == originalLabel)
    }
}
