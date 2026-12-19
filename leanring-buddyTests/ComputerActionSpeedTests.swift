//
//  ComputerActionSpeedTests.swift
//  leanring-buddyTests
//
//  Clicky Drive phases 0 and 1: when a settle wait ends, how two screen
//  samples are compared, how long cursor flights take, the saved pace,
//  and the ⏱️ timing lines. No screen is sampled and nothing is clicked.
//

import Foundation
import CoreGraphics
import Testing
@testable import leanring_buddy

struct ComputerActionSpeedTests {

    // MARK: Settling

    @Test func stillScreenSettlesAfterTheQuietPeriod() {
        var settleProgress = ScreenSettleProgress(timing: ComputerActionSettleKind.click.timing)
        #expect(settleProgress.addSample(secondsSinceAction: 0.04, didScreenChange: false) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.08, didScreenChange: false) == .keepWaiting)
        // 0.12 s of stillness since the click.
        #expect(settleProgress.addSample(secondsSinceAction: 0.12, didScreenChange: false) == .settled)
    }

    @Test func movingScreenRestartsTheQuietPeriod() {
        var settleProgress = ScreenSettleProgress(timing: ComputerActionSettleKind.click.timing)
        #expect(settleProgress.addSample(secondsSinceAction: 0.04, didScreenChange: true) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.20, didScreenChange: true) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.28, didScreenChange: false) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.32, didScreenChange: false) == .settled)
        #expect(settleProgress.changedSampleCount == 2)
    }

    @Test func busyScreenStopsAtTheLimit() {
        var settleProgress = ScreenSettleProgress(timing: ComputerActionSettleKind.scroll.timing)
        var lastDecision = ScreenSettleProgress.Decision.keepWaiting
        var sampleTime = 0.0
        while lastDecision == .keepWaiting {
            sampleTime += 0.04
            lastDecision = settleProgress.addSample(secondsSinceAction: sampleTime, didScreenChange: true)
        }
        #expect(lastDecision == .reachedTheLimit)
        #expect(sampleTime >= 0.7 && sampleTime < 0.75)
    }

    @Test func minimumWaitHoldsEvenWhenStill() {
        var settleProgress = ScreenSettleProgress(timing: ComputerActionSettleKind.openPage.timing)
        #expect(settleProgress.addSample(secondsSinceAction: 0.32, didScreenChange: false) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.4, didScreenChange: false) == .settled)
    }

    @Test func everyKindIsCappedAtItsOldFixedWait() {
        let settleKinds: [ComputerActionSettleKind] = [.click, .keyPress, .scroll, .focusField, .afterTyping, .openPage, .openLink, .modelRequestedWait(seconds: 2)]
        for settleKind in settleKinds {
            #expect(settleKind.timing.maximumWaitInSeconds <= settleKind.oldFixedWaitInSeconds)
            #expect(settleKind.timing.minimumWaitInSeconds <= settleKind.timing.maximumWaitInSeconds)
        }
        // Opening an app may wait longer than the old 1.5 s, but only while
        // its window is still flying in.
        #expect(ComputerActionSettleKind.openApp.timing.maximumWaitInSeconds == 2.5)
    }

    @Test func linkClicksWaitThroughAShortNetworkPause() {
        var settleProgress = ScreenSettleProgress(timing: ComputerActionSettleKind.openLink.timing)
        #expect(settleProgress.addSample(secondsSinceAction: 0.04, didScreenChange: true) == .keepWaiting)
        // 0.2 s of stillness would end a plain click's wait, not a link's.
        #expect(settleProgress.addSample(secondsSinceAction: 0.24, didScreenChange: false) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.32, didScreenChange: false) == .keepWaiting)
        #expect(settleProgress.addSample(secondsSinceAction: 0.40, didScreenChange: false) == .settled)
    }

    @Test func pageLoadStateComesFromTheLoadedFlagAndProgress() {
        #expect(BrowserPageLoadState.from(loadedFlag: true, loadingProgress: 1) == .loaded)
        #expect(BrowserPageLoadState.from(loadedFlag: true, loadingProgress: nil) == .loaded)
        #expect(BrowserPageLoadState.from(loadedFlag: nil, loadingProgress: 1) == .loaded)
        #expect(BrowserPageLoadState.from(loadedFlag: false, loadingProgress: 0.4) == .loading(progress: 0.4))
        #expect(BrowserPageLoadState.from(loadedFlag: nil, loadingProgress: 0.5) == .loading(progress: 0.5))
        #expect(BrowserPageLoadState.from(loadedFlag: true, loadingProgress: 0.7) == .loading(progress: 0.7))
        #expect(BrowserPageLoadState.from(loadedFlag: nil, loadingProgress: nil) == .unknown)
    }

    @Test func aLoadingPageHoldsAStillScreenUntilItLoads() {
        var pageLoadWait = BrowserPageLoadWait(maximumWaitWhileLoadingInSeconds: 6, contentRule: nil)
        let loading = BrowserPageReading(loadState: .loading(progress: 0.5), pageElementCount: nil)
        let loaded = BrowserPageReading(loadState: .loaded, pageElementCount: nil)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loading, secondsSinceAction: 0.5) == .keepWaiting)
        // Past the screen's own cap, still held while loading.
        #expect(pageLoadWait.decision(screenDecision: .reachedTheLimit, pageReading: loading, secondsSinceAction: 3) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded, secondsSinceAction: 3.2) == .settled)
        #expect(pageLoadWait.sawPageLoading)
    }

    @Test func aPageThatNeverLoadsStopsAtItsOwnCap() {
        var pageLoadWait = BrowserPageLoadWait(maximumWaitWhileLoadingInSeconds: 6, contentRule: nil)
        let loading = BrowserPageReading(loadState: .loading(progress: 0.9), pageElementCount: nil)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loading, secondsSinceAction: 6.0) == .reachedTheLimit)
    }

    @Test func unknownPagesAndNonBrowsersGoOnAsTheScreenSays() {
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        let unknown = BrowserPageReading(loadState: .unknown, pageElementCount: nil)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: unknown, secondsSinceAction: 0.2) == .settled)
        #expect(pageLoadWait.decision(screenDecision: .reachedTheLimit, pageReading: unknown, secondsSinceAction: 1.0) == .reachedTheLimit)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: unknown, secondsSinceAction: 1.5) == .keepWaiting)
        #expect(pageLoadWait.sawPageLoading == false)
    }

    @Test func anOpenedPageWaitsUntilItsContentStopsGrowing() {
        // YouTube's results: the page says loaded with 146 elements, then
        // fills in to 1,800.
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        func loaded(_ pageElementCount: Int) -> BrowserPageReading {
            BrowserPageReading(loadState: .loaded, pageElementCount: pageElementCount)
        }
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(146), secondsSinceAction: 0.5) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(146), secondsSinceAction: 0.75) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(1_800), secondsSinceAction: 1.0) == .keepWaiting)
        #expect(pageLoadWait.sawPageLoading)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(1_805), secondsSinceAction: 1.25) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(1_812), secondsSinceAction: 1.5) == .settled)
    }

    @Test func aReadyPageEndsTheWaitWhileAVideoKeepsTheScreenMoving() {
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        let videoPage = BrowserPageReading(loadState: .loaded, pageElementCount: 700)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: videoPage, secondsSinceAction: 1.0) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: videoPage, secondsSinceAction: 1.25) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: videoPage, secondsSinceAction: 1.5) == .settled)
    }

    @Test func pageReadingsAreSpacedOutAndOnlyWhenUseful() {
        let pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        #expect(pageLoadWait.wantsPageReading(screenDecision: .settled, secondsSinceAction: 0.3, secondsSinceLastPageReading: nil))
        #expect(!pageLoadWait.wantsPageReading(screenDecision: .settled, secondsSinceAction: 0.4, secondsSinceLastPageReading: 0.1))
        // A moving screen is only checked once a ready page could end it.
        #expect(!pageLoadWait.wantsPageReading(screenDecision: .keepWaiting, secondsSinceAction: 0.6, secondsSinceLastPageReading: nil))
        #expect(pageLoadWait.wantsPageReading(screenDecision: .keepWaiting, secondsSinceAction: 1.1, secondsSinceLastPageReading: 0.3))
        let plainClickWait = BrowserPageLoadWait(contentRule: nil)
        #expect(!plainClickWait.wantsPageReading(screenDecision: .keepWaiting, secondsSinceAction: 1.1, secondsSinceLastPageReading: nil))
    }

    @Test func onlyActionsThatCanLoadAPageWaitForIt() {
        #expect(ComputerActionSettleKind.openPage.waitsForBrowserPageToLoad)
        #expect(ComputerActionSettleKind.openLink.waitsForBrowserPageToLoad)
        #expect(ComputerActionSettleKind.click.waitsForBrowserPageToLoad)
        #expect(ComputerActionSettleKind.keyPress.waitsForBrowserPageToLoad)
        #expect(!ComputerActionSettleKind.scroll.waitsForBrowserPageToLoad)
        #expect(!ComputerActionSettleKind.afterTyping.waitsForBrowserPageToLoad)
        #expect(ComputerActionSettleKind.modelRequestedWait(seconds: 2).waitsForBrowserPageToLoad)
        #expect(ComputerActionSettleKind.openPage.watchesBrowserPageContentGrow)
        #expect(ComputerActionSettleKind.openLink.watchesBrowserPageContentGrow)
        #expect(!ComputerActionSettleKind.click.watchesBrowserPageContentGrow)
    }

    @Test func anOpenedPageMustHoldStillForAFullSecond() {
        // YouTube's results page sat at 150 elements for half a second on a
        // network wait, so two steady readings let the model see it empty.
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openPage.browserPageContentRule)
        let emptyResultsPage = BrowserPageReading(loadState: .loaded, pageElementCount: 150)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: emptyResultsPage, secondsSinceAction: 0.5) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: emptyResultsPage, secondsSinceAction: 0.75) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: emptyResultsPage, secondsSinceAction: 1.0) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: emptyResultsPage, secondsSinceAction: 1.25) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: emptyResultsPage, secondsSinceAction: 1.5) == .settled)
    }

    @Test func aVideoPageStillGrowingStopsHoldingTheWaitAfterALinkClick() {
        // Comments kept loading under a playing video, so the wait ran to
        // its limit (about 4 s).
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        func loaded(_ pageElementCount: Int) -> BrowserPageReading {
            BrowserPageReading(loadState: .loaded, pageElementCount: pageElementCount)
        }
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: loaded(1_000), secondsSinceAction: 1.0) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: loaded(1_300), secondsSinceAction: 1.25) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .keepWaiting, pageReading: loaded(1_600), secondsSinceAction: 1.5) == .settled)
        // A page still loading keeps holding past the growth limit.
        var loadingPageWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openLink.browserPageContentRule)
        let loadingPage = BrowserPageReading(loadState: .loading(progress: 0.6), pageElementCount: 900)
        #expect(loadingPageWait.decision(screenDecision: .settled, pageReading: loadingPage, secondsSinceAction: 2.0) == .keepWaiting)
    }

    @Test func theModelsWaitHoldsUntilThePageChangesThenSettles() {
        var pageLoadWait = BrowserPageLoadWait(
            maximumWaitWhileLoadingInSeconds: ComputerActionSettleKind.modelRequestedWait(seconds: 2).maximumWaitWhileBrowserPageLoadsInSeconds,
            contentRule: ComputerActionSettleKind.modelRequestedWait(seconds: 2).browserPageContentRule
        )
        func loaded(_ pageElementCount: Int) -> BrowserPageReading {
            BrowserPageReading(loadState: .loaded, pageElementCount: pageElementCount)
        }
        // Still and unchanged: the old wait ended here at 0.6 s and the
        // model saw the same empty page again.
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(150), secondsSinceAction: 0.6) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(150), secondsSinceAction: 0.85) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(900), secondsSinceAction: 1.1, didScreenChangeSinceAction: true) == .keepWaiting)
        #expect(pageLoadWait.sawPageChange)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(905), secondsSinceAction: 1.35, didScreenChangeSinceAction: true) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: loaded(905), secondsSinceAction: 1.6, didScreenChangeSinceAction: true) == .settled)

        // Nothing ever changes: it ends at what the model asked for.
        var unchangedPageWait = BrowserPageLoadWait(
            maximumWaitWhileLoadingInSeconds: 2,
            contentRule: ComputerActionSettleKind.modelRequestedWait(seconds: 2).browserPageContentRule
        )
        #expect(unchangedPageWait.decision(screenDecision: .settled, pageReading: loaded(150), secondsSinceAction: 1.0) == .keepWaiting)
        #expect(unchangedPageWait.decision(screenDecision: .settled, pageReading: loaded(150), secondsSinceAction: 2.0) == .settled)

        // Outside a browser, the screen decides as before.
        var otherAppWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.modelRequestedWait(seconds: 2).browserPageContentRule)
        let notABrowser = BrowserPageReading(loadState: .unknown, pageElementCount: nil)
        #expect(otherAppWait.decision(screenDecision: .settled, pageReading: notABrowser, secondsSinceAction: 0.6) == .settled)
    }

    @Test func aBlankNewTabHoldsTheWaitUntilThePageShows() {
        // After open_url, Brave showed a flat gray tab still loading its
        // address and the model spent a turn on wait(2).
        var pageLoadWait = BrowserPageLoadWait(contentRule: ComputerActionSettleKind.openPage.browserPageContentRule)
        let pageWithNothingYet = BrowserPageReading(loadState: .loaded, pageElementCount: 1)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: pageWithNothingYet, secondsSinceAction: 2.0) == .keepWaiting)
        #expect(pageLoadWait.sawPageLoading)
        let blankLookingPage = BrowserPageReading(loadState: .loaded, pageElementCount: 150)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: blankLookingPage, secondsSinceAction: 2.5, isPageAreaBlank: true) == .keepWaiting)
        #expect(pageLoadWait.decision(screenDecision: .settled, pageReading: blankLookingPage, secondsSinceAction: 6.5, isPageAreaBlank: true) == .reachedTheLimit)
    }

    @Test func aFlatPageAreaIsBlankButAnyContentIsNot() {
        let displayFrame = CGRect(x: 0, y: 0, width: 240, height: 100)
        let pageFrame = CGRect(x: 0, y: 20, width: 240, height: 80)
        var flatSample = [UInt8](repeating: 50, count: 240 * 100)
        for column in 0..<240 { flatSample[column] = 200 }
        #expect(BrowserPageBlankCheck.isPageAreaBlank(sample: flatSample, sampleWidth: 240, displayFrameInCoreGraphicsCoordinates: displayFrame, pageFrameInCoreGraphicsCoordinates: pageFrame))

        var sampleWithALogo = flatSample
        for row in 50..<56 {
            for column in 100..<130 { sampleWithALogo[row * 240 + column] = 230 }
        }
        #expect(!BrowserPageBlankCheck.isPageAreaBlank(sample: sampleWithALogo, sampleWidth: 240, displayFrameInCoreGraphicsCoordinates: displayFrame, pageFrameInCoreGraphicsCoordinates: pageFrame))
    }

    @Test func modelRequestedWaitNeverGoesPastWhatTheModelAsked() {
        #expect(ComputerActionSettleKind.modelRequestedWait(seconds: 2).maximumWaitWhileBrowserPageLoadsInSeconds == 2)
        #expect(ComputerActionSettleKind.openPage.maximumWaitWhileBrowserPageLoadsInSeconds == 6)
        let shortWait = ComputerActionSettleKind.modelRequestedWait(seconds: 0.2).timing
        #expect(shortWait.maximumWaitInSeconds == 0.2)
        #expect(shortWait.minimumWaitInSeconds == 0.2)
        let negativeWait = ComputerActionSettleKind.modelRequestedWait(seconds: -1).timing
        #expect(negativeWait.maximumWaitInSeconds == 0)
    }

    // MARK: Several actions per look

    @Test func onlyClicksKeysAndScrollsLetAReplyGoOn() {
        #expect(ComputerActionChaining.replyMayGoOn(after: .click(target: .element(number: 3), clickCount: 1)))
        #expect(ComputerActionChaining.replyMayGoOn(after: .press(keyCombination: "space")))
        #expect(ComputerActionChaining.replyMayGoOn(after: .scroll(target: nil, direction: .down)))
        // A new page or app is a screen the model hasn't seen at all.
        #expect(!ComputerActionChaining.replyMayGoOn(after: .openURL(address: "https://www.youtube.com")))
        #expect(!ComputerActionChaining.replyMayGoOn(after: .openApp(applicationName: "Notes")))
        #expect(!ComputerActionChaining.replyMayGoOn(after: .look))
    }

    @Test func theNextActionIsCheckedByWhatItPointsAt() {
        #expect(ComputerActionChaining.check(forNextAction: .click(target: .element(number: 9), clickCount: 1)) == .checkItsSpot)
        #expect(ComputerActionChaining.check(forNextAction: .click(target: .screenshotPoint(x: 10, y: 20), clickCount: 2)) == .checkItsSpot)
        #expect(ComputerActionChaining.check(forNextAction: .type(target: .element(number: 4), text: "hi")) == .checkItsSpot)
        #expect(ComputerActionChaining.check(forNextAction: .type(target: nil, text: "hi")) == .lookAgainFirst)
        #expect(ComputerActionChaining.check(forNextAction: .press(keyCombination: "return")) == .lookAgainFirst)
        #expect(ComputerActionChaining.check(forNextAction: .scroll(target: nil, direction: .down)) == .lookAgainFirst)
        #expect(ComputerActionChaining.check(forNextAction: .done(summary: "playing")) == .runWithoutCheck)
        #expect(ComputerActionChaining.check(forNextAction: .wait(seconds: 1)) == .runWithoutCheck)
        #expect(ComputerActionChaining.check(forNextAction: .look) == .lookAgainFirst)
    }

    @Test func thePatchSitsAroundThePointInsideTheDisplay() {
        let middlePatch = ComputerActionSpotCheck.patchRect(aroundDisplayPoint: CGPoint(x: 500, y: 300), displayWidthInPoints: 1470, displayHeightInPoints: 956)
        #expect(middlePatch == CGRect(x: 464, y: 284, width: 72, height: 32))
        let cornerPatch = ComputerActionSpotCheck.patchRect(aroundDisplayPoint: CGPoint(x: 5, y: 950), displayWidthInPoints: 1470, displayHeightInPoints: 956)
        #expect(cornerPatch == CGRect(x: 0, y: 924, width: 72, height: 32))
    }

    @Test func aSpotGivesUpPast8PercentChanged() {
        let patchTheModelSaw = [UInt8](repeating: 200, count: 72 * 32)
        var nearlySamePatch = patchTheModelSaw.map { $0 &- 10 }
        for pixelIndex in 0..<100 { nearlySamePatch[pixelIndex] = 30 }
        let nearlySameFraction = ComputerActionSpotCheck.changedFraction(between: patchTheModelSaw, and: nearlySamePatch)
        #expect(ComputerActionSpotCheck.spotLooksTheSame(changedFraction: nearlySameFraction))

        var coveredPatch = patchTheModelSaw
        for pixelIndex in 0..<400 { coveredPatch[pixelIndex] = 30 }
        let coveredFraction = ComputerActionSpotCheck.changedFraction(between: patchTheModelSaw, and: coveredPatch)
        #expect(!ComputerActionSpotCheck.spotLooksTheSame(changedFraction: coveredFraction))
        #expect(ComputerActionSpotCheck.changedFraction(between: [1, 2], and: [1]) == 1)
    }

    // MARK: Comparing samples

    @Test func smallChangesDoNotCountAsMoving() {
        let earlierSample = [UInt8](repeating: 200, count: 10_000)
        var caretBlinkSample = earlierSample
        // A blinking caret: a few pixels.
        for pixelIndex in 0..<20 { caretBlinkSample[pixelIndex] = 20 }
        #expect(!ScreenFingerprintComparison.isMoving(between: earlierSample, and: caretBlinkSample))

        // Compression noise: every pixel off by a little.
        let noisySample = earlierSample.map { $0 &+ 5 }
        #expect(ScreenFingerprintComparison.changedFraction(between: earlierSample, and: noisySample) == 0)
    }

    @Test func aMenuOpeningCountsAsMoving() {
        let earlierSample = [UInt8](repeating: 230, count: 10_000)
        var menuSample = earlierSample
        for pixelIndex in 0..<400 { menuSample[pixelIndex] = 40 }
        #expect(ScreenFingerprintComparison.isMoving(between: earlierSample, and: menuSample))
        #expect(abs(ScreenFingerprintComparison.changedFraction(between: earlierSample, and: menuSample) - 0.04) < 0.0001)
    }

    @Test func samplesOfDifferentSizesCountAsFullyChanged() {
        #expect(ScreenFingerprintComparison.changedFraction(between: [1, 2, 3], and: [1, 2]) == 1)
        #expect(ScreenFingerprintComparison.changedFraction(between: [], and: []) == 1)
    }

    // MARK: Cursor flight

    @Test func fastFlightsAreShortHops() {
        #expect(CursorFlightTiming.fastFlightDurationInSeconds(distanceInPoints: 0) == 0.12)
        #expect(CursorFlightTiming.fastFlightDurationInSeconds(distanceInPoints: 600) == 0.2)
        #expect(CursorFlightTiming.fastFlightDurationInSeconds(distanceInPoints: 5000) == 0.25)
    }

    @Test func normalFlightsStayAsBefore() {
        #expect(CursorFlightTiming.normalFlightDurationInSeconds(distanceInPoints: 100) == 0.6)
        #expect(CursorFlightTiming.normalFlightDurationInSeconds(distanceInPoints: 800) == 1.0)
        #expect(CursorFlightTiming.normalFlightDurationInSeconds(distanceInPoints: 3000) == 1.4)
    }

    // MARK: Pace

    @Test func paceDefaultsToFastAndRemembersWatch() throws {
        let testDefaults = try #require(UserDefaults(suiteName: "ComputerActionSpeedTests-\(UUID().uuidString)"))
        #expect(ComputerActionPace.savedPace(in: testDefaults) == .fast)
        testDefaults.set("watch", forKey: ComputerActionPace.userDefaultsKey)
        #expect(ComputerActionPace.savedPace(in: testDefaults) == .watch)
        testDefaults.set("something else", forKey: ComputerActionPace.userDefaultsKey)
        #expect(ComputerActionPace.savedPace(in: testDefaults) == .fast)
        #expect(ComputerActionPace.fast.switchButtonTitle == "Slow down")
        #expect(ComputerActionPace.watch.switchButtonTitle == "Speed up")
    }

    // MARK: Timing log

    @Test func timingLogMeasuresGapsBetweenActions() {
        var timingLog = ComputerActionTimingLog(pace: .fast)
        timingLog.startTurn(turnNumber: 1)
        timingLog.noteLooking(readWindowMilliseconds: 240, captureMilliseconds: 380)
        timingLog.noteFirstActionLine(millisecondsAfterRequest: 1350)
        timingLog.noteFirstActionLine(millisecondsAfterRequest: 9999)
        timingLog.notePerformedAction(.init(actionName: "click \u{201C}Search\u{201D}", flightMilliseconds: 180, actingMilliseconds: 30, settleMilliseconds: 210, settleNote: "settled", actedAtMillisecondsSinceRunStart: 2200))
        timingLog.startTurn(turnNumber: 2)
        timingLog.notePerformedAction(.init(actionName: "type 4 characters", flightMilliseconds: 150, actingMilliseconds: 40, settleMilliseconds: 120, settleNote: "settled", actedAtMillisecondsSinceRunStart: 4000))
        timingLog.notePerformedAction(.init(actionName: "press return", flightMilliseconds: 0, actingMilliseconds: 5, settleMilliseconds: 600, settleNote: "limit", actedAtMillisecondsSinceRunStart: 4400))

        #expect(timingLog.gapsBetweenActionsInMilliseconds == [1800, 400])
        #expect(ComputerActionTimingLog.median(of: [1800, 400]) == 1100)
        #expect(ComputerActionTimingLog.median(of: [5, 1, 3]) == 3)
        #expect(ComputerActionTimingLog.median(of: []) == nil)

        let firstTurnLine = timingLog.summaryLine(forTurnNumber: 1)
        #expect(firstTurnLine == "⏱️ Do it turn 1 (fast): read 240, capture 380, first action line 1350; click \u{201C}Search\u{201D} flight 180 act 30 settle 210 (settled)")
        #expect(timingLog.summaryLine(forTurnNumber: 2)?.contains("no action line") == true)
        #expect(timingLog.summaryLine(forTurnNumber: 3) == nil)

        let runLine = timingLog.runSummaryLine(totalMilliseconds: 5200)
        #expect(runLine == "⏱️ Do it run (fast): 5.2 s, 2 model turns, 3 actions, median 1100 ms between actions, first action at 2200 ms, flights 330 ms, waits 930 ms")
    }

    @Test func timingLogLabelsTurnsWithThePaceTheirActionsReallyUsed() {
        // Pace switched on the pill while turn 1's model reply was still
        // coming: that turn's click already ran in Watch.
        var timingLog = ComputerActionTimingLog(pace: .fast)
        timingLog.startTurn(turnNumber: 1)
        timingLog.pace = .watch
        timingLog.notePerformedAction(.init(actionName: "click", flightMilliseconds: 760, actingMilliseconds: 90, settleMilliseconds: 1005, settleNote: "fixed", actedAtMillisecondsSinceRunStart: 2500))
        timingLog.startTurn(turnNumber: 2)

        #expect(timingLog.summaryLine(forTurnNumber: 1)?.hasPrefix("⏱️ Do it turn 1 (watch)") == true)
        #expect(timingLog.summaryLine(forTurnNumber: 2)?.hasPrefix("⏱️ Do it turn 2 (watch)") == true)
        #expect(timingLog.runSummaryLine(totalMilliseconds: 3000).hasPrefix("⏱️ Do it run (watch):") == true)

        var switchedRunTimingLog = ComputerActionTimingLog(pace: .fast)
        switchedRunTimingLog.startTurn(turnNumber: 1)
        switchedRunTimingLog.pace = .watch
        switchedRunTimingLog.startTurn(turnNumber: 2)
        #expect(switchedRunTimingLog.runSummaryLine(totalMilliseconds: 0).hasPrefix("⏱️ Do it run (fast and watch):") == true)
    }

    @Test func timingLogIgnoresNotesBeforeTheFirstTurn() {
        var timingLog = ComputerActionTimingLog(pace: .watch)
        timingLog.noteLooking(readWindowMilliseconds: 1, captureMilliseconds: 1)
        timingLog.noteFirstActionLine(millisecondsAfterRequest: 1)
        #expect(timingLog.turns.isEmpty)
        #expect(timingLog.runSummaryLine(totalMilliseconds: 0) == "⏱️ Do it run (watch): 0.0 s, 0 model turns, 0 actions, flights 0 ms, waits 0 ms")
    }
}
