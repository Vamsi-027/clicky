//
//  ComputerActionSpeed.swift
//  leanring-buddy
//
//  Clicky Drive, phases 0 and 1 (plan: docs/architecture/clicky-drive-speed-plan.md):
//  the plain rules that make "Do it for me" faster, kept apart from the
//  Mac parts so they can be tested.
//
//  - `ComputerActionPace`: Fast (the default) waits only until the screen
//    stops moving and flies the cursor in about 0.2 s; Watch keeps the old
//    fixed waits and the slow flight, easy to follow and the "before" of a
//    speed test.
//  - `ComputerActionSettleKind` / `ScreenSettleTiming` / `ScreenSettleProgress`:
//    how long to wait after each kind of action. Instead of a fixed sleep,
//    Clicky watches the screen (and the app's Accessibility changes) and
//    goes on once nothing has moved for a short quiet period, with a cap.
//  - `ScreenFingerprintComparison`: how much of a tiny grayscale picture
//    changed between two samples.
//  - `CursorFlightTiming`: how long the blue cursor's flight takes.
//  - `ComputerActionTimingLog`: one ⏱️ line per model turn and a summary per
//    run, so a speed change is checked with numbers.
//

import Foundation
import CoreGraphics

// MARK: - Pace

/// How fast Clicky works when it uses an app for you.
nonisolated enum ComputerActionPace: String, CaseIterable, Sendable {
    /// Waits until the screen settles, short cursor flights.
    case fast
    /// The old pace: fixed waits after each action and the slow, arcing
    /// flight, so a person can follow every step.
    case watch

    static let userDefaultsKey = "computerActionPace"
    static let defaultPace: ComputerActionPace = .fast

    static func savedPace(in userDefaults: UserDefaults = .standard) -> ComputerActionPace {
        guard let savedRawValue = userDefaults.string(forKey: userDefaultsKey),
              let savedPace = ComputerActionPace(rawValue: savedRawValue) else {
            return defaultPace
        }
        return savedPace
    }

    /// What the pill's pace button says (it switches to the other pace).
    var switchButtonTitle: String {
        switch self {
        case .fast: return "Slow down"
        case .watch: return "Speed up"
        }
    }

    var nameForLogs: String { rawValue }

    /// Fast asks the model for the least thinking it takes (OpenAI effort
    /// "none"); Watch keeps the usual setting.
    var modelThinking: ChatRequestThinking {
        switch self {
        case .fast: return .least
        case .watch: return .usual
        }
    }
}

// MARK: - Settling After An Action

/// What Clicky just did, which decides how long the screen may take to
/// show the result.
nonisolated enum ComputerActionSettleKind: Equatable, Sendable {
    /// A click or double click on a control or a spot.
    case click
    /// A key or shortcut.
    case keyPress
    case scroll
    /// The click into a field just before typing (the field takes focus).
    case focusField
    /// Pasting typed text.
    case afterTyping
    /// `open_app`: the app launches or comes to the front.
    case openApp
    /// `open_url`: a page starts loading.
    case openPage
    /// A click on a link in a web browser: the next page (or a web app's
    /// next view, which loads without the browser showing it) arrives
    /// after a network wait with nothing moving, so the quiet period is
    /// longer than a plain click's.
    case openLink
    /// The model wrote `wait(seconds)`: wait at most that long, less if the
    /// screen is already still. In a browser it first waits for the page
    /// to change (the model asks for a wait because the page it saw wasn't
    /// ready), then for it to settle.
    case modelRequestedWait(seconds: Double)

    /// The waits used before settle watching, kept for the Watch pace and
    /// as the fallback when the screen can't be sampled.
    var oldFixedWaitInSeconds: Double {
        switch self {
        case .click, .keyPress: return 1.0
        case .scroll: return 0.7
        case .focusField: return 0.3
        case .afterTyping: return 0.5
        case .openApp: return 1.5
        case .openPage, .openLink: return 2.5
        case .modelRequestedWait(let seconds): return seconds
        }
    }

    /// Whether the wait also holds while the browser in front says its page
    /// is still loading (Accessibility's loaded flag and load progress on
    /// the page). Looking at a half-loaded page made the model spend a
    /// whole turn on wait(3).
    var waitsForBrowserPageToLoad: Bool {
        switch self {
        case .click, .keyPress, .openPage, .openLink, .modelRequestedWait: return true
        case .scroll, .focusField, .afterTyping, .openApp: return false
        }
    }

    /// How long a loading page may hold the wait, past the screen's own cap.
    static let maximumWaitWhileBrowserPageLoadsInSeconds: Double = 6.0

    /// How the page's content is watched while waiting; nil when it isn't
    /// (plain clicks rarely bring new content, and counting costs a little).
    var browserPageContentRule: BrowserPageContentRule? {
        switch self {
        case .openPage:
            // A freshly opened web app (YouTube's results) can sit still on
            // a network wait for half a second before its results arrive,
            // so its content must hold still for a full second.
            return BrowserPageContentRule(steadyReadingsNeeded: 4, growthHoldsAtMostSeconds: 4.0, waitsForPageToChangeFirst: false)
        case .openLink:
            // The next view is mostly in by the time it is loaded; what
            // keeps growing after that (comments under a video) is rarely
            // what the model needs next.
            return BrowserPageContentRule(steadyReadingsNeeded: 2, growthHoldsAtMostSeconds: 1.5, waitsForPageToChangeFirst: false)
        case .modelRequestedWait(let seconds):
            return BrowserPageContentRule(steadyReadingsNeeded: 2, growthHoldsAtMostSeconds: max(0, seconds), waitsForPageToChangeFirst: true)
        case .click, .keyPress, .scroll, .focusField, .afterTyping, .openApp:
            return nil
        }
    }

    var watchesBrowserPageContentGrow: Bool {
        browserPageContentRule != nil
    }

    /// How long a loading page may hold this wait: never past what the
    /// model asked for with wait().
    var maximumWaitWhileBrowserPageLoadsInSeconds: Double {
        if case .modelRequestedWait(let seconds) = self {
            return max(0, seconds)
        }
        return Self.maximumWaitWhileBrowserPageLoadsInSeconds
    }

    var timing: ScreenSettleTiming {
        switch self {
        case .click, .keyPress:
            // A menu or sheet starts moving within a frame or two of the
            // click; 120 ms of stillness is what Open Voice Cursor waits
            // after an app switch. The cap is the old fixed wait.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.05, quietPeriodInSeconds: 0.12, maximumWaitInSeconds: 1.0)
        case .scroll:
            // Smooth scrolling keeps the page moving for a few hundred ms;
            // the quiet period starts once it stops.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.05, quietPeriodInSeconds: 0.12, maximumWaitInSeconds: 0.7)
        case .focusField:
            return ScreenSettleTiming(minimumWaitInSeconds: 0.03, quietPeriodInSeconds: 0.06, maximumWaitInSeconds: 0.3)
        case .afterTyping:
            // Suggestions under a search box pop in after typing.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.05, quietPeriodInSeconds: 0.1, maximumWaitInSeconds: 0.5)
        case .openApp:
            // A launching app's Dock icon bounces and its window flies in,
            // so the screen keeps moving until the app is ready.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.3, quietPeriodInSeconds: 0.15, maximumWaitInSeconds: 2.5)
        case .openPage:
            // Pages load in bursts with short pauses between them, so the
            // quiet period is longer. The cap is the old fixed wait.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.4, quietPeriodInSeconds: 0.3, maximumWaitInSeconds: 2.5)
        case .openLink:
            // Long enough to bridge the pause between the click and the
            // next view's first paint; still well under a model turn.
            return ScreenSettleTiming(minimumWaitInSeconds: 0.25, quietPeriodInSeconds: 0.35, maximumWaitInSeconds: 2.5)
        case .modelRequestedWait(let seconds):
            let cappedSeconds = max(0, seconds)
            return ScreenSettleTiming(
                minimumWaitInSeconds: min(cappedSeconds, 0.3),
                quietPeriodInSeconds: 0.3,
                maximumWaitInSeconds: cappedSeconds
            )
        }
    }

    var nameForLogs: String {
        switch self {
        case .click: return "click"
        case .keyPress: return "key"
        case .scroll: return "scroll"
        case .focusField: return "focus"
        case .afterTyping: return "typing"
        case .openApp: return "open app"
        case .openPage: return "open page"
        case .openLink: return "open link"
        case .modelRequestedWait: return "wait"
        }
    }
}

nonisolated struct ScreenSettleTiming: Equatable, Sendable {
    /// Never go on sooner than this, so the action has started to show.
    let minimumWaitInSeconds: Double
    /// Nothing may move for this long.
    let quietPeriodInSeconds: Double
    /// Go on after this however busy the screen is (a video, a spinner).
    let maximumWaitInSeconds: Double

    /// How often the screen is sampled. A tiny capture takes a few ms.
    static let sampleIntervalInSeconds: Double = 0.04
}

/// One wait's decisions, fed a sample at a time. Pure, so it is tested
/// without a screen.
nonisolated struct ScreenSettleProgress: Sendable {

    enum Decision: Equatable, Sendable {
        case keepWaiting
        /// Nothing moved for the quiet period.
        case settled
        /// The cap was reached while the screen was still moving.
        case reachedTheLimit
    }

    let timing: ScreenSettleTiming
    private(set) var secondsOfLastChange: Double = 0
    private(set) var sampleCount: Int = 0
    private(set) var changedSampleCount: Int = 0

    init(timing: ScreenSettleTiming) {
        self.timing = timing
    }

    /// `secondsSinceAction` is when this sample was taken. `didScreenChange`
    /// says whether this sample differs from the one before it (or the app
    /// reported an Accessibility change since).
    mutating func addSample(secondsSinceAction: Double, didScreenChange: Bool) -> Decision {
        sampleCount += 1
        if didScreenChange {
            changedSampleCount += 1
            secondsOfLastChange = secondsSinceAction
        }
        if secondsSinceAction >= timing.maximumWaitInSeconds {
            return isQuiet(atSecondsSinceAction: secondsSinceAction) ? .settled : .reachedTheLimit
        }
        if secondsSinceAction >= timing.minimumWaitInSeconds && isQuiet(atSecondsSinceAction: secondsSinceAction) {
            return .settled
        }
        return .keepWaiting
    }

    private func isQuiet(atSecondsSinceAction secondsSinceAction: Double) -> Bool {
        secondsSinceAction - secondsOfLastChange >= timing.quietPeriodInSeconds
    }
}

// MARK: - Waiting For A Browser Page To Load

/// What the browser in front says about its page, read through
/// Accessibility (BrowserPageLoadReader in ScreenSettleWatcher.swift).
nonisolated enum BrowserPageLoadState: Equatable, Sendable {
    /// The page's loaded flag is set and its progress (if given) is full.
    case loaded
    /// Still loading; progress 0 to 1 when the browser reports it.
    case loading(progress: Double?)
    /// Not a browser, no page found, or the browser doesn't say.
    case unknown

    /// The page's `AXLoaded` flag and `AXLoadingProgress` value, either of
    /// which a browser may leave out.
    static func from(loadedFlag: Bool?, loadingProgress: Double?) -> BrowserPageLoadState {
        if loadedFlag == false {
            return .loading(progress: loadingProgress)
        }
        if let loadingProgress, loadingProgress < 0.999 {
            return .loading(progress: loadingProgress)
        }
        if loadedFlag == true || loadingProgress != nil {
            return .loaded
        }
        return .unknown
    }
}

/// One look at the browser's page during a wait.
nonisolated struct BrowserPageReading: Equatable, Sendable {
    let loadState: BrowserPageLoadState
    /// Elements inside the page, counted up to
    /// `BrowserPageLoadReader.maximumPageElementsCounted`; nil when the
    /// page wasn't counted (not a browser, no page).
    let pageElementCount: Int?
    /// Where the page area is on screen, so the settle watcher can check
    /// from its pixels that the page shows anything yet.
    var pageFrameInCoreGraphicsCoordinates: CGRect? = nil
}

/// Whether the page area of a screen sample is still blank: a new tab
/// whose address is still loading shows one flat color, holds still and
/// may not say it is loading. Any real page, even a mostly white one, has
/// some text, a logo or a box on it.
nonisolated enum BrowserPageBlankCheck {

    /// The page's own edges (scroll bars, a border) are left out.
    static let edgeInsetInPoints: CGFloat = 24
    /// Pixels this close to the most common brightness count as background.
    static let backgroundBrightnessTolerance = 8
    /// Share of the page that must be background to call it blank.
    static let blankBackgroundShare = 0.995

    /// `sample` is one brightness byte per pixel, `sampleWidth` pixels per
    /// row, covering `displayFrameInCoreGraphicsCoordinates`.
    static func isPageAreaBlank(
        sample: [UInt8],
        sampleWidth: Int,
        displayFrameInCoreGraphicsCoordinates: CGRect,
        pageFrameInCoreGraphicsCoordinates: CGRect
    ) -> Bool {
        guard sampleWidth > 0, displayFrameInCoreGraphicsCoordinates.width > 0 else { return false }
        let sampleHeight = sample.count / sampleWidth
        let insetPageFrame = pageFrameInCoreGraphicsCoordinates
            .insetBy(dx: edgeInsetInPoints, dy: edgeInsetInPoints)
            .intersection(displayFrameInCoreGraphicsCoordinates)
        guard !insetPageFrame.isNull, insetPageFrame.width > 0, insetPageFrame.height > 0 else { return false }
        let pixelsPerPoint = Double(sampleWidth) / displayFrameInCoreGraphicsCoordinates.width
        let firstColumn = max(0, Int(((insetPageFrame.minX - displayFrameInCoreGraphicsCoordinates.minX) * pixelsPerPoint).rounded(.down)))
        let lastColumn = min(sampleWidth, Int(((insetPageFrame.maxX - displayFrameInCoreGraphicsCoordinates.minX) * pixelsPerPoint).rounded(.up)))
        let firstRow = max(0, Int(((insetPageFrame.minY - displayFrameInCoreGraphicsCoordinates.minY) * pixelsPerPoint).rounded(.down)))
        let lastRow = min(sampleHeight, Int(((insetPageFrame.maxY - displayFrameInCoreGraphicsCoordinates.minY) * pixelsPerPoint).rounded(.up)))
        guard lastColumn > firstColumn, lastRow > firstRow else { return false }

        var brightnessHistogram = [Int](repeating: 0, count: 256)
        for row in firstRow..<lastRow {
            for column in firstColumn..<lastColumn {
                brightnessHistogram[Int(sample[row * sampleWidth + column])] += 1
            }
        }
        let pixelCount = (lastRow - firstRow) * (lastColumn - firstColumn)
        let mostCommonBrightness = brightnessHistogram.indices.max { brightnessHistogram[$0] < brightnessHistogram[$1] } ?? 0
        let backgroundRange = max(0, mostCommonBrightness - backgroundBrightnessTolerance)...min(255, mostCommonBrightness + backgroundBrightnessTolerance)
        let backgroundPixelCount = backgroundRange.reduce(0) { runningCount, brightness in runningCount + brightnessHistogram[brightness] }
        return Double(backgroundPixelCount) / Double(pixelCount) >= blankBackgroundShare
    }
}

/// How a wait watches the browser page's content (only what is on
/// screen is counted, so a page filling in below the fold, like comments
/// under a video, doesn't hold the wait).
nonisolated struct BrowserPageContentRule: Equatable, Sendable {
    /// Readings (0.25 s apart) the on-screen content must hold its size.
    let steadyReadingsNeeded: Int
    /// After this long, a page that says it is loaded no longer holds the
    /// wait just because its content still grows.
    let growthHoldsAtMostSeconds: Double
    /// The model's wait(): the page it saw wasn't ready, so the wait holds
    /// until the page changes at all, then settles as usual (up to the
    /// seconds the model gave).
    let waitsForPageToChangeFirst: Bool
}

/// Decides, with the browser's page, when a wait after an action ends.
/// Pure, so it is tested without a browser:
/// - a page that says it is loading holds a still screen, up to its cap;
/// - with a content rule, a page whose on-screen content is still growing
///   holds it too (web apps like YouTube fill in their results after the
///   page reports loaded, so the model saw an empty page and spent a turn
///   on wait()), until the rule's growth limit once loaded;
/// - with a content rule, a loaded page whose content stopped growing (or
///   passed the growth limit) ends the wait even while the screen still
///   moves, since a playing video never goes still;
/// - for the model's wait(), nothing ends until the page or screen changed.
nonisolated struct BrowserPageLoadWait: Sendable {

    let maximumWaitWhileLoadingInSeconds: Double
    let contentRule: BrowserPageContentRule?

    var watchesPageContentGrow: Bool { contentRule != nil }

    /// Page readings this far apart are compared for growth.
    static let secondsBetweenPageReadings: Double = 0.25
    /// A ready page ends a wait with a moving screen only after this long.
    static let readyPageEndsMovingScreenAfterSeconds: Double = 1.0
    /// Fewer on-screen elements than this is a page not shown yet: a
    /// window with no page area at all, or an empty one.
    static let fewestElementsOfAShownPage = 2

    /// Set once the page was seen loading or growing (for the log).
    private(set) var sawPageLoading = false
    /// Set once the page's content or the screen changed since the action
    /// (only matters for the model's wait()).
    private(set) var sawPageChange = false
    private var previousPageElementCount: Int?
    private var steadyReadingCount = 0

    init(
        maximumWaitWhileLoadingInSeconds: Double = ComputerActionSettleKind.maximumWaitWhileBrowserPageLoadsInSeconds,
        contentRule: BrowserPageContentRule?
    ) {
        self.maximumWaitWhileLoadingInSeconds = maximumWaitWhileLoadingInSeconds
        self.contentRule = contentRule
    }

    /// Whether the watcher should read the page now, given what the screen
    /// says and when the page was last read.
    func wantsPageReading(
        screenDecision: ScreenSettleProgress.Decision,
        secondsSinceAction: Double,
        secondsSinceLastPageReading: Double?
    ) -> Bool {
        if let secondsSinceLastPageReading, secondsSinceLastPageReading < Self.secondsBetweenPageReadings {
            return false
        }
        if screenDecision != .keepWaiting { return true }
        return watchesPageContentGrow && secondsSinceAction >= Self.readyPageEndsMovingScreenAfterSeconds
    }

    /// `screenDecision` is what the screen samples alone say;
    /// `didScreenChangeSinceAction` whether any sample moved since the action.
    mutating func decision(
        screenDecision: ScreenSettleProgress.Decision,
        pageReading: BrowserPageReading,
        secondsSinceAction: Double,
        didScreenChangeSinceAction: Bool = false,
        isPageAreaBlank: Bool = false
    ) -> ScreenSettleProgress.Decision {
        var isPageStillComing = false
        var isPageGrowing = false
        if case .loading = pageReading.loadState {
            isPageStillComing = true
            sawPageLoading = true
        }
        if didScreenChangeSinceAction {
            sawPageChange = true
        }
        if let contentRule, let pageElementCount = pageReading.pageElementCount {
            if let previousPageElementCount {
                // A few elements come and go (a clock, an ad); a twentieth
                // more is the page still filling in.
                let didPageGrow = pageElementCount > previousPageElementCount + max(5, previousPageElementCount / 20)
                if pageElementCount != previousPageElementCount {
                    sawPageChange = true
                }
                if didPageGrow {
                    steadyReadingCount = 0
                    sawPageLoading = true
                } else {
                    steadyReadingCount += 1
                }
            }
            previousPageElementCount = pageElementCount
            if steadyReadingCount < contentRule.steadyReadingsNeeded {
                let isPastGrowthLimit = pageReading.loadState == .loaded
                    && secondsSinceAction >= contentRule.growthHoldsAtMostSeconds
                if !isPastGrowthLimit {
                    isPageGrowing = true
                }
            }
        }
        if isPageGrowing {
            isPageStillComing = true
        }
        // A page area with nothing on it yet (a new tab still blank while
        // its address loads) holds still and may not say it is loading.
        let hasNoPageYet = pageReading.pageElementCount.map { $0 < Self.fewestElementsOfAShownPage } ?? false
        if contentRule != nil, hasNoPageYet || isPageAreaBlank {
            isPageStillComing = true
            sawPageLoading = true
        }

        // The model's wait(): the page it saw wasn't ready, so a page that
        // hasn't changed at all yet keeps the wait going (up to its cap).
        if let contentRule, contentRule.waitsForPageToChangeFirst,
           pageReading.pageElementCount != nil, !sawPageChange {
            if screenDecision == .reachedTheLimit { return .reachedTheLimit }
            return secondsSinceAction < contentRule.growthHoldsAtMostSeconds ? .keepWaiting : .settled
        }

        if isPageStillComing {
            if screenDecision == .keepWaiting { return .keepWaiting }
            return secondsSinceAction < maximumWaitWhileLoadingInSeconds ? .keepWaiting : .reachedTheLimit
        }

        if screenDecision == .keepWaiting {
            let isReadyPage = watchesPageContentGrow
                && pageReading.pageElementCount != nil
                && pageReading.loadState != .unknown
                && secondsSinceAction >= Self.readyPageEndsMovingScreenAfterSeconds
            return isReadyPage ? .settled : .keepWaiting
        }
        return screenDecision
    }
}

// MARK: - Comparing Two Screen Samples

nonisolated enum ScreenFingerprintComparison {

    /// Brightness steps a pixel must move to count as changed, so video
    /// compression noise and font smoothing don't.
    static let changedBrightnessThreshold = 12
    /// Share of pixels that must change to call the screen moving. On a
    /// 240 px wide sample that is about 170 pixels, so a blinking text
    /// caret (a few pixels) is still.
    static let movingFractionThreshold = 0.003

    /// Share of pixels (0 to 1) whose brightness moved by more than the
    /// threshold. Samples of different sizes count as fully changed.
    static func changedFraction(between earlierSample: [UInt8], and laterSample: [UInt8]) -> Double {
        guard earlierSample.count == laterSample.count, !earlierSample.isEmpty else { return 1 }
        var changedPixelCount = 0
        for pixelIndex in earlierSample.indices {
            let brightnessDifference = abs(Int(earlierSample[pixelIndex]) - Int(laterSample[pixelIndex]))
            if brightnessDifference > changedBrightnessThreshold {
                changedPixelCount += 1
            }
        }
        return Double(changedPixelCount) / Double(earlierSample.count)
    }

    static func isMoving(between earlierSample: [UInt8], and laterSample: [UInt8]) -> Bool {
        changedFraction(between: earlierSample, and: laterSample) > movingFractionThreshold
    }
}

// MARK: - Several Actions Per Look

/// Lets one model reply run several actions in a row, like Open Voice
/// Cursor (https://github.com/voice-cursor/open-voice-cursor, MIT): after
/// an action that changes the screen, the reply's next action still runs
/// when the spot it points at looks the same as when the model saw it.
/// Otherwise Clicky looks again and asks the model, as before. Pure, so it
/// is tested without a screen.
nonisolated enum ComputerActionChaining {

    /// How the next action of a reply is treated once the screen may have
    /// changed under it.
    enum NextActionCheck: Equatable, Sendable {
        /// Doesn't depend on what is on screen (speak, wait, open an
        /// address or app, finish, ask).
        case runWithoutCheck
        /// Points at a control or a spot: run it only if that spot still
        /// looks as it did.
        case checkItsSpot
        /// Depends on the whole screen in a way a spot can't vouch for
        /// (a key press, typing into whatever has focus, look()).
        case lookAgainFirst
    }

    /// Whether a reply may go on after this action changed the screen.
    /// Opening an app or page brings a screen the model hasn't seen at all.
    static func replyMayGoOn(after previousAction: ComputerAction) -> Bool {
        switch previousAction {
        case .click, .press, .scroll:
            return true
        case .openApp, .openURL, .look, .say, .type, .wait, .ask, .done:
            return false
        }
    }

    static func check(forNextAction nextAction: ComputerAction) -> NextActionCheck {
        switch nextAction {
        case .say, .wait, .done, .ask, .openApp, .openURL:
            return .runWithoutCheck
        case .click:
            return .checkItsSpot
        case .type(let target, _):
            return target == nil ? .lookAgainFirst : .checkItsSpot
        case .scroll(let target, _):
            return target == nil ? .lookAgainFirst : .checkItsSpot
        case .press, .look:
            return .lookAgainFirst
        }
    }
}

/// The check before acting on an older look: a small patch around the
/// target, as the model saw it and as it is now (Open Voice Cursor checks
/// a 72 x 32 patch and gives up at 8% changed).
nonisolated enum ComputerActionSpotCheck {

    static let patchWidthInPoints: Double = 72
    static let patchHeightInPoints: Double = 32
    /// Brightness steps a pixel must move to count as changed; two
    /// captures of the same pixels differ by a few steps (scaling).
    static let changedBrightnessThreshold = 24
    /// More than this share of the patch changed: the spot is not the
    /// same any more.
    static let maximumChangedFraction = 0.08

    /// The patch around a point, in display points with a top-left origin,
    /// moved inside the display.
    static func patchRect(aroundDisplayPoint displayPoint: CGPoint, displayWidthInPoints: Double, displayHeightInPoints: Double) -> CGRect {
        let patchWidth = min(patchWidthInPoints, displayWidthInPoints)
        let patchHeight = min(patchHeightInPoints, displayHeightInPoints)
        let originX = min(max(0, displayPoint.x - patchWidth / 2), displayWidthInPoints - patchWidth)
        let originY = min(max(0, displayPoint.y - patchHeight / 2), displayHeightInPoints - patchHeight)
        return CGRect(x: originX, y: originY, width: patchWidth, height: patchHeight)
    }

    /// Share of pixels (0 to 1) that moved by more than the threshold.
    /// Patches of different sizes count as fully changed.
    static func changedFraction(between patchTheModelSaw: [UInt8], and patchNow: [UInt8]) -> Double {
        guard patchTheModelSaw.count == patchNow.count, !patchTheModelSaw.isEmpty else { return 1 }
        var changedPixelCount = 0
        for pixelIndex in patchTheModelSaw.indices {
            if abs(Int(patchTheModelSaw[pixelIndex]) - Int(patchNow[pixelIndex])) > changedBrightnessThreshold {
                changedPixelCount += 1
            }
        }
        return Double(changedPixelCount) / Double(patchTheModelSaw.count)
    }

    static func spotLooksTheSame(changedFraction: Double) -> Bool {
        changedFraction <= maximumChangedFraction
    }
}

// MARK: - Cursor Flight

nonisolated enum CursorFlightTiming {

    /// The overlay's usual flight (pointing at answers, Watch pace):
    /// scales with distance, 0.6 to 1.4 s.
    static func normalFlightDurationInSeconds(distanceInPoints: Double) -> Double {
        min(max(distanceInPoints / 800.0, 0.6), 1.4)
    }

    /// Fast pace: still a visible hop so the user sees where Clicky is
    /// about to click, 0.12 to 0.25 s.
    static func fastFlightDurationInSeconds(distanceInPoints: Double) -> Double {
        min(max(distanceInPoints / 3000.0, 0.12), 0.25)
    }

    /// Watch pace keeps the old 0.75 s wait before acting.
    static let watchPaceWaitBeforeActingInSeconds: Double = 0.75
}

// MARK: - Timing Log

/// Per-turn and per-run timing of a Do it for me run, in ms since the run
/// started. Printed as `⏱️ Do it …` lines.
nonisolated struct ComputerActionTimingLog: Sendable {

    /// One action Clicky performed, with where its time went.
    struct PerformedAction: Equatable, Sendable {
        let actionName: String
        let flightMilliseconds: Int
        let actingMilliseconds: Int
        let settleMilliseconds: Int
        let settleNote: String
        /// When the action itself happened (after the flight), in ms
        /// since the run started. Gaps between these are "time per action",
        /// like the Speed Grid's time between hits.
        let actedAtMillisecondsSinceRunStart: Int
    }

    /// One model turn: look, ask, act.
    struct Turn: Equatable, Sendable {
        let turnNumber: Int
        var readWindowMilliseconds: Int = 0
        var captureMilliseconds: Int = 0
        var firstActionLineMilliseconds: Int?
        var performedActions: [PerformedAction] = []
        /// The pace this turn's actions really used. The pill's pace
        /// button can switch it while the model is still answering, so it
        /// is taken again when each action is noted, not only at the start.
        var paceUsed: ComputerActionPace = .fast
        /// How the model request went out (phase 2), e.g. "WebSocket,
        /// builds on the last reply, outline changes (4 lines)".
        var modelRequestNote: String?
    }

    /// The run's current pace; `ComputerActionRun.pace` keeps it in step
    /// when the user switches pace mid-run.
    var pace: ComputerActionPace
    private(set) var turns: [Turn] = []

    init(pace: ComputerActionPace) {
        self.pace = pace
    }

    mutating func startTurn(turnNumber: Int) {
        var startedTurn = Turn(turnNumber: turnNumber)
        startedTurn.paceUsed = pace
        turns.append(startedTurn)
    }

    mutating func noteLooking(readWindowMilliseconds: Int, captureMilliseconds: Int) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].readWindowMilliseconds = readWindowMilliseconds
        turns[turns.count - 1].captureMilliseconds = captureMilliseconds
    }

    mutating func noteFirstActionLine(millisecondsAfterRequest: Int) {
        guard !turns.isEmpty, turns[turns.count - 1].firstActionLineMilliseconds == nil else { return }
        turns[turns.count - 1].firstActionLineMilliseconds = millisecondsAfterRequest
    }

    mutating func noteModelRequest(_ modelRequestNote: String) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].modelRequestNote = modelRequestNote
    }

    mutating func notePerformedAction(_ performedAction: PerformedAction) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].performedActions.append(performedAction)
        turns[turns.count - 1].paceUsed = pace
    }

    var allPerformedActions: [PerformedAction] {
        turns.flatMap(\.performedActions)
    }

    /// Gaps between consecutive actions, in ms.
    var gapsBetweenActionsInMilliseconds: [Int] {
        let actedMoments = allPerformedActions.map(\.actedAtMillisecondsSinceRunStart)
        guard actedMoments.count >= 2 else { return [] }
        return zip(actedMoments.dropFirst(), actedMoments).map { laterMoment, earlierMoment in
            laterMoment - earlierMoment
        }
    }

    /// The middle value (the mean of the two middle ones for an even count).
    static func median(of values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        let sortedValues = values.sorted()
        let middleIndex = sortedValues.count / 2
        if sortedValues.count % 2 == 1 {
            return sortedValues[middleIndex]
        }
        return (sortedValues[middleIndex - 1] + sortedValues[middleIndex]) / 2
    }

    /// `⏱️ Do it turn 2 (fast): read 240, capture 380, first action line 1350; click "Search" flight 180 act 30 settle 210 (settled)`
    func summaryLine(forTurnNumber turnNumber: Int) -> String? {
        guard let turn = turns.last(where: { $0.turnNumber == turnNumber }) else { return nil }
        var lineParts = [
            "read \(turn.readWindowMilliseconds)",
            "capture \(turn.captureMilliseconds)",
        ]
        if let firstActionLineMilliseconds = turn.firstActionLineMilliseconds {
            lineParts.append("first action line \(firstActionLineMilliseconds)")
        } else {
            lineParts.append("no action line")
        }
        if let modelRequestNote = turn.modelRequestNote {
            lineParts.append("sent \(modelRequestNote)")
        }
        var line = "⏱️ Do it turn \(turn.turnNumber) (\(turn.paceUsed.nameForLogs)): " + lineParts.joined(separator: ", ")
        for performedAction in turn.performedActions {
            line += "; \(performedAction.actionName) flight \(performedAction.flightMilliseconds) act \(performedAction.actingMilliseconds) settle \(performedAction.settleMilliseconds) (\(performedAction.settleNote))"
        }
        return line
    }

    /// "fast", "watch", or "fast and watch" when the pace was switched
    /// during the run (its numbers then mix both paces).
    var paceNameForRunSummary: String {
        let pacesUsed = Set(turns.map(\.paceUsed))
        if pacesUsed.count > 1 {
            return "\(ComputerActionPace.fast.nameForLogs) and \(ComputerActionPace.watch.nameForLogs)"
        }
        return (pacesUsed.first ?? pace).nameForLogs
    }

    /// `⏱️ Do it run (fast): 14.2 s, 4 model turns, 6 actions, median 1820 ms between actions, first action at 3100 ms`
    func runSummaryLine(totalMilliseconds: Int) -> String {
        let performedActions = allPerformedActions
        var line = "⏱️ Do it run (\(paceNameForRunSummary)): \(String(format: "%.1f", Double(totalMilliseconds) / 1000)) s, \(turns.count) model turn\(turns.count == 1 ? "" : "s"), \(performedActions.count) action\(performedActions.count == 1 ? "" : "s")"
        if let medianGap = Self.median(of: gapsBetweenActionsInMilliseconds) {
            line += ", median \(medianGap) ms between actions"
        }
        if let firstAction = performedActions.first {
            line += ", first action at \(firstAction.actedAtMillisecondsSinceRunStart) ms"
        }
        let totalSettleMilliseconds = performedActions.reduce(0) { $0 + $1.settleMilliseconds }
        let totalFlightMilliseconds = performedActions.reduce(0) { $0 + $1.flightMilliseconds }
        line += ", flights \(totalFlightMilliseconds) ms, waits \(totalSettleMilliseconds) ms"
        return line
    }
}
