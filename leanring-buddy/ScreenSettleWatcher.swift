//
//  ScreenSettleWatcher.swift
//  leanring-buddy
//
//  Clicky Drive, phase 1: wait for the screen to settle instead of a fixed
//  sleep after each "Do it for me" action. Clicky samples a tiny grayscale
//  picture of the display it just acted on (Clicky's own windows and the
//  mouse pointer left out) every 40 ms and listens for the front app's
//  Accessibility changes (a menu opened, a value changed, a window
//  appeared). Once nothing has moved for the action's quiet period, the
//  next look happens. The samples are compared in memory and dropped; no
//  picture is kept or sent. The rules are in ComputerActionSpeed.swift.
//

import AppKit
import ApplicationServices
import ScreenCaptureKit

/// How one wait ended, for the timing log.
nonisolated struct ScreenSettleOutcome: Equatable, Sendable {
    let waitedMilliseconds: Int
    /// "settled", "limit", "fixed" (no screen samples, so the old wait).
    let note: String
}

@MainActor
enum ScreenSettleWatcher {

    /// Width of the sampled picture. Big enough to see a menu or a page
    /// change, small enough to compare in well under a millisecond.
    private static let samplePictureWidthInPixels = 240

    /// The display filter (Clicky's own windows left out) is reused for a
    /// few seconds, since asking ScreenCaptureKit for it takes tens of ms.
    private static var cachedDisplayFilter: (displayID: CGDirectDisplayID, contentFilter: SCContentFilter, displayFrameInCoreGraphicsCoordinates: CGRect, madeDate: Date)?
    private static let displayFilterReuseInSeconds: TimeInterval = 5

    /// Waits until the screen around `nearCoreGraphicsPoint` (else under
    /// the mouse) stops changing, or the action kind's cap. With
    /// `extraConditionToGoOn`, a settled screen only counts once it is true
    /// (an opened app is in front), up to the cap.
    static func waitUntilScreenSettles(
        after settleKind: ComputerActionSettleKind,
        nearCoreGraphicsPoint: CGPoint?,
        frontApplicationProcessIdentifier: pid_t?,
        extraConditionToGoOn: (() -> Bool)? = nil
    ) async -> ScreenSettleOutcome {
        let waitStartDate = Date()
        let timing = settleKind.timing
        guard timing.maximumWaitInSeconds > 0 else {
            return ScreenSettleOutcome(waitedMilliseconds: 0, note: "settled")
        }

        guard let displayFilter = await displayFilter(nearCoreGraphicsPoint: nearCoreGraphicsPoint) else {
            return await waitTheOldFixedTime(for: settleKind, since: waitStartDate)
        }

        let accessibilityChangeCounter = AccessibilityChangeCounter()
        if let frontApplicationProcessIdentifier {
            accessibilityChangeCounter.start(processIdentifier: frontApplicationProcessIdentifier)
        }
        defer { accessibilityChangeCounter.stop() }

        let sampleConfiguration = SCStreamConfiguration()
        let displaySizeInPoints = displayFilter.displayFrameInCoreGraphicsCoordinates.size
        let sampleHeight = max(1, Int((Double(samplePictureWidthInPixels) * displaySizeInPoints.height / max(1, displaySizeInPoints.width)).rounded()))
        sampleConfiguration.width = samplePictureWidthInPixels
        sampleConfiguration.height = sampleHeight
        sampleConfiguration.showsCursor = false

        var settleProgress = ScreenSettleProgress(timing: timing)
        var browserPageLoadWait = BrowserPageLoadWait(
            maximumWaitWhileLoadingInSeconds: settleKind.maximumWaitWhileBrowserPageLoadsInSeconds,
            contentRule: settleKind.browserPageContentRule
        )
        var lastPageReadingDate: Date?
        // What the last page reading saw, for the ⏱️ line, so a wait that
        // runs long says whether the page looked empty or blank.
        var lastPageCheckNote = ""
        var previousSample: [UInt8]?
        var accessibilityChangeCountAlreadySeen = 0

        while true {
            guard !Task.isCancelled else {
                return ScreenSettleOutcome(waitedMilliseconds: millisecondsSince(waitStartDate), note: "stopped")
            }
            let sampleImage: CGImage
            do {
                sampleImage = try await SCScreenshotManager.captureImage(
                    contentFilter: displayFilter.contentFilter,
                    configuration: sampleConfiguration
                )
            } catch {
                print("⚠️ Settle: couldn't sample the screen (\(error.localizedDescription)), using the fixed wait")
                cachedDisplayFilter = nil
                return await waitTheOldFixedTime(for: settleKind, since: waitStartDate)
            }
            guard let currentSample = grayscaleBytes(of: sampleImage, width: samplePictureWidthInPixels, height: sampleHeight) else {
                return await waitTheOldFixedTime(for: settleKind, since: waitStartDate)
            }

            let secondsSinceAction = Date().timeIntervalSince(waitStartDate)
            let didAccessibilityChange = accessibilityChangeCounter.changeCount != accessibilityChangeCountAlreadySeen
            accessibilityChangeCountAlreadySeen = accessibilityChangeCounter.changeCount
            let didPixelsChange = previousSample.map { ScreenFingerprintComparison.isMoving(between: $0, and: currentSample) } ?? false
            previousSample = currentSample

            var decision = settleProgress.addSample(
                secondsSinceAction: secondsSinceAction,
                didScreenChange: didPixelsChange || didAccessibilityChange
            )
            if decision == .settled,
               let extraConditionToGoOn,
               !extraConditionToGoOn(),
               secondsSinceAction < timing.maximumWaitInSeconds {
                decision = .keepWaiting
            }
            // The screen looks still, but a page may still be loading or
            // filling in behind a network wait; and after opening a page,
            // a ready page ends the wait even while a video keeps playing.
            // So ask the browser.
            if settleKind.waitsForBrowserPageToLoad {
                let secondsSinceLastPageReading = lastPageReadingDate.map { Date().timeIntervalSince($0) }
                if browserPageLoadWait.wantsPageReading(
                    screenDecision: decision,
                    secondsSinceAction: secondsSinceAction,
                    secondsSinceLastPageReading: secondsSinceLastPageReading
                ) {
                    let countsPageElements = settleKind.watchesBrowserPageContentGrow
                    let pageReading = await Task.detached(priority: .userInitiated) {
                        BrowserPageLoadReader.readFrontPage(countingPageElements: countsPageElements)
                    }.value
                    lastPageReadingDate = Date()
                    var isPageAreaBlank = false
                    if countsPageElements, let pageFrame = pageReading.pageFrameInCoreGraphicsCoordinates {
                        isPageAreaBlank = BrowserPageBlankCheck.isPageAreaBlank(
                            sample: currentSample,
                            sampleWidth: samplePictureWidthInPixels,
                            displayFrameInCoreGraphicsCoordinates: displayFilter.displayFrameInCoreGraphicsCoordinates,
                            pageFrameInCoreGraphicsCoordinates: pageFrame
                        )
                    }
                    if countsPageElements {
                        let elementCountText = pageReading.pageElementCount.map { "\($0) elements" } ?? "no count"
                        let pageAreaText = pageReading.pageFrameInCoreGraphicsCoordinates == nil ? "no page area" : (isPageAreaBlank ? "blank" : "not blank")
                        lastPageCheckNote = " (page: \(elementCountText), \(pageAreaText), \(pageReading.loadState))"
                    }
                    decision = browserPageLoadWait.decision(
                        screenDecision: decision,
                        pageReading: pageReading,
                        secondsSinceAction: Date().timeIntervalSince(waitStartDate),
                        didScreenChangeSinceAction: settleProgress.changedSampleCount > 0,
                        isPageAreaBlank: isPageAreaBlank
                    )
                } else if decision != .keepWaiting, lastPageReadingDate != nil {
                    // Between page readings, a still screen waits for the
                    // next one rather than going on unchecked.
                    decision = .keepWaiting
                }
            }
            let pageLoadNote = (browserPageLoadWait.sawPageLoading ? ", after page load" : "") + lastPageCheckNote
            switch decision {
            case .settled:
                return ScreenSettleOutcome(waitedMilliseconds: millisecondsSince(waitStartDate), note: "settled" + pageLoadNote)
            case .reachedTheLimit:
                return ScreenSettleOutcome(waitedMilliseconds: millisecondsSince(waitStartDate), note: "limit" + pageLoadNote)
            case .keepWaiting:
                try? await Task.sleep(for: .seconds(ScreenSettleTiming.sampleIntervalInSeconds))
            }
        }
    }

    /// The patch around a point as it is now (ComputerActionSpotCheck), as
    /// one brightness byte per point, Clicky's own windows left out. Nil
    /// when the screen can't be captured.
    static func grayscalePatchNow(aroundCoreGraphicsPoint coreGraphicsPoint: CGPoint) async -> [UInt8]? {
        var matchingDisplayID: CGDirectDisplayID = 0
        var matchingDisplayCount: UInt32 = 0
        guard CGGetDisplaysWithPoint(coreGraphicsPoint, 1, &matchingDisplayID, &matchingDisplayCount) == .success,
              matchingDisplayCount > 0,
              let displayFilter = await displayFilter(nearCoreGraphicsPoint: coreGraphicsPoint) else {
            return nil
        }
        let displayBounds = CGDisplayBounds(matchingDisplayID)
        let patchRect = ComputerActionSpotCheck.patchRect(
            aroundDisplayPoint: CGPoint(x: coreGraphicsPoint.x - displayBounds.minX, y: coreGraphicsPoint.y - displayBounds.minY),
            displayWidthInPoints: displayBounds.width,
            displayHeightInPoints: displayBounds.height
        )
        let patchWidthInPixels = Int(patchRect.width.rounded())
        let patchHeightInPixels = Int(patchRect.height.rounded())
        let patchConfiguration = SCStreamConfiguration()
        patchConfiguration.sourceRect = patchRect
        patchConfiguration.width = patchWidthInPixels
        patchConfiguration.height = patchHeightInPixels
        patchConfiguration.showsCursor = false
        guard let patchImage = try? await SCScreenshotManager.captureImage(
            contentFilter: displayFilter.contentFilter,
            configuration: patchConfiguration
        ) else {
            return nil
        }
        return grayscaleBytes(of: patchImage, width: patchWidthInPixels, height: patchHeightInPixels)
    }

    /// The same patch cut from a sharp picture of the whole display taken
    /// earlier (the look the model got), at one byte per point.
    static func grayscalePatch(
        aroundCoreGraphicsPoint coreGraphicsPoint: CGPoint,
        inDisplayPicture displayPicture: CGImage,
        displayFrameInCoreGraphicsCoordinates: CGRect
    ) -> [UInt8]? {
        guard displayFrameInCoreGraphicsCoordinates.contains(coreGraphicsPoint),
              displayFrameInCoreGraphicsCoordinates.width > 0 else { return nil }
        let patchRect = ComputerActionSpotCheck.patchRect(
            aroundDisplayPoint: CGPoint(
                x: coreGraphicsPoint.x - displayFrameInCoreGraphicsCoordinates.minX,
                y: coreGraphicsPoint.y - displayFrameInCoreGraphicsCoordinates.minY
            ),
            displayWidthInPoints: displayFrameInCoreGraphicsCoordinates.width,
            displayHeightInPoints: displayFrameInCoreGraphicsCoordinates.height
        )
        let pixelsPerPoint = CGFloat(displayPicture.width) / displayFrameInCoreGraphicsCoordinates.width
        let pixelRect = CGRect(
            x: patchRect.minX * pixelsPerPoint,
            y: patchRect.minY * pixelsPerPoint,
            width: patchRect.width * pixelsPerPoint,
            height: patchRect.height * pixelsPerPoint
        ).integral
        guard let patchPicture = displayPicture.cropping(to: pixelRect) else { return nil }
        return grayscaleBytes(of: patchPicture, width: Int(patchRect.width.rounded()), height: Int(patchRect.height.rounded()))
    }

    /// Whether the front app has a real window showing on the screen right
    /// now. A browser in full screen lives on its own Space: macOS makes it
    /// the front app (and Accessibility reads its window) a moment before
    /// the Space slides in, so the screen can look still while it still
    /// shows the app that was there before. Windows on another Space are
    /// not in the on-screen window list.
    nonisolated static func frontApplicationHasWindowOnScreen() -> Bool {
        guard let frontProcessIdentifier = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        let smallestWindowSideInPoints = 200.0
        var frontApplicationWindowFrames: [CGRect] = []
        var otherApplicationWindowFrames: [CGRect] = []
        for windowInfo in windowInfoList {
            guard let ownerProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? pid_t,
                  let windowLayer = windowInfo[kCGWindowLayer as String] as? Int,
                  windowLayer == 0,
                  let windowBoundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let windowBounds = CGRect(dictionaryRepresentation: windowBoundsDictionary),
                  windowBounds.width >= smallestWindowSideInPoints,
                  windowBounds.height >= smallestWindowSideInPoints else {
                continue
            }
            if ownerProcessIdentifier == frontProcessIdentifier {
                frontApplicationWindowFrames.append(windowBounds)
            } else {
                otherApplicationWindowFrames.append(windowBounds)
            }
        }
        guard !frontApplicationWindowFrames.isEmpty else { return false }

        // While macOS slides from one full-screen Space to another, the
        // windows of both Spaces count as on screen. A full-screen window
        // (its frame is the whole display, menu bar strip included, unlike
        // a merely large window) only shows on its own once no other app's
        // window shares that display. Behind a large normal window other
        // apps' windows stay "on screen", so those are not checked.
        for frontWindowFrame in frontApplicationWindowFrames {
            var displayIdentifier: CGDirectDisplayID = 0
            var displayCount: UInt32 = 0
            let frontWindowCenter = CGPoint(x: frontWindowFrame.midX, y: frontWindowFrame.midY)
            guard CGGetDisplaysWithPoint(frontWindowCenter, 1, &displayIdentifier, &displayCount) == .success, displayCount > 0 else {
                continue
            }
            let displayFrame = CGDisplayBounds(displayIdentifier)
            let fullScreenFrameSlackInPoints = 2.0
            let isFullScreenWindow = abs(frontWindowFrame.minX - displayFrame.minX) <= fullScreenFrameSlackInPoints
                && abs(frontWindowFrame.minY - displayFrame.minY) <= fullScreenFrameSlackInPoints
                && abs(frontWindowFrame.width - displayFrame.width) <= fullScreenFrameSlackInPoints
                && abs(frontWindowFrame.height - displayFrame.height) <= fullScreenFrameSlackInPoints
            guard isFullScreenWindow else { continue }
            let anotherAppSharesTheDisplay = otherApplicationWindowFrames.contains { otherWindowFrame in
                otherWindowFrame.intersects(displayFrame)
            }
            if anotherAppSharesTheDisplay { return false }
        }
        return true
    }

    /// Whether a click at this spot lands on a link (or on something inside
    /// one, like a video thumbnail), read through Accessibility. Used when
    /// the model clicks a browser page by pixels, so the wait afterwards is
    /// the longer one for a new page or view instead of a plain click's.
    nonisolated static func isLinkUnderPoint(_ coreGraphicsPoint: CGPoint) -> Bool {
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, 0.15)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWideElement, Float(coreGraphicsPoint.x), Float(coreGraphicsPoint.y), &hitElement) == .success,
              var currentElement = hitElement else {
            return false
        }
        let mostLevelsToWalkUp = 10
        for _ in 0..<mostLevelsToWalkUp {
            var roleValue: CFTypeRef?
            AXUIElementCopyAttributeValue(currentElement, kAXRoleAttribute as CFString, &roleValue)
            let role = roleValue as? String
            if role == "AXLink" { return true }
            if role == "AXWebArea" || role == "AXWindow" { return false }
            var parentValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(currentElement, kAXParentAttribute as CFString, &parentValue) == .success,
                  let parentValue,
                  CFGetTypeID(parentValue) == AXUIElementGetTypeID() else {
                return false
            }
            currentElement = parentValue as! AXUIElement
        }
        return false
    }

    /// The old fixed sleep, used for the Watch pace and when the screen
    /// can't be sampled (no Screen Recording permission, no display).
    static func waitTheOldFixedTime(for settleKind: ComputerActionSettleKind, since waitStartDate: Date = Date()) async -> ScreenSettleOutcome {
        let remainingSeconds = settleKind.oldFixedWaitInSeconds - Date().timeIntervalSince(waitStartDate)
        if remainingSeconds > 0 {
            try? await Task.sleep(for: .seconds(remainingSeconds))
        }
        return ScreenSettleOutcome(waitedMilliseconds: millisecondsSince(waitStartDate), note: "fixed")
    }

    private static func millisecondsSince(_ startDate: Date) -> Int {
        Int((Date().timeIntervalSince(startDate) * 1000).rounded())
    }

    /// The display containing the point (else the one under the mouse),
    /// with Clicky's own windows (cursor overlay, the pill) left out.
    private static func displayFilter(nearCoreGraphicsPoint: CGPoint?) async -> (contentFilter: SCContentFilter, displayFrameInCoreGraphicsCoordinates: CGRect)? {
        let primaryDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
        let mouseLocationInAppKit = NSEvent.mouseLocation
        let pointInCoreGraphics = nearCoreGraphicsPoint
            ?? CGPoint(x: mouseLocationInAppKit.x, y: primaryDisplayHeight - mouseLocationInAppKit.y)

        var matchingDisplayID: CGDirectDisplayID = 0
        var matchingDisplayCount: UInt32 = 0
        let displayLookupResult = CGGetDisplaysWithPoint(pointInCoreGraphics, 1, &matchingDisplayID, &matchingDisplayCount)
        let displayID = (displayLookupResult == .success && matchingDisplayCount > 0) ? matchingDisplayID : CGMainDisplayID()

        if let cachedDisplayFilter,
           cachedDisplayFilter.displayID == displayID,
           Date().timeIntervalSince(cachedDisplayFilter.madeDate) < displayFilterReuseInSeconds {
            return (cachedDisplayFilter.contentFilter, cachedDisplayFilter.displayFrameInCoreGraphicsCoordinates)
        }

        guard let shareableContent = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = shareableContent.displays.first(where: { $0.displayID == displayID }) else {
            return nil
        }
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownAppWindows = shareableContent.windows.filter { window in
            window.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }
        let contentFilter = SCContentFilter(display: display, excludingWindows: ownAppWindows)
        let displayFrameInCoreGraphicsCoordinates = CGDisplayBounds(displayID)
        cachedDisplayFilter = (displayID, contentFilter, displayFrameInCoreGraphicsCoordinates, Date())
        return (contentFilter, displayFrameInCoreGraphicsCoordinates)
    }

    /// The picture redrawn as one brightness byte per pixel.
    private static func grayscaleBytes(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var grayBytes = [UInt8](repeating: 0, count: width * height)
        let didDraw = grayBytes.withUnsafeMutableBytes { grayBuffer -> Bool in
            guard let grayContext = CGContext(
                data: grayBuffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            grayContext.interpolationQuality = .low
            grayContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return didDraw ? grayBytes : nil
    }
}

// MARK: - Browser Page Loading

/// Reads whether the front browser's page has finished loading: the
/// biggest AXWebArea in its focused window, its `AXLoaded` flag and
/// `AXLoadingProgress` value (Safari and Chromium browsers report them).
/// The page is found afresh each time, since opening an address can bring
/// a new tab with a new page.
nonisolated enum BrowserPageLoadReader {

    /// The page sits a few levels under the window; its own contents are
    /// never walked.
    /// Brave's tab strip and toolbar can hold hundreds of elements before
    /// the page, so the walk goes far enough to reach it.
    private static let maximumElementsVisited = 1_500
    private static let timeBudgetInSeconds: TimeInterval = 0.3

    /// Elements inside the page counted at most, so a huge page costs no
    /// more than a few tens of ms to count.
    static let maximumPageElementsCounted = 3_000

    /// Tabs, address bar and bookmarks bar on top of a browser window.
    private static let browserToolbarHeightGuessInPoints: CGFloat = 120

    static func readFrontPage(countingPageElements: Bool) -> BrowserPageReading {
        guard let frontApplication = NSWorkspace.shared.frontmostApplication,
              let bundleIdentifier = frontApplication.bundleIdentifier,
              ScreenCaptureExclusion.browserBundleIdentifiers.contains(bundleIdentifier) else {
            return BrowserPageReading(loadState: .unknown, pageElementCount: nil)
        }
        let applicationElement = AXUIElementCreateApplication(frontApplication.processIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: applicationElement)

        var focusedWindowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(applicationElement, kAXFocusedWindowAttribute as CFString, &focusedWindowValue) == .success,
              let focusedWindowValue,
              CFGetTypeID(focusedWindowValue) == AXUIElementGetTypeID() else {
            // A browser in front with no window yet is still on its way
            // (a full-screen window's Space sliding in), so it counts as
            // loading rather than ready.
            return BrowserPageReading(loadState: .loading(progress: nil), pageElementCount: nil)
        }
        let focusedWindowElement = focusedWindowValue as! AXUIElement

        // Breadth first; the biggest web area is the page (not developer
        // tools or a side panel).
        let deadline = Date().addingTimeInterval(timeBudgetInSeconds)
        var elementsToVisit: [AXUIElement] = [focusedWindowElement]
        var visitedElementCount = 0
        var biggestWebArea: (element: AXUIElement, area: CGFloat)?
        while !elementsToVisit.isEmpty, visitedElementCount < maximumElementsVisited, Date() < deadline {
            let element = elementsToVisit.removeFirst()
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)
            if AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) == "AXWebArea" {
                let webAreaFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element) ?? .zero
                let webAreaSize = webAreaFrame.width * webAreaFrame.height
                if biggestWebArea == nil || webAreaSize > biggestWebArea!.area {
                    biggestWebArea = (element, webAreaSize)
                }
                continue
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }
        guard let pageElement = biggestWebArea?.element else {
            // No page area found (Accessibility didn't reach it in time).
            // That says nothing about the page, so no count; the blank
            // check still looks at the window below its tab strip and
            // toolbar.
            var pageFrameGuess: CGRect?
            if let windowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: focusedWindowElement),
               windowFrame.height > browserToolbarHeightGuessInPoints * 2 {
                pageFrameGuess = CGRect(
                    x: windowFrame.minX,
                    y: windowFrame.minY + browserToolbarHeightGuessInPoints,
                    width: windowFrame.width,
                    height: windowFrame.height - browserToolbarHeightGuessInPoints
                )
            }
            return BrowserPageReading(loadState: .unknown, pageElementCount: nil, pageFrameInCoreGraphicsCoordinates: pageFrameGuess)
        }

        var loadedValue: CFTypeRef?
        var loadedFlag: Bool?
        if AXUIElementCopyAttributeValue(pageElement, "AXLoaded" as CFString, &loadedValue) == .success,
           let loadedNumber = loadedValue as? NSNumber {
            loadedFlag = loadedNumber.boolValue
        }
        var progressValue: CFTypeRef?
        var loadingProgress: Double?
        if AXUIElementCopyAttributeValue(pageElement, "AXLoadingProgress" as CFString, &progressValue) == .success,
           let progressNumber = progressValue as? NSNumber {
            loadingProgress = progressNumber.doubleValue
        }
        let loadState = BrowserPageLoadState.from(loadedFlag: loadedFlag, loadingProgress: loadingProgress)
        let pageElementCount: Int?
        if countingPageElements {
            // The page area can be taller than the window (Safari reports
            // the whole document), so the window bounds what is visible.
            let windowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: focusedWindowElement)
            let pageFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: pageElement)
            var visibleRegion = windowFrame ?? pageFrame
            if let windowFrame, let pageFrame, windowFrame.intersects(pageFrame) {
                visibleRegion = windowFrame.intersection(pageFrame)
            }
            pageElementCount = countElements(inside: pageElement, visibleRegion: visibleRegion)
        } else {
            pageElementCount = nil
        }
        return BrowserPageReading(
            loadState: loadState,
            pageElementCount: pageElementCount,
            pageFrameInCoreGraphicsCoordinates: AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: pageElement)
        )
    }

    /// How many of the page's elements are on screen (inside the window's
    /// visible part), up to the limit or the time budget. Content filling
    /// in below the fold (comments under a video) is left out, so it
    /// doesn't hold the wait; a part of the page wholly outside the window
    /// is skipped with everything in it.
    private static func countElements(inside pageElement: AXUIElement, visibleRegion: CGRect?) -> Int {
        let deadline = Date().addingTimeInterval(0.15)
        var elementsToVisit: [AXUIElement] = [pageElement]
        var countedElementCount = 0
        while let element = elementsToVisit.popLast(),
              countedElementCount < maximumPageElementsCounted,
              Date() < deadline {
            AccessibilityElementReading.setShortMessagingTimeout(on: element)
            if let visibleRegion,
               let elementFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
               elementFrame.width > 0, elementFrame.height > 0,
               !elementFrame.intersects(visibleRegion) {
                continue
            }
            countedElementCount += 1
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }
        return countedElementCount
    }
}

// MARK: - Accessibility Changes

/// Counts the front app's Accessibility notifications while a wait runs:
/// a menu opening or a field's value changing can happen in a part of the
/// screen too small for the pixel sample to notice.
@MainActor
final class AccessibilityChangeCounter {

    private(set) var changeCount = 0
    private var accessibilityObserver: AXObserver?
    private var observedApplicationElement: AXUIElement?

    /// Value and layout changes are left out on purpose: a playing video or
    /// a ticking clock posts them many times a second, which would keep
    /// every wait at its cap. Changes the user can see are caught by the
    /// pixel samples anyway.
    private static let watchedNotificationNames: [String] = [
        kAXFocusedUIElementChangedNotification,
        kAXFocusedWindowChangedNotification,
        kAXWindowCreatedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXMenuOpenedNotification,
        kAXMenuClosedNotification,
        kAXTitleChangedNotification,
        kAXSelectedChildrenChangedNotification,
        kAXSelectedTextChangedNotification,
        "AXLoadComplete",
    ]

    func start(processIdentifier: pid_t) {
        stop()
        var createdObserver: AXObserver?
        let observerCallback: AXObserverCallback = { _, _, _, changeCounterPointer in
            guard let changeCounterPointer else { return }
            let changeCounter = Unmanaged<AccessibilityChangeCounter>.fromOpaque(changeCounterPointer).takeUnretainedValue()
            // The observer's run loop source is on the main run loop.
            MainActor.assumeIsolated {
                changeCounter.changeCount += 1
            }
        }
        guard AXObserverCreate(processIdentifier, observerCallback, &createdObserver) == .success,
              let createdObserver else { return }
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        let changeCounterPointer = Unmanaged.passUnretained(self).toOpaque()
        for notificationName in Self.watchedNotificationNames {
            // Apps that don't post a notification refuse it; that's fine.
            _ = AXObserverAddNotification(createdObserver, applicationElement, notificationName as CFString, changeCounterPointer)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(createdObserver), .defaultMode)
        accessibilityObserver = createdObserver
        observedApplicationElement = applicationElement
    }

    func stop() {
        guard let accessibilityObserver, let observedApplicationElement else { return }
        for notificationName in Self.watchedNotificationNames {
            _ = AXObserverRemoveNotification(accessibilityObserver, observedApplicationElement, notificationName as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(accessibilityObserver), .defaultMode)
        self.accessibilityObserver = nil
        self.observedApplicationElement = nil
    }
}
