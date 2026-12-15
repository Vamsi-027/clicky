//
//  ReplayVisualLocator.swift
//  leanring-buddy
//
//  Replay a saved task: finding a step's control by looking at the screen,
//  for apps that don't describe it through Accessibility (canvases, custom
//  wheels and palettes, many web apps, games). Two on-device looks, used
//  in order after Accessibility fails and before the model is asked:
//
//  1. Its words: Vision reads the text on screen and looks for the
//     control's recorded name ("New Folder", "Export…").
//  2. Its picture: the picture saved around the click while recording is
//     slid over the screen (normalized cross-correlation, coarse then
//     fine, with Accelerate) and the best clear match is taken.
//
//  Works for any app and any task: nothing here knows about a particular
//  app. Rules are tested in leanring-buddyTests/ReplayVisualLocatorTests.swift.
//

import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// One display to search, taken from a fresh snapshot. Unchecked because
/// CGImage is immutable and safe to read from any thread.
nonisolated struct ReplayVisualSearchDisplay: @unchecked Sendable {
    let displayImage: CGImage
    /// Core Graphics global coordinates (top-left origin of the main display).
    let displayFrameInCoreGraphicsCoordinates: CGRect
    let isCursorScreen: Bool
}

/// What the visual search knows about the recorded step.
nonisolated struct ReplayVisualSearchRequest: @unchecked Sendable {
    /// The control's recorded name, read on screen as text. Nil when it had none.
    let recordedName: String?
    /// The picture saved around the click while recording, if any.
    let recordedClickPicture: CGImage?
    /// Where the click was inside that picture, in points from its top-left.
    let clickPointInRecordedPicture: CGPoint
    /// Where the click landed when recording, to choose between several
    /// matches (Core Graphics global).
    let recordedClickPointOnScreen: CGPoint?
    /// The recorded control's size, for the ring. Nil when unknown.
    let recordedControlSize: CGSize?
    /// Skills v2: the words under the click when recording (a nameless
    /// control's own text, read from the screen). Nil when none.
    var textUnderClick: String? = nil
    /// Skills v2: steady words near the click and the click's offset from
    /// them, for controls with no words of their own (icons, canvas spots).
    var textAnchor: RecordedTextAnchor? = nil
}

/// A visual find: where to ring, and how it was found (for the logs).
nonisolated struct ReplayVisualMatch: Equatable, Sendable {
    let frameOnScreen: CGRect
    let howItWasFound: String
    /// Short kind for the skill's run log ("its words", "text anchor",
    /// "picture").
    var foundByKind: String = "on screen"
}

nonisolated enum ReplayVisualLocator {

    /// The recorded picture covers this many points (see TaskRecordingPictureMaker).
    static let recordedPictureSizeInPoints = TaskRecordingPictureMaker.clickPictureSizeInPoints
    /// Ring size when the control's own size is unknown.
    static let defaultRingSizeInPoints = CGSize(width: 44, height: 28)

    static func locate(
        _ searchRequest: ReplayVisualSearchRequest,
        on searchDisplays: [ReplayVisualSearchDisplay]
    ) -> ReplayVisualMatch? {
        // The cursor's display first: that's where the user is working.
        let displaysInSearchOrder = searchDisplays.sorted { $0.isCursorScreen && !$1.isCursorScreen }

        // Words to look for: the control's recorded name, else the words
        // that were under the click (skills v2, read from the screen).
        let wordsToFind = [searchRequest.recordedName, searchRequest.textUnderClick]
            .compactMap { $0 }
            .first { ReplayTextMatching.isWorthReadingOnScreen($0) }
        let needsScreenText = wordsToFind != nil || searchRequest.textAnchor != nil
        // Each display's text is read once and used by both text looks.
        let recognizedTextByDisplay: [[RecognizedScreenText]] = needsScreenText
            ? displaysInSearchOrder.map { recognizedText(on: $0) }
            : []

        if let wordsToFind {
            var textMatchFrames: [CGRect] = []
            for recognizedTextOnDisplay in recognizedTextByDisplay {
                textMatchFrames += findText(wordsToFind, in: recognizedTextOnDisplay)
            }
            if let nearestTextFrame = nearest(textMatchFrames, to: searchRequest.recordedClickPointOnScreen) {
                return ReplayVisualMatch(
                    frameOnScreen: nearestTextFrame.insetBy(dx: -4, dy: -3),
                    howItWasFound: "its words \"\(wordsToFind)\" on screen (\(textMatchFrames.count) match\(textMatchFrames.count == 1 ? "" : "es"))",
                    foundByKind: "its words"
                )
            }
        }

        // A nameless control: find the steady words recorded beside it and
        // go the same distance from them.
        if let textAnchor = searchRequest.textAnchor {
            var anchorFrames: [CGRect] = []
            for recognizedTextOnDisplay in recognizedTextByDisplay {
                anchorFrames += findText(textAnchor.text, in: recognizedTextOnDisplay)
            }
            // The anchor nearest where it was when recording.
            let recordedAnchorCenter = searchRequest.recordedClickPointOnScreen.map {
                CGPoint(
                    x: $0.x - textAnchor.offsetFromAnchorCenterToClick.width,
                    y: $0.y - textAnchor.offsetFromAnchorCenterToClick.height
                )
            }
            if let nearestAnchorFrame = nearest(anchorFrames, to: recordedAnchorCenter) {
                let clickPoint = RecordedTextAnchorFinder.clickPoint(anchorFrameOnScreenNow: nearestAnchorFrame, anchor: textAnchor)
                let ringSize = ringSize(for: searchRequest.recordedControlSize)
                return ReplayVisualMatch(
                    frameOnScreen: CGRect(
                        x: clickPoint.x - ringSize.width / 2,
                        y: clickPoint.y - ringSize.height / 2,
                        width: ringSize.width,
                        height: ringSize.height
                    ),
                    howItWasFound: "beside the words \"\(textAnchor.text)\" (\(anchorFrames.count) match\(anchorFrames.count == 1 ? "" : "es"))",
                    foundByKind: "text anchor"
                )
            }
        }

        if let recordedClickPicture = searchRequest.recordedClickPicture {
            // The recorded size first; then a little smaller and bigger, for
            // a window zoomed, a different display scale or a sidebar resized.
            for pictureScale in pictureScalesToTry {
                for searchDisplay in displaysInSearchOrder {
                    guard let pictureMatch = findPictureOnDisplay(
                        recordedClickPicture,
                        clickPointInRecordedPicture: searchRequest.clickPointInRecordedPicture,
                        pictureScale: pictureScale,
                        on: searchDisplay
                    ) else { continue }
                    let baseRingSize = ringSize(for: searchRequest.recordedControlSize)
                    let ringSize = CGSize(width: baseRingSize.width * pictureScale, height: baseRingSize.height * pictureScale)
                    return ReplayVisualMatch(
                        frameOnScreen: CGRect(
                            x: pictureMatch.clickPointOnScreen.x - ringSize.width / 2,
                            y: pictureMatch.clickPointOnScreen.y - ringSize.height / 2,
                            width: ringSize.width,
                            height: ringSize.height
                        ),
                        howItWasFound: String(format: "its recorded picture at %.0f%% size (match %.2f, next best %.2f)", pictureScale * 100, pictureMatch.score, pictureMatch.secondBestScore),
                        foundByKind: "picture"
                    )
                }
            }
        }
        return nil
    }

    /// Picture sizes tried, in order (1 = as recorded).
    static let pictureScalesToTry: [CGFloat] = [1.0, 0.8, 1.25]

    /// The ring's size: the recorded control's, kept reasonable.
    static func ringSize(for recordedControlSize: CGSize?) -> CGSize {
        recordedControlSize.map {
            CGSize(width: min(max($0.width, 20), 400), height: min(max($0.height, 16), 200))
        } ?? defaultRingSizeInPoints
    }

    /// The candidate whose center is nearest the recorded click; the first
    /// when that is unknown.
    static func nearest(_ candidateFrames: [CGRect], to recordedPoint: CGPoint?) -> CGRect? {
        guard let recordedPoint else { return candidateFrames.first }
        return candidateFrames.min { firstFrame, secondFrame in
            hypot(firstFrame.midX - recordedPoint.x, firstFrame.midY - recordedPoint.y)
                < hypot(secondFrame.midX - recordedPoint.x, secondFrame.midY - recordedPoint.y)
        }
    }

    // MARK: Words On Screen

    /// One line Vision read, and the display it is on (for mapping boxes).
    nonisolated struct RecognizedScreenText {
        let recognizedText: VNRecognizedText
        let lineBoundingBox: CGRect
        let displayFrameInCoreGraphicsCoordinates: CGRect
    }

    private static func recognizedText(on searchDisplay: ReplayVisualSearchDisplay) -> [RecognizedScreenText] {
        let textRecognitionRequest = VNRecognizeTextRequest()
        textRecognitionRequest.recognitionLevel = .accurate
        // Control names are often not dictionary words ("Untitled-1").
        textRecognitionRequest.usesLanguageCorrection = false
        let imageRequestHandler = VNImageRequestHandler(cgImage: searchDisplay.displayImage, options: [:])
        do {
            try imageRequestHandler.perform([textRecognitionRequest])
        } catch {
            print("🔁 Task replay: reading the screen's text failed: \(error)")
            return []
        }
        return (textRecognitionRequest.results ?? []).compactMap { textObservation in
            guard let recognizedText = textObservation.topCandidates(1).first else { return nil }
            return RecognizedScreenText(
                recognizedText: recognizedText,
                lineBoundingBox: textObservation.boundingBox,
                displayFrameInCoreGraphicsCoordinates: searchDisplay.displayFrameInCoreGraphicsCoordinates
            )
        }
    }

    private static func findText(_ wordsToFind: String, in recognizedLines: [RecognizedScreenText]) -> [CGRect] {
        var matchedFrames: [CGRect] = []
        for recognizedLine in recognizedLines {
            let recognizedText = recognizedLine.recognizedText
            guard let matchedRange = ReplayTextMatching.rangeOfName(wordsToFind, in: recognizedText.string) else { continue }
            // The words' own box when Vision gives it, else the whole line.
            let normalizedBox = (try? recognizedText.boundingBox(for: matchedRange))?.boundingBox ?? recognizedLine.lineBoundingBox
            let displayFrame = recognizedLine.displayFrameInCoreGraphicsCoordinates
            // Vision boxes are normalized with a bottom-left origin.
            matchedFrames.append(CGRect(
                x: displayFrame.minX + normalizedBox.minX * displayFrame.width,
                y: displayFrame.minY + (1 - normalizedBox.maxY) * displayFrame.height,
                width: normalizedBox.width * displayFrame.width,
                height: normalizedBox.height * displayFrame.height
            ))
        }
        return matchedFrames
    }

    // MARK: Picture On Screen

    /// Coarse pass: one pixel for this many points.
    static let coarsePointsPerPixel: CGFloat = 3
    /// The part of the recorded picture that is matched, centered on the
    /// click: the control and a little around it, not the whole 300x200
    /// picture, whose edges (other files, other text) often change.
    static let matchedPatchSizeInPoints = CGSize(width: 140, height: 70)
    /// Accept only a clear match: this good, and better than the next best
    /// place by this much (a repeated icon in a list is ambiguous).
    static let minimumMatchScore: Float = 0.8
    static let minimumLeadOverNextBestScore: Float = 0.04

    nonisolated struct PictureMatch: Equatable, Sendable {
        let clickPointOnScreen: CGPoint
        let score: Float
        let secondBestScore: Float
    }

    private static func findPictureOnDisplay(
        _ recordedClickPicture: CGImage,
        clickPointInRecordedPicture recordedClickPointInPicture: CGPoint,
        pictureScale: CGFloat,
        on searchDisplay: ReplayVisualSearchDisplay
    ) -> PictureMatch? {
        let displayFrame = searchDisplay.displayFrameInCoreGraphicsCoordinates
        // The recorded picture drawn at this scale; the patch stays the
        // same size on screen around the scaled click point.
        let scaledPictureSizeInPoints = CGSize(
            width: (recordedPictureSizeInPoints.width * pictureScale).rounded(),
            height: (recordedPictureSizeInPoints.height * pictureScale).rounded()
        )
        let clickPointInRecordedPicture = CGPoint(
            x: recordedClickPointInPicture.x * pictureScale,
            y: recordedClickPointInPicture.y * pictureScale
        )
        let patchAreaInPicture = matchedPatchArea(
            clickPointInPicture: clickPointInRecordedPicture,
            pictureSizeInPoints: scaledPictureSizeInPoints
        )

        // Coarse: the whole display at one pixel per 3 points.
        guard let coarseDisplay = GrayscalePixelBuffer.make(
                from: searchDisplay.displayImage,
                width: Int(displayFrame.width / coarsePointsPerPixel),
                height: Int(displayFrame.height / coarsePointsPerPixel)),
              let coarsePicture = GrayscalePixelBuffer.make(
                from: recordedClickPicture,
                width: Int(scaledPictureSizeInPoints.width / coarsePointsPerPixel),
                height: Int(scaledPictureSizeInPoints.height / coarsePointsPerPixel)) else { return nil }
        let coarsePatch = coarsePicture.cropped(to: CGRect(
            x: patchAreaInPicture.minX / coarsePointsPerPixel,
            y: patchAreaInPicture.minY / coarsePointsPerPixel,
            width: patchAreaInPicture.width / coarsePointsPerPixel,
            height: patchAreaInPicture.height / coarsePointsPerPixel
        ))
        guard let coarseResult = TemplateMatcher.bestMatch(of: coarsePatch, in: coarseDisplay),
              coarseResult.score >= minimumMatchScore - 0.1 else { return nil }

        // Fine: one pixel per point, near the coarse spot.
        let coarseSpotInDisplayPoints = CGPoint(
            x: CGFloat(coarseResult.x) * coarsePointsPerPixel,
            y: CGFloat(coarseResult.y) * coarsePointsPerPixel
        )
        let searchMarginInPoints: CGFloat = 12
        let fineSearchArea = CGRect(
            x: coarseSpotInDisplayPoints.x - searchMarginInPoints,
            y: coarseSpotInDisplayPoints.y - searchMarginInPoints,
            width: patchAreaInPicture.width + searchMarginInPoints * 2,
            height: patchAreaInPicture.height + searchMarginInPoints * 2
        ).intersection(CGRect(origin: .zero, size: displayFrame.size))
        guard !fineSearchArea.isNull,
              let fineDisplayPart = GrayscalePixelBuffer.make(
                from: searchDisplay.displayImage,
                showingPart: fineSearchArea,
                ofImageCoveringPoints: displayFrame.size),
              let finePicture = GrayscalePixelBuffer.make(
                from: recordedClickPicture,
                width: Int(scaledPictureSizeInPoints.width),
                height: Int(scaledPictureSizeInPoints.height)) else { return nil }
        let finePatch = finePicture.cropped(to: patchAreaInPicture)
        guard let fineResult = TemplateMatcher.bestMatch(of: finePatch, in: fineDisplayPart) else { return nil }

        // The fine pass only looks near one spot, so the ambiguity check
        // comes from the coarse pass over the whole display.
        let isClearMatch = fineResult.score >= minimumMatchScore
            && coarseResult.score - coarseResult.secondBestScore >= minimumLeadOverNextBestScore
        print(String(format: "🔁 Task replay: picture search at %.0f%%: best %.2f, next best elsewhere %.2f (coarse), fine %.2f → %@",
                     pictureScale * 100, coarseResult.score, coarseResult.secondBestScore, fineResult.score, isClearMatch ? "found" : "not clear enough"))
        guard isClearMatch else { return nil }

        let patchTopLeftInDisplayPoints = CGPoint(
            x: fineSearchArea.minX + CGFloat(fineResult.x),
            y: fineSearchArea.minY + CGFloat(fineResult.y)
        )
        let clickPointInPatch = CGPoint(
            x: clickPointInRecordedPicture.x - patchAreaInPicture.minX,
            y: clickPointInRecordedPicture.y - patchAreaInPicture.minY
        )
        return PictureMatch(
            clickPointOnScreen: CGPoint(
                x: displayFrame.minX + patchTopLeftInDisplayPoints.x + clickPointInPatch.x,
                y: displayFrame.minY + patchTopLeftInDisplayPoints.y + clickPointInPatch.y
            ),
            score: fineResult.score,
            secondBestScore: coarseResult.secondBestScore
        )
    }

    /// The matched patch: `matchedPatchSizeInPoints` centered on the click,
    /// moved inside the picture.
    static func matchedPatchArea(clickPointInPicture: CGPoint, pictureSizeInPoints: CGSize) -> CGRect {
        TaskRecordingPictureMaker.areaCentered(
            on: clickPointInPicture,
            size: matchedPatchSizeInPoints,
            insideDisplayOfSize: pictureSizeInPoints
        )
    }

    /// Loads a saved step picture.
    static func loadRecordedPicture(fileName: String, taskIdentifier: String) -> CGImage? {
        let pictureURL = RecordedTaskStore.taskFolderURL(forTaskIdentifier: taskIdentifier)
            .appendingPathComponent(RecordedTaskStore.picturesFolderName, isDirectory: true)
            .appendingPathComponent(fileName)
        guard let imageSource = CGImageSourceCreateWithURL(pictureURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    }
}

// MARK: - Matching A Name In Read Text

nonisolated enum ReplayTextMatching {

    /// Short or symbol-only names ("+", "OK" is fine) match too much text.
    static func isWorthReadingOnScreen(_ recordedName: String) -> Bool {
        let normalizedName = normalized(recordedName)
        return normalizedName.count >= 2 && normalizedName.count <= 60
            && normalizedName.contains(where: { $0.isLetter })
    }

    /// Where the recorded name sits in a line of read text: the whole line,
    /// or whole words inside a line not much longer than the name. Ignores
    /// case, "…" and punctuation at the ends.
    static func rangeOfName(_ recordedName: String, in readLine: String) -> Range<String.Index>? {
        let normalizedName = normalized(recordedName)
        guard !normalizedName.isEmpty else { return nil }
        if normalized(readLine) == normalizedName {
            return readLine.startIndex..<readLine.endIndex
        }
        // A long line (a paragraph) mentioning the name isn't the control.
        guard readLine.count <= normalizedName.count + 24 else { return nil }
        let namePattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: normalizedName) + "(?![\\p{L}\\p{N}])"
        return readLine.range(of: namePattern, options: [.regularExpression, .caseInsensitive])
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
    }
}

// MARK: - Grey Pixels And Template Matching

/// A greyscale picture as floats, row 0 at the top.
nonisolated struct GrayscalePixelBuffer: Equatable, Sendable {
    let width: Int
    let height: Int
    let pixels: [Float]

    /// The whole image drawn at `width` x `height`.
    static func make(from image: CGImage, width: Int, height: Int) -> GrayscalePixelBuffer? {
        make(from: image, showingPart: nil, ofImageCoveringPoints: nil, width: width, height: height)
    }

    /// One part of an image that covers `imageSizeInPoints`, drawn at one
    /// pixel per point.
    static func make(from image: CGImage, showingPart partInPoints: CGRect, ofImageCoveringPoints imageSizeInPoints: CGSize) -> GrayscalePixelBuffer? {
        make(
            from: image,
            showingPart: partInPoints,
            ofImageCoveringPoints: imageSizeInPoints,
            width: Int(partInPoints.width),
            height: Int(partInPoints.height)
        )
    }

    private static func make(
        from image: CGImage,
        showingPart partInPoints: CGRect?,
        ofImageCoveringPoints imageSizeInPoints: CGSize?,
        width: Int,
        height: Int
    ) -> GrayscalePixelBuffer? {
        guard width > 0, height > 0 else { return nil }
        var grayBytes = [UInt8](repeating: 0, count: width * height)
        let didDraw = grayBytes.withUnsafeMutableBytes { grayBytesPointer -> Bool in
            guard let bitmapContext = CGContext(
                data: grayBytesPointer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            bitmapContext.interpolationQuality = .medium
            if let partInPoints, let imageSizeInPoints {
                // Draw the whole image scaled to one pixel per point, moved
                // so the part lands on the bitmap. The context's origin is
                // bottom-left, so the part's top edge is measured from the top.
                let drawnImageRect = CGRect(
                    x: -partInPoints.minX,
                    y: -(imageSizeInPoints.height - partInPoints.maxY),
                    width: imageSizeInPoints.width,
                    height: imageSizeInPoints.height
                )
                bitmapContext.draw(image, in: drawnImageRect)
            } else {
                bitmapContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return true
        }
        guard didDraw else { return nil }
        var grayFloats = [Float](repeating: 0, count: width * height)
        vDSP.convertElements(of: grayBytes, to: &grayFloats)
        return GrayscalePixelBuffer(width: width, height: height, pixels: grayFloats)
    }

    /// The pixels inside `area` (pixel units), clamped to the picture.
    func cropped(to area: CGRect) -> GrayscalePixelBuffer {
        let cropX = max(0, min(width - 1, Int(area.minX.rounded())))
        let cropY = max(0, min(height - 1, Int(area.minY.rounded())))
        let cropWidth = max(1, min(width - cropX, Int(area.width.rounded())))
        let cropHeight = max(1, min(height - cropY, Int(area.height.rounded())))
        var croppedPixels: [Float] = []
        croppedPixels.reserveCapacity(cropWidth * cropHeight)
        for rowIndex in cropY..<(cropY + cropHeight) {
            let rowStart = rowIndex * width + cropX
            croppedPixels.append(contentsOf: pixels[rowStart..<(rowStart + cropWidth)])
        }
        return GrayscalePixelBuffer(width: cropWidth, height: cropHeight, pixels: croppedPixels)
    }
}

/// Normalized cross-correlation: how alike a small picture is to every
/// same-sized place in a bigger one, from -1 to 1, unaffected by overall
/// brightness and contrast.
nonisolated enum TemplateMatcher {

    nonisolated struct Result: Equatable, Sendable {
        /// Top-left of the best place, in pixels of the searched picture.
        let x: Int
        let y: Int
        let score: Float
        /// The best score at least half the template's size away from the
        /// best place (another copy of the same icon scores high here).
        let secondBestScore: Float
    }

    static func bestMatch(of template: GrayscalePixelBuffer, in searchedPicture: GrayscalePixelBuffer) -> Result? {
        let templateWidth = template.width
        let templateHeight = template.height
        let positionCountX = searchedPicture.width - templateWidth + 1
        let positionCountY = searchedPicture.height - templateHeight + 1
        guard templateWidth >= 4, templateHeight >= 4, positionCountX >= 1, positionCountY >= 1 else { return nil }

        let templatePixelCount = Float(templateWidth * templateHeight)
        let templateMean = vDSP.mean(template.pixels)
        let zeroMeanTemplate = vDSP.add(-templateMean, template.pixels)
        let templateSumOfSquares = vDSP.sumOfSquares(zeroMeanTemplate)
        // A flat patch (blank background) matches anything.
        guard templateSumOfSquares / templatePixelCount > 4 else { return nil }

        let summedArea = SummedAreaTables(picture: searchedPicture)
        var scores = [Float](repeating: -1, count: positionCountX * positionCountY)

        searchedPicture.pixels.withUnsafeBufferPointer { searchedPixels in
            zeroMeanTemplate.withUnsafeBufferPointer { templatePixels in
                for positionY in 0..<positionCountY {
                    for positionX in 0..<positionCountX {
                        let (windowSum, windowSumOfSquares) = summedArea.sums(
                            x: positionX, y: positionY, width: templateWidth, height: templateHeight
                        )
                        let windowVariancePart = windowSumOfSquares - windowSum * windowSum / Double(templatePixelCount)
                        guard windowVariancePart > 1 else { continue }
                        // Σ window × (template − its mean) equals the
                        // covariance part, since the template part sums to 0.
                        var crossProductSum: Float = 0
                        for templateRowIndex in 0..<templateHeight {
                            var rowDotProduct: Float = 0
                            vDSP_dotpr(
                                searchedPixels.baseAddress! + (positionY + templateRowIndex) * searchedPicture.width + positionX, 1,
                                templatePixels.baseAddress! + templateRowIndex * templateWidth, 1,
                                &rowDotProduct,
                                vDSP_Length(templateWidth)
                            )
                            crossProductSum += rowDotProduct
                        }
                        let score = Double(crossProductSum) / (windowVariancePart * Double(templateSumOfSquares)).squareRoot()
                        scores[positionY * positionCountX + positionX] = Float(score)
                    }
                }
            }
        }

        guard let bestIndex = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[bestIndex] > -1 else { return nil }
        let bestX = bestIndex % positionCountX
        let bestY = bestIndex / positionCountX
        let exclusionHalfWidth = max(1, templateWidth / 2)
        let exclusionHalfHeight = max(1, templateHeight / 2)
        var secondBestScore: Float = -1
        for positionY in 0..<positionCountY {
            for positionX in 0..<positionCountX
            where abs(positionX - bestX) >= exclusionHalfWidth || abs(positionY - bestY) >= exclusionHalfHeight {
                secondBestScore = max(secondBestScore, scores[positionY * positionCountX + positionX])
            }
        }
        return Result(x: bestX, y: bestY, score: scores[bestIndex], secondBestScore: secondBestScore)
    }
}

/// Sums of pixels and squared pixels over any rectangle in constant time.
nonisolated struct SummedAreaTables {
    private let tableWidth: Int
    private let pixelSums: [Double]
    private let squaredPixelSums: [Double]

    init(picture: GrayscalePixelBuffer) {
        tableWidth = picture.width + 1
        var pixelSums = [Double](repeating: 0, count: (picture.width + 1) * (picture.height + 1))
        var squaredPixelSums = pixelSums
        for rowIndex in 0..<picture.height {
            var rowSum: Double = 0
            var rowSquaredSum: Double = 0
            for columnIndex in 0..<picture.width {
                let pixelValue = Double(picture.pixels[rowIndex * picture.width + columnIndex])
                rowSum += pixelValue
                rowSquaredSum += pixelValue * pixelValue
                let tableIndex = (rowIndex + 1) * (picture.width + 1) + columnIndex + 1
                pixelSums[tableIndex] = pixelSums[tableIndex - (picture.width + 1)] + rowSum
                squaredPixelSums[tableIndex] = squaredPixelSums[tableIndex - (picture.width + 1)] + rowSquaredSum
            }
        }
        self.pixelSums = pixelSums
        self.squaredPixelSums = squaredPixelSums
    }

    func sums(x: Int, y: Int, width: Int, height: Int) -> (sum: Double, sumOfSquares: Double) {
        let topLeft = y * tableWidth + x
        let topRight = y * tableWidth + x + width
        let bottomLeft = (y + height) * tableWidth + x
        let bottomRight = (y + height) * tableWidth + x + width
        return (
            pixelSums[bottomRight] - pixelSums[topRight] - pixelSums[bottomLeft] + pixelSums[topLeft],
            squaredPixelSums[bottomRight] - squaredPixelSums[topRight] - squaredPixelSums[bottomLeft] + squaredPixelSums[topLeft]
        )
    }
}
