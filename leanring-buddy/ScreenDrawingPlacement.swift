//
//  ScreenDrawingPlacement.swift
//  leanring-buddy
//
//  Makes marks land on what they are about and stay out of its way:
//
//  - highlight(...) and underline(...) snap onto the real line of text the
//    model meant, read on device with Vision around the model's box (the
//    model's box is often a line too high or low, or starts mid-word).
//  - sticky(...), write(...) and label(...) notes move to the nearest free
//    side when they would cover something already marked, and stay on the
//    display.
//  - Marks already drawn fade when the screen under them changes (a menu or
//    window opens over them, or the window they are on moves), so a ring
//    never sits over a context menu that wasn't there when it was drawn.
//
//  All rects here are AppKit global coordinates (bottom-left origin of the
//  main display) unless a name says otherwise.
//

import AppKit
import Foundation

// MARK: - Text Snapping

/// Where a highlight or underline should go, given the lines of text found
/// around the model's box.
nonisolated enum ScreenDrawingTextSnapping {

    /// The snapped box for highlight(...), or nil to keep the model's box
    /// (no text there, or the text there doesn't fit what it asked for).
    static func snappedHighlightRect(modelRect: CGRect, textLineFrames: [CGRect]) -> CGRect? {
        let horizontallyOverlappingLines = textLineFrames.filter { textLineFrame in
            horizontallyOverlaps(textLineFrame, minimumX: modelRect.minX, maximumX: modelRect.maxX)
        }
        guard !horizontallyOverlappingLines.isEmpty else { return nil }

        let typicalLineHeight = median(horizontallyOverlappingLines.map(\.height))
        let chosenLines: [CGRect]
        if modelRect.height < typicalLineHeight * 1.6 {
            // One line meant: the line whose middle is closest to the box's
            // middle, within about one line (the usual miss).
            guard let closestLine = horizontallyOverlappingLines.min(by: {
                abs($0.midY - modelRect.midY) < abs($1.midY - modelRect.midY)
            }), abs(closestLine.midY - modelRect.midY) <= max(10, closestLine.height * 1.2) else {
                return nil
            }
            chosenLines = [closestLine]
        } else {
            // A passage: every line whose middle is inside the box, give or
            // take half a line.
            chosenLines = horizontallyOverlappingLines.filter { textLineFrame in
                let verticalSlack = textLineFrame.height * 0.5
                return textLineFrame.midY >= modelRect.minY - verticalSlack
                    && textLineFrame.midY <= modelRect.maxY + verticalSlack
            }
        }
        guard let firstChosenLine = chosenLines.first else { return nil }
        let chosenLinesUnion = chosenLines.dropFirst().reduce(firstChosenLine) { $0.union($1) }
        // Many more lines than the model's box covered means dense text was
        // read (code, a table): better to keep the model's box.
        guard chosenLinesUnion.height <= modelRect.height * 3 + 40 else { return nil }

        let snappedHorizontalRange = snappedHorizontalRange(
            modelMinimumX: modelRect.minX,
            modelMaximumX: modelRect.maxX,
            textMinimumX: chosenLinesUnion.minX,
            textMaximumX: chosenLinesUnion.maxX
        )
        return CGRect(
            x: snappedHorizontalRange.minimumX,
            y: chosenLinesUnion.minY - 1,
            width: snappedHorizontalRange.maximumX - snappedHorizontalRange.minimumX,
            height: chosenLinesUnion.height + 2
        )
    }

    /// The snapped underline (left end just under the text, and width), or
    /// nil to keep the model's. `modelStart` is the bottom-left of the
    /// words the model meant.
    static func snappedUnderline(modelStart: CGPoint, modelWidth: CGFloat, textLineFrames: [CGRect]) -> (start: CGPoint, width: CGFloat)? {
        let candidateLines = textLineFrames.filter { textLineFrame in
            horizontallyOverlaps(textLineFrame, minimumX: modelStart.x, maximumX: modelStart.x + modelWidth)
                && abs(textLineFrame.minY - modelStart.y) <= max(10, textLineFrame.height)
        }
        guard let closestLine = candidateLines.min(by: {
            abs($0.minY - modelStart.y) < abs($1.minY - modelStart.y)
        }) else { return nil }

        let snappedHorizontalRange = snappedHorizontalRange(
            modelMinimumX: modelStart.x,
            modelMaximumX: modelStart.x + modelWidth,
            textMinimumX: closestLine.minX,
            textMaximumX: closestLine.maxX
        )
        return (
            start: CGPoint(x: snappedHorizontalRange.minimumX, y: closestLine.minY),
            width: max(4, snappedHorizontalRange.maximumX - snappedHorizontalRange.minimumX)
        )
    }

    /// An end of the model's mark close to an end of the text (or past it)
    /// moves onto it; an end well inside the line is kept, since the model
    /// may mean a few words in the middle of it.
    static func snappedHorizontalRange(
        modelMinimumX: CGFloat,
        modelMaximumX: CGFloat,
        textMinimumX: CGFloat,
        textMaximumX: CGFloat
    ) -> (minimumX: CGFloat, maximumX: CGFloat) {
        let endSnapDistance: CGFloat = 14
        var snappedMinimumX = modelMinimumX < textMinimumX + endSnapDistance ? textMinimumX : modelMinimumX
        var snappedMaximumX = modelMaximumX > textMaximumX - endSnapDistance ? textMaximumX : modelMaximumX
        if snappedMaximumX - snappedMinimumX < 12 {
            snappedMinimumX = textMinimumX
            snappedMaximumX = textMaximumX
        }
        return (snappedMinimumX, snappedMaximumX)
    }

    private static func horizontallyOverlaps(_ textLineFrame: CGRect, minimumX: CGFloat, maximumX: CGFloat) -> Bool {
        let overlapWidth = min(textLineFrame.maxX, maximumX) - max(textLineFrame.minX, minimumX)
        let narrowerWidth = min(textLineFrame.width, maximumX - minimumX)
        return overlapWidth > min(20, narrowerWidth * 0.3)
    }

    private static func median(_ values: [CGFloat]) -> CGFloat {
        let sortedValues = values.sorted()
        guard !sortedValues.isEmpty else { return 0 }
        return sortedValues[sortedValues.count / 2]
    }
}

// MARK: - Reading Text Near a Mark

/// Reads the lines of text around a mark from the sharp screenshot the model
/// saw (on device, Vision). Nothing is captured again and nothing leaves the
/// Mac.
@MainActor
enum ScreenDrawingTextLineReader {

    /// Line frames (AppKit global) around `areaInAppKitCoordinates`, read
    /// from `screenCapture`. Empty when there is no picture to read.
    static func textLineFrames(near areaInAppKitCoordinates: CGRect, in screenCapture: CompanionScreenCapture) async -> [CGRect] {
        guard let sharpestPicture = sharpestPicture(of: screenCapture) else { return [] }
        let pictureToRead = sharpestPicture.picture
        let pictureRegionInDisplayPoints = sharpestPicture.regionInDisplayPoints
        guard pictureRegionInDisplayPoints.width > 0, pictureRegionInDisplayPoints.height > 0 else { return [] }
        let displayFrame = screenCapture.displayFrame
        let displayHeight = CGFloat(screenCapture.displayHeightInPoints)

        // AppKit global → display points with a top-left origin, plus room
        // for the line above and below (the model's usual miss).
        let areaInDisplayPoints = CGRect(
            x: areaInAppKitCoordinates.minX - displayFrame.minX,
            y: displayHeight - (areaInAppKitCoordinates.maxY - displayFrame.minY),
            width: areaInAppKitCoordinates.width,
            height: areaInAppKitCoordinates.height
        ).insetBy(dx: -48, dy: -36).intersection(pictureRegionInDisplayPoints)
        guard !areaInDisplayPoints.isNull, areaInDisplayPoints.width > 4, areaInDisplayPoints.height > 4 else {
            return []
        }

        let pixelsPerPointHorizontally = CGFloat(pictureToRead.width) / pictureRegionInDisplayPoints.width
        let pixelsPerPointVertically = CGFloat(pictureToRead.height) / pictureRegionInDisplayPoints.height
        let cropInPixels = CGRect(
            x: (areaInDisplayPoints.minX - pictureRegionInDisplayPoints.minX) * pixelsPerPointHorizontally,
            y: (areaInDisplayPoints.minY - pictureRegionInDisplayPoints.minY) * pixelsPerPointVertically,
            width: areaInDisplayPoints.width * pixelsPerPointHorizontally,
            height: areaInDisplayPoints.height * pixelsPerPointVertically
        ).integral
        guard let croppedPicture = pictureToRead.cropping(to: cropInPixels) else { return [] }
        // The display area the cropped picture really shows (after rounding
        // to whole pixels).
        let croppedAreaInDisplayPoints = CGRect(
            x: pictureRegionInDisplayPoints.minX + cropInPixels.minX / pixelsPerPointHorizontally,
            y: pictureRegionInDisplayPoints.minY + cropInPixels.minY / pixelsPerPointVertically,
            width: cropInPixels.width / pixelsPerPointHorizontally,
            height: cropInPixels.height / pixelsPerPointVertically
        )

        let pictureBox = SkillPictureBox(image: croppedPicture)
        // ScreenTextReader places lines in whatever area it is told the
        // picture shows: here, display points with a top-left origin.
        let textLinesInDisplayPoints = await Task.detached(priority: .userInitiated) {
            ScreenTextReader.textLines(in: pictureBox.image, showingAreaOnScreen: croppedAreaInDisplayPoints, isAccurate: true)
        }.value

        return textLinesInDisplayPoints
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { textLine in
                let lineFrame = textLine.frameOnScreen
                return CGRect(
                    x: lineFrame.minX + displayFrame.minX,
                    y: displayFrame.minY + displayHeight - lineFrame.maxY,
                    width: lineFrame.width,
                    height: lineFrame.height
                )
            }
    }

    /// The sharp picture the capture was made from (before it was scaled
    /// down to send) and the display area it shows, else the sent image.
    static func sharpestPicture(of screenCapture: CompanionScreenCapture) -> (picture: CGImage, regionInDisplayPoints: CGRect)? {
        let wholeDisplayInPoints = CGRect(
            x: 0, y: 0,
            width: CGFloat(screenCapture.displayWidthInPoints),
            height: CGFloat(screenCapture.displayHeightInPoints)
        )
        if let sourceImageForEditing = screenCapture.sourceImageForEditing {
            return (sourceImageForEditing, screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin ?? wholeDisplayInPoints)
        }
        guard let imageSource = CGImageSourceCreateWithData(screenCapture.imageData as CFData, nil),
              let sentImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            return nil
        }
        return (sentImage, screenCapture.capturedRegionInDisplayPointsTopLeftOrigin ?? wholeDisplayInPoints)
    }
}

// MARK: - Notes Out of the Way

/// Moves a note (sticky, write, label) off what is already marked.
nonisolated enum ScreenDrawingNotePlacement {

    /// Room kept between a note and the display edge or another mark.
    static let gapInPoints: CGFloat = 12

    /// About how big a note will be once drawn, so it can be placed before
    /// it is measured. Errs a little large.
    static func estimatedNoteSize(for noteShape: ScreenDrawingMarkShape) -> CGSize? {
        switch noteShape {
        case .sticky(_, let text):
            let noteWidth = ScreenDrawingMarkPathBuilder.stickyNoteWidthInPoints
            let lettersPerLine = max(1, Int((noteWidth - 28) / 8))
            let lineCount = max(1, Int(ceil(Double(text.count) / Double(lettersPerLine))))
            return CGSize(width: noteWidth, height: min(320, CGFloat(lineCount) * 20 + 30))
        case .write(_, let text):
            let maximumWidth = ScreenDrawingMarkPathBuilder.writingWidthInPoints
            let lettersPerLine = max(1, Int((maximumWidth - 28) / 9))
            let lineCount = max(1, Int(ceil(Double(text.count) / Double(lettersPerLine))))
            let noteWidth = min(maximumWidth, CGFloat(text.count) * 9 + 32)
            return CGSize(width: noteWidth, height: min(320, CGFloat(lineCount) * 22 + 26))
        case .label(_, let text):
            return CGSize(width: CGFloat(text.count) * 8 + 28, height: 30)
        default:
            return nil
        }
    }

    /// Where a note should go: where the model put it if that covers no
    /// marked thing, else just beside the thing it would cover (right,
    /// left, below, above, nearest first), always inside the display.
    static func placedNoteFrame(proposedFrame: CGRect, avoiding occupiedFrames: [CGRect], within displayFrame: CGRect) -> CGRect {
        let usableDisplayFrame = displayFrame.insetBy(dx: gapInPoints, dy: gapInPoints)
        let keptOnDisplay = clamped(proposedFrame, into: usableDisplayFrame)

        func coversSomethingMarked(_ candidateFrame: CGRect) -> Bool {
            occupiedFrames.contains { occupiedFrame in
                candidateFrame.intersects(occupiedFrame.insetBy(dx: -4, dy: -4))
            }
        }
        guard coversSomethingMarked(keptOnDisplay) else { return keptOnDisplay }

        let coveredFrames = occupiedFrames.filter { keptOnDisplay.intersects($0.insetBy(dx: -4, dy: -4)) }
        guard let firstCoveredFrame = coveredFrames.first else { return keptOnDisplay }
        let coveredArea = coveredFrames.dropFirst().reduce(firstCoveredFrame) { $0.union($1) }

        let noteWidth = keptOnDisplay.width
        let noteHeight = keptOnDisplay.height
        let candidateOrigins = [
            // Right of it, top edges level.
            CGPoint(x: coveredArea.maxX + gapInPoints, y: coveredArea.maxY - noteHeight),
            // Left of it.
            CGPoint(x: coveredArea.minX - gapInPoints - noteWidth, y: coveredArea.maxY - noteHeight),
            // Below it (AppKit: lower y).
            CGPoint(x: keptOnDisplay.minX, y: coveredArea.minY - gapInPoints - noteHeight),
            // Above it.
            CGPoint(x: keptOnDisplay.minX, y: coveredArea.maxY + gapInPoints),
        ]
        let freeCandidates = candidateOrigins
            .map { clamped(CGRect(origin: $0, size: keptOnDisplay.size), into: usableDisplayFrame) }
            .filter { !coversSomethingMarked($0) }
        let nearestFreeCandidate = freeCandidates.min { firstCandidate, secondCandidate in
            distanceBetweenOrigins(firstCandidate, keptOnDisplay) < distanceBetweenOrigins(secondCandidate, keptOnDisplay)
        }
        return nearestFreeCandidate ?? keptOnDisplay
    }

    /// The note's top-left corner (AppKit, where notes are anchored) for a
    /// frame, and the frame for a top-left corner and size.
    static func noteFrame(topLeft: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
    }

    static func topLeft(ofNoteFrame noteFrame: CGRect) -> CGPoint {
        CGPoint(x: noteFrame.minX, y: noteFrame.maxY)
    }

    static func clamped(_ frame: CGRect, into containerFrame: CGRect) -> CGRect {
        var clampedFrame = frame
        if clampedFrame.width > containerFrame.width {
            clampedFrame.size.width = containerFrame.width
        }
        if clampedFrame.height > containerFrame.height {
            clampedFrame.size.height = containerFrame.height
        }
        clampedFrame.origin.x = min(max(clampedFrame.minX, containerFrame.minX), containerFrame.maxX - clampedFrame.width)
        clampedFrame.origin.y = min(max(clampedFrame.minY, containerFrame.minY), containerFrame.maxY - clampedFrame.height)
        return clampedFrame
    }

    private static func distanceBetweenOrigins(_ firstFrame: CGRect, _ secondFrame: CGRect) -> CGFloat {
        hypot(firstFrame.minX - secondFrame.minX, firstFrame.minY - secondFrame.minY)
    }
}

// MARK: - Fading When the Screen Changes

/// Whether the screen under the drawing changed since it was drawn.
nonisolated enum ScreenDrawingScreenChangeRules {

    /// Windows above this level (screen savers, the cursor, assistive
    /// overlays) are never what the user opened.
    static let highestWindowLayerConsidered = OnScreenWindowList.popUpMenuWindowLayer

    /// True when a window that wasn't there before now covers part of a
    /// mark (a menu, a sheet, a new window), or a window a mark was on
    /// moved or changed size. `markFramesInCoreGraphicsCoordinates` use a
    /// top-left origin, like the window list.
    static func screenChangedUnderMarks(
        markFramesInCoreGraphicsCoordinates: [CGRect],
        windowsWhenDrawn: [OnScreenWindowSummary],
        windowsNow: [OnScreenWindowSummary]
    ) -> Bool {
        let consideredWindowsWhenDrawn = windowsWhenDrawn.filter { $0.windowLayer <= highestWindowLayerConsidered }
        let consideredWindowsNow = windowsNow.filter { $0.windowLayer <= highestWindowLayerConsidered }
        let windowsWhenDrawnByNumber = Dictionary(
            consideredWindowsWhenDrawn.map { ($0.windowNumber, $0) },
            uniquingKeysWith: { firstWindow, _ in firstWindow }
        )

        for windowNow in consideredWindowsNow {
            if let windowWhenDrawn = windowsWhenDrawnByNumber[windowNow.windowNumber] {
                let movedOrResized = abs(windowNow.frameOnScreen.minX - windowWhenDrawn.frameOnScreen.minX) > 10
                    || abs(windowNow.frameOnScreen.minY - windowWhenDrawn.frameOnScreen.minY) > 10
                    || abs(windowNow.frameOnScreen.width - windowWhenDrawn.frameOnScreen.width) > 10
                    || abs(windowNow.frameOnScreen.height - windowWhenDrawn.frameOnScreen.height) > 10
                guard movedOrResized else { continue }
                let markWasOnThisWindow = markFramesInCoreGraphicsCoordinates.contains { markFrame in
                    windowWhenDrawn.frameOnScreen.contains(CGPoint(x: markFrame.midX, y: markFrame.midY))
                }
                if markWasOnThisWindow {
                    return true
                }
            } else {
                // Tooltips and tiny helper windows don't count.
                guard windowNow.frameOnScreen.width >= 40, windowNow.frameOnScreen.height >= 24 else { continue }
                let newWindowCoversAMark = markFramesInCoreGraphicsCoordinates.contains { markFrame in
                    let overlap = markFrame.intersection(windowNow.frameOnScreen)
                    guard !overlap.isNull else { return false }
                    let overlapArea = overlap.width * overlap.height
                    let markArea = max(1, markFrame.width * markFrame.height)
                    let windowArea = max(1, windowNow.frameOnScreen.width * windowNow.frameOnScreen.height)
                    return overlapArea >= markArea * 0.25 || overlapArea >= windowArea * 0.5
                }
                if newWindowCoversAMark {
                    return true
                }
            }
        }
        return false
    }

    /// The part of the screen a mark is about (AppKit global), for the
    /// marks that sit on a particular thing. Nil for marks that float on
    /// calm space (notes, arrows, lines, spotlight).
    static func anchoredFrame(of markShape: ScreenDrawingMarkShape) -> CGRect? {
        switch markShape {
        case .pointRing(let center):
            return CGRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36)
        case .ring(let rect, _), .highlight(let rect), .frame(let rect, _):
            return rect
        case .underline(let start, let width):
            return CGRect(x: start.x, y: start.y - 2, width: width, height: 16)
        case .stepNumber(let center, _), .check(let center), .cross(let center):
            return CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
        case .tie(_, _, let ringRect, _):
            return ringRect
        case .zoom(let sourceRect, _, _, _), .callout(let sourceRect, _, _, _):
            return sourceRect
        case .arrow, .label, .trace, .write, .sticky, .spotlight, .board, .node, .group, .link, .flowDot, .boxGlow, .chart, .table, .formula, .stepList,
             .questionPill, .boardBackdrop, .freeShape, .styledText:
            return nil
        }
    }

    /// AppKit global (bottom-left origin) → Core Graphics global (top-left
    /// origin of the main display), the window list's coordinates.
    static func coreGraphicsFrame(forAppKitFrame appKitFrame: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: appKitFrame.minX,
            y: mainDisplayHeight - appKitFrame.maxY,
            width: appKitFrame.width,
            height: appKitFrame.height
        )
    }
}
