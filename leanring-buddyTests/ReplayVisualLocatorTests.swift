//
//  ReplayVisualLocatorTests.swift
//  leanring-buddyTests
//
//  Checks the app-independent replay rules: matching a recorded picture on
//  a screen (template matching on made-up pixels), matching a control's
//  name in read text, the after-step check, and scroll steps. No screen,
//  Vision or Accessibility.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct ReplayVisualLocatorTests {

    /// A noisy but repeatable picture, so every place looks different.
    private func makeNoisyPicture(width: Int, height: Int, seed: UInt64) -> GrayscalePixelBuffer {
        var generatorState = seed
        var pixels: [Float] = []
        pixels.reserveCapacity(width * height)
        for _ in 0..<(width * height) {
            generatorState = generatorState &* 6364136223846793005 &+ 1442695040888963407
            pixels.append(Float((generatorState >> 33) % 256))
        }
        return GrayscalePixelBuffer(width: width, height: height, pixels: pixels)
    }

    // MARK: Template matching

    @Test func aPatchIsFoundWhereItWasCut() {
        let screen = makeNoisyPicture(width: 120, height: 80, seed: 7)
        let patch = screen.cropped(to: CGRect(x: 53, y: 21, width: 20, height: 12))
        let matchResult = TemplateMatcher.bestMatch(of: patch, in: screen)
        #expect(matchResult?.x == 53)
        #expect(matchResult?.y == 21)
        #expect((matchResult?.score ?? 0) > 0.99)
        #expect((matchResult?.secondBestScore ?? 1) < 0.5)
    }

    @Test func brighterAndHigherContrastStillMatches() {
        let screen = makeNoisyPicture(width: 90, height: 60, seed: 11)
        let patch = screen.cropped(to: CGRect(x: 30, y: 30, width: 16, height: 10))
        let brighterPatch = GrayscalePixelBuffer(width: patch.width, height: patch.height, pixels: patch.pixels.map { $0 * 0.5 + 60 })
        let matchResult = TemplateMatcher.bestMatch(of: brighterPatch, in: screen)
        #expect(matchResult?.x == 30)
        #expect(matchResult?.y == 30)
    }

    @Test func aFlatPatchIsNeverMatched() {
        let screen = makeNoisyPicture(width: 60, height: 40, seed: 3)
        let flatPatch = GrayscalePixelBuffer(width: 10, height: 8, pixels: [Float](repeating: 200, count: 80))
        #expect(TemplateMatcher.bestMatch(of: flatPatch, in: screen) == nil)
    }

    @Test func aRepeatedIconHasAHighSecondBest() {
        var screenPixels = makeNoisyPicture(width: 100, height: 40, seed: 5).pixels
        let icon = makeNoisyPicture(width: 12, height: 10, seed: 99)
        for (iconOriginX, iconOriginY) in [(10, 10), (70, 20)] {
            for rowIndex in 0..<icon.height {
                for columnIndex in 0..<icon.width {
                    screenPixels[(iconOriginY + rowIndex) * 100 + iconOriginX + columnIndex] = icon.pixels[rowIndex * icon.width + columnIndex]
                }
            }
        }
        let screen = GrayscalePixelBuffer(width: 100, height: 40, pixels: screenPixels)
        let matchResult = TemplateMatcher.bestMatch(of: icon, in: screen)
        #expect((matchResult?.score ?? 0) > 0.99)
        #expect((matchResult?.secondBestScore ?? 0) > 0.99)
    }

    @Test func thePatchStaysInsideThePictureNearItsEdge() {
        let patchArea = ReplayVisualLocator.matchedPatchArea(
            clickPointInPicture: CGPoint(x: 10, y: 190),
            pictureSizeInPoints: CGSize(width: 300, height: 200)
        )
        #expect(patchArea.minX == 0)
        #expect(patchArea.maxY == 200)
        #expect(patchArea.size == ReplayVisualLocator.matchedPatchSizeInPoints)
    }

    @Test func theNearestOfSeveralMatchesWins() {
        let farFrame = CGRect(x: 900, y: 900, width: 40, height: 20)
        let nearFrame = CGRect(x: 100, y: 100, width: 40, height: 20)
        #expect(ReplayVisualLocator.nearest([farFrame, nearFrame], to: CGPoint(x: 110, y: 105)) == nearFrame)
        #expect(ReplayVisualLocator.nearest([farFrame, nearFrame], to: nil) == farFrame)
    }

    // MARK: Names in read text

    @Test func aControlNameMatchesItsOwnLabel() {
        #expect(ReplayTextMatching.rangeOfName("New Folder…", in: "New Folder") != nil)
        #expect(ReplayTextMatching.rangeOfName("Export", in: "Export As…") != nil)
        #expect(ReplayTextMatching.rangeOfName("OK", in: "Book") == nil)
        #expect(ReplayTextMatching.rangeOfName("Save", in: "Click Save to keep a copy of everything you changed in the document today") == nil)
    }

    @Test func symbolOnlyNamesAreNotReadOnScreen() {
        #expect(!ReplayTextMatching.isWorthReadingOnScreen("+"))
        #expect(ReplayTextMatching.isWorthReadingOnScreen("OK"))
    }

    // MARK: After-step check

    private func makeWindow(number: CGWindowID, layer: Int) -> OnScreenWindowSummary {
        OnScreenWindowSummary(
            windowNumber: number,
            owningProcessIdentifier: 1,
            owningApplicationName: "App",
            windowTitle: "",
            windowLayer: layer,
            frameOnScreen: CGRect(x: 0, y: 0, width: 100, height: 100)
        )
    }

    @Test func aMissingMenuIsReported() {
        let expected = RecordedAfterClickObservation(menuOpened: true)
        let missing = TaskReplayStepCheck.missingResult(
            expectedAfterClick: expected,
            recordedApplicationName: "App",
            windowNumbersWhenStepStarted: [1],
            windowsNow: [makeWindow(number: 1, layer: 0)],
            frontApplicationNameNow: "App"
        )
        #expect(missing == "a menu")
        let found = TaskReplayStepCheck.missingResult(
            expectedAfterClick: expected,
            recordedApplicationName: "App",
            windowNumbersWhenStepStarted: [1],
            windowsNow: [makeWindow(number: 1, layer: 0), makeWindow(number: 2, layer: OnScreenWindowList.popUpMenuWindowLayer)],
            frontApplicationNameNow: "App"
        )
        #expect(found == nil)
    }

    @Test func aNewWindowIsJudgedByNumberNotTitle() {
        let expected = RecordedAfterClickObservation(newWindowTitles: ["Report 2026-11-23.pdf"])
        #expect(TaskReplayStepCheck.missingResult(
            expectedAfterClick: expected,
            recordedApplicationName: "App",
            windowNumbersWhenStepStarted: [1],
            windowsNow: [makeWindow(number: 1, layer: 0), makeWindow(number: 5, layer: 0)],
            frontApplicationNameNow: "App"
        ) == nil)
        #expect(TaskReplayStepCheck.missingResult(
            expectedAfterClick: expected,
            recordedApplicationName: "App",
            windowNumbersWhenStepStarted: [1],
            windowsNow: [makeWindow(number: 1, layer: 0)],
            frontApplicationNameNow: "App"
        ) == "a new window")
    }

    @Test func nothingRecordedMeansNothingToCheck() {
        #expect(TaskReplayStepCheck.missingResult(
            expectedAfterClick: RecordedAfterClickObservation(),
            recordedApplicationName: "App",
            windowNumbersWhenStepStarted: [],
            windowsNow: [],
            frontApplicationNameNow: "Other"
        ) == nil)
    }

    // MARK: Scrolling

    @Test func scrollDirectionFollowsTheContent() {
        #expect(TaskRecordingScrollRules.direction(horizontalDistance: 0, verticalDistance: -300) == "down")
        #expect(TaskRecordingScrollRules.direction(horizontalDistance: 0, verticalDistance: 120) == "up")
        #expect(TaskRecordingScrollRules.direction(horizontalDistance: -200, verticalDistance: 10) == "right")
        #expect(TaskRecordingScrollRules.isTurningAround(runHorizontalDistance: 0, runVerticalDistance: -80, horizontalDelta: 0, verticalDelta: 6))
        #expect(!TaskRecordingScrollRules.isTurningAround(runHorizontalDistance: 0, runVerticalDistance: -80, horizontalDelta: 0, verticalDelta: -6))
    }

    @Test func scrollsTheSameWayBecomeOneStepThatWaitsForScrolling() {
        var firstScroll = RecordedTaskEvent(kind: .scroll, secondsSinceStart: 1, applicationName: "Safari")
        firstScroll.scrollDirection = "down"
        firstScroll.scrollDistanceInPoints = 200
        var secondScroll = firstScroll
        secondScroll.scrollDistanceInPoints = 150
        let steps = RecordedTaskStepBuilder.buildSteps(from: [firstScroll, secondScroll])
        #expect(steps.count == 1)
        #expect(steps[0].instruction == "Scroll down in Safari")
        #expect(steps[0].scrollDistanceInPoints == 350)
        let stepPlans = TaskReplayPlanner.makePlan(for: RecordedTask(id: "x", name: "Read", createdDate: Date(), steps: steps, spokenRequestToStart: nil))
        #expect(stepPlans.map(\.waitKind) == [.scroll(direction: "down")])
        #expect(stepPlans[0].spokenInstruction.contains("once you've scrolled"))
    }
}
