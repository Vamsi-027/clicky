//
//  ClickyCursorMoodTests.swift
//  leanring-buddyTests
//
//  Checks the cursor's moods: which mood shows for what Clicky is doing,
//  each mood's telling pose, the blend between moods, and the body
//  outline staying a clean closed shape.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ClickyCursorMoodTests {

    // MARK: - Which Mood

    @Test func listeningWinsOverEverything() {
        #expect(ClickyCursorMoodRules.moodToShow(isListening: true, isWaitingForAnswer: true, isWorkingInApps: true, reactionMood: .sorry) == .listening)
    }

    @Test func reactionWinsOverWorkingAndThinking() {
        #expect(ClickyCursorMoodRules.moodToShow(isListening: false, isWaitingForAnswer: true, isWorkingInApps: true, reactionMood: .happy) == .happy)
    }

    @Test func workingWinsOverThinking() {
        #expect(ClickyCursorMoodRules.moodToShow(isListening: false, isWaitingForAnswer: true, isWorkingInApps: true, reactionMood: nil) == .working)
    }

    @Test func waitingForAnswerIsThinkingElseCalm() {
        #expect(ClickyCursorMoodRules.moodToShow(isListening: false, isWaitingForAnswer: true, isWorkingInApps: false, reactionMood: nil) == .thinking)
        #expect(ClickyCursorMoodRules.moodToShow(isListening: false, isWaitingForAnswer: false, isWorkingInApps: false, reactionMood: nil) == .calm)
    }

    @Test func onlyReactionsHaveALength() {
        let reactions = ClickyCursorMood.allCases.filter { $0.reactionLengthInSeconds != nil }
        #expect(Set(reactions) == [.happy, .unsure, .startled, .sorry])
    }

    // MARK: - Poses

    private func pose(_ mood: ClickyCursorMood, moodSeconds: Double = 0, clock: Double = 0.5, voice: Double = 0, reduceMotion: Bool = false) -> ClickyCursorMoodPose {
        ClickyCursorMoodPoseMaker.pose(
            for: mood,
            secondsSinceMoodStarted: moodSeconds,
            clockSeconds: clock,
            voiceLevel: voice,
            isReduceMotionOn: reduceMotion
        )
    }

    @Test func listeningTurnsTheHeadOverSevenTenthsOfASecond() {
        #expect(pose(.listening, moodSeconds: 0).headTurnAmount == 0)
        #expect(pose(.listening, moodSeconds: 0.7).headTurnAmount == 1)
        let turnedPose = pose(.listening, moodSeconds: 1)
        #expect(turnedPose.squashX < 0.8)
        #expect(turnedPose.leftEye.widthScale < 0.7)
    }

    @Test func listeningRidesTheVoice() {
        #expect(pose(.listening, moodSeconds: 1, voice: 1).offsetY > pose(.listening, moodSeconds: 1, voice: 0).offsetY)
    }

    @Test func thinkingLooksUpWithBrows() {
        let thinkingPose = pose(.thinking)
        #expect(thinkingPose.thinkingAmount == 1)
        #expect(thinkingPose.leftEye.pupilOffsetY < -1)
        #expect(thinkingPose.leftEye.lidAmount == 0)
    }

    @Test func happyBouncesWithArcEyes() {
        let topOfBounce = pose(.happy, moodSeconds: 0.374)
        #expect(topOfBounce.happyEyesAmount == 1)
        #expect(topOfBounce.offsetY < -2.5)
        #expect(topOfBounce.body.roundness >= 0.5)
    }

    @Test func unsureShrugsUpThenDown() {
        #expect(ClickyCursorMoodPoseMaker.shrugAmount(atMoodSeconds: 0.1) == 0)
        #expect(ClickyCursorMoodPoseMaker.shrugAmount(atMoodSeconds: 1.2) == 1)
        #expect(ClickyCursorMoodPoseMaker.shrugAmount(atMoodSeconds: 2.5) == 0)
        let shruggingPose = pose(.unsure, moodSeconds: 1.2)
        // The shoulders (bottom corners) come up.
        #expect(shruggingPose.body.corners[1].y < 26)
    }

    @Test func startledJumpsOnceWithBigEyes() {
        #expect(ClickyCursorMoodPoseMaker.startledJumpAmount(atMoodSeconds: 0.275) > 0.99)
        #expect(ClickyCursorMoodPoseMaker.startledJumpAmount(atMoodSeconds: 0.8) == 0)
        let jumpingPose = pose(.startled, moodSeconds: 0.275)
        #expect(jumpingPose.offsetY < -2.9)
        #expect(jumpingPose.leftEye.radius > 3)
    }

    @Test func sorryShakesThenHangsItsHeadWithDroopyLids() {
        #expect(ClickyCursorMoodPoseMaker.sorryHeadShake(atMoodSeconds: 0.2) == 0)
        #expect(abs(ClickyCursorMoodPoseMaker.sorryHeadShake(atMoodSeconds: 1.0)) > 0.1)
        #expect(ClickyCursorMoodPoseMaker.sorryHeadDownAmount(atMoodSeconds: 2) == 1)
        #expect(ClickyCursorMoodPoseMaker.sorryHeadDownAmount(atMoodSeconds: 4.1) == 0)
        let sorryPose = pose(.sorry, moodSeconds: 3)
        #expect(sorryPose.leftEye.lidAmount > 0.4)
        #expect(sorryPose.leftEye.lidTiltDegrees == 16)
        #expect(sorryPose.offsetY > 3)
    }

    @Test func workingTakesTurnsTapping() {
        let workingPose = pose(.working, clock: 0.1)
        #expect(workingPose.workingAmount == 1)
        #expect(workingPose.leftHandTapAmount == 0 || workingPose.rightHandTapAmount == 0)
    }

    @Test func pointingIsSharpWithEyesOnTheTip() {
        let pointingPose = pose(.pointing)
        #expect(pointingPose.body.roundness == 0)
        #expect(pointingPose.rotationDegrees == -35)
        #expect(pointingPose.leftEye.pupilOffsetY < 0)
    }

    @Test func reduceMotionHoldsTheClearestStillFrame() {
        let stillSorry = pose(.sorry, moodSeconds: 0, clock: 7, reduceMotion: true)
        #expect(stillSorry.leftEye.lidAmount > 0.5)
        let stillCalm = pose(.calm, clock: 3, reduceMotion: true)
        #expect(stillCalm.offsetY == 0)
        #expect(stillCalm.leftEye.openness == 1)
    }

    @Test func blinkClosesBrieflyOncePerPeriod() {
        #expect(ClickyCursorMoodMath.blinkOpenness(atClockSeconds: 0.08, blinkEverySeconds: 3.2) < 0.01)
        #expect(ClickyCursorMoodMath.blinkOpenness(atClockSeconds: 1.0, blinkEverySeconds: 3.2) == 1)
    }

    @Test func voiceLevelLiftsSpeechToOne() {
        #expect(ClickyCursorMoodMath.voiceLevel(fromAudioPowerLevel: 0) == 0)
        #expect(ClickyCursorMoodMath.voiceLevel(fromAudioPowerLevel: 0.5) == 1)
        #expect(ClickyCursorMoodMath.voiceLevel(fromAudioPowerLevel: 0.15) > 0.3)
    }

    // MARK: - Blending

    @Test func blendHalfwayMixesColorsAndNumbers() {
        let calmPose = pose(.calm, reduceMotion: true)
        let happyPose = pose(.happy, moodSeconds: 0, reduceMotion: true)
        let halfwayPose = ClickyCursorMoodPose.blended(from: calmPose, to: happyPose, fraction: 0.5)
        #expect(abs(halfwayPose.topColor.red - (calmPose.topColor.red + happyPose.topColor.red) / 2) < 1e-9)
        #expect(abs(halfwayPose.body.roundness - (calmPose.body.roundness + happyPose.body.roundness) / 2) < 1e-9)
        #expect(ClickyCursorMoodPose.blended(from: calmPose, to: happyPose, fraction: 1) == happyPose)
    }

    @Test func animatorBlendsIntoANewMoodOverHalfASecond() {
        let moodAnimator = ClickyCursorMoodAnimator()
        let startDate = Date(timeIntervalSinceReferenceDate: 1000)
        let calmPose = moodAnimator.pose(showing: .calm, at: startDate, voiceLevel: 0, isReduceMotionOn: true)
        let quarterWayPose = moodAnimator.pose(showing: .sorry, at: startDate.addingTimeInterval(0.01), voiceLevel: 0, isReduceMotionOn: true)
        // Still mostly calm right after the change.
        #expect(abs(quarterWayPose.topColor.red - calmPose.topColor.red) < 0.05)
        let finishedPose = moodAnimator.pose(showing: .sorry, at: startDate.addingTimeInterval(0.7), voiceLevel: 0, isReduceMotionOn: true)
        #expect(finishedPose.topColor == ClickyCursorMoodColor(hex: "#B3BED3"))
    }

    @Test func hexColorsReadAndFallBack() {
        let readColor = ClickyCursorMoodColor(hex: "#FF0000")
        #expect(readColor.red == 1 && readColor.green == 0 && readColor.blue == 0)
        #expect(ClickyCursorMoodColor(hex: "nope").blue == 1)
    }

    // MARK: - Outline

    @Test func outlineIsClosedRingAroundTheBody() {
        for mood in ClickyCursorMood.allCases {
            let moodPose = pose(mood, moodSeconds: 1)
            let outlinePoints = ClickyCursorBodyOutline.outlinePoints(for: moodPose.body)
            #expect(outlinePoints.count == ClickyCursorBodyOutline.outlinePointCount)
            for outlinePoint in outlinePoints {
                #expect(outlinePoint.x.isFinite && outlinePoint.y.isFinite)
                #expect(outlinePoint.x > -6 && outlinePoint.x < 38)
                #expect(outlinePoint.y > -6 && outlinePoint.y < 36)
            }
        }
    }

    @Test func sharpOutlineReachesTheTip() {
        let sharpShape = ClickyCursorBodyShape(roundness: 0, pinch: 0, sag: 0, softeningPasses: 0)
        let outlinePoints = ClickyCursorBodyOutline.outlinePoints(for: sharpShape)
        let highestPointY = outlinePoints.map(\.y).min() ?? 99
        // A ray from the middle doesn't land exactly on the tip, but close.
        #expect(highestPointY < 4.5)
    }

    @Test func roundOutlineIsNearlyACircle() {
        let roundShape = ClickyCursorBodyShape(roundness: 1, pinch: 0, sag: 0, softeningPasses: 0)
        let outlinePoints = ClickyCursorBodyOutline.outlinePoints(for: roundShape)
        let middle = CGPoint(x: 16, y: 55.0 / 3)
        let distances = outlinePoints.map { hypot(Double($0.x - middle.x), Double($0.y - middle.y)) }
        #expect((distances.max() ?? 0) - (distances.min() ?? 0) < 0.01)
    }

    @Test func pinchPullsInTheSides() {
        let plainShape = ClickyCursorBodyShape(roundness: 0, pinch: 0, sag: 0, softeningPasses: 0)
        let pinchedShape = ClickyCursorBodyShape(roundness: 0, pinch: 1, sag: 0, softeningPasses: 0)
        // Ray straight down (index 24 of 96) hits the middle of the bottom side.
        let plainBottomY = ClickyCursorBodyOutline.outlinePoints(for: plainShape)[24].y
        let pinchedBottomY = ClickyCursorBodyOutline.outlinePoints(for: pinchedShape)[24].y
        #expect(pinchedBottomY < plainBottomY - 1)
    }
}
