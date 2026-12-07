//
//  ScreenContextSnapshot.swift
//  leanring-buddy
//
//  Captures everything the screen decision step needs, on the Mac only,
//  the moment the user lets go of the push-to-talk shortcut: a sharp image
//  of every display and a list of the visible windows (app, title, frame,
//  front-to-back order). Nothing here is uploaded. ScreenContextDecider
//  picks which displays or windows the question needs, and
//  ScreenContextImageBuilder turns only those into the JPEGs that get sent.
//

import AppKit
import CoreGraphics
import ScreenCaptureKit

/// One display, captured at a higher resolution than we send so a single
/// window can be cropped out of it and still have readable text.
struct ScreenContextCapturedDisplay {
    let screenshotImage: CGImage
    let isCursorScreen: Bool
    /// AppKit coordinates (bottom-left origin), matching NSEvent.mouseLocation
    /// and the overlay windows. Used to map [POINT:...] tags back to the screen.
    let displayFrameInAppKitCoordinates: CGRect
    /// Core Graphics coordinates (top-left origin of the main display),
    /// matching the window bounds that CGWindowListCopyWindowInfo reports.
    let displayFrameInCoreGraphicsCoordinates: CGRect
}

/// A normal app window that was visible when the user let go of the shortcut.
struct ScreenContextVisibleWindow {
    let windowNumber: CGWindowID
    let owningApplicationName: String
    let windowTitle: String
    /// 0 is the frontmost window on screen, 1 the one behind it, and so on.
    let frontToBackOrderIndex: Int
    /// Index into ScreenContextSnapshot.capturedDisplays of the display that
    /// shows most of this window.
    let displayIndex: Int
    /// The window's frame on that display, in points, with a top-left origin,
    /// clipped to the display's edges.
    let frameInDisplayPointsTopLeftOrigin: CGRect
    /// True for the top window of the app the user is working in, which is
    /// the window keyboard input goes to.
    let isFrontmostApplicationTopWindow: Bool
    /// True if this is the topmost window under the mouse cursor.
    let isUnderMouseCursor: Bool
    /// Roughly how much of the window is hidden behind windows in front of
    /// it (0 = fully visible, 1 = fully hidden). A crop of a mostly hidden
    /// window would show the windows covering it instead, so the decider
    /// sends the whole display in that case.
    let fractionCoveredByWindowsInFront: CGFloat
}

/// Everything captured at key release. A class (main-actor isolated by the
/// project's default isolation) so it can be handed between tasks.
final class ScreenContextSnapshot {
    /// The display with the cursor comes first.
    let capturedDisplays: [ScreenContextCapturedDisplay]
    /// Front to back.
    let visibleWindows: [ScreenContextVisibleWindow]
    let captureDurationInSeconds: TimeInterval

    init(
        capturedDisplays: [ScreenContextCapturedDisplay],
        visibleWindows: [ScreenContextVisibleWindow],
        captureDurationInSeconds: TimeInterval
    ) {
        self.capturedDisplays = capturedDisplays
        self.visibleWindows = visibleWindows
        self.captureDurationInSeconds = captureDurationInSeconds
    }

    var cursorDisplayIndex: Int {
        capturedDisplays.firstIndex(where: { $0.isCursorScreen }) ?? 0
    }
}

enum ScreenContextSnapshotCapture {
    /// Long edge of the local capture. Larger than what we send (see
    /// ScreenContextImageBuilder) so a cropped window stays sharp.
    static let maximumCapturedLongEdgeInPixels = 2048

    static func captureSnapshot() async throws -> ScreenContextSnapshot {
        let captureStartDate = Date()
        let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        guard !shareableContent.displays.isEmpty else {
            throw NSError(domain: "ScreenContextSnapshot", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No display available for capture"])
        }

        let mouseLocationInAppKitCoordinates = NSEvent.mouseLocation

        // Never capture Clicky's own overlay and panel.
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownAppWindows = shareableContent.windows.filter { window in
            window.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }

        // SCDisplay.frame is in Core Graphics coordinates (top-left origin),
        // while NSEvent.mouseLocation and the overlay use AppKit coordinates
        // (bottom-left origin). Keep both for each display.
        var nsScreenByDisplayID: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                nsScreenByDisplayID[screenNumber] = screen
            }
        }

        func appKitFrame(for display: SCDisplay) -> CGRect {
            return nsScreenByDisplayID[display.displayID]?.frame
                ?? CGRect(x: display.frame.origin.x, y: display.frame.origin.y,
                          width: CGFloat(display.width), height: CGFloat(display.height))
        }

        // Cursor display first, so it is image 1 whenever it is sent.
        let sortedDisplays = shareableContent.displays.sorted { displayA, displayB in
            let displayAContainsCursor = appKitFrame(for: displayA).contains(mouseLocationInAppKitCoordinates)
            let displayBContainsCursor = appKitFrame(for: displayB).contains(mouseLocationInAppKitCoordinates)
            if displayAContainsCursor != displayBContainsCursor { return displayAContainsCursor }
            return false
        }

        var capturedDisplays: [ScreenContextCapturedDisplay] = []
        for display in sortedDisplays {
            let displayFrameInAppKitCoordinates = appKitFrame(for: display)

            let streamConfiguration = SCStreamConfiguration()
            let aspectRatio = CGFloat(display.width) / CGFloat(display.height)
            if display.width >= display.height {
                streamConfiguration.width = maximumCapturedLongEdgeInPixels
                streamConfiguration.height = Int(CGFloat(maximumCapturedLongEdgeInPixels) / aspectRatio)
            } else {
                streamConfiguration.height = maximumCapturedLongEdgeInPixels
                streamConfiguration.width = Int(CGFloat(maximumCapturedLongEdgeInPixels) * aspectRatio)
            }

            let contentFilter = SCContentFilter(display: display, excludingWindows: ownAppWindows)
            let screenshotImage = try await SCScreenshotManager.captureImage(
                contentFilter: contentFilter,
                configuration: streamConfiguration
            )

            capturedDisplays.append(ScreenContextCapturedDisplay(
                screenshotImage: screenshotImage,
                isCursorScreen: displayFrameInAppKitCoordinates.contains(mouseLocationInAppKitCoordinates),
                displayFrameInAppKitCoordinates: displayFrameInAppKitCoordinates,
                displayFrameInCoreGraphicsCoordinates: display.frame
            ))
        }

        let visibleWindows = listVisibleWindows(
            on: capturedDisplays,
            mouseLocationInAppKitCoordinates: mouseLocationInAppKitCoordinates
        )

        return ScreenContextSnapshot(
            capturedDisplays: capturedDisplays,
            visibleWindows: visibleWindows,
            captureDurationInSeconds: Date().timeIntervalSince(captureStartDate)
        )
    }

    /// Lists normal app windows front to back. CGWindowListCopyWindowInfo is
    /// used (rather than SCShareableContent.windows) because it reports the
    /// windows in front-to-back order, which we need to know which window
    /// the user is working in and which windows are covered.
    private static func listVisibleWindows(
        on capturedDisplays: [ScreenContextCapturedDisplay],
        mouseLocationInAppKitCoordinates: CGPoint
    ) -> [ScreenContextVisibleWindow] {
        guard let windowInfoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        // Window bounds use Core Graphics coordinates, whose origin is the
        // top-left of the main display (the NSScreen at AppKit origin 0,0).
        let mainDisplayHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        let mouseLocationInCoreGraphicsCoordinates = CGPoint(
            x: mouseLocationInAppKitCoordinates.x,
            y: mainDisplayHeight - mouseLocationInAppKitCoordinates.y
        )

        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        let frontmostApplicationProcessIdentifier = NSWorkspace.shared.frontmostApplication?.processIdentifier

        struct NormalWindowCandidate {
            let windowNumber: CGWindowID
            let owningProcessIdentifier: pid_t
            let owningApplicationName: String
            let windowTitle: String
            let frameInCoreGraphicsCoordinates: CGRect
        }

        var normalWindowCandidates: [NormalWindowCandidate] = []
        for windowInfo in windowInfoList {
            // Layer 0 is where normal app windows live. Menu bar, Dock,
            // overlays and status items sit on other layers.
            guard let windowLayer = windowInfo[kCGWindowLayer as String] as? Int, windowLayer == 0 else { continue }
            guard let owningProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? pid_t,
                  owningProcessIdentifier != ownProcessIdentifier else { continue }
            if let windowAlpha = windowInfo[kCGWindowAlpha as String] as? Double, windowAlpha <= 0.01 { continue }
            guard let windowNumber = windowInfo[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let frameInCoreGraphicsCoordinates = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else { continue }
            // Skip tiny windows like tooltips and palettes.
            guard frameInCoreGraphicsCoordinates.width >= 120,
                  frameInCoreGraphicsCoordinates.height >= 120 else { continue }

            normalWindowCandidates.append(NormalWindowCandidate(
                windowNumber: windowNumber,
                owningProcessIdentifier: owningProcessIdentifier,
                owningApplicationName: windowInfo[kCGWindowOwnerName as String] as? String ?? "",
                windowTitle: windowInfo[kCGWindowName as String] as? String ?? "",
                frameInCoreGraphicsCoordinates: frameInCoreGraphicsCoordinates
            ))
        }

        let frontmostApplicationTopWindowNumber = normalWindowCandidates.first(where: { candidate in
            candidate.owningProcessIdentifier == frontmostApplicationProcessIdentifier
        })?.windowNumber
        let topWindowUnderMouseNumber = normalWindowCandidates.first(where: { candidate in
            candidate.frameInCoreGraphicsCoordinates.contains(mouseLocationInCoreGraphicsCoordinates)
        })?.windowNumber

        var visibleWindows: [ScreenContextVisibleWindow] = []
        for (frontToBackOrderIndex, candidate) in normalWindowCandidates.enumerated() {
            // The display showing the biggest part of the window owns it.
            var bestDisplayIndex: Int?
            var bestVisibleAreaOnDisplay: CGFloat = 0
            for (displayIndex, capturedDisplay) in capturedDisplays.enumerated() {
                let visiblePartOnDisplay = candidate.frameInCoreGraphicsCoordinates
                    .intersection(capturedDisplay.displayFrameInCoreGraphicsCoordinates)
                let visibleAreaOnDisplay = visiblePartOnDisplay.isNull ? 0 : visiblePartOnDisplay.width * visiblePartOnDisplay.height
                if visibleAreaOnDisplay > bestVisibleAreaOnDisplay {
                    bestVisibleAreaOnDisplay = visibleAreaOnDisplay
                    bestDisplayIndex = displayIndex
                }
            }
            guard let displayIndex = bestDisplayIndex else { continue }

            let displayFrameInCoreGraphicsCoordinates = capturedDisplays[displayIndex].displayFrameInCoreGraphicsCoordinates
            let visibleFrameInCoreGraphicsCoordinates = candidate.frameInCoreGraphicsCoordinates
                .intersection(displayFrameInCoreGraphicsCoordinates)
            let frameInDisplayPointsTopLeftOrigin = visibleFrameInCoreGraphicsCoordinates.offsetBy(
                dx: -displayFrameInCoreGraphicsCoordinates.origin.x,
                dy: -displayFrameInCoreGraphicsCoordinates.origin.y
            )

            // Add up the overlap with every window in front of this one. Overlaps
            // between those front windows are counted twice, so this can
            // overestimate coverage, which only makes the decider more careful.
            var coveredArea: CGFloat = 0
            for windowInFront in normalWindowCandidates.prefix(frontToBackOrderIndex) {
                let overlap = windowInFront.frameInCoreGraphicsCoordinates.intersection(visibleFrameInCoreGraphicsCoordinates)
                if !overlap.isNull {
                    coveredArea += overlap.width * overlap.height
                }
            }
            let visibleArea = visibleFrameInCoreGraphicsCoordinates.width * visibleFrameInCoreGraphicsCoordinates.height
            let fractionCoveredByWindowsInFront = visibleArea > 0 ? min(1, coveredArea / visibleArea) : 1

            visibleWindows.append(ScreenContextVisibleWindow(
                windowNumber: candidate.windowNumber,
                owningApplicationName: candidate.owningApplicationName,
                windowTitle: candidate.windowTitle,
                frontToBackOrderIndex: frontToBackOrderIndex,
                displayIndex: displayIndex,
                frameInDisplayPointsTopLeftOrigin: frameInDisplayPointsTopLeftOrigin,
                isFrontmostApplicationTopWindow: candidate.windowNumber == frontmostApplicationTopWindowNumber,
                isUnderMouseCursor: candidate.windowNumber == topWindowUnderMouseNumber,
                fractionCoveredByWindowsInFront: fractionCoveredByWindowsInFront
            ))
        }

        return visibleWindows
    }
}

/// Turns the decider's targets into the labeled JPEGs that are sent.
enum ScreenContextImageBuilder {
    /// Long edge of every image sent. Image tokens grow with pixel count, so
    /// 1024 instead of the old 1280 cuts about a third of them per full screen.
    static let maximumSentLongEdgeInPixels = 1024

    static func makeImagesToSend(
        for targets: [ScreenContextTarget],
        from snapshot: ScreenContextSnapshot
    ) -> [CompanionScreenCapture] {
        var imagesToSend: [CompanionScreenCapture] = []
        let sentImageCount = targets.count

        for (targetIndex, target) in targets.enumerated() {
            let imageNumber = targetIndex + 1
            switch target {
            case .wholeDisplay(let displayIndex):
                guard snapshot.capturedDisplays.indices.contains(displayIndex) else { continue }
                let capturedDisplay = snapshot.capturedDisplays[displayIndex]
                guard let encodedImage = makeResizedJPEG(
                    from: capturedDisplay.screenshotImage,
                    maximumLongEdgeInPixels: maximumSentLongEdgeInPixels
                ) else { continue }

                let imageLabel: String
                if sentImageCount == 1 && capturedDisplay.isCursorScreen {
                    imageLabel = "user's screen (cursor is here)"
                } else if capturedDisplay.isCursorScreen {
                    imageLabel = "screen \(imageNumber) of \(sentImageCount) — cursor is on this screen (primary focus)"
                } else {
                    imageLabel = "screen \(imageNumber) of \(sentImageCount) — secondary screen"
                }

                imagesToSend.append(CompanionScreenCapture(
                    imageData: encodedImage.jpegData,
                    label: imageLabel,
                    isCursorScreen: capturedDisplay.isCursorScreen,
                    displayWidthInPoints: Int(capturedDisplay.displayFrameInAppKitCoordinates.width),
                    displayHeightInPoints: Int(capturedDisplay.displayFrameInAppKitCoordinates.height),
                    displayFrame: capturedDisplay.displayFrameInAppKitCoordinates,
                    screenshotWidthInPixels: encodedImage.widthInPixels,
                    screenshotHeightInPixels: encodedImage.heightInPixels
                ))

            case .singleWindow(let visibleWindow):
                guard snapshot.capturedDisplays.indices.contains(visibleWindow.displayIndex) else { continue }
                let capturedDisplay = snapshot.capturedDisplays[visibleWindow.displayIndex]
                let displaySizeInPoints = capturedDisplay.displayFrameInAppKitCoordinates.size
                guard displaySizeInPoints.width > 0, displaySizeInPoints.height > 0 else { continue }

                // The capture is in pixels, the window frame in points.
                let pixelsPerPointHorizontally = CGFloat(capturedDisplay.screenshotImage.width) / displaySizeInPoints.width
                let pixelsPerPointVertically = CGFloat(capturedDisplay.screenshotImage.height) / displaySizeInPoints.height
                let windowFrame = visibleWindow.frameInDisplayPointsTopLeftOrigin
                let cropRectInPixels = CGRect(
                    x: windowFrame.minX * pixelsPerPointHorizontally,
                    y: windowFrame.minY * pixelsPerPointVertically,
                    width: windowFrame.width * pixelsPerPointHorizontally,
                    height: windowFrame.height * pixelsPerPointVertically
                ).integral.intersection(CGRect(
                    x: 0, y: 0,
                    width: capturedDisplay.screenshotImage.width,
                    height: capturedDisplay.screenshotImage.height
                ))
                guard !cropRectInPixels.isNull, cropRectInPixels.width >= 1, cropRectInPixels.height >= 1,
                      let croppedWindowImage = capturedDisplay.screenshotImage.cropping(to: cropRectInPixels),
                      let encodedImage = makeResizedJPEG(
                        from: croppedWindowImage,
                        maximumLongEdgeInPixels: maximumSentLongEdgeInPixels
                      ) else { continue }

                // The exact region that ended up in the image, in display
                // points, so a [POINT:x,y] in the crop maps back to the screen.
                let croppedRegionInDisplayPointsTopLeftOrigin = CGRect(
                    x: cropRectInPixels.minX / pixelsPerPointHorizontally,
                    y: cropRectInPixels.minY / pixelsPerPointVertically,
                    width: cropRectInPixels.width / pixelsPerPointHorizontally,
                    height: cropRectInPixels.height / pixelsPerPointVertically
                )

                let windowDescription = visibleWindow.windowTitle.isEmpty
                    ? "the \(visibleWindow.owningApplicationName) window"
                    : "the \(visibleWindow.owningApplicationName) window \"\(visibleWindow.windowTitle)\""
                let displayDescription = capturedDisplay.isCursorScreen
                    ? "the screen the cursor is on"
                    : "a screen the cursor is not on"
                let imageLabel = "screen \(imageNumber) of \(sentImageCount) — only \(windowDescription), cropped from \(displayDescription)"

                var windowImageToSend = CompanionScreenCapture(
                    imageData: encodedImage.jpegData,
                    label: imageLabel,
                    isCursorScreen: capturedDisplay.isCursorScreen,
                    displayWidthInPoints: Int(displaySizeInPoints.width),
                    displayHeightInPoints: Int(displaySizeInPoints.height),
                    displayFrame: capturedDisplay.displayFrameInAppKitCoordinates,
                    screenshotWidthInPixels: encodedImage.widthInPixels,
                    screenshotHeightInPixels: encodedImage.heightInPixels
                )
                windowImageToSend.capturedRegionInDisplayPointsTopLeftOrigin = croppedRegionInDisplayPointsTopLeftOrigin
                imagesToSend.append(windowImageToSend)
            }
        }

        return imagesToSend
    }

    /// Scales the image down (never up) so its long edge fits, then encodes
    /// it as JPEG at the same quality Clicky always used.
    private static func makeResizedJPEG(
        from sourceImage: CGImage,
        maximumLongEdgeInPixels: Int
    ) -> (jpegData: Data, widthInPixels: Int, heightInPixels: Int)? {
        let sourceLongEdgeInPixels = max(sourceImage.width, sourceImage.height)
        guard sourceLongEdgeInPixels > 0 else { return nil }
        let scaleFactor = min(1.0, CGFloat(maximumLongEdgeInPixels) / CGFloat(sourceLongEdgeInPixels))
        let resizedWidthInPixels = max(1, Int((CGFloat(sourceImage.width) * scaleFactor).rounded()))
        let resizedHeightInPixels = max(1, Int((CGFloat(sourceImage.height) * scaleFactor).rounded()))

        var imageToEncode = sourceImage
        if scaleFactor < 1.0 {
            guard let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let resizingContext = CGContext(
                    data: nil,
                    width: resizedWidthInPixels,
                    height: resizedHeightInPixels,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: sRGBColorSpace,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else { return nil }
            resizingContext.interpolationQuality = .high
            resizingContext.draw(sourceImage, in: CGRect(x: 0, y: 0, width: resizedWidthInPixels, height: resizedHeightInPixels))
            guard let resizedImage = resizingContext.makeImage() else { return nil }
            imageToEncode = resizedImage
        }

        guard let jpegData = NSBitmapImageRep(cgImage: imageToEncode)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            return nil
        }
        return (jpegData, imageToEncode.width, imageToEncode.height)
    }
}
