//
//  ScreenDrawingZoom.swift
//  leanring-buddy
//
//  Zoom and callouts: `zoom(...)` puts an enlarged picture of a small part
//  of the real screen (a tiny icon, fine print) in a lens card beside it,
//  and `callout(...)` labels several parts of the screen with numbered
//  badges whose words are listed in a legend card on calm space. The
//  geometry here is plain math (tested); the conductor places the marks and
//  the overlay draws them.
//

import CoreGraphics
import Foundation

nonisolated enum ScreenDrawingZoomLayout {

    /// The lens is never bigger than this, whatever is zoomed.
    static let maximumLensWidthInPoints: CGFloat = 340
    static let maximumLensHeightInPoints: CGFloat = 240
    /// More than three times bigger only shows blurry pixels.
    static let maximumMagnification: CGFloat = 3
    /// The lens always enlarges at least this much: a bigger area than the
    /// lens can show at this zoom is cut down to its middle.
    static let minimumMagnification: CGFloat = 1.5
    /// Space between the zoomed thing and its lens.
    static let lensGapInPoints: CGFloat = 36
    /// The lens stays this far inside the display's edges.
    static let displayInsetInPoints: CGFloat = 12

    /// The area that is really zoomed: the model's box, cut down around its
    /// middle when it is too big to enlarge at least 1.5 times in the lens.
    static func clampedSourceRect(_ sourceRect: CGRect) -> CGRect {
        let largestSourceWidth = maximumLensWidthInPoints / minimumMagnification
        let largestSourceHeight = maximumLensHeightInPoints / minimumMagnification
        let clampedWidth = min(sourceRect.width, largestSourceWidth)
        let clampedHeight = min(sourceRect.height, largestSourceHeight)
        return CGRect(
            x: sourceRect.midX - clampedWidth / 2,
            y: sourceRect.midY - clampedHeight / 2,
            width: clampedWidth,
            height: clampedHeight
        )
    }

    /// How many times bigger the lens shows the area: as much as fits the
    /// lens, up to three times.
    static func magnification(forSourceSize sourceSize: CGSize) -> CGFloat {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return 1 }
        return max(1, min(
            maximumMagnification,
            maximumLensWidthInPoints / sourceSize.width,
            maximumLensHeightInPoints / sourceSize.height
        ))
    }

    static func lensSize(forSourceSize sourceSize: CGSize) -> CGSize {
        let lensMagnification = magnification(forSourceSize: sourceSize)
        return CGSize(width: sourceSize.width * lensMagnification, height: sourceSize.height * lensMagnification)
    }

    /// Where the lens goes (AppKit coordinates, y up): right of the zoomed
    /// thing, else left, else below, else above, the first spot that stays
    /// on the display without covering the thing itself or anything already
    /// marked (`occupiedFrames`). When every spot covers a marked thing,
    /// the first one that leaves the zoomed thing visible is used.
    static func lensFrame(
        sourceRect: CGRect,
        lensSize: CGSize,
        displayFrame: CGRect,
        occupiedFrames: [CGRect]
    ) -> CGRect {
        let usableDisplayArea = displayFrame.insetBy(dx: displayInsetInPoints, dy: displayInsetInPoints)
        let candidateOrigins = [
            // Right.
            CGPoint(x: sourceRect.maxX + lensGapInPoints, y: sourceRect.midY - lensSize.height / 2),
            // Left.
            CGPoint(x: sourceRect.minX - lensGapInPoints - lensSize.width, y: sourceRect.midY - lensSize.height / 2),
            // Below (smaller y in AppKit).
            CGPoint(x: sourceRect.midX - lensSize.width / 2, y: sourceRect.minY - lensGapInPoints - lensSize.height),
            // Above.
            CGPoint(x: sourceRect.midX - lensSize.width / 2, y: sourceRect.maxY + lensGapInPoints),
        ]
        let candidateFrames = candidateOrigins.map { candidateOrigin in
            clamped(CGRect(origin: candidateOrigin, size: lensSize), inside: usableDisplayArea)
        }
        let areaAroundSource = sourceRect.insetBy(dx: -8, dy: -8)
        let framesClearOfSource = candidateFrames.filter { !$0.intersects(areaAroundSource) }
        if let clearFrame = framesClearOfSource.first(where: { candidateFrame in
            !occupiedFrames.contains(where: { $0.intersects(candidateFrame) })
        }) {
            return clearFrame
        }
        return framesClearOfSource.first ?? candidateFrames[0]
    }

    /// The part of a picture (in its pixels, top-left origin) that shows
    /// `displayPointsRect` (display points, top-left origin). The picture
    /// shows `pictureRegion` of the display. Nil when the area is not in
    /// the picture.
    static func pixelRect(
        forDisplayPointsRect displayPointsRect: CGRect,
        pictureRegion: CGRect,
        pictureSize: CGSize
    ) -> CGRect? {
        guard pictureRegion.width > 0, pictureRegion.height > 0 else { return nil }
        let visibleArea = displayPointsRect.intersection(pictureRegion)
        guard !visibleArea.isNull, visibleArea.width >= 1, visibleArea.height >= 1 else { return nil }
        let pixelsPerPointHorizontally = pictureSize.width / pictureRegion.width
        let pixelsPerPointVertically = pictureSize.height / pictureRegion.height
        let pixelRect = CGRect(
            x: (visibleArea.minX - pictureRegion.minX) * pixelsPerPointHorizontally,
            y: (visibleArea.minY - pictureRegion.minY) * pixelsPerPointVertically,
            width: visibleArea.width * pixelsPerPointHorizontally,
            height: visibleArea.height * pixelsPerPointVertically
        ).integral
        return pixelRect.intersection(CGRect(origin: .zero, size: pictureSize))
    }

    // MARK: - Callouts And Their Legend

    /// Callouts listed in one legend; more get a badge but no row.
    static let maximumLegendRowCount = 6
    static let legendWidthInPoints: CGFloat = 280
    static let legendRowHeightInPoints: CGFloat = 34
    static let legendRowGapInPoints: CGFloat = 6

    /// The space a full legend takes, reserved when the first callout is
    /// drawn so later rows never land on something.
    static var legendColumnSize: CGSize {
        let rowCount = CGFloat(maximumLegendRowCount)
        return CGSize(
            width: legendWidthInPoints,
            height: rowCount * legendRowHeightInPoints + (rowCount - 1) * legendRowGapInPoints
        )
    }

    /// Row `index` (from 0) of the legend, top row first (AppKit
    /// coordinates, y up, so rows go down from the column's top).
    static func legendRowFrame(index: Int, columnFrame: CGRect) -> CGRect {
        CGRect(
            x: columnFrame.minX,
            y: columnFrame.maxY - CGFloat(index + 1) * legendRowHeightInPoints - CGFloat(index) * legendRowGapInPoints,
            width: columnFrame.width,
            height: legendRowHeightInPoints
        )
    }

    static func clamped(_ frame: CGRect, inside area: CGRect) -> CGRect {
        var clampedFrame = frame
        clampedFrame.origin.x = min(max(area.minX, frame.minX), max(area.minX, area.maxX - frame.width))
        clampedFrame.origin.y = min(max(area.minY, frame.minY), max(area.minY, area.maxY - frame.height))
        return clampedFrame
    }
}

/// The pictures zoom lenses show. Marks are plain values (compared and
/// passed around freely), so a lens refers to its picture by a number kept
/// here. Only the last few are kept; a drawing never has many lenses up.
enum ScreenDrawingZoomPictureStore {
    private static var picturesByIdentifier: [Int: CGImage] = [:]
    private static var nextPictureIdentifier = 1
    private static let picturesKept = 12

    static func store(_ picture: CGImage) -> Int {
        let pictureIdentifier = nextPictureIdentifier
        nextPictureIdentifier += 1
        picturesByIdentifier[pictureIdentifier] = picture
        picturesByIdentifier = picturesByIdentifier.filter { $0.key > pictureIdentifier - picturesKept }
        return pictureIdentifier
    }

    static func picture(forIdentifier pictureIdentifier: Int) -> CGImage? {
        picturesByIdentifier[pictureIdentifier]
    }
}
