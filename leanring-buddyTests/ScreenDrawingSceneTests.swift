//
//  ScreenDrawingSceneTests.swift
//  leanring-buddyTests
//
//  Checks the video-like explainer: the camera push, the question pill,
//  page pans, pictures building in, the picture library's word matching,
//  and pictures the model draws itself (read and checked, never run).
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingSceneTests {

    private let boardContentRect = CGRect(x: 0, y: 0, width: 600, height: 360)

    // MARK: - Easing

    @Test func easingStartsAtZeroEndsAtOneAndIsClamped() {
        #expect(ScreenDrawingSceneEasing.easeInOut(0) == 0)
        #expect(ScreenDrawingSceneEasing.easeInOut(1) == 1)
        #expect(abs(ScreenDrawingSceneEasing.easeInOut(0.5) - 0.5) < 0.0001)
        #expect(ScreenDrawingSceneEasing.easeInOut(-3) == 0)
        #expect(ScreenDrawingSceneEasing.easeInOut(7) == 1)
        #expect(ScreenDrawingSceneEasing.easeOut(2) == 1)
        // Never past 1 (no overshoot).
        for step in 0...100 {
            let value = ScreenDrawingSceneEasing.easeOut(Double(step) / 100)
            #expect(value >= 0 && value <= 1)
        }
    }

    // MARK: - Camera

    @Test func pushScaleFitsTheBoxAndStaysWithinLimits() {
        let smallBox = CGRect(x: 100, y: 100, width: 60, height: 60)
        #expect(ScreenDrawingBoardCamera.pushScale(forTargetRect: smallBox, boardContentRect: boardContentRect) == 2.5)
        let hugeBox = CGRect(x: 0, y: 0, width: 590, height: 350)
        #expect(ScreenDrawingBoardCamera.pushScale(forTargetRect: hugeBox, boardContentRect: boardContentRect) == 1)
        let mediumBox = CGRect(x: 0, y: 0, width: 150, height: 150)
        let mediumScale = ScreenDrawingBoardCamera.pushScale(forTargetRect: mediumBox, boardContentRect: boardContentRect)
        #expect(abs(mediumScale - 360 * 0.62 / 150) < 0.001)
    }

    @Test func cameraEasesInAndSettlesOnTheBox() {
        let startDate = Date(timeIntervalSince1970: 1_000)
        let lensBox = CGRect(x: 400, y: 200, width: 80, height: 80)
        let pushMove = ScreenDrawingBoardCameraMove(boardContentRect: boardContentRect, targetRect: lensBox, startDate: startDate)

        let before = ScreenDrawingBoardCamera.shot(at: startDate.addingTimeInterval(-1), moves: [pushMove], boardContentRect: boardContentRect)
        #expect(before.scale == 1)
        #expect(!before.isPushedIn)

        let halfway = ScreenDrawingBoardCamera.shot(at: startDate.addingTimeInterval(0.45), moves: [pushMove], boardContentRect: boardContentRect)
        #expect(halfway.scale > 1 && halfway.scale < 2.5)

        let settled = ScreenDrawingBoardCamera.shot(at: startDate.addingTimeInterval(2), moves: [pushMove], boardContentRect: boardContentRect)
        #expect(settled.scale == 2.5)
        #expect(settled.focusPoint == CGPoint(x: 440, y: 240))
        #expect(settled.closeness == 1)
        // The box's middle lands on the board's middle.
        let boxMiddleOnScreen = ScreenDrawingBoardCamera.pointThroughCamera(CGPoint(x: 440, y: 240), shot: settled, boardContentRect: boardContentRect)
        #expect(boxMiddleOnScreen == CGPoint(x: 300, y: 180))
        #expect(ScreenDrawingBoardCamera.isCameraTarget(markRect: lensBox.insetBy(dx: 0.2, dy: 0.2), targetRect: settled.targetRect))
        #expect(!ScreenDrawingBoardCamera.isCameraTarget(markRect: CGRect(x: 0, y: 0, width: 80, height: 80), targetRect: settled.targetRect))
    }

    @Test func pullingBackReturnsToTheWholeBoard() {
        let startDate = Date(timeIntervalSince1970: 1_000)
        let lensBox = CGRect(x: 400, y: 200, width: 80, height: 80)
        let moves = [
            ScreenDrawingBoardCameraMove(boardContentRect: boardContentRect, targetRect: lensBox, startDate: startDate),
            ScreenDrawingBoardCameraMove(boardContentRect: boardContentRect, targetRect: nil, startDate: startDate.addingTimeInterval(3)),
        ]
        let leaving = ScreenDrawingBoardCamera.shot(at: startDate.addingTimeInterval(3.3), moves: moves, boardContentRect: boardContentRect)
        #expect(leaving.scale > 1 && leaving.scale < 2.5)
        #expect(leaving.targetRect == lensBox)
        let back = ScreenDrawingBoardCamera.shot(at: startDate.addingTimeInterval(5), moves: moves, boardContentRect: boardContentRect)
        #expect(back.scale == 1)
        #expect(back.targetRect == nil)
        #expect(back.focusPoint == CGPoint(x: 300, y: 180))
    }

    // MARK: - Question Pill

    @Test func questionPillSitsAboveTheCardWhenThereIsRoom() {
        let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = CGRect(x: 400, y: 200, width: 640, height: 420)
        let pillFrame = ScreenDrawingQuestionPillLayout.frame(forQuestion: "How does exposure work?", cardFrame: cardFrame, displayFrame: displayFrame)
        #expect(pillFrame.minY == cardFrame.maxY + 12)
        #expect(abs(pillFrame.midX - cardFrame.midX) < 0.001)
        #expect(pillFrame.width <= cardFrame.width)
    }

    @Test func questionPillMovesBelowWhenTheCardTouchesTheTop() {
        let displayFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = CGRect(x: 400, y: 460, width: 640, height: 430)
        let pillFrame = ScreenDrawingQuestionPillLayout.frame(forQuestion: "Why?", cardFrame: cardFrame, displayFrame: displayFrame)
        #expect(pillFrame.maxY == cardFrame.minY - 12)
        #expect(pillFrame.width >= 120)
    }

    @Test func longQuestionsAreShortenedToOneLine() {
        let longQuestion = String(repeating: "word ", count: 40) + "\nend"
        let cleaned = ScreenDrawingQuestionPillLayout.cleanedQuestion(longQuestion)
        #expect(cleaned.count <= 90)
        #expect(cleaned.hasSuffix("…"))
        #expect(!cleaned.contains("\n"))
    }

    // MARK: - Page Pan

    @Test func pagesPanLeftAndTheNewPageSlidesInFromTheRight() {
        #expect(ScreenDrawingBoardPagePan.outgoingOffset(secondsSinceTurn: 0, eraseDurationInSeconds: 0.45, boardWidth: 600) == 0)
        #expect(ScreenDrawingBoardPagePan.outgoingOffset(secondsSinceTurn: 1, eraseDurationInSeconds: 0.45, boardWidth: 600) + 210 < 0.001)
        let arriving = ScreenDrawingBoardPagePan.incoming(secondsSinceStart: 0, boardWidth: 600)
        #expect(abs(arriving.offset - 108) < 0.001)
        #expect(arriving.opacity == 0)
        let arrived = ScreenDrawingBoardPagePan.incoming(secondsSinceStart: 1, boardWidth: 600)
        #expect(arrived.offset == 0)
        #expect(arrived.opacity == 1)
    }

    // MARK: - Pictures Building In

    @Test func layersBuildInOrderAndAllFinish() {
        let layerCount = 30
        let early = (0..<layerCount).map { ScreenDrawingPictureBuild.layerProgress(layerIndex: $0, layerCount: layerCount, buildProgress: 0.2) }
        for index in 1..<layerCount {
            #expect(early[index] <= early[index - 1])
        }
        for index in 0..<layerCount {
            #expect(ScreenDrawingPictureBuild.layerProgress(layerIndex: index, layerCount: layerCount, buildProgress: 1) == 1)
        }
        #expect(ScreenDrawingPictureBuild.layerProgress(layerIndex: 0, layerCount: 1, buildProgress: 1) == 1)
    }

    @Test func movingPartsEndExactlyInPlace() {
        let motions: [ScreenDrawingPicturePartMotion] = [
            ScreenDrawingPictureBuild.partMotion(illustrationName: "sun", layerIndex: 2),
            ScreenDrawingPictureBuild.partMotion(illustrationName: "rain", layerIndex: 3),
            ScreenDrawingPictureBuild.partMotion(illustrationName: "tree", layerIndex: 3),
            ScreenDrawingPictureBuild.partMotion(illustrationName: nil, layerIndex: 0),
        ]
        #expect(motions[0] != motions[3])
        for motion in motions {
            let finished = ScreenDrawingPictureBuild.transform(for: motion, layerProgress: 1)
            let movedPoint = CGPoint(x: 37, y: 61).applying(finished.transform)
            #expect(abs(movedPoint.x - 37) < 0.001 && abs(movedPoint.y - 61) < 0.001)
            #expect(finished.opacity == 1)
            #expect(ScreenDrawingPictureBuild.transform(for: motion, layerProgress: 0).opacity == 0)
        }
    }

    // MARK: - Script Lines

    @Test func parsesCameraQuestionAndPictureLines() {
        #expect(ScreenDrawingLineParser.parse(#"zoom("lens")"#) == .command(.boardCameraPush(name: "lens")))
        #expect(ScreenDrawingLineParser.parse(#"push("photo")"#) == .command(.boardCameraPush(name: "photo")))
        #expect(ScreenDrawingLineParser.parse("zoomOut()") == .command(.boardCameraPullBack))
        #expect(ScreenDrawingLineParser.parse(#"ask("How does exposure work?")"#) == .command(.boardQuestion(text: "How does exposure work?")))
        #expect(ScreenDrawingLineParser.parse(#"picture("heron")"#) == .command(.pictureStart(name: "heron")))
        #expect(ScreenDrawingLineParser.parse(#"layer("navy", "M10 10 L90 10 L50 80 Z")"#)
            == .command(.pictureLayer(colorText: "navy", pathData: "M10 10 L90 10 L50 80 Z", strokeWidth: nil)))
        #expect(ScreenDrawingLineParser.parse(#"layer("#F2A93B", "M10 50 Q50 10 90 50", 3)"#)
            == .command(.pictureLayer(colorText: "#F2A93B", pathData: "M10 50 Q50 10 90 50", strokeWidth: 3)))
        #expect(ScreenDrawingLineParser.parse("endPicture()") == .command(.pictureEnd))
        #expect(!ScreenDrawingCommand.boardCameraPush(name: "lens").isMark)
        #expect(!ScreenDrawingCommand.pictureEnd.isMark)
    }

    @Test func zoomWithNumbersIsStillTheLens() {
        #expect(ScreenDrawingLineParser.parse(#"zoom(10, 20, 100, 50, "the error")"#)
            == .command(.zoom(x: 10, y: 20, width: 100, height: 50, label: "the error")))
    }

    // MARK: - Pictures The Model Draws

    @Test func drawnLayersAreChecked() {
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "sky", pathData: "M10 10 L90 10 L50 80 Z", strokeWidth: nil)?.colorHex == "#A9BCD9")
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "#abc", pathData: "M10 10 L90 10 Z", strokeWidth: 2)?.colorHex == "#AABBCC")
        // Unknown color, a path outside the box, a command outside the subset, a silly width.
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "chartreuse-ish", pathData: "M10 10 L90 10 Z", strokeWidth: nil) == nil)
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "navy", pathData: "M10 10 L300 10 Z", strokeWidth: nil) == nil)
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "navy", pathData: "M10 10 A5 5 0 0 1 20 20", strokeWidth: nil) == nil)
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "navy", pathData: "M10 10 L20 20", strokeWidth: 40) == nil)
        let tooLongPath = "M10 10 " + String(repeating: "L20 20 ", count: 300)
        #expect(ScreenDrawingDrawnPictureRules.validatedLayer(colorText: "navy", pathData: tooLongPath, strokeWidth: nil) == nil)
    }

    @Test func drawnPictureNeedsTwoLayersAndKeepsAtMostForty() {
        let oneLayer = ScreenDrawingDrawnPicture.Layer(colorHex: "#22385E", pathData: "M10 10 L90 10 L50 80 Z", strokeWidth: nil)
        #expect(ScreenDrawingDrawnPictureRules.finishedPicture(name: "heron", checkedLayers: [oneLayer]) == nil)
        let manyLayers = Array(repeating: oneLayer, count: 55)
        let finished = ScreenDrawingDrawnPictureRules.finishedPicture(name: "Grey Heron!", checkedLayers: manyLayers)
        #expect(finished?.name == "grey-heron")
        #expect(finished?.layers.count == 40)
        #expect(finished?.illustrationLayers.count == 40)
    }

    // MARK: - Picture Library

    @Test func libraryMatchingPrefersEverydayWordsThenShortNames() {
        let libraryNames = ["red-apple", "green-apple", "apple-face", "dog", "dog-face", "camera", "camera-with-flash"]
        let namesByWord = ScreenDrawingPictureLibraryMatching.namesByWord(libraryNames)
        func best(_ word: String) -> String? {
            ScreenDrawingPictureLibraryMatching.bestPictureName(
                forIconWord: word,
                hasPicture: { libraryNames.contains($0) },
                namesByWord: namesByWord
            )
        }
        #expect(best("camera") == "camera")
        #expect(best("Cameras") == "camera")
        #expect(best("dog") == "dog")
        #expect(best("apple") == "green-apple" || best("apple") == "red-apple")
        #expect(best("the dog") == "dog")
        #expect(best("spaceship") == nil)
        #expect(ScreenDrawingPictureLibraryMatching.singular(of: "batteries") == "battery")
        #expect(ScreenDrawingPictureLibraryMatching.singular(of: "boxes") == "box")
        #expect(ScreenDrawingPictureLibraryMatching.singular(of: "glass") == "glass")
    }

    @Test func pictureSourcesAreTriedBestFirst() {
        func reference(_ iconWord: String, drawn: Set<String> = [], library: String? = nil, cached: Bool = false) -> ScreenDrawingPictureReference? {
            ScreenDrawingPictureLookup.pictureReference(
                forIconWord: iconWord,
                drawnThisReply: drawn,
                libraryPictureName: { _ in library },
                hasCachedDrawnPicture: { _ in cached },
                symbolExists: { _ in true }
            )
        }
        // The hand-made sun wins over everything.
        if case .symbol = reference("sun", drawn: ["sun"], library: "sun", cached: true) {} else {
            Issue.record("the hero sun should win")
        }
        #expect(reference("kayak", drawn: ["kayak"], library: "canoe") == .drawn("kayak"))
        #expect(reference("kayak", library: "canoe", cached: true) == .library("canoe"))
        #expect(reference("kayak", cached: true) == .drawn("kayak"))
        #expect(reference("   ") == nil)
    }

    @Test func storedNamesRoundTrip() {
        for reference in [ScreenDrawingPictureReference.symbol("sun.max.fill"), .library("red-apple"), .drawn("heron")] {
            #expect(ScreenDrawingPictureReference(storedName: reference.storedName) == reference)
        }
    }
}

struct ScreenDrawingPictureDrawingTests {

    @Test func drawnPictureIsReadFromTheModelsReply() {
        let modelReply = """
        ```
        layer("navy", "M20 20 L80 20 L80 80 L20 80 Z")
        layer("#F2A93B", "M30 50 Q50 20 70 50", 4)
        layer("red", "M10 10 A5 5 0 0 1 20 20")
        here is your picture
        layer("sky", "M40 40 L60 40 L50 60 Z")
        ```
        """
        let drawnPicture = ScreenDrawingPictureDrawingPrompt.drawnPicture(fromModelReply: modelReply, thingName: "Piston")
        #expect(drawnPicture?.name == "piston")
        // The arc layer fails the checks; the other three pass.
        #expect(drawnPicture?.layers.count == 3)
        #expect(drawnPicture?.layers[1].strokeWidth == 4)
    }

    @Test func replyWithoutUsableLayersGivesNoPicture() {
        #expect(ScreenDrawingPictureDrawingPrompt.drawnPicture(fromModelReply: "sorry, I can't draw", thingName: "piston") == nil)
        #expect(ScreenDrawingPictureDrawingPrompt.drawnPicture(fromModelReply: #"layer("navy", "M20 20 L80 20 Z")"#, thingName: "piston") == nil)
    }

    @Test func multiWordThingsDontBorrowAnotherThingsPicture() {
        let libraryNames = ["fire-engine", "engine"]
        let namesByWord = ScreenDrawingPictureLibraryMatching.namesByWord(["fire-engine"])
        #expect(ScreenDrawingPictureLibraryMatching.bestPictureName(
            forIconWord: "jet engine",
            hasPicture: { $0 == "fire-engine" },
            namesByWord: namesByWord
        ) == nil)
        #expect(!libraryNames.isEmpty)
    }

    @Test func pendingPictureIsNotADrawnPicture() {
        let pendingReference = ScreenDrawingPictureReference(storedName: ScreenDrawingPictureReference.pendingDrawnPrefix + "piston")
        #expect(pendingReference == .symbol("drawing:piston"))
    }
}
