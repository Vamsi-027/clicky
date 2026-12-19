//
//  ScreenDrawingScriptTests.swift
//  leanring-buddyTests
//
//  Checks how drawing replies are read: script lines, streaming block
//  splitting, coordinate mapping, mark pacing and ring snapping.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct ScreenDrawingScriptTests {

    // MARK: - Line Parsing

    @Test func parsesSayLine() {
        #expect(ScreenDrawingLineParser.parse(#"say("open the source control menu")"#)
            == .command(.say(spokenText: "open the source control menu")))
    }

    @Test func parsesRingWithLabel() {
        #expect(ScreenDrawingLineParser.parse(#"ring(285, 11, 120, 22, "Source Control")"#)
            == .command(.ring(x: 285, y: 11, width: 120, height: 22, label: "Source Control")))
    }

    @Test func toleratesSemicolonsSingleQuotesAndCommasInsideText() {
        #expect(ScreenDrawingLineParser.parse("say('first this, then that');")
            == .command(.say(spokenText: "first this, then that")))
    }

    @Test func keepsEscapedQuotesInText() {
        #expect(ScreenDrawingLineParser.parse(#"label(10, 20, "the \"run\" button")"#)
            == .command(.label(x: 10, y: 20, text: #"the "run" button"#)))
    }

    @Test func connectIsAnArrow() {
        #expect(ScreenDrawingLineParser.parse(#"connect(1, 2, 3, 4, "Commit")"#)
            == .command(.arrow(fromX: 1, fromY: 2, toX: 3, toY: 4, label: "Commit")))
    }

    @Test func pointWithoutLabelAndNamedScreenArgument() {
        #expect(ScreenDrawingLineParser.parse("point(300, 64)") == .command(.point(x: 300, y: 64, label: nil)))
        #expect(ScreenDrawingLineParser.parse("onScreen(screen: 2)") == .command(.onScreen(screenNumber: 2)))
    }

    @Test func numberBadge() {
        #expect(ScreenDrawingLineParser.parse("num(40, 50, 2)") == .command(.stepNumber(x: 40, y: 50, number: 2)))
    }

    @Test func malformedOrUnknownCallsAreIgnored() {
        if case .ignored = ScreenDrawingLineParser.parse("ring(1, 2)") {} else { Issue.record("ring with too few numbers should be ignored") }
        if case .ignored = ScreenDrawingLineParser.parse("explode(1, 2)") {} else { Issue.record("unknown call should be ignored") }
        if case .ignored = ScreenDrawingLineParser.parse(#"say("never closed)"#) {} else { Issue.record("unclosed quote should be ignored") }
        if case .ignored = ScreenDrawingLineParser.parse("const x = 5;") {} else { Issue.record("code should be ignored") }
        if case .ignored = ScreenDrawingLineParser.parse("// a comment") {} else { Issue.record("comment should be ignored") }
    }

    @Test func plainSentenceInsideBlockIsSpoken() {
        #expect(ScreenDrawingLineParser.parse("click the blue button up top") == .prose("click the blue button up top"))
    }

    // MARK: - Phase 2 Marks And Options

    @Test func parsesFrameTraceWriteAndSticky() {
        #expect(ScreenDrawingLineParser.parse(#"frame(10, 20, 300, 200, "sidebar")"#)
            == .command(.frame(x: 10, y: 20, width: 300, height: 200, label: "sidebar")))
        #expect(ScreenDrawingLineParser.parse(#"trace(0, 0, 10, 5, 20, 0, "peak")"#)
            == .command(.trace(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 5), CGPoint(x: 20, y: 0)], label: "peak")))
        #expect(ScreenDrawingLineParser.parse(#"write(40, 50, "three steps left")"#)
            == .command(.write(x: 40, y: 50, text: "three steps left")))
        #expect(ScreenDrawingLineParser.parse(#"sticky(40, 50, "tip: hold shift")"#)
            == .command(.sticky(x: 40, y: 50, text: "tip: hold shift")))
    }

    @Test func parsesCheckCrossAndSpotlight() {
        #expect(ScreenDrawingLineParser.parse("check(5, 6)") == .command(.check(x: 5, y: 6)))
        #expect(ScreenDrawingLineParser.parse("cross(5, 6)") == .command(.cross(x: 5, y: 6)))
        #expect(ScreenDrawingLineParser.parse("spotlight(1, 2, 30, 40)") == .command(.spotlight(x: 1, y: 2, width: 30, height: 40)))
    }

    @Test func traceNeedsTwoPoints() {
        if case .ignored = ScreenDrawingLineParser.parse("trace(1, 2)") {} else { Issue.record("one point is not a trace") }
    }

    @Test func markOptionsAreReadByName() {
        let parsedLine = ScreenDrawingLineParser.parse(#"ring(10, 20, 80, 24, "save", id: "save", color: "red", screen: 2)"#)
        var expectedOptions = ScreenDrawingMarkOptions()
        expectedOptions.markIdentifier = "save"
        expectedOptions.inkColor = .red
        expectedOptions.screenNumber = 2
        #expect(parsedLine == .command(.ring(x: 10, y: 20, width: 80, height: 24, label: "save"), options: expectedOptions))
    }

    @Test func eraseAndRecolorByName() {
        #expect(ScreenDrawingLineParser.parse(#"erase("save")"#) == .command(.eraseMark(markIdentifier: "save")))
        #expect(ScreenDrawingLineParser.parse(#"erase(id: "save")"#) == .command(.eraseMark(markIdentifier: "save")))
        #expect(ScreenDrawingLineParser.parse("erase()") == .command(.clearDrawing))
        #expect(ScreenDrawingLineParser.parse(#"color("save", "green")"#) == .command(.recolorMark(markIdentifier: "save", inkColor: .green)))
        if case .ignored = ScreenDrawingLineParser.parse(#"color("save", "plaid")"#) {} else { Issue.record("unknown color should be ignored") }
    }

    @Test func checkIsGreenAndCrossIsRedByDefault() {
        #expect(ScreenDrawingConductor.defaultInkColor(for: .check(center: .zero)) == .green)
        #expect(ScreenDrawingConductor.defaultInkColor(for: .cross(center: .zero)) == .red)
        #expect(ScreenDrawingConductor.defaultInkColor(for: .frame(rect: .zero, label: nil)) == .blue)
    }

    @Test func canvasErasesAndRecolorsNamedMarks() async {
        let screenDrawingCanvas = ScreenDrawingCanvas()
        screenDrawingCanvas.addMark(shape: .check(center: .zero), drawStartDate: Date(), revealDurationInSeconds: 0.1, markIdentifier: "a")
        screenDrawingCanvas.addMark(shape: .cross(center: .zero), drawStartDate: Date(), revealDurationInSeconds: 0.1, markIdentifier: "b")
        #expect(screenDrawingCanvas.recolorMark(withIdentifier: "a", to: .purple))
        #expect(screenDrawingCanvas.marks.first?.inkColor == .purple)
        #expect(!screenDrawingCanvas.recolorMark(withIdentifier: "missing", to: .red))

        #expect(screenDrawingCanvas.eraseMark(withIdentifier: "b"))
        try? await Task.sleep(nanoseconds: UInt64((ScreenDrawingCanvas.eraseDurationInSeconds + 0.2) * 1_000_000_000))
        #expect(screenDrawingCanvas.marks.map(\.markIdentifier) == ["a"])
        screenDrawingCanvas.removeAllMarksNow()
    }

    @Test func smoothTracePassesThroughItsPoints() {
        let tracePath = ScreenDrawingMarkPathBuilder.smoothPath(through: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 40), CGPoint(x: 100, y: 0)])
        let traceBounds = tracePath.boundingRect
        #expect(traceBounds.minX <= 0.5 && traceBounds.maxX >= 99.5)
        #expect(traceBounds.maxY >= 39.5)
    }

    // MARK: - Streaming Block Splitting

    @Test func handsOutOnlyCompleteLinesWhileStreaming() {
        var replySplitter = ScreenDrawingReplySplitter()
        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "``", isReplyComplete: false).isEmpty)
        #expect(replySplitter.replyKind == .undecided)

        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"hi", isReplyComplete: false).isEmpty)
        #expect(replySplitter.replyKind == .drawing)

        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"hi\")\nring(1,", isReplyComplete: false) == [#"say("hi")"#])

        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"hi\")\nring(1, 2, 3, 4)\n```\nignored", isReplyComplete: false)
            == ["ring(1, 2, 3, 4)", ""])
        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"hi\")\nring(1, 2, 3, 4)\n```\nignored", isReplyComplete: true).isEmpty)
    }

    @Test func lastLineWithoutNewlineIsHandedOutWhenReplyCompletes() {
        var replySplitter = ScreenDrawingReplySplitter()
        _ = replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"a\")\npoint(1, 2)", isReplyComplete: false)
        #expect(replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "```draw\nsay(\"a\")\npoint(1, 2)", isReplyComplete: true) == ["point(1, 2)"])
    }

    @Test func plainReplyIsPlainSpeechAndKeepsSpeechBeforeBlock() {
        var plainReplySplitter = ScreenDrawingReplySplitter()
        _ = plainReplySplitter.takeNewBlockLines(fromAccumulatedReplyText: "html is the skeleton of a page. [POINT:none]", isReplyComplete: true)
        #expect(plainReplySplitter.replyKind == .plainSpeech)

        var mixedReplySplitter = ScreenDrawingReplySplitter()
        let lines = mixedReplySplitter.takeNewBlockLines(fromAccumulatedReplyText: "sure thing.\n```draw\nsay(\"look here\")\n```", isReplyComplete: true)
        #expect(mixedReplySplitter.replyKind == .drawing)
        #expect(mixedReplySplitter.spokenTextBeforeBlock == "sure thing.")
        #expect(lines == [#"say("look here")"#, ""])
    }

    @Test func codeBlockInPlainAnswerIsNotADrawing() {
        var replySplitter = ScreenDrawingReplySplitter()
        let lines = replySplitter.takeNewBlockLines(fromAccumulatedReplyText: "try this:\n```swift\nlet x = 1\n```", isReplyComplete: true)
        #expect(lines.isEmpty)
        #expect(replySplitter.replyKind == .plainSpeech)
    }

    @Test func speakablePrefixStopsAtFenceOrTag() {
        #expect(ScreenDrawingReplySplitter.speakablePrefixOfPlainReply("one. two [POINT:1,2]") == "one. two ")
        #expect(ScreenDrawingReplySplitter.speakablePrefixOfPlainReply("ok\n``") == "ok\n")
        #expect(ScreenDrawingReplySplitter.speakablePrefixOfPlainReply("all plain") == "all plain")
    }

    // MARK: - Mapping, Pacing, Snapping

    @Test func mapsScreenshotPixelsToAppKitGlobalCoordinates() {
        // A 1000x500 pt display at the origin, sent as a 2000x1000 px image.
        let screenCapture = CompanionScreenCapture(
            imageData: Data(),
            label: "screen 1",
            isCursorScreen: true,
            displayWidthInPoints: 1000,
            displayHeightInPoints: 500,
            displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500),
            screenshotWidthInPixels: 2000,
            screenshotHeightInPixels: 1000
        )
        // Top-left of the image is the display's top-left (AppKit y = 500).
        #expect(ScreenshotCoordinateMapper.appKitGlobalPoint(forScreenshotPixelPoint: .zero, in: screenCapture) == CGPoint(x: 0, y: 500))
        let mappedRect = ScreenshotCoordinateMapper.appKitGlobalRect(
            forScreenshotPixelRect: CGRect(x: 200, y: 100, width: 400, height: 200),
            in: screenCapture
        )
        #expect(mappedRect == CGRect(x: 100, y: 350, width: 200, height: 100))
    }

    @Test func mapsThroughACroppedWindow() {
        // The image is a 400x300 pt window at (100, 50) on the display.
        var screenCapture = CompanionScreenCapture(
            imageData: Data(),
            label: "window",
            isCursorScreen: true,
            displayWidthInPoints: 1000,
            displayHeightInPoints: 500,
            displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500),
            screenshotWidthInPixels: 800,
            screenshotHeightInPixels: 600
        )
        screenCapture.capturedRegionInDisplayPointsTopLeftOrigin = CGRect(x: 100, y: 50, width: 400, height: 300)
        #expect(ScreenshotCoordinateMapper.appKitGlobalPoint(forScreenshotPixelPoint: CGPoint(x: 800, y: 600), in: screenCapture)
            == CGPoint(x: 500, y: 300))
    }

    @Test func marksOfOneLineAreSpreadButNotTooTight() {
        #expect(ScreenDrawingConductor.markSpacing(forMarkCount: 1, spokenLineDurationInSeconds: 3) == 0)
        #expect(ScreenDrawingConductor.markSpacing(forMarkCount: 2, spokenLineDurationInSeconds: 3) == 1.2)
        #expect(ScreenDrawingConductor.markSpacing(forMarkCount: 4, spokenLineDurationInSeconds: 1) == 0.3)
    }

    @Test func ringSnapsOnlyOntoASimilarControlAtItsCenter() {
        let modelRing = CGRect(x: 100, y: 100, width: 100, height: 24)
        #expect(ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 104, y: 98, width: 90, height: 26)))
        // A whole toolbar is far bigger than the ring.
        #expect(!ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 0, y: 90, width: 900, height: 50)))
        // A control well away from the ring.
        #expect(!ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 400, y: 100, width: 100, height: 24)))
    }

    @Test func ringFollowsAControlFoundByNameEvenOffCenter() {
        let modelRing = CGRect(x: 100, y: 100, width: 100, height: 24)
        // The model's box missed, but the control's name matches: ring it.
        #expect(ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 300, y: 160, width: 90, height: 26), labelMatchScore: 1))
        // Still never a whole panel far bigger than the box.
        #expect(!ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 0, y: 0, width: 600, height: 400), labelMatchScore: 1))
        // A weak name match keeps the old center rule.
        #expect(!ScreenDrawingRingSnapping.shouldSnapRing(modelRect: modelRing, toControlFrame: CGRect(x: 300, y: 160, width: 90, height: 26), labelMatchScore: 0.5))
    }

    @Test func wobbleIsStableForTheSameSeed() {
        let ringShape = ScreenDrawingMarkShape.ring(rect: CGRect(x: 10, y: 10, width: 100, height: 30), label: nil)
        let firstPath = ScreenDrawingMarkPathBuilder.strokePath(for: ringShape, wobbleSeed: 42)
        let secondPath = ScreenDrawingMarkPathBuilder.strokePath(for: ringShape, wobbleSeed: 42)
        #expect(firstPath?.description == secondPath?.description)
        // The loop goes around the box, outside it.
        let ringBounds = firstPath?.boundingRect ?? .zero
        #expect(ringBounds.minX < 10 && ringBounds.maxX > 110)
    }
}
