//
//  ScreenDrawingExplainerPacingTests.swift
//  leanring-buddyTests
//
//  Checks that whiteboard explainers take their time: marks are drawn one
//  after another, the next line waits for the drawing, and notes, points
//  and rings can be put on a box by its name.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingExplainerPacingTests {

    // MARK: - Script Lines

    @Test func parsesNoteBesideABox() {
        #expect(ScreenDrawingLineParser.parse(#"note("lens", "the opening")"#)
            == .command(.boardNote(name: "lens", text: "the opening")))
        #expect(ScreenDrawingLineParser.parse(#"write("photo", "too dark")"#)
            == .command(.boardNote(name: "photo", text: "too dark")))
        #expect(ScreenDrawingCommand.boardNote(name: "a", text: "b").isMark)
    }

    @Test func noteWithoutWordsIsSkipped() {
        #expect(ScreenDrawingLineParser.parse(#"note("lens")"#) != .command(.boardNote(name: "lens", text: "lens")))
    }

    @Test func parsesPointAndRingAtABox() {
        #expect(ScreenDrawingLineParser.parse(#"point("server", "builds the page")"#)
            == .command(.boardPoint(name: "server", label: "builds the page")))
        #expect(ScreenDrawingLineParser.parse(#"ring("photo")"#)
            == .command(.boardRing(name: "photo", label: nil)))
        #expect(ScreenDrawingLineParser.parse(#"circle("photo", "brighter")"#)
            == .command(.boardRing(name: "photo", label: "brighter")))
    }

    @Test func pointAndRingWithNumbersStayScreenMarks() {
        #expect(ScreenDrawingLineParser.parse(#"point(10, 20, "save")"#)
            == .command(.point(x: 10, y: 20, label: "save")))
        #expect(ScreenDrawingLineParser.parse(#"ring(10, 20, 30, 40, "save")"#)
            == .command(.ring(x: 10, y: 20, width: 30, height: 40, label: "save")))
    }

    // MARK: - Pacing

    @Test func boardMarksAreDrawnOneAfterAnother() {
        let markStartOffsets = ScreenDrawingConductor.sequentialMarkStartOffsets(revealSeconds: [1.5, 0.2, 1.0])
        #expect(markStartOffsets.count == 3)
        #expect(markStartOffsets[0] == 0)
        #expect(abs(markStartOffsets[1] - 1.2) < 0.001)
        #expect(abs(markStartOffsets[2] - 1.65) < 0.001)
    }

    @Test func markStepStaysBetweenItsLimits() {
        #expect(ScreenDrawingConductor.sequentialMarkStep(revealSeconds: 0.1) == 0.45)
        #expect(ScreenDrawingConductor.sequentialMarkStep(revealSeconds: 5) == 1.5)
    }

    @Test func nextBoardLineWaitsForTheDrawing() {
        // Drawing needs 4 s, the words take 2 s: wait the 2 s still needed
        // plus a breath.
        let pause = ScreenDrawingConductor.pauseBeforeNextBoardLine(previousLineDrawingSeconds: 4, previousLineSpeakingSeconds: 2)
        #expect(abs(pause - 2.45) < 0.001)
        // Drawing done before the words end: just the breath.
        #expect(ScreenDrawingConductor.pauseBeforeNextBoardLine(previousLineDrawingSeconds: 1, previousLineSpeakingSeconds: 3) == 0.45)
        // Never more than 3 s.
        #expect(ScreenDrawingConductor.pauseBeforeNextBoardLine(previousLineDrawingSeconds: 20, previousLineSpeakingSeconds: 1) == 3)
    }

    @Test func drawingDurationCountsStepsThenTheLastMark() {
        #expect(ScreenDrawingConductor.sequentialDrawingDuration(of: []) == 0)
        #expect(abs(ScreenDrawingConductor.sequentialDrawingDuration(of: [1.5, 1.0]) - 2.2) < 0.001)
    }

    // MARK: - Note Placement

    @Test func noteGoesUnderTheBoxWhenThereIsRoom() {
        // AppKit coordinates: y grows upward.
        let drawingArea = CGRect(x: 0, y: 0, width: 600, height: 360)
        let boxFrame = CGRect(x: 100, y: 200, width: 120, height: 100)
        let noteTopCenter = ScreenDrawingConductor.boardNoteTopCenter(
            besideBoxFrame: boxFrame,
            noteSize: CGSize(width: 100, height: 22),
            drawingAreaFrame: drawingArea
        )
        #expect(noteTopCenter.x == boxFrame.midX)
        #expect(noteTopCenter.y == boxFrame.minY - 4)
    }

    @Test func noteGoesAboveABoxAtTheBottom() {
        let drawingArea = CGRect(x: 0, y: 0, width: 600, height: 360)
        let boxFrame = CGRect(x: 0, y: 10, width: 120, height: 100)
        let noteTopCenter = ScreenDrawingConductor.boardNoteTopCenter(
            besideBoxFrame: boxFrame,
            noteSize: CGSize(width: 200, height: 22),
            drawingAreaFrame: drawingArea
        )
        #expect(noteTopCenter.y == boxFrame.maxY + 4 + 22)
        // Kept inside the board side to side.
        #expect(noteTopCenter.x == 100)
    }

    // MARK: - A last page turn with no words after it

    @Test func trailingRecapWaitsForTheLastLineAndItsDrawing() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        // The last line starts in 10 s and takes 4 s; its drawing ends at 16 s.
        let startDate = ScreenDrawingConductor.trailingPageSectionStartDate(
            lastLinePlaybackStartDate: now.addingTimeInterval(10),
            lastLinePlaybackDurationInSeconds: 4,
            lastLineDrawingEndDate: now.addingTimeInterval(16),
            now: now
        )
        #expect(abs(startDate.timeIntervalSince(now) - (16 + ScreenDrawingConductor.trailingPageSectionBreathInSeconds)) < 0.001)
    }

    @Test func trailingRecapAfterTheVoiceWhenTheDrawingEndedFirst() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        let startDate = ScreenDrawingConductor.trailingPageSectionStartDate(
            lastLinePlaybackStartDate: now.addingTimeInterval(2),
            lastLinePlaybackDurationInSeconds: 5,
            lastLineDrawingEndDate: now.addingTimeInterval(3),
            now: now
        )
        #expect(abs(startDate.timeIntervalSince(now) - (7 + ScreenDrawingConductor.trailingPageSectionBreathInSeconds)) < 0.001)
    }

    @Test func trailingRecapNeverStartsInThePast() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        let longAgo = ScreenDrawingConductor.trailingPageSectionStartDate(
            lastLinePlaybackStartDate: now.addingTimeInterval(-30),
            lastLinePlaybackDurationInSeconds: 3,
            lastLineDrawingEndDate: .distantPast,
            now: now
        )
        #expect(longAgo == now)
        let noLine = ScreenDrawingConductor.trailingPageSectionStartDate(
            lastLinePlaybackStartDate: nil,
            lastLinePlaybackDurationInSeconds: 0,
            lastLineDrawingEndDate: .distantPast,
            now: now
        )
        #expect(noLine == now)
    }
}
