//
//  SensitiveTextReuse.swift
//  leanring-buddy
//
//  Hiding secrets during Do it for me without reading the whole screen
//  every step. Each step of a run looks at the same display again, and
//  usually only a small part of it changed (a button pressed, a field
//  filled, a page scrolled a little). Reading every line of text with
//  Vision took about 0.3 s per look, a sixth of each click.
//
//  So the run keeps what the last look read: a small grayscale copy of the
//  display, every line of text with where it was, and the secrets the
//  patterns matched. On the next look:
//
//  1. Rows of the display whose pixels changed are found by comparing the
//     grayscale copies (any pixel in the row, not an average, so a single
//     new character counts).
//  2. Changed rows become full-width bands, padded and grown so no line of
//     text is cut at a band's edge (text runs sideways, so full-width
//     bands never split a line).
//  3. Only those bands are read with Vision. Lines and secrets from the
//     last look are kept where nothing changed; the label layout rule
//     ("the value beside Password") runs again over all lines.
//  4. When most of the display changed, or the display or its size
//     differs, the whole display is read as before.
//
//  The window and Accessibility checks still run in full every look; they
//  are fast.
//

import CoreGraphics
import Foundation

// MARK: - What One Look Read

/// The text reading of one display kept from the last look of a Do it run.
nonisolated struct SensitiveTextReadingOfDisplay: Sendable {
    let displayIndex: Int
    let displaySizeInPoints: CGSize
    /// The display drawn small and gray, compared with the next look.
    let grayscalePicture: GrayscalePixelBuffer
    let recognizedTextLines: [RecognizedTextLine]
    /// Secrets the line patterns matched (the label layout rule is run
    /// again over all lines each look, so its areas are not kept).
    let patternMatchAreas: [SensitiveScreenArea]
}

// MARK: - Which Parts To Read Again

nonisolated enum SensitiveTextRereadPlanner {

    /// The grayscale copy has one pixel per this many display points.
    static let displayPointsPerComparisonPixel: CGFloat = 2
    /// A pixel counts as changed above this difference (0 to 255).
    /// Screenshots of the same screen match exactly, so this only has to
    /// stay above scaling noise.
    static let changedPixelDifference: Float = 6
    /// Space added above and below each changed band, in display points.
    static let paddingAroundChangedRowsInPoints: CGFloat = 24
    /// Bands closer than this are read as one.
    static let mergeBandsCloserThanPoints: CGFloat = 48
    /// When the bands cover more of the display than this, the whole
    /// display is read (reading in pieces would save little).
    static let largestShareOfDisplayToReadInBands: CGFloat = 0.6

    /// What to do on this look.
    enum Plan: Equatable {
        /// Nothing changed: reuse the last reading as is.
        case reuseLastReading
        /// Read only these full-width bands (display points, top-left origin).
        case readBands([CGRect])
        /// Read the whole display.
        case readWholeDisplay
    }

    /// The size of the grayscale copy for a display.
    static func comparisonPictureSize(forDisplaySizeInPoints displaySizeInPoints: CGSize) -> (width: Int, height: Int) {
        (
            width: max(1, Int((displaySizeInPoints.width / displayPointsPerComparisonPixel).rounded())),
            height: max(1, Int((displaySizeInPoints.height / displayPointsPerComparisonPixel).rounded()))
        )
    }

    /// Pixel rows (of the grayscale copies) where any pixel changed, as
    /// runs of consecutive rows. Nil when the pictures can't be compared.
    static func changedRowRuns(before pictureBefore: GrayscalePixelBuffer, after pictureAfter: GrayscalePixelBuffer) -> [ClosedRange<Int>]? {
        guard pictureBefore.width == pictureAfter.width,
              pictureBefore.height == pictureAfter.height,
              pictureBefore.width > 0, pictureBefore.height > 0 else { return nil }
        let width = pictureBefore.width
        var changedRowRuns: [ClosedRange<Int>] = []
        var currentRunStartRow: Int?
        for rowIndex in 0..<pictureBefore.height {
            let rowStart = rowIndex * width
            var rowChanged = false
            for columnIndex in 0..<width where abs(pictureBefore.pixels[rowStart + columnIndex] - pictureAfter.pixels[rowStart + columnIndex]) > changedPixelDifference {
                rowChanged = true
                break
            }
            if rowChanged {
                if currentRunStartRow == nil { currentRunStartRow = rowIndex }
            } else if let runStartRow = currentRunStartRow {
                changedRowRuns.append(runStartRow...(rowIndex - 1))
                currentRunStartRow = nil
            }
        }
        if let runStartRow = currentRunStartRow {
            changedRowRuns.append(runStartRow...(pictureBefore.height - 1))
        }
        return changedRowRuns
    }

    /// Decides what to read on this look from the last look's reading
    /// (nil on the first look) and this look's grayscale copy.
    static func plan(
        lastReading: SensitiveTextReadingOfDisplay?,
        displayIndex: Int,
        displaySizeInPoints: CGSize,
        currentGrayscalePicture: GrayscalePixelBuffer?
    ) -> Plan {
        guard let lastReading,
              lastReading.displayIndex == displayIndex,
              lastReading.displaySizeInPoints == displaySizeInPoints,
              let currentGrayscalePicture,
              let changedRowRuns = changedRowRuns(before: lastReading.grayscalePicture, after: currentGrayscalePicture) else {
            return .readWholeDisplay
        }
        if changedRowRuns.isEmpty {
            return .reuseLastReading
        }

        let pointsPerRow = displaySizeInPoints.height / CGFloat(currentGrayscalePicture.height)
        let changedBandsInPoints = changedRowRuns.map { rowRun in
            CGRect(
                x: 0,
                y: CGFloat(rowRun.lowerBound) * pointsPerRow,
                width: displaySizeInPoints.width,
                height: CGFloat(rowRun.count) * pointsPerRow
            )
        }
        let bandsToRead = bandsToRead(
            changedBandsInPoints: changedBandsInPoints,
            lastRecognizedTextLines: lastReading.recognizedTextLines,
            displaySizeInPoints: displaySizeInPoints
        )
        let coveredHeight = bandsToRead.reduce(CGFloat(0)) { $0 + $1.height }
        if coveredHeight > displaySizeInPoints.height * largestShareOfDisplayToReadInBands {
            return .readWholeDisplay
        }
        return .readBands(bandsToRead)
    }

    /// Pads the changed bands, grows them over any line of text from the
    /// last look that they cut through, and merges bands that touch or
    /// sit close together. Full display width, clamped to the display.
    static func bandsToRead(
        changedBandsInPoints: [CGRect],
        lastRecognizedTextLines: [RecognizedTextLine],
        displaySizeInPoints: CGSize
    ) -> [CGRect] {
        let displayRect = CGRect(origin: .zero, size: displaySizeInPoints)
        var bands = changedBandsInPoints
            .map { changedBand in
                fullWidthBand(
                    fromTop: changedBand.minY - paddingAroundChangedRowsInPoints,
                    toBottom: changedBand.maxY + paddingAroundChangedRowsInPoints,
                    displayRect: displayRect
                )
            }
            .sorted { $0.minY < $1.minY }

        // Grow and merge until nothing changes: growing over a line can
        // make two bands touch, and merging can reach another line.
        var somethingChanged = true
        while somethingChanged {
            somethingChanged = false

            bands = bands.map { band in
                var grownBand = band
                for textLine in lastRecognizedTextLines {
                    let lineFrame = textLine.frameInDisplayPointsTopLeftOrigin
                    let lineOverlapsBand = lineFrame.maxY > grownBand.minY && lineFrame.minY < grownBand.maxY
                    let lineIsCutByBand = lineFrame.minY < grownBand.minY || lineFrame.maxY > grownBand.maxY
                    if lineOverlapsBand && lineIsCutByBand {
                        grownBand = fullWidthBand(
                            fromTop: min(grownBand.minY, lineFrame.minY),
                            toBottom: max(grownBand.maxY, lineFrame.maxY),
                            displayRect: displayRect
                        )
                    }
                }
                if grownBand != band { somethingChanged = true }
                return grownBand
            }

            var mergedBands: [CGRect] = []
            for band in bands.sorted(by: { $0.minY < $1.minY }) {
                if let previousBand = mergedBands.last, band.minY - previousBand.maxY < mergeBandsCloserThanPoints {
                    mergedBands[mergedBands.count - 1] = fullWidthBand(
                        fromTop: previousBand.minY,
                        toBottom: max(previousBand.maxY, band.maxY),
                        displayRect: displayRect
                    )
                    somethingChanged = true
                } else {
                    mergedBands.append(band)
                }
            }
            bands = mergedBands
        }
        return bands.filter { !$0.isEmpty }
    }

    private static func fullWidthBand(fromTop topY: CGFloat, toBottom bottomY: CGFloat, displayRect: CGRect) -> CGRect {
        let clampedTopY = max(displayRect.minY, topY)
        let clampedBottomY = min(displayRect.maxY, bottomY)
        return CGRect(x: displayRect.minX, y: clampedTopY, width: displayRect.width, height: max(0, clampedBottomY - clampedTopY))
    }

    /// Puts the last look's lines and secrets outside the read bands
    /// together with what the bands read now. Lines and secrets touching a
    /// band are dropped: the band's reading replaces them.
    static func combining(
        lastReading: SensitiveTextReadingOfDisplay,
        bandReadings: [SensitiveTextReading],
        readBands: [CGRect]
    ) -> (recognizedTextLines: [RecognizedTextLine], patternMatchAreas: [SensitiveScreenArea]) {
        func touchesAReadBand(_ frame: CGRect) -> Bool {
            readBands.contains { readBand in frame.maxY > readBand.minY && frame.minY < readBand.maxY }
        }
        let keptLines = lastReading.recognizedTextLines.filter { !touchesAReadBand($0.frameInDisplayPointsTopLeftOrigin) }
        let keptAreas = lastReading.patternMatchAreas.filter { !touchesAReadBand($0.frameInDisplayPointsTopLeftOrigin) }
        return (
            recognizedTextLines: keptLines + bandReadings.flatMap(\.recognizedTextLines),
            patternMatchAreas: keptAreas + bandReadings.flatMap(\.patternMatchAreas)
        )
    }
}

// MARK: - Reading One Look

nonisolated enum SensitiveTextReuseReader {

    /// Reads the secrets on one display for a Do it look, reusing the last
    /// look's reading where nothing changed. Returns the areas to cover
    /// (patterns + label layout) and the reading to keep for the next
    /// look. Call from a background task.
    static func findSensitiveTextAreas(
        onOneDisplay recognitionInput: SensitiveTextRecognitionInput,
        lastReading: SensitiveTextReadingOfDisplay?
    ) -> (sensitiveTextAreas: [SensitiveScreenArea], readingToKeep: SensitiveTextReadingOfDisplay?, descriptionForLogs: String) {
        let displaySizeInPoints = recognitionInput.displaySizeInPoints
        let comparisonPictureSize = SensitiveTextRereadPlanner.comparisonPictureSize(forDisplaySizeInPoints: displaySizeInPoints)
        let currentGrayscalePicture = GrayscalePixelBuffer.make(
            from: recognitionInput.displayImage,
            width: comparisonPictureSize.width,
            height: comparisonPictureSize.height
        )
        let plan = SensitiveTextRereadPlanner.plan(
            lastReading: lastReading,
            displayIndex: recognitionInput.displayIndex,
            displaySizeInPoints: displaySizeInPoints,
            currentGrayscalePicture: currentGrayscalePicture
        )

        let recognizedTextLines: [RecognizedTextLine]
        let patternMatchAreas: [SensitiveScreenArea]
        let descriptionForLogs: String
        switch plan {
        case .reuseLastReading:
            // Only reachable with a last reading (see plan(...)).
            recognizedTextLines = lastReading?.recognizedTextLines ?? []
            patternMatchAreas = lastReading?.patternMatchAreas ?? []
            descriptionForLogs = "nothing changed, reused the last reading"
        case .readBands(let bands):
            let bandReadings = bands.map { band in
                SensitiveScreenAreaDetector.readText(onOneDisplay: recognitionInput, insideRegionInDisplayPoints: band)
            }
            if let lastReading {
                let combinedReading = SensitiveTextRereadPlanner.combining(lastReading: lastReading, bandReadings: bandReadings, readBands: bands)
                recognizedTextLines = combinedReading.recognizedTextLines
                patternMatchAreas = combinedReading.patternMatchAreas
            } else {
                recognizedTextLines = bandReadings.flatMap(\.recognizedTextLines)
                patternMatchAreas = bandReadings.flatMap(\.patternMatchAreas)
            }
            let readHeight = bands.reduce(CGFloat(0)) { $0 + $1.height }
            let readPercent = Int((readHeight / max(1, displaySizeInPoints.height) * 100).rounded())
            descriptionForLogs = "read \(bands.count) changed band\(bands.count == 1 ? "" : "s") (\(readPercent)% of the display)"
        case .readWholeDisplay:
            let wholeDisplayReading = SensitiveScreenAreaDetector.readText(
                onOneDisplay: recognitionInput,
                insideRegionInDisplayPoints: CGRect(origin: .zero, size: displaySizeInPoints)
            )
            recognizedTextLines = wholeDisplayReading.recognizedTextLines
            patternMatchAreas = wholeDisplayReading.patternMatchAreas
            descriptionForLogs = "read the whole display"
        }

        let sensitiveTextAreas = patternMatchAreas + SensitiveScreenAreaDetector.valueNextToSecretLabelAreas(
            in: recognizedTextLines,
            displayIndex: recognitionInput.displayIndex
        )
        let readingToKeep = currentGrayscalePicture.map { currentGrayscalePicture in
            SensitiveTextReadingOfDisplay(
                displayIndex: recognitionInput.displayIndex,
                displaySizeInPoints: displaySizeInPoints,
                grayscalePicture: currentGrayscalePicture,
                recognizedTextLines: recognizedTextLines,
                patternMatchAreas: patternMatchAreas
            )
        }
        return (sensitiveTextAreas: sensitiveTextAreas, readingToKeep: readingToKeep, descriptionForLogs: descriptionForLogs)
    }
}
