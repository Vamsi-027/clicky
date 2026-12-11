//
//  ClickAlongWalkthroughTests.swift
//  leanring-buddyTests
//
//  Checks the click-along walkthrough rules: the new script lines, the
//  click hit test, the next-step message and the voice commands. No
//  clicks, Accessibility or model calls.
//

import CoreGraphics
import Testing
@testable import leanring_buddy

@MainActor
struct ClickAlongWalkthroughTests {

    // MARK: Script lines

    @Test func parsesTargetLikeARing() {
        #expect(ScreenDrawingLineParser.parse("target(262, 2, 100, 18, \"source control\")")
            == .command(.clickTarget(x: 262, y: 2, width: 100, height: 18, label: "source control")))
        #expect(ScreenDrawingCommand.clickTarget(x: 0, y: 0, width: 10, height: 10, label: nil).isMark)
    }

    @Test func targetWithoutASizeIsSkipped() {
        if case .ignored = ScreenDrawingLineParser.parse("target(262, 2, \"source control\")") {
            return
        }
        Issue.record("a target needs x, y, width and height")
    }

    @Test func parsesWaitForUserAndDone() {
        #expect(ScreenDrawingLineParser.parse("waitForUser(\"type the branch name\")")
            == .command(.waitForUser(hint: "type the branch name")))
        #expect(ScreenDrawingLineParser.parse("waitForUser()") == .command(.waitForUser(hint: nil)))
        #expect(ScreenDrawingLineParser.parse("done(\"that's it, your branch is ready\")")
            == .command(.finishWalkthrough(spokenText: "that's it, your branch is ready")))
        #expect(ScreenDrawingLineParser.parse("done()") == .command(.finishWalkthrough(spokenText: nil)))
        #expect(ScreenDrawingCommand.waitForUser(hint: nil).isMark == false)
        #expect(ScreenDrawingCommand.finishWalkthrough(spokenText: nil).isMark == false)
    }

    // MARK: Hit test

    private let targetRect = CGRect(x: 100, y: 100, width: 80, height: 24)

    @Test func clickInsideTargetIsAHit() {
        #expect(WalkthroughClickHitTest.isHit(
            clickPointInAppKitCoordinates: CGPoint(x: 140, y: 112),
            targetRectInAppKitCoordinates: targetRect,
            clickedControlFrameInAppKitCoordinates: nil
        ))
    }

    @Test func clickJustOutsideTargetStillCounts() {
        // 10 pt left of the box, inside the 12 pt slack.
        #expect(WalkthroughClickHitTest.isHit(
            clickPointInAppKitCoordinates: CGPoint(x: 90, y: 112),
            targetRectInAppKitCoordinates: targetRect,
            clickedControlFrameInAppKitCoordinates: nil
        ))
    }

    @Test func clickFarAwayIsAMiss() {
        #expect(!WalkthroughClickHitTest.isHit(
            clickPointInAppKitCoordinates: CGPoint(x: 400, y: 112),
            targetRectInAppKitCoordinates: targetRect,
            clickedControlFrameInAppKitCoordinates: CGRect(x: 380, y: 100, width: 60, height: 24)
        ))
    }

    @Test func clickOnTheControlUnderTheTargetIsAHit() {
        // The ring was drawn a bit off; the real button is wider and the
        // user clicked its far end, outside the ring.
        let realButtonFrame = CGRect(x: 90, y: 98, width: 160, height: 28)
        #expect(WalkthroughClickHitTest.isHit(
            clickPointInAppKitCoordinates: CGPoint(x: 240, y: 112),
            targetRectInAppKitCoordinates: targetRect,
            clickedControlFrameInAppKitCoordinates: realButtonFrame
        ))
    }

    @Test func clickOnABigContainerAroundTheTargetIsAMiss() {
        // A whole toolbar row holds the target's center but is far bigger.
        let toolbarFrame = CGRect(x: 0, y: 90, width: 1200, height: 44)
        #expect(!WalkthroughClickHitTest.isHit(
            clickPointInAppKitCoordinates: CGPoint(x: 600, y: 112),
            targetRectInAppKitCoordinates: targetRect,
            clickedControlFrameInAppKitCoordinates: toolbarFrame
        ))
    }

    // MARK: Next-step message

    @Test func nextStepMessageHasGoalStepsAndWhatHappened() {
        let question = WalkthroughPrompt.questionForModel(
            goal: "how do i make a new branch",
            completedStepDescriptions: ["clicked \"source control\""],
            latestEvent: .clickedElsewhere(targetLabel: "new branch", clickedControlDescription: "menu item \"Commit…\""),
            nextStepNumber: 3
        )
        #expect(question.contains("step 3"))
        #expect(question.contains("\"how do i make a new branch\""))
        #expect(question.contains("1. clicked \"source control\""))
        #expect(question.contains("was asked to click \"new branch\" but clicked menu item \"Commit…\" instead"))
    }

    @Test func clickedControlDescriptionReadsNaturally() {
        let clickedControl = WalkthroughClickedControl(role: "AXMenuItem", nameText: "New Branch…", frameInAppKitCoordinates: .zero)
        #expect(clickedControl.descriptionForModel == "menu item \"New Branch…\"")
        let unnamedControl = WalkthroughClickedControl(role: "AXButton", nameText: "  ", frameInAppKitCoordinates: .zero)
        #expect(unnamedControl.descriptionForModel == "button")
    }

    @Test func historySummaryListsTheSteps() {
        let summary = WalkthroughPrompt.historySummary(
            completedStepDescriptions: ["clicked \"source control\"", "clicked \"new branch\""],
            endReason: "finished"
        )
        #expect(summary == "(walked the user through it on screen: clicked \"source control\"; clicked \"new branch\"; finished)")
    }

    // MARK: Voice commands

    @Test func voiceCommands() {
        #expect(WalkthroughVoiceCommand.classify("Stop.") == .stop)
        #expect(WalkthroughVoiceCommand.classify("never mind") == .stop)
        #expect(WalkthroughVoiceCommand.classify("Next") == .continueToNextStep)
        #expect(WalkthroughVoiceCommand.classify("Okay, done.") == .continueToNextStep)
        #expect(WalkthroughVoiceCommand.classify("What's next?") == .continueToNextStep)
        #expect(WalkthroughVoiceCommand.classify("I can't find the button") == .other)
        #expect(WalkthroughVoiceCommand.classify("stop sharing this doc") == .other)
    }
}
