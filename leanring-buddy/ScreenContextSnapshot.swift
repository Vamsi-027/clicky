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
    let owningProcessIdentifier: pid_t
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
    /// The whole window frame in Core Graphics global coordinates (top-left
    /// origin of the main display), not clipped to a display.
    let fullFrameInCoreGraphicsCoordinates: CGRect
    /// True if ScreenCaptureExclusion left this window out of the capture
    /// (never send list, private window). A crop of it would show only a box.
    let isLeftOutOfCapture: Bool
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
    /// Windows whose pixels were never captured (see ScreenCaptureExclusion).
    let windowsLeftOutOfCapture: [WindowLeftOutOfCapture]
    /// Boxes over the visible parts of those windows, put into every sent
    /// image whether or not "Hide secrets before sending" is on.
    let leftOutWindowAreas: [SensitiveScreenArea]
    let captureDurationInSeconds: TimeInterval

    init(
        capturedDisplays: [ScreenContextCapturedDisplay],
        visibleWindows: [ScreenContextVisibleWindow],
        windowsLeftOutOfCapture: [WindowLeftOutOfCapture],
        leftOutWindowAreas: [SensitiveScreenArea],
        captureDurationInSeconds: TimeInterval
    ) {
        self.capturedDisplays = capturedDisplays
        self.visibleWindows = visibleWindows
        self.windowsLeftOutOfCapture = windowsLeftOutOfCapture
        self.leftOutWindowAreas = leftOutWindowAreas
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

    /// `neverSendEntries` is the user's "Never send these apps or sites"
    /// list; matching windows (and private browsing windows) are left out
    /// of the capture itself.
    static func captureSnapshot(neverSendEntries: [String]) async throws -> ScreenContextSnapshot {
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

        // Auto-hide layer 1: windows that must never be captured.
        let exclusionStartDate = Date()
        let exclusionWindowCandidates: [CaptureExclusionWindowCandidate] = shareableContent.windows.compactMap { window in
            guard window.isOnScreen, window.windowLayer == 0,
                  let owningApplication = window.owningApplication,
                  owningApplication.bundleIdentifier != ownBundleIdentifier,
                  window.frame.width > 0, window.frame.height > 0 else { return nil }
            return CaptureExclusionWindowCandidate(
                windowNumber: window.windowID,
                owningProcessIdentifier: owningApplication.processID,
                owningApplicationName: owningApplication.applicationName,
                owningApplicationBundleIdentifier: owningApplication.bundleIdentifier,
                windowTitle: window.title ?? "",
                frameInCoreGraphicsCoordinates: window.frame
            )
        }
        // Accessibility calls go to other apps, so off the main thread.
        let windowsLeftOutOfCapture = await Task.detached(priority: .userInitiated) {
            ScreenCaptureExclusion.findWindowsToLeaveOut(
                among: exclusionWindowCandidates,
                neverSendEntries: neverSendEntries
            )
        }.value
        let leftOutWindowNumbers = Set(windowsLeftOutOfCapture.map(\.windowNumber))
        let leftOutWindows = shareableContent.windows.filter { window in
            leftOutWindowNumbers.contains(window.windowID)
        }
        if !windowsLeftOutOfCapture.isEmpty {
            let exclusionMilliseconds = Int(Date().timeIntervalSince(exclusionStartDate) * 1000)
            let leftOutReasons = windowsLeftOutOfCapture.map(\.reasonForLogs).joined(separator: ", ")
            print("🔒 Auto-hide: left \(windowsLeftOutOfCapture.count) window(s) out of the capture (\(leftOutReasons)) in \(exclusionMilliseconds) ms")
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

            let contentFilter = SCContentFilter(display: display, excludingWindows: ownAppWindows + leftOutWindows)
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
            mouseLocationInAppKitCoordinates: mouseLocationInAppKitCoordinates,
            leftOutWindowNumbers: leftOutWindowNumbers
        )

        let leftOutWindowAreas = leftOutWindowNumbers.isEmpty ? [] : SensitiveWindowFinder.findSensitiveWindowAreas(
            on: capturedDisplays,
            leftOutWindowNumbers: leftOutWindowNumbers,
            isLookingForPasswordManagersAndBanners: false
        )

        return ScreenContextSnapshot(
            capturedDisplays: capturedDisplays,
            visibleWindows: visibleWindows,
            windowsLeftOutOfCapture: windowsLeftOutOfCapture,
            leftOutWindowAreas: leftOutWindowAreas,
            captureDurationInSeconds: Date().timeIntervalSince(captureStartDate)
        )
    }

    /// Lists normal app windows front to back. CGWindowListCopyWindowInfo is
    /// used (rather than SCShareableContent.windows) because it reports the
    /// windows in front-to-back order, which we need to know which window
    /// the user is working in and which windows are covered.
    private static func listVisibleWindows(
        on capturedDisplays: [ScreenContextCapturedDisplay],
        mouseLocationInAppKitCoordinates: CGPoint,
        leftOutWindowNumbers: Set<CGWindowID>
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
                owningProcessIdentifier: candidate.owningProcessIdentifier,
                owningApplicationName: candidate.owningApplicationName,
                windowTitle: candidate.windowTitle,
                frontToBackOrderIndex: frontToBackOrderIndex,
                displayIndex: displayIndex,
                frameInDisplayPointsTopLeftOrigin: frameInDisplayPointsTopLeftOrigin,
                fullFrameInCoreGraphicsCoordinates: candidate.frameInCoreGraphicsCoordinates,
                isLeftOutOfCapture: leftOutWindowNumbers.contains(candidate.windowNumber),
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

    /// Width of the highlight trail drawn into the screenshot, in points.
    private static let highlightTrailLineWidthInPoints: CGFloat = 6

    /// `screenHighlightGesture`, when given, is drawn into the full
    /// screenshot of the display it was made on, so the model sees exactly
    /// what was marked (Clicky's own overlay is never in screenshots).
    static func makeImagesToSend(
        for targets: [ScreenContextTarget],
        from snapshot: ScreenContextSnapshot,
        screenHighlightGesture: ScreenHighlightGesture? = nil
    ) -> [CompanionScreenCapture] {
        var imagesToSend: [CompanionScreenCapture] = []
        let sentImageCount = targets.count

        for (targetIndex, target) in targets.enumerated() {
            let imageNumber = targetIndex + 1
            switch target {
            case .wholeDisplay(let displayIndex):
                guard snapshot.capturedDisplays.indices.contains(displayIndex) else { continue }
                let capturedDisplay = snapshot.capturedDisplays[displayIndex]

                var displayImage = capturedDisplay.screenshotImage
                var showsHighlightTrail = false
                if let screenHighlightGesture,
                   capturedDisplay.displayFrameInAppKitCoordinates.contains(CGPoint(
                    x: screenHighlightGesture.displayFrameInAppKitCoordinates.midX,
                    y: screenHighlightGesture.displayFrameInAppKitCoordinates.midY
                   )),
                   let displayImageWithTrail = drawingHighlightTrail(
                    screenHighlightGesture.strokePointsInDisplayPointsTopLeftOrigin,
                    onto: capturedDisplay.screenshotImage,
                    displaySizeInPoints: capturedDisplay.displayFrameInAppKitCoordinates.size
                   ) {
                    displayImage = displayImageWithTrail
                    showsHighlightTrail = true
                }

                guard let encodedImage = makeResizedJPEG(
                    from: displayImage,
                    maximumLongEdgeInPixels: maximumSentLongEdgeInPixels
                ) else { continue }

                var imageLabel: String
                if sentImageCount == 1 && capturedDisplay.isCursorScreen {
                    imageLabel = "user's screen (cursor is here)"
                } else if capturedDisplay.isCursorScreen {
                    imageLabel = "screen \(imageNumber) of \(sentImageCount) — cursor is on this screen (primary focus)"
                } else {
                    imageLabel = "screen \(imageNumber) of \(sentImageCount) — secondary screen"
                }
                if showsHighlightTrail {
                    imageLabel += ", with the user's highlight drawn on it in blue"
                }

                imagesToSend.append(CompanionScreenCapture(
                    imageData: encodedImage.jpegData,
                    label: imageLabel,
                    isCursorScreen: capturedDisplay.isCursorScreen,
                    displayWidthInPoints: Int(capturedDisplay.displayFrameInAppKitCoordinates.width),
                    displayHeightInPoints: Int(capturedDisplay.displayFrameInAppKitCoordinates.height),
                    displayFrame: capturedDisplay.displayFrameInAppKitCoordinates,
                    screenshotWidthInPixels: encodedImage.widthInPixels,
                    screenshotHeightInPixels: encodedImage.heightInPixels,
                    descriptionForUser: snapshot.capturedDisplays.count > 1
                        ? "Screen \(displayIndex + 1)"
                        : "Your screen",
                    sourceImageForEditing: displayImage
                ))

            case .singleWindow(let visibleWindow):
                guard snapshot.capturedDisplays.indices.contains(visibleWindow.displayIndex) else { continue }
                let capturedDisplay = snapshot.capturedDisplays[visibleWindow.displayIndex]

                let windowDescription = visibleWindow.windowTitle.isEmpty
                    ? "the \(visibleWindow.owningApplicationName) window"
                    : "the \(visibleWindow.owningApplicationName) window \"\(visibleWindow.windowTitle)\""
                let displayDescription = capturedDisplay.isCursorScreen
                    ? "the screen the cursor is on"
                    : "a screen the cursor is not on"
                let imageLabel = "screen \(imageNumber) of \(sentImageCount) — only \(windowDescription), cropped from \(displayDescription)"

                if var croppedImageToSend = makeCroppedImage(
                    of: visibleWindow.frameInDisplayPointsTopLeftOrigin,
                    from: capturedDisplay,
                    imageLabel: imageLabel
                ) {
                    croppedImageToSend.descriptionForUser = "\(visibleWindow.owningApplicationName) window"
                    imagesToSend.append(croppedImageToSend)
                }

            case .highlightedArea(let displayIndex, let areaInDisplayPointsTopLeftOrigin):
                guard snapshot.capturedDisplays.indices.contains(displayIndex) else { continue }
                let capturedDisplay = snapshot.capturedDisplays[displayIndex]

                let displayDescription = capturedDisplay.isCursorScreen
                    ? "the screen the cursor is on"
                    : "a screen the cursor is not on"
                let imageLabel = "screen \(imageNumber) of \(sentImageCount) — close-up of the area the user highlighted on \(displayDescription), at full resolution and without the drawn highlight"

                if var croppedImageToSend = makeCroppedImage(
                    of: areaInDisplayPointsTopLeftOrigin,
                    from: capturedDisplay,
                    imageLabel: imageLabel
                ) {
                    croppedImageToSend.descriptionForUser = "Close-up of your highlight"
                    imagesToSend.append(croppedImageToSend)
                }
            }
        }

        return imagesToSend
    }

    /// Cuts an area (display points, top-left origin) out of the sharp local
    /// capture and records exactly which area it is, so a [POINT:x,y] in the
    /// crop maps back to the right spot on the screen.
    private static func makeCroppedImage(
        of areaInDisplayPointsTopLeftOrigin: CGRect,
        from capturedDisplay: ScreenContextCapturedDisplay,
        imageLabel: String
    ) -> CompanionScreenCapture? {
        let displaySizeInPoints = capturedDisplay.displayFrameInAppKitCoordinates.size
        guard displaySizeInPoints.width > 0, displaySizeInPoints.height > 0 else { return nil }

        // The capture is in pixels, the area in points.
        let pixelsPerPointHorizontally = CGFloat(capturedDisplay.screenshotImage.width) / displaySizeInPoints.width
        let pixelsPerPointVertically = CGFloat(capturedDisplay.screenshotImage.height) / displaySizeInPoints.height
        let cropRectInPixels = CGRect(
            x: areaInDisplayPointsTopLeftOrigin.minX * pixelsPerPointHorizontally,
            y: areaInDisplayPointsTopLeftOrigin.minY * pixelsPerPointVertically,
            width: areaInDisplayPointsTopLeftOrigin.width * pixelsPerPointHorizontally,
            height: areaInDisplayPointsTopLeftOrigin.height * pixelsPerPointVertically
        ).integral.intersection(CGRect(
            x: 0, y: 0,
            width: capturedDisplay.screenshotImage.width,
            height: capturedDisplay.screenshotImage.height
        ))
        guard !cropRectInPixels.isNull, cropRectInPixels.width >= 1, cropRectInPixels.height >= 1,
              let croppedImage = capturedDisplay.screenshotImage.cropping(to: cropRectInPixels),
              let encodedImage = makeResizedJPEG(
                from: croppedImage,
                maximumLongEdgeInPixels: maximumSentLongEdgeInPixels
              ) else { return nil }

        // The exact region that ended up in the image, in display points.
        let croppedRegionInDisplayPointsTopLeftOrigin = CGRect(
            x: cropRectInPixels.minX / pixelsPerPointHorizontally,
            y: cropRectInPixels.minY / pixelsPerPointVertically,
            width: cropRectInPixels.width / pixelsPerPointHorizontally,
            height: cropRectInPixels.height / pixelsPerPointVertically
        )

        var croppedImageToSend = CompanionScreenCapture(
            imageData: encodedImage.jpegData,
            label: imageLabel,
            isCursorScreen: capturedDisplay.isCursorScreen,
            displayWidthInPoints: Int(displaySizeInPoints.width),
            displayHeightInPoints: Int(displaySizeInPoints.height),
            displayFrame: capturedDisplay.displayFrameInAppKitCoordinates,
            screenshotWidthInPixels: encodedImage.widthInPixels,
            screenshotHeightInPixels: encodedImage.heightInPixels
        )
        croppedImageToSend.capturedRegionInDisplayPointsTopLeftOrigin = croppedRegionInDisplayPointsTopLeftOrigin
        croppedImageToSend.sourceImageForEditing = croppedImage
        croppedImageToSend.sourceImageRegionInDisplayPointsTopLeftOrigin = croppedRegionInDisplayPointsTopLeftOrigin
        return croppedImageToSend
    }

    /// Cuts the full-resolution close-up of an area out of a captured
    /// display, for on-device text recognition. Nil if the area is empty.
    static func makeCloseUpImageForTextRecognition(
        of areaInDisplayPointsTopLeftOrigin: CGRect,
        from capturedDisplay: ScreenContextCapturedDisplay
    ) -> CGImage? {
        let displaySizeInPoints = capturedDisplay.displayFrameInAppKitCoordinates.size
        guard displaySizeInPoints.width > 0, displaySizeInPoints.height > 0 else { return nil }
        let pixelsPerPointHorizontally = CGFloat(capturedDisplay.screenshotImage.width) / displaySizeInPoints.width
        let pixelsPerPointVertically = CGFloat(capturedDisplay.screenshotImage.height) / displaySizeInPoints.height
        let cropRectInPixels = CGRect(
            x: areaInDisplayPointsTopLeftOrigin.minX * pixelsPerPointHorizontally,
            y: areaInDisplayPointsTopLeftOrigin.minY * pixelsPerPointVertically,
            width: areaInDisplayPointsTopLeftOrigin.width * pixelsPerPointHorizontally,
            height: areaInDisplayPointsTopLeftOrigin.height * pixelsPerPointVertically
        ).integral
        return capturedDisplay.screenshotImage.cropping(to: cropRectInPixels)
    }

    /// Draws the trail (display points, top-left origin) onto the capture in
    /// Clicky blue, matching what the user saw on screen.
    private static func drawingHighlightTrail(
        _ strokePointsInDisplayPointsTopLeftOrigin: [[CGPoint]],
        onto displayImage: CGImage,
        displaySizeInPoints: CGSize
    ) -> CGImage? {
        guard displaySizeInPoints.width > 0, displaySizeInPoints.height > 0,
              let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let drawingContext = CGContext(
                data: nil,
                width: displayImage.width,
                height: displayImage.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }

        let imageHeightInPixels = CGFloat(displayImage.height)
        drawingContext.draw(displayImage, in: CGRect(x: 0, y: 0, width: displayImage.width, height: displayImage.height))

        let pixelsPerPointHorizontally = CGFloat(displayImage.width) / displaySizeInPoints.width
        let pixelsPerPointVertically = CGFloat(displayImage.height) / displaySizeInPoints.height
        drawingContext.setStrokeColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 1.0, alpha: 0.85))
        drawingContext.setLineWidth(highlightTrailLineWidthInPoints * pixelsPerPointHorizontally)
        drawingContext.setLineCap(.round)
        drawingContext.setLineJoin(.round)

        for strokePoints in strokePointsInDisplayPointsTopLeftOrigin where strokePoints.count >= 2 {
            // Core Graphics contexts have a bottom-left origin, so flip y.
            let strokePointsInPixels = strokePoints.map { pointInDisplayPoints in
                CGPoint(
                    x: pointInDisplayPoints.x * pixelsPerPointHorizontally,
                    y: imageHeightInPixels - pointInDisplayPoints.y * pixelsPerPointVertically
                )
            }
            drawingContext.beginPath()
            drawingContext.addLines(between: strokePointsInPixels)
            drawingContext.strokePath()
        }

        return drawingContext.makeImage()
    }

    /// Scales the image down (never up) so its long edge fits, then encodes
    /// it as JPEG at the same quality Clicky always used. Also used by the
    /// strip's editor to encode an edited image the same way.
    static func makeResizedJPEG(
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
