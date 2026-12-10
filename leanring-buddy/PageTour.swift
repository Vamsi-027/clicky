//
//  PageTour.swift
//  leanring-buddy
//
//  Scroll and explain: when the user asks about a whole page open in their
//  browser ("how can I improve my portfolio?"), Clicky first skims the page
//  top to bottom, taking a screenshot of the page area at each step (read
//  ahead), sends all of them in one request, and then plays the answer as a
//  guided tour: the drawing script's scrollTo(n) lines scroll the page back
//  to where screenshot n was taken before its marks are drawn.
//
//  How scrolling is done: synthetic scroll wheel events (pixel units),
//  posted straight to the browser process, at the middle of the page area.
//  How positions are measured: each screenshot of the page area is reduced
//  to a small "row fingerprint" (a few brightness numbers per 2-point row),
//  and two fingerprints are slid against each other to find how far the
//  page moved. That measures real scrolling (the end of the page, smooth
//  scrolling, a sticky header) instead of trusting what was asked for, and
//  during playback it corrects any drift before the marks appear.
//

import AppKit
import ApplicationServices
import ScreenCaptureKit

// MARK: - Asking For A Tour

/// Decides from the words alone whether the question is about the whole
/// page (so it's worth reading ahead), not just what is on screen now.
nonisolated enum PageTourRequestDetector {

    /// Words that name a whole page or site.
    private static let wholePageNouns = [
        "page", "webpage", "web page", "website", "site", "portfolio",
        "article", "blog post", "blog", "post", "landing page", "homepage",
        "home page", "documentation", "docs", "readme", "resume", "essay"
    ]

    /// Phrases that ask about all of it on their own.
    private static let wholePagePhrases = [
        "whole page", "entire page", "full page", "all of the page", "all of this page",
        "whole website", "entire website", "whole site", "entire site",
        "whole article", "entire article", "whole thing", "entire thing",
        "top to bottom", "from top to bottom", "scroll through", "scroll down and",
        "scroll and explain", "go through the page", "go through this page",
        "walk me through this page", "walk me through the page",
        "walk me through this website", "walk me through my website",
        "walk me through this site", "walk me through my portfolio"
    ]

    /// Verbs that ask for a review or a walk-through of something.
    private static let reviewVerbs = [
        "improve", "review", "critique", "feedback", "roast", "audit",
        "walk me through", "go through", "explain", "summarize", "summarise",
        "what do you think", "make better", "redesign", "fix"
    ]

    static func isAskingForPageTour(_ transcript: String) -> Bool {
        let lowercasedTranscript = " " + transcript.lowercased() + " "

        if wholePagePhrases.contains(where: { lowercasedTranscript.contains($0) }) {
            return true
        }

        // "improve my portfolio website", "review this landing page",
        // "explain this article": a review verb plus a whole-page noun
        // after "my/this/the/our".
        let mentionsReviewVerb = reviewVerbs.contains(where: { lowercasedTranscript.contains($0) })
        guard mentionsReviewVerb else { return false }
        for wholePageNoun in wholePageNouns {
            for determiner in ["my", "this", "the", "our", "his", "her", "their"] {
                if lowercasedTranscript.contains(" \(determiner) \(wholePageNoun) ")
                    || lowercasedTranscript.contains(" \(determiner) \(wholePageNoun)?")
                    || lowercasedTranscript.contains(" \(determiner) \(wholePageNoun).")
                    || lowercasedTranscript.contains(" \(determiner) \(wholePageNoun),") {
                    return true
                }
                // "my portfolio website", "this blog post"
                if lowercasedTranscript.range(of: " \(determiner) [a-z]+ \(wholePageNoun)[ ?.,]", options: .regularExpression) != nil {
                    return true
                }
            }
        }
        return false
    }
}

// MARK: - Measuring How Far The Page Moved

/// A small summary of a page-area screenshot: for each 2-point row, the
/// average brightness of a few column blocks. Enough to line up two
/// screenshots of the same page vertically, small enough to compare fast
/// even in a debug build.
nonisolated struct PageAreaRowFingerprint: Sendable {
    static let columnBlockCount = 16
    static let pointsPerRow: CGFloat = 2

    let rowCount: Int
    /// rowCount × columnBlockCount brightness values, 0 to 255, row by row.
    let rowFeatures: [Float]

    func feature(row: Int, columnBlock: Int) -> Float {
        rowFeatures[row * Self.columnBlockCount + columnBlock]
    }
}

nonisolated enum PageScrollShiftEstimator {

    /// Rows this similar (average brightness difference, 0 to 255) count
    /// as the same, for finding a sticky header or footer.
    static let sameRowDifferenceThreshold: Float = 1.5

    /// Draws the image into a tiny grayscale bitmap: one pixel row per
    /// 2-point row of the page area, 4 pixels per column block.
    static func makeFingerprint(of pageAreaImage: CGImage, pageAreaHeightInPoints: CGFloat) -> PageAreaRowFingerprint? {
        let rowCount = max(8, Int((pageAreaHeightInPoints / PageAreaRowFingerprint.pointsPerRow).rounded()))
        let pixelsPerColumnBlock = 4
        let bitmapWidth = PageAreaRowFingerprint.columnBlockCount * pixelsPerColumnBlock

        guard let grayscaleContext = CGContext(
            data: nil,
            width: bitmapWidth,
            height: rowCount,
            bitsPerComponent: 8,
            bytesPerRow: bitmapWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        grayscaleContext.interpolationQuality = .medium
        grayscaleContext.draw(pageAreaImage, in: CGRect(x: 0, y: 0, width: bitmapWidth, height: rowCount))
        guard let bitmapData = grayscaleContext.data else { return nil }
        let brightnessBytes = bitmapData.bindMemory(to: UInt8.self, capacity: bitmapWidth * rowCount)

        // The bitmap's first row in memory is the top of the image, so
        // fingerprint rows run top to bottom, like the page.
        var rowFeatures = [Float](repeating: 0, count: rowCount * PageAreaRowFingerprint.columnBlockCount)
        for bitmapRow in 0..<rowCount {
            let fingerprintRow = bitmapRow
            let rowStart = bitmapRow * bitmapWidth
            for columnBlock in 0..<PageAreaRowFingerprint.columnBlockCount {
                var brightnessSum = 0
                for pixelInBlock in 0..<pixelsPerColumnBlock {
                    brightnessSum += Int(brightnessBytes[rowStart + columnBlock * pixelsPerColumnBlock + pixelInBlock])
                }
                rowFeatures[fingerprintRow * PageAreaRowFingerprint.columnBlockCount + columnBlock] =
                    Float(brightnessSum) / Float(pixelsPerColumnBlock)
            }
        }
        return PageAreaRowFingerprint(rowCount: rowCount, rowFeatures: rowFeatures)
    }

    /// How far down the page moved between two screenshots of the same page
    /// area, in points (positive: `laterFingerprint` shows content further
    /// down the page). Nil when the two can't be lined up (a different
    /// page, or too little overlap). `expectedShiftInPoints` breaks ties on
    /// plain areas (blank space matches at many shifts).
    static func estimatedScrollShiftInPoints(
        from earlierFingerprint: PageAreaRowFingerprint,
        to laterFingerprint: PageAreaRowFingerprint,
        expectedShiftInPoints: CGFloat,
        maximumShiftInPoints: CGFloat
    ) -> CGFloat? {
        let rowCount = min(earlierFingerprint.rowCount, laterFingerprint.rowCount)
        guard rowCount >= 8 else { return nil }
        // Raw buffers: this runs up to a few million times per comparison,
        // and array bounds checks would make it slow in debug builds.
        return earlierFingerprint.rowFeatures.withUnsafeBufferPointer { earlierFeatures in
            laterFingerprint.rowFeatures.withUnsafeBufferPointer { laterFeatures in
                estimatedScrollShiftInPoints(
                    earlierFeatures: earlierFeatures,
                    laterFeatures: laterFeatures,
                    rowCount: rowCount,
                    expectedShiftInPoints: expectedShiftInPoints,
                    maximumShiftInPoints: maximumShiftInPoints
                )
            }
        }
    }

    private static func estimatedScrollShiftInPoints(
        earlierFeatures: UnsafeBufferPointer<Float>,
        laterFeatures: UnsafeBufferPointer<Float>,
        rowCount: Int,
        expectedShiftInPoints: CGFloat,
        maximumShiftInPoints: CGFloat
    ) -> CGFloat? {
        let columnBlockCount = PageAreaRowFingerprint.columnBlockCount
        guard let earlierBase = earlierFeatures.baseAddress, let laterBase = laterFeatures.baseAddress else { return nil }

        func rowDifference(earlierRow: Int, laterRow: Int) -> Float {
            var differenceSum: Float = 0
            let earlierRowStart = earlierBase + earlierRow * columnBlockCount
            let laterRowStart = laterBase + laterRow * columnBlockCount
            for columnBlock in 0..<columnBlockCount {
                differenceSum += abs(earlierRowStart[columnBlock] - laterRowStart[columnBlock])
            }
            return differenceSum / Float(columnBlockCount)
        }

        // Nothing changed at all: the page didn't move.
        let everyRowUnchanged = (0..<rowCount).allSatisfy { row in
            rowDifference(earlierRow: row, laterRow: row) < sameRowDifferenceThreshold
        }
        if everyRowUnchanged {
            return 0
        }

        // A sticky header or footer looks the same before and after
        // scrolling and would pull the answer to zero: leave out the rows
        // at the top and bottom that didn't change. At most a quarter of
        // the area each: a plain background band (common on portfolio
        // sites) also looks unchanged, and counting all of it would leave
        // too little to line up and read as "didn't move".
        let maximumStickyRows = rowCount / 4
        var unchangedRowsAtTop = 0
        while unchangedRowsAtTop < maximumStickyRows,
              rowDifference(earlierRow: unchangedRowsAtTop, laterRow: unchangedRowsAtTop) < sameRowDifferenceThreshold {
            unchangedRowsAtTop += 1
        }
        var unchangedRowsAtBottom = 0
        while unchangedRowsAtBottom < maximumStickyRows,
              rowDifference(earlierRow: rowCount - 1 - unchangedRowsAtBottom, laterRow: rowCount - 1 - unchangedRowsAtBottom) < sameRowDifferenceThreshold {
            unchangedRowsAtBottom += 1
        }
        let contentRows = unchangedRowsAtTop..<(rowCount - unchangedRowsAtBottom)
        guard contentRows.count >= 6 else { return 0 }

        let maximumShiftInRows = min(rowCount - 1, Int((maximumShiftInPoints / PageAreaRowFingerprint.pointsPerRow).rounded()))
        let expectedShiftInRows = Float(expectedShiftInPoints / PageAreaRowFingerprint.pointsPerRow)
        let minimumOverlapRows = max(5, contentRows.count / 5)

        var bestShiftInRows: Int?
        var bestScore = Float.greatestFiniteMagnitude
        for candidateShiftInRows in -maximumShiftInRows...maximumShiftInRows {
            // Later row r shows what earlier row r + shift showed.
            let firstLaterRow = max(contentRows.lowerBound, contentRows.lowerBound - candidateShiftInRows)
            let lastLaterRow = min(contentRows.upperBound - 1, contentRows.upperBound - 1 - candidateShiftInRows)
            let overlapRowCount = lastLaterRow - firstLaterRow + 1
            guard overlapRowCount >= minimumOverlapRows else { continue }

            var differenceSum: Float = 0
            for laterRow in firstLaterRow...lastLaterRow {
                differenceSum += rowDifference(earlierRow: laterRow + candidateShiftInRows, laterRow: laterRow)
            }
            let averageDifference = differenceSum / Float(overlapRowCount)
            // A tiny pull toward the expected shift settles ties on blank areas.
            let score = averageDifference + 0.002 * abs(Float(candidateShiftInRows) - expectedShiftInRows)
            if score < bestScore {
                bestScore = score
                bestShiftInRows = candidateShiftInRows
            }
        }

        guard let bestShiftInRows, bestScore < 25 else { return nil }
        return CGFloat(bestShiftInRows) * PageAreaRowFingerprint.pointsPerRow
    }

    /// True when two screenshots of the page area show the same thing
    /// (nearly every row matches in place): the page didn't move, which
    /// after a scroll down means the end of the page.
    static func fingerprintsLookIdentical(_ earlierFingerprint: PageAreaRowFingerprint, _ laterFingerprint: PageAreaRowFingerprint) -> Bool {
        let rowCount = min(earlierFingerprint.rowCount, laterFingerprint.rowCount)
        guard rowCount > 0 else { return false }
        let columnBlockCount = PageAreaRowFingerprint.columnBlockCount
        var differenceSum: Float = 0
        for featureIndex in 0..<(rowCount * columnBlockCount) {
            differenceSum += abs(earlierFingerprint.rowFeatures[featureIndex] - laterFingerprint.rowFeatures[featureIndex])
        }
        return differenceSum / Float(rowCount * columnBlockCount) < 0.75
    }
}

// MARK: - Where Each Screenshot Was Taken

/// Stored on each page screenshot sent for a tour, so scrollTo(n) can bring
/// that part of the page back.
struct PageTourScrollPosition {
    /// How far below the top of the page the page area showed, in points.
    let pageOffsetFromTopInPoints: CGFloat
    /// The page area as it looked then, to check where playback landed.
    let pageAreaFingerprint: PageAreaRowFingerprint
}

/// One step of the read ahead.
struct PageTourCapturedScreen {
    /// The page area only, at the sharp capture resolution.
    let pageAreaImage: CGImage
    let scrollPosition: PageTourScrollPosition
}

// MARK: - The Tour

@MainActor
final class PageTourController {

    /// Read ahead stops after this many screenshots.
    static let maximumScreenCount = 8
    /// Each step scrolls this share of the page area, so neighbouring
    /// screenshots overlap and can be lined up.
    static let scrollStepShareOfPageAreaHeight: CGFloat = 0.8
    /// Marks every scroll event Clicky posts, so its own scrolling never
    /// counts as the user scrolling.
    nonisolated static let scrollEventSourceTag: Int64 = 0x434C_4B59

    /// Browsers whose page shows up in Accessibility as an AXWebArea.
    static let browserBundleIdentifiers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "org.chromium.Chromium", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen", "com.kagi.kagimacOS"
    ]
    static let chromiumBrowserBundleIdentifiers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "org.chromium.Chromium", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"
    ]

    /// Where scroll events go. Posting to the browser itself reaches the
    /// page wherever the mouse is; if the browser ignores that, events go
    /// through the normal event stream instead.
    private enum ScrollEventDelivery {
        case toBrowserProcess
        case toEventStream
    }

    let browserApplicationName: String
    private let browserProcessIdentifier: pid_t
    /// The web page part of the browser window (no toolbar, no tabs), in
    /// Core Graphics global coordinates (top-left origin of the main display).
    let pageAreaFrameInCoreGraphicsCoordinates: CGRect
    private let displayID: CGDirectDisplayID
    let displayFrameInAppKitCoordinates: CGRect
    private let displayFrameInCoreGraphicsCoordinates: CGRect
    let isOnCursorScreen: Bool

    private var scrollEventDelivery: ScrollEventDelivery = .toBrowserProcess
    private var currentPageOffsetFromTopInPoints: CGFloat = 0
    private var userScrollMonitor: Any?
    /// When Clicky last posted scroll events. Scroll events seen by the
    /// global monitor shortly after are Clicky's own (posted through the
    /// event stream they can arrive without the tag), not the user's.
    private var lastOwnScrollPostDate = Date.distantPast
    private static let ownScrollEchoWindowInSeconds: TimeInterval = 1.5
    /// Where the user's pointer was before Clicky moved it over the page
    /// (scrolling through the event stream reaches only the window under
    /// the pointer). Nil when the pointer wasn't moved.
    private var pointerLocationBeforeMovingOverPage: CGPoint?
    /// Called once when the user scrolls during the tour.
    var onUserScrolled: (() -> Void)?

    private init(
        browserApplicationName: String,
        browserProcessIdentifier: pid_t,
        pageAreaFrameInCoreGraphicsCoordinates: CGRect,
        displayID: CGDirectDisplayID,
        displayFrameInAppKitCoordinates: CGRect,
        displayFrameInCoreGraphicsCoordinates: CGRect,
        isOnCursorScreen: Bool
    ) {
        self.browserApplicationName = browserApplicationName
        self.browserProcessIdentifier = browserProcessIdentifier
        self.pageAreaFrameInCoreGraphicsCoordinates = pageAreaFrameInCoreGraphicsCoordinates
        self.displayID = displayID
        self.displayFrameInAppKitCoordinates = displayFrameInAppKitCoordinates
        self.displayFrameInCoreGraphicsCoordinates = displayFrameInCoreGraphicsCoordinates
        self.isOnCursorScreen = isOnCursorScreen
    }

    /// The page area on its display, in display points with a top-left
    /// origin (what CompanionScreenCapture uses to map marks back).
    var pageAreaInDisplayPointsTopLeftOrigin: CGRect {
        pageAreaFrameInCoreGraphicsCoordinates.offsetBy(
            dx: -displayFrameInCoreGraphicsCoordinates.minX,
            dy: -displayFrameInCoreGraphicsCoordinates.minY
        )
    }

    /// A tour of the page in the browser window the user is working in, or
    /// nil if that window isn't a browser page Clicky can read (another
    /// app, a page left out of the capture, no page found).
    static func makeForFrontBrowserWindow(in snapshot: ScreenContextSnapshot) async -> PageTourController? {
        guard let frontWindow = snapshot.visibleWindows.first(where: { $0.isFrontmostApplicationTopWindow }) else {
            print("📜 Page tour: no front window")
            return nil
        }
        guard !frontWindow.isLeftOutOfCapture else {
            print("📜 Page tour: the front window is on the never send list, so no tour")
            return nil
        }
        guard let browserApplication = NSRunningApplication(processIdentifier: frontWindow.owningProcessIdentifier),
              let browserBundleIdentifier = browserApplication.bundleIdentifier,
              browserBundleIdentifiers.contains(browserBundleIdentifier) else {
            print("📜 Page tour: \(frontWindow.owningApplicationName) isn't a browser Clicky can scroll")
            return nil
        }
        guard snapshot.capturedDisplays.indices.contains(frontWindow.displayIndex) else { return nil }
        let capturedDisplay = snapshot.capturedDisplays[frontWindow.displayIndex]

        let browserProcessIdentifier = frontWindow.owningProcessIdentifier
        let windowFrameInCoreGraphicsCoordinates = frontWindow.fullFrameInCoreGraphicsCoordinates
        let turnOnChromiumAccessibility = chromiumBrowserBundleIdentifiers.contains(browserBundleIdentifier)
        // Accessibility calls go to the browser, so off the main thread.
        let webAreaFrame = await Task.detached(priority: .userInitiated) {
            PageAreaFinder.findWebAreaFrame(
                ofBrowserProcess: browserProcessIdentifier,
                inWindowWithFrame: windowFrameInCoreGraphicsCoordinates,
                turnOnChromiumAccessibility: turnOnChromiumAccessibility
            )
        }.value

        guard let webAreaFrame else {
            print("📜 Page tour: couldn't find the web page in the \(frontWindow.owningApplicationName) window")
            return nil
        }
        // Only the part of the page that is on the display.
        let visiblePageArea = webAreaFrame
            .intersection(windowFrameInCoreGraphicsCoordinates)
            .intersection(capturedDisplay.displayFrameInCoreGraphicsCoordinates)
        guard !visiblePageArea.isNull, visiblePageArea.width >= 200, visiblePageArea.height >= 200 else {
            print("📜 Page tour: the page area is too small")
            return nil
        }

        guard let displayID = displayIdentifier(forDisplayFrameInCoreGraphicsCoordinates: capturedDisplay.displayFrameInCoreGraphicsCoordinates) else {
            return nil
        }

        let pageTourController = PageTourController(
            browserApplicationName: frontWindow.owningApplicationName,
            browserProcessIdentifier: browserProcessIdentifier,
            pageAreaFrameInCoreGraphicsCoordinates: visiblePageArea.integral,
            displayID: displayID,
            displayFrameInAppKitCoordinates: capturedDisplay.displayFrameInAppKitCoordinates,
            displayFrameInCoreGraphicsCoordinates: capturedDisplay.displayFrameInCoreGraphicsCoordinates,
            isOnCursorScreen: capturedDisplay.isCursorScreen
        )
        // Chromium browsers (Chrome, Brave, Edge, Arc…) ignore scroll events
        // posted straight to their process (seen in Brave), so they get the
        // normal event stream from the start.
        if turnOnChromiumAccessibility {
            pageTourController.scrollEventDelivery = .toEventStream
        }
        return pageTourController
    }

    private static func displayIdentifier(forDisplayFrameInCoreGraphicsCoordinates displayFrame: CGRect) -> CGDirectDisplayID? {
        var displayCount: UInt32 = 0
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displayIDs, &displayCount) == .success else { return nil }
        return displayIDs.prefix(Int(displayCount)).first { candidateDisplayID in
            CGDisplayBounds(candidateDisplayID) == displayFrame
        }
    }

    // MARK: Read Ahead

    /// Scrolls to the top, then down the page one step at a time, taking a
    /// screenshot of the page area at each step, until the end of the page
    /// or `maximumScreenCount`. Leaves the page back at the top.
    /// `onScreenCaptured` is called with each screenshot as soon as it is
    /// taken (screen index, page area image), so slow work on it (the
    /// secrets check) can run while the page keeps scrolling. Index 0 can
    /// come twice if the read has to start over from the real top.
    func readAheadThroughPage(
        onScreenCaptured: (_ screenIndex: Int, _ pageAreaImage: CGImage) -> Void = { _, _ in }
    ) async throws -> [PageTourCapturedScreen] {
        let readAheadStartDate = Date()
        defer { movePointerBackIfMoved() }
        let pageAreaHeight = pageAreaFrameInCoreGraphicsCoordinates.height
        let scrollStepInPoints = (pageAreaHeight * Self.scrollStepShareOfPageAreaHeight).rounded()

        // Start from the top of the page, wherever the user was.
        let topOfPageImage = try await scrollToTopOfPage()

        var capturedScreens: [PageTourCapturedScreen] = []
        guard var currentFingerprint = PageScrollShiftEstimator.makeFingerprint(of: topOfPageImage, pageAreaHeightInPoints: pageAreaHeight) else {
            return []
        }
        var pageOffsetFromTop: CGFloat = 0
        capturedScreens.append(PageTourCapturedScreen(
            pageAreaImage: topOfPageImage,
            scrollPosition: PageTourScrollPosition(pageOffsetFromTopInPoints: 0, pageAreaFingerprint: currentFingerprint)
        ))
        onScreenCaptured(0, topOfPageImage)

        while capturedScreens.count < Self.maximumScreenCount {
            try Task.checkCancellation()
            postScroll(pointsDown: scrollStepInPoints)
            // Short: the settle check below waits for the page to stop.
            try await Task.sleep(nanoseconds: 200_000_000)
            let nextImage = try await captureSettledPageArea()
            guard let nextFingerprint = PageScrollShiftEstimator.makeFingerprint(of: nextImage, pageAreaHeightInPoints: pageAreaHeight) else { break }
            let measuredShift = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
                from: currentFingerprint,
                to: nextFingerprint,
                expectedShiftInPoints: scrollStepInPoints,
                maximumShiftInPoints: pageAreaHeight
            )

            let pageDidNotMove = PageScrollShiftEstimator.fingerprintsLookIdentical(currentFingerprint, nextFingerprint)

            // Nothing moved on the very first step: the browser may ignore
            // events posted to it directly, in which case the scroll to the
            // top was ignored too and screen 1 isn't the top. Switch to the
            // normal event stream and start over from the real top.
            if capturedScreens.count == 1, pageDidNotMove, scrollEventDelivery == .toBrowserProcess {
                print("📜 Page tour: the browser ignored scrolling sent to it; trying the normal event stream")
                scrollEventDelivery = .toEventStream
                let realTopOfPageImage = try await scrollToTopOfPage()
                guard let realTopFingerprint = PageScrollShiftEstimator.makeFingerprint(of: realTopOfPageImage, pageAreaHeightInPoints: pageAreaHeight) else { break }
                capturedScreens = [PageTourCapturedScreen(
                    pageAreaImage: realTopOfPageImage,
                    scrollPosition: PageTourScrollPosition(pageOffsetFromTopInPoints: 0, pageAreaFingerprint: realTopFingerprint)
                )]
                currentFingerprint = realTopFingerprint
                onScreenCaptured(0, realTopOfPageImage)
                continue
            }

            // The same picture after scrolling down (or one that lines up
            // with no movement, with only an animation changing): the end
            // of the page.
            if pageDidNotMove || (measuredShift.map { abs($0) < 8 } ?? false) {
                print("📜 Page tour: reached the end of the page")
                break
            }

            // The page changed but the two pictures can't be lined up
            // exactly (scroll-in animations, big plain areas): go on,
            // assuming the whole step was scrolled. Playback checks and
            // corrects where it lands anyway.
            let scrolledInPoints: CGFloat
            if let measuredShift, measuredShift > 0 {
                scrolledInPoints = measuredShift
            } else {
                print("📜 Page tour: couldn't measure screen \(capturedScreens.count + 1)'s scroll exactly (\(measuredShift.map { "\(Int($0)) pt" } ?? "no match")); assuming \(Int(scrollStepInPoints)) pt")
                scrolledInPoints = scrollStepInPoints
            }

            pageOffsetFromTop += scrolledInPoints
            capturedScreens.append(PageTourCapturedScreen(
                pageAreaImage: nextImage,
                scrollPosition: PageTourScrollPosition(pageOffsetFromTopInPoints: pageOffsetFromTop, pageAreaFingerprint: nextFingerprint)
            ))
            onScreenCaptured(capturedScreens.count - 1, nextImage)
            currentFingerprint = nextFingerprint
        }
        currentPageOffsetFromTopInPoints = pageOffsetFromTop

        // Back to the top, where the tour starts.
        if let firstScreen = capturedScreens.first {
            await scrollPage(to: firstScreen.scrollPosition)
        }

        let readAheadMilliseconds = Int(Date().timeIntervalSince(readAheadStartDate) * 1000)
        print("📜 Page tour: read \(capturedScreens.count) screen(s) of the \(browserApplicationName) page, \(Int(pageOffsetFromTop + pageAreaHeight)) pt tall, in \(readAheadMilliseconds) ms")
        return capturedScreens
    }

    /// Scrolls up until scrolling up more no longer moves the page, so
    /// screen 1 really is the top (one big jump can be cut short or still
    /// be animating). Returns the settled image of the top of the page.
    private func scrollToTopOfPage() async throws -> CGImage {
        let pageAreaHeight = pageAreaFrameInCoreGraphicsCoordinates.height
        for attempt in 1...6 {
            try Task.checkCancellation()
            postScroll(pointsDown: -30_000)
            try await Task.sleep(nanoseconds: 300_000_000)
            let afterBigScrollImage = try await captureSettledPageArea()

            // One more small push up: if nothing moves, this is the top.
            postScroll(pointsDown: -(pageAreaHeight * 0.5).rounded())
            try await Task.sleep(nanoseconds: 250_000_000)
            let afterCheckScrollImage = try await captureSettledPageArea()
            if let beforeFingerprint = PageScrollShiftEstimator.makeFingerprint(of: afterBigScrollImage, pageAreaHeightInPoints: pageAreaHeight),
               let afterFingerprint = PageScrollShiftEstimator.makeFingerprint(of: afterCheckScrollImage, pageAreaHeightInPoints: pageAreaHeight),
               let movedWhileChecking = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
                from: beforeFingerprint,
                to: afterFingerprint,
                expectedShiftInPoints: 0,
                maximumShiftInPoints: pageAreaHeight * 0.6
               ),
               abs(movedWhileChecking) <= 2 {
                print("📜 Page tour: at the top of the page (try \(attempt))")
                return afterCheckScrollImage
            }
            // Still moving after both scrolls (the page was busy or a
            // scroll was cut short): try again.
        }
        print("📜 Page tour: couldn't confirm the top of the page; starting from here")
        return try await captureSettledPageArea()
    }

    // MARK: Playback

    /// Scrolls the page to where a screenshot was taken, then checks the
    /// page area against that screenshot and nudges it if it landed a bit
    /// off (smooth scrolling, a lazy image that loaded since). Returns how
    /// far the page still sits from that screenshot once it has settled, in
    /// points (positive: the page is further down, so its content is that
    /// much higher on screen than in the screenshot), so the marks can
    /// follow it. 0 when it couldn't be measured.
    @discardableResult
    func scrollPage(to scrollPosition: PageTourScrollPosition) async -> CGFloat {
        defer { movePointerBackIfMoved() }
        let scrollDistance = scrollPosition.pageOffsetFromTopInPoints - currentPageOffsetFromTopInPoints
        if scrollPosition.pageOffsetFromTopInPoints == 0 {
            // The top of the page: a push up well past where the page
            // should be always gets there, whatever happened to it since
            // (not a huge one: a long burst of events keeps arriving after
            // Clicky has moved on).
            postScroll(pointsDown: -(currentPageOffsetFromTopInPoints + pageAreaFrameInCoreGraphicsCoordinates.height * 2).rounded())
        } else if abs(scrollDistance) >= 1 {
            postScroll(pointsDown: scrollDistance)
        }
        currentPageOffsetFromTopInPoints = scrollPosition.pageOffsetFromTopInPoints

        let pageAreaHeight = pageAreaFrameInCoreGraphicsCoordinates.height
        let maximumCorrectionCount = 2
        var correctionCount = 0
        while true {
            // Smooth scrolling animates, so wait for the page to stop.
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled,
                  let landedImage = try? await captureSettledPageArea(),
                  let landedFingerprint = PageScrollShiftEstimator.makeFingerprint(of: landedImage, pageAreaHeightInPoints: pageAreaHeight),
                  let landedOffBy = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
                    from: scrollPosition.pageAreaFingerprint,
                    to: landedFingerprint,
                    expectedShiftInPoints: 0,
                    maximumShiftInPoints: pageAreaHeight * 0.5
                  ) else {
                print("📜 Page tour: couldn't check where the page landed; marks use the screenshot as is")
                return 0
            }
            if abs(landedOffBy) <= 3 || correctionCount >= maximumCorrectionCount {
                if abs(landedOffBy) > 3 {
                    print("📜 Page tour: page still \(Int(landedOffBy)) pt off after \(correctionCount) correction(s); moving the marks with it")
                }
                return landedOffBy
            }
            correctionCount += 1
            print("📜 Page tour: landed \(Int(landedOffBy)) pt off; correcting")
            postScroll(pointsDown: -landedOffBy)
        }
    }

    // MARK: Watching For The User

    /// While the tour plays, a scroll by the user stops it (the marks would
    /// no longer sit on what they point at).
    func startWatchingForUserScrolls() {
        guard userScrollMonitor == nil else { return }
        userScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] scrollEvent in
            // Clicky's own scrolling: tagged, or posted by this process (the
            // tag doesn't always survive the event stream, seen in Brave).
            if let scrollCGEvent = scrollEvent.cgEvent {
                if scrollCGEvent.getIntegerValueField(.eventSourceUserData) == Self.scrollEventSourceTag {
                    return
                }
                if scrollCGEvent.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier) {
                    return
                }
            }
            // Momentum from a flick the user made before asking.
            guard scrollEvent.momentumPhase.isEmpty else { return }
            guard scrollEvent.phase.isEmpty || scrollEvent.phase.contains(.began) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard Date().timeIntervalSince(self.lastOwnScrollPostDate) > Self.ownScrollEchoWindowInSeconds else { return }
                let onUserScrolled = self.onUserScrolled
                self.onUserScrolled = nil
                onUserScrolled?()
            }
        }
    }

    func stopWatchingForUserScrolls() {
        if let userScrollMonitor {
            NSEvent.removeMonitor(userScrollMonitor)
        }
        userScrollMonitor = nil
        onUserScrolled = nil
    }

    // MARK: Scrolling And Capturing

    /// Posts pixel scroll events at the middle of the page area. Positive
    /// moves further down the page. Split into small events because some
    /// browsers cap one event's distance.
    private func postScroll(pointsDown: CGFloat) {
        let eventLocation = CGPoint(x: pageAreaFrameInCoreGraphicsCoordinates.midX, y: pageAreaFrameInCoreGraphicsCoordinates.midY)
        var remainingPoints = Int(pointsDown.rounded())
        lastOwnScrollPostDate = Date()
        while remainingPoints != 0 {
            let pointsInThisEvent = max(-300, min(300, remainingPoints))
            // A positive wheel value moves the page up (toward its top).
            guard let scrollEvent = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: Int32(-pointsInThisEvent),
                wheel2: 0,
                wheel3: 0
            ) else { return }
            scrollEvent.location = eventLocation
            scrollEvent.setIntegerValueField(.eventSourceUserData, value: Self.scrollEventSourceTag)
            switch scrollEventDelivery {
            case .toBrowserProcess:
                scrollEvent.postToPid(browserProcessIdentifier)
            case .toEventStream:
                movePointerOverPageAreaIfNeeded()
                scrollEvent.post(tap: .cgSessionEventTap)
            }
            remainingPoints -= pointsInThisEvent
        }
    }

    /// Scroll events in the event stream go to the window under the
    /// pointer, not to the spot written in the event, so the pointer has to
    /// be over the page (in the first tests the pointer sat on Xcode on the
    /// other display and the page never moved). Moved back afterwards by
    /// `movePointerBackIfMoved`.
    private func movePointerOverPageAreaIfNeeded() {
        guard let currentPointerLocation = CGEvent(source: nil)?.location else { return }
        let pageAreaInsetFromEdges = pageAreaFrameInCoreGraphicsCoordinates.insetBy(dx: 8, dy: 8)
        guard !pageAreaInsetFromEdges.contains(currentPointerLocation) else { return }
        if pointerLocationBeforeMovingOverPage == nil {
            pointerLocationBeforeMovingOverPage = currentPointerLocation
            print("📜 Page tour: moved the pointer over the page so \(browserApplicationName) gets the scrolling")
        }
        let pageAreaCenter = CGPoint(x: pageAreaFrameInCoreGraphicsCoordinates.midX, y: pageAreaFrameInCoreGraphicsCoordinates.midY)
        CGWarpMouseCursorPosition(pageAreaCenter)
        // Without this the pointer freezes for a moment after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private func movePointerBackIfMoved() {
        guard let pointerLocationBeforeMovingOverPage else { return }
        self.pointerLocationBeforeMovingOverPage = nil
        CGWarpMouseCursorPosition(pointerLocationBeforeMovingOverPage)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Captures a moment apart until two captures in a row match (smooth
    /// scrolling animates, and a long jump can take a second), at most
    /// about 1.5 s.
    private func captureSettledPageArea() async throws -> CGImage {
        let pageAreaHeight = pageAreaFrameInCoreGraphicsCoordinates.height
        var previousImage = try await capturePageArea()
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 150_000_000)
            let latestImage = try await capturePageArea()
            guard let previousFingerprint = PageScrollShiftEstimator.makeFingerprint(of: previousImage, pageAreaHeightInPoints: pageAreaHeight),
                  let latestFingerprint = PageScrollShiftEstimator.makeFingerprint(of: latestImage, pageAreaHeightInPoints: pageAreaHeight) else {
                return latestImage
            }
            // No match at all means the page moved more than half a page
            // between the two captures: still scrolling, not settled.
            if let movement = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
                from: previousFingerprint,
                to: latestFingerprint,
                expectedShiftInPoints: 0,
                maximumShiftInPoints: pageAreaHeight * 0.5
            ), abs(movement) <= 2 {
                return latestImage
            }
            previousImage = latestImage
        }
        return previousImage
    }

    /// One screenshot of the display, without Clicky's own windows (so the
    /// marks and the strip never get in), cropped to the page area.
    private func capturePageArea() async throws -> CGImage {
        let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = shareableContent.displays.first(where: { $0.displayID == displayID }) else {
            throw NSError(domain: "PageTour", code: -1, userInfo: [NSLocalizedDescriptionKey: "The page's display is gone"])
        }
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownAppWindows = shareableContent.windows.filter { window in
            window.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }

        let streamConfiguration = SCStreamConfiguration()
        let maximumLongEdge = CGFloat(ScreenContextSnapshotCapture.maximumCapturedLongEdgeInPixels)
        let displayWidthInPoints = displayFrameInCoreGraphicsCoordinates.width
        let displayHeightInPoints = displayFrameInCoreGraphicsCoordinates.height
        let captureScale = min(2, maximumLongEdge / max(displayWidthInPoints, displayHeightInPoints))
        streamConfiguration.width = Int(displayWidthInPoints * captureScale)
        streamConfiguration.height = Int(displayHeightInPoints * captureScale)

        let displayImage = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: ownAppWindows),
            configuration: streamConfiguration
        )

        let pixelsPerPointHorizontally = CGFloat(displayImage.width) / displayWidthInPoints
        let pixelsPerPointVertically = CGFloat(displayImage.height) / displayHeightInPoints
        let pageArea = pageAreaInDisplayPointsTopLeftOrigin
        let cropRectInPixels = CGRect(
            x: pageArea.minX * pixelsPerPointHorizontally,
            y: pageArea.minY * pixelsPerPointVertically,
            width: pageArea.width * pixelsPerPointHorizontally,
            height: pageArea.height * pixelsPerPointVertically
        ).integral
        guard let pageAreaImage = displayImage.cropping(to: cropRectInPixels) else {
            throw NSError(domain: "PageTour", code: -2, userInfo: [NSLocalizedDescriptionKey: "Couldn't crop the page area"])
        }
        return pageAreaImage
    }
}

// MARK: - Finding The Page

/// Finds the web page (AXWebArea) in a browser window through Accessibility.
nonisolated enum PageAreaFinder {

    /// The page sits a few levels under the window; its own contents are
    /// never walked.
    private static let maximumElementsVisited = 500

    static func findWebAreaFrame(
        ofBrowserProcess browserProcessIdentifier: pid_t,
        inWindowWithFrame windowFrameInCoreGraphicsCoordinates: CGRect,
        turnOnChromiumAccessibility: Bool
    ) -> CGRect? {
        let browserApplicationElement = AXUIElementCreateApplication(browserProcessIdentifier)
        AccessibilityElementReading.setShortMessagingTimeout(on: browserApplicationElement)
        if turnOnChromiumAccessibility {
            AccessibilityElementReading.turnOnChromiumAccessibilityTree(in: browserApplicationElement)
        }

        let deadline = Date().addingTimeInterval(0.6)
        let browserWindowElement = AccessibilityElementReading.windows(of: browserApplicationElement).first { browserWindowElement in
            guard let accessibilityWindowFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: browserWindowElement) else { return false }
            return abs(accessibilityWindowFrame.minX - windowFrameInCoreGraphicsCoordinates.minX) < 4
                && abs(accessibilityWindowFrame.minY - windowFrameInCoreGraphicsCoordinates.minY) < 4
                && abs(accessibilityWindowFrame.width - windowFrameInCoreGraphicsCoordinates.width) < 4
                && abs(accessibilityWindowFrame.height - windowFrameInCoreGraphicsCoordinates.height) < 4
        }
        guard let browserWindowElement else { return nil }

        // Breadth first. A window can hold more than one web area (developer
        // tools, a side panel): the biggest one is the page.
        var elementsToVisit: [AXUIElement] = [browserWindowElement]
        var visitedElementCount = 0
        var biggestWebAreaFrame: CGRect?
        while !elementsToVisit.isEmpty, visitedElementCount < maximumElementsVisited, Date() < deadline {
            let element = elementsToVisit.removeFirst()
            visitedElementCount += 1
            AccessibilityElementReading.setShortMessagingTimeout(on: element)

            if AccessibilityElementReading.stringAttribute(kAXRoleAttribute, of: element) == "AXWebArea" {
                if let webAreaFrame = AccessibilityElementReading.frameInCoreGraphicsCoordinates(of: element),
                   webAreaFrame.width * webAreaFrame.height > (biggestWebAreaFrame.map { $0.width * $0.height } ?? 0) {
                    biggestWebAreaFrame = webAreaFrame
                }
                continue
            }
            elementsToVisit.append(contentsOf: AccessibilityElementReading.children(of: element))
        }
        return biggestWebAreaFrame
    }
}
