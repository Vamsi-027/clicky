//
//  SentScreenImageEditing.swift
//  leanring-buddy
//
//  Applies the user's edits from the strip's editor (a crop and dark boxes
//  over areas they don't want to share) to an image Clicky sends, and keeps
//  the crop's position on the display so [POINT:x,y] still lands on the
//  right spot after a crop.
//

import AppKit

/// The edits the user made to one sent image. Every rectangle is in
/// normalized coordinates of the image's sharp source (0 to 1, top-left
/// origin), so edits don't depend on how big the image is drawn on screen
/// or how big it is when sent.
struct SentScreenImageEdits: Equatable {
    /// The part of the image to keep. Nil keeps the whole image.
    var cropAreaInNormalizedImageCoordinates: CGRect? = nil
    /// Areas the user covered with a solid dark box.
    var hiddenAreasInNormalizedImageCoordinates: [CGRect] = []
    /// Areas Clicky covered on its own because they looked like secrets
    /// (see SensitiveScreenAreaDetector).
    var automaticallyHiddenAreasInNormalizedImageCoordinates: [CGRect] = []
    /// True when the user chose, in the editor, to send this image with
    /// the automatically hidden areas uncovered.
    var isShowingAutomaticallyHiddenAreas = false

    /// Every area that gets a dark box in the sent image.
    var areasCoveredByBoxesInNormalizedImageCoordinates: [CGRect] {
        hiddenAreasInNormalizedImageCoordinates
            + (isShowingAutomaticallyHiddenAreas ? [] : automaticallyHiddenAreasInNormalizedImageCoordinates)
    }

    /// Whether the user changed anything themselves (Clicky's own boxes
    /// don't count).
    var hasUserMadeEdits: Bool {
        cropAreaInNormalizedImageCoordinates != nil
            || !hiddenAreasInNormalizedImageCoordinates.isEmpty
            || (isShowingAutomaticallyHiddenAreas && !automaticallyHiddenAreasInNormalizedImageCoordinates.isEmpty)
    }

    /// Whether the sent image differs from the plain capture at all.
    var hasAnyEdits: Bool {
        cropAreaInNormalizedImageCoordinates != nil || !areasCoveredByBoxesInNormalizedImageCoordinates.isEmpty
    }

    /// How many automatic boxes are covering secrets in the sent image.
    var automaticallyHiddenAreaCountStillCovered: Int {
        isShowingAutomaticallyHiddenAreas ? 0 : automaticallyHiddenAreasInNormalizedImageCoordinates.count
    }
}

enum SentScreenImageEditing {

    /// Crops or boxes smaller than this (as a fraction of the image's
    /// width or height) are treated as stray clicks and ignored.
    static let smallestEditAreaFraction: CGFloat = 0.02

    /// Marks where the note about the edits starts in the label the
    /// model reads, so editing again replaces the note instead of adding a
    /// second one.
    static let userEditsLabelMarker = " — edited before sending:"

    /// Draws the user's edits into the sharp source image and makes the
    /// image that's sent: dark boxes first, then the crop, then the usual
    /// scale-down and JPEG encoding. Edits always start from the untouched
    /// source, so editing twice never compounds. Nil if the capture can't
    /// be edited or drawing fails.
    static func applying(
        _ userEdits: SentScreenImageEdits,
        to screenCapture: CompanionScreenCapture
    ) -> CompanionScreenCapture? {
        guard let sourceImageForEditing = screenCapture.sourceImageForEditing else { return nil }

        guard let imageWithHiddenAreas = drawingHiddenAreas(
            userEdits.areasCoveredByBoxesInNormalizedImageCoordinates,
            onto: sourceImageForEditing
        ) else { return nil }

        // Crop on whole pixels, then work out exactly which normalized area
        // that is, so the display mapping below matches the image to the pixel.
        var imageToSend = imageWithHiddenAreas
        var keptAreaInNormalizedImageCoordinates = CGRect(x: 0, y: 0, width: 1, height: 1)
        if let cropAreaInNormalizedImageCoordinates = userEdits.cropAreaInNormalizedImageCoordinates {
            let cropRectInPixels = pixelRect(
                forNormalizedArea: cropAreaInNormalizedImageCoordinates,
                imageWidthInPixels: imageWithHiddenAreas.width,
                imageHeightInPixels: imageWithHiddenAreas.height
            )
            guard cropRectInPixels.width >= 1, cropRectInPixels.height >= 1,
                  let croppedImage = imageWithHiddenAreas.cropping(to: cropRectInPixels) else { return nil }
            imageToSend = croppedImage
            keptAreaInNormalizedImageCoordinates = normalizedArea(
                forPixelRect: cropRectInPixels,
                imageWidthInPixels: imageWithHiddenAreas.width,
                imageHeightInPixels: imageWithHiddenAreas.height
            )
        }

        guard let encodedImage = ScreenContextImageBuilder.makeResizedJPEG(
            from: imageToSend,
            maximumLongEdgeInPixels: ScreenContextImageBuilder.maximumSentLongEdgeInPixels
        ) else { return nil }

        let sourceRegionInDisplayPoints = screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin
            ?? CGRect(x: 0, y: 0, width: screenCapture.displayWidthInPoints, height: screenCapture.displayHeightInPoints)

        var editedScreenCapture = CompanionScreenCapture(
            imageData: encodedImage.jpegData,
            label: labelForModel(screenCapture.label, describing: userEdits),
            isCursorScreen: screenCapture.isCursorScreen,
            displayWidthInPoints: screenCapture.displayWidthInPoints,
            displayHeightInPoints: screenCapture.displayHeightInPoints,
            displayFrame: screenCapture.displayFrame,
            screenshotWidthInPixels: encodedImage.widthInPixels,
            screenshotHeightInPixels: encodedImage.heightInPixels
        )
        // Uncropped images keep the region they had (nil for a whole display).
        editedScreenCapture.capturedRegionInDisplayPointsTopLeftOrigin = userEdits.cropAreaInNormalizedImageCoordinates == nil
            ? screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin
            : regionInDisplayPoints(
                ofNormalizedArea: keptAreaInNormalizedImageCoordinates,
                withinSourceRegionInDisplayPoints: sourceRegionInDisplayPoints
            )
        editedScreenCapture.descriptionForUser = screenCapture.descriptionForUser
        editedScreenCapture.sourceImageForEditing = sourceImageForEditing
        editedScreenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin = screenCapture.sourceImageRegionInDisplayPointsTopLeftOrigin
        editedScreenCapture.userEdits = userEdits
        editedScreenCapture.pageTourScrollPosition = screenCapture.pageTourScrollPosition
        return editedScreenCapture
    }

    // MARK: - Geometry

    /// Where a normalized area of the source image sits on the display.
    /// This is what keeps pointing right after a crop: the model's
    /// [POINT:x,y] is in the cropped image's pixels, and CompanionManager
    /// maps it through this region.
    static func regionInDisplayPoints(
        ofNormalizedArea normalizedArea: CGRect,
        withinSourceRegionInDisplayPoints sourceRegionInDisplayPoints: CGRect
    ) -> CGRect {
        CGRect(
            x: sourceRegionInDisplayPoints.minX + normalizedArea.minX * sourceRegionInDisplayPoints.width,
            y: sourceRegionInDisplayPoints.minY + normalizedArea.minY * sourceRegionInDisplayPoints.height,
            width: normalizedArea.width * sourceRegionInDisplayPoints.width,
            height: normalizedArea.height * sourceRegionInDisplayPoints.height
        )
    }

    /// The whole-pixel rectangle (top-left origin) covering a normalized
    /// area, kept inside the image.
    static func pixelRect(
        forNormalizedArea normalizedArea: CGRect,
        imageWidthInPixels: Int,
        imageHeightInPixels: Int
    ) -> CGRect {
        let imageWidth = CGFloat(imageWidthInPixels)
        let imageHeight = CGFloat(imageHeightInPixels)
        let pixelRectBeforeRounding = CGRect(
            x: normalizedArea.minX * imageWidth,
            y: normalizedArea.minY * imageHeight,
            width: normalizedArea.width * imageWidth,
            height: normalizedArea.height * imageHeight
        )
        let pixelRectInsideImage = pixelRectBeforeRounding.integral.intersection(
            CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        )
        return pixelRectInsideImage.isNull ? .zero : pixelRectInsideImage
    }

    static func normalizedArea(
        forPixelRect pixelRect: CGRect,
        imageWidthInPixels: Int,
        imageHeightInPixels: Int
    ) -> CGRect {
        let imageWidth = CGFloat(max(1, imageWidthInPixels))
        let imageHeight = CGFloat(max(1, imageHeightInPixels))
        return CGRect(
            x: pixelRect.minX / imageWidth,
            y: pixelRect.minY / imageHeight,
            width: pixelRect.width / imageWidth,
            height: pixelRect.height / imageHeight
        )
    }

    /// Turns a drag on the editor's picture (start and end in the picture's
    /// own points, top-left origin) into a normalized area, kept inside the
    /// picture whichever direction the user dragged. Nil for a drag too
    /// small to mean anything.
    static func normalizedArea(
        fromDragStart dragStartPoint: CGPoint,
        to dragEndPoint: CGPoint,
        inPictureOfSize pictureSizeInPoints: CGSize
    ) -> CGRect? {
        guard pictureSizeInPoints.width > 0, pictureSizeInPoints.height > 0 else { return nil }

        func clampedToUnitRange(_ value: CGFloat) -> CGFloat {
            min(1, max(0, value))
        }
        let startX = clampedToUnitRange(dragStartPoint.x / pictureSizeInPoints.width)
        let startY = clampedToUnitRange(dragStartPoint.y / pictureSizeInPoints.height)
        let endX = clampedToUnitRange(dragEndPoint.x / pictureSizeInPoints.width)
        let endY = clampedToUnitRange(dragEndPoint.y / pictureSizeInPoints.height)

        let draggedArea = CGRect(
            x: min(startX, endX),
            y: min(startY, endY),
            width: abs(endX - startX),
            height: abs(endY - startY)
        )
        guard draggedArea.width >= smallestEditAreaFraction,
              draggedArea.height >= smallestEditAreaFraction else { return nil }
        return draggedArea
    }

    // MARK: - Label For The Model

    /// The image's label with a short note about the user's edits, so the
    /// model knows the dark boxes are deliberate and doesn't point at them
    /// or ask what's under them. Any earlier note is replaced.
    static func labelForModel(
        _ currentLabel: String,
        describing userEdits: SentScreenImageEdits
    ) -> String {
        var labelWithoutEditsNote = currentLabel
        if let markerRange = currentLabel.range(of: userEditsLabelMarker) {
            labelWithoutEditsNote = String(currentLabel[..<markerRange.lowerBound])
        }
        guard userEdits.hasAnyEdits else { return labelWithoutEditsNote }

        var editDescriptions: [String] = []
        if userEdits.cropAreaInNormalizedImageCoordinates != nil {
            editDescriptions.append("cropped to the part they want to share")
        }
        let hiddenAreaCount = userEdits.areasCoveredByBoxesInNormalizedImageCoordinates.count
        if hiddenAreaCount > 0 {
            let areaWord = hiddenAreaCount == 1 ? "1 area" : "\(hiddenAreaCount) areas"
            editDescriptions.append("\(areaWord) with private information deliberately hidden behind solid dark grey boxes (don't point at them or ask what's under them)")
        }
        return labelWithoutEditsNote + userEditsLabelMarker + " " + editDescriptions.joined(separator: "; ")
    }

    // MARK: - Drawing

    /// Covers each hidden area with a solid box. Solid rather than blurred,
    /// because a light blur can sometimes be read back.
    private static func drawingHiddenAreas(
        _ hiddenAreasInNormalizedImageCoordinates: [CGRect],
        onto sourceImage: CGImage
    ) -> CGImage? {
        if hiddenAreasInNormalizedImageCoordinates.isEmpty { return sourceImage }

        guard let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let drawingContext = CGContext(
                data: nil,
                width: sourceImage.width,
                height: sourceImage.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }

        let imageWidth = CGFloat(sourceImage.width)
        let imageHeight = CGFloat(sourceImage.height)
        drawingContext.draw(sourceImage, in: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))

        drawingContext.setFillColor(CGColor(gray: 0.22, alpha: 1))
        for hiddenAreaInNormalizedImageCoordinates in hiddenAreasInNormalizedImageCoordinates {
            // Core Graphics draws with a bottom-left origin; the areas are top-left.
            let hiddenRectInContext = CGRect(
                x: hiddenAreaInNormalizedImageCoordinates.minX * imageWidth,
                y: (1 - hiddenAreaInNormalizedImageCoordinates.maxY) * imageHeight,
                width: hiddenAreaInNormalizedImageCoordinates.width * imageWidth,
                height: hiddenAreaInNormalizedImageCoordinates.height * imageHeight
            ).integral
            drawingContext.fill(hiddenRectInContext)
        }

        return drawingContext.makeImage()
    }
}
