//
//  ScreenDrawingExplainerMotionTests.swift
//  leanring-buddyTests
//
//  Checks the moving parts of whiteboard explainers (like the launch
//  video): things that change in place, faded pictures that brighten, and
//  where the cursor waits beside the thing being talked about.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingExplainerMotionTests {

    // MARK: - Script Lines

    @Test func parsesChangeWithNewWords() {
        #expect(ScreenDrawingLineParser.parse(#"change("lens", "f/2")"#)
            == .command(.boardChange(name: "lens", text: "f/2", iconWord: nil, look: nil)))
        #expect(ScreenDrawingLineParser.parse(#"become("lens", "f/2", icon: "sun")"#)
            == .command(.boardChange(name: "lens", text: "f/2", iconWord: "sun", look: nil)))
        #expect(ScreenDrawingCommand.boardChange(name: "a", text: "b", iconWord: nil, look: nil).isMark)
    }

    @Test func parsesChangeWithOnlyALook() {
        #expect(ScreenDrawingLineParser.parse(#"change("photo", look: "bright")"#)
            == .command(.boardChange(name: "photo", text: nil, iconWord: nil, look: "bright")))
    }

    @Test func changeWithNothingToChangeIsSkipped() {
        if case .command = ScreenDrawingLineParser.parse(#"change("photo")"#) {
            Issue.record("change with nothing new should not be a command")
        }
    }

    @Test func parsesALookOnANamedBox() {
        #expect(ScreenDrawingLineParser.parse(#"node("photo", "your photo", icon: "photo", look: "dim")"#)
            == .command(.boardBox(name: "photo", text: "your photo", column: nil, row: nil, style: nil, iconWord: "photo", look: "dim")))
    }

    // MARK: - Looks

    @Test func lookWordsMapToDimOrNormal() {
        #expect(ScreenDrawingBoardPictureLook.named("dim") == .dim)
        #expect(ScreenDrawingBoardPictureLook.named(" Dark ") == .dim)
        #expect(ScreenDrawingBoardPictureLook.named("bright") == .normal)
        #expect(ScreenDrawingBoardPictureLook.named("open") == .normal)
        #expect(ScreenDrawingBoardPictureLook.named("sparkly") == nil)
        #expect(ScreenDrawingBoardPictureLook.named(nil) == nil)
        #expect(ScreenDrawingBoardPictureLook.dim.pictureOpacity < ScreenDrawingBoardPictureLook.normal.pictureOpacity)
    }

    // MARK: - Change Timing

    @Test func changeFadesTheOldLookBeforeTheNewOneIsDone() {
        #expect(ScreenDrawingBoardChangeTiming.progress(secondsSinceChange: -1) == 0)
        #expect(ScreenDrawingBoardChangeTiming.progress(secondsSinceChange: 0.45) == 0.5)
        #expect(ScreenDrawingBoardChangeTiming.progress(secondsSinceChange: 5) == 1)

        // At the start only the old look shows.
        #expect(ScreenDrawingBoardChangeTiming.oldShapeOpacity(changeProgress: 0) == 1)
        #expect(ScreenDrawingBoardChangeTiming.newShapeRevealProgress(changeProgress: 0) == 0)
        // The old look is gone by 40%, the new one has started by then.
        #expect(ScreenDrawingBoardChangeTiming.oldShapeOpacity(changeProgress: 0.4) == 0)
        #expect(ScreenDrawingBoardChangeTiming.newShapeRevealProgress(changeProgress: 0.4) > 0)
        // Halfway through the new reveal: (0.625 - 0.25) / 0.75.
        #expect(abs(ScreenDrawingBoardChangeTiming.newShapeRevealProgress(changeProgress: 0.625) - 0.5) < 0.0001)
        #expect(ScreenDrawingBoardChangeTiming.newShapeRevealProgress(changeProgress: 1) == 1)
    }

    // MARK: - Cursor

    @Test func cursorWaitsInsideTheRightEdgeAboveTheMiddle() {
        // AppKit coordinates: y grows upward, so above the middle is a
        // larger y.
        let boxFrame = CGRect(x: 100, y: 200, width: 150, height: 100)
        let cursorSpot = ScreenDrawingBoardPictureNode.cursorSpot(besideBoxFrame: boxFrame)
        #expect(cursorSpot == CGPoint(x: 246, y: 260))
        #expect(boxFrame.contains(cursorSpot))
    }
}
