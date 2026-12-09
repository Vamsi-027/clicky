//
//  ScreenDrawingConductor.swift
//  leanring-buddy
//
//  Plays one drawing reply: reads the script lines as they stream in,
//  speaks each say(...) line, and draws the marks written after it while
//  that line is being spoken, so the pen moves with the voice.
//
//  Timing: each say line is its own speech clip. When the clip is queued,
//  the voice reports when it will start and how long it lasts; the marks of
//  that line are spread across it. Marks written before the first say line
//  go with the first one. A mark that arrives after its line already
//  started is drawn right away (after the previous one).
//
//  Placement: coordinates are pixels of the screenshot the model saw, mapped
//  to the screen like [POINT:x,y] (window crops and user crops included).
//  point(...) and ring(...) then snap onto the real control nearby through
//  Accessibility (PrecisePointingSnapper), when one fits.
//
//  Replies without a drawing block go through the usual spoken-reply path:
//  this only holds back text that might start a block ("`") or a tag ("[").
//

import AppKit
import Foundation

/// Maps a spot in a screenshot the model saw to the real screen.
@MainActor
enum ScreenshotCoordinateMapper {

    /// Screenshot pixels (top-left origin) → AppKit global coordinates
    /// (bottom-left origin of the main display). Clamped to the image.
    static func appKitGlobalPoint(forScreenshotPixelPoint screenshotPixelPoint: CGPoint, in screenCapture: CompanionScreenCapture) -> CGPoint {
        let screenshotWidth = CGFloat(screenCapture.screenshotWidthInPixels)
        let screenshotHeight = CGFloat(screenCapture.screenshotHeightInPixels)
        let displayWidth = CGFloat(screenCapture.displayWidthInPoints)
        let displayHeight = CGFloat(screenCapture.displayHeightInPoints)
        let displayFrame = screenCapture.displayFrame

        let clampedX = max(0, min(screenshotPixelPoint.x, screenshotWidth))
        let clampedY = max(0, min(screenshotPixelPoint.y, screenshotHeight))

        // The part of the display the image shows: the whole display, or a
        // cropped window's frame on it.
        let capturedRegion = screenCapture.capturedRegionInDisplayPointsTopLeftOrigin
            ?? CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)

        let displayLocalX = capturedRegion.minX + clampedX * (capturedRegion.width / screenshotWidth)
        let displayLocalY = capturedRegion.minY + clampedY * (capturedRegion.height / screenshotHeight)

        return CGPoint(
            x: displayLocalX + displayFrame.origin.x,
            y: (displayHeight - displayLocalY) + displayFrame.origin.y
        )
    }

    /// A box in screenshot pixels (top-left corner, size) → AppKit global
    /// rect.
    static func appKitGlobalRect(forScreenshotPixelRect screenshotPixelRect: CGRect, in screenCapture: CompanionScreenCapture) -> CGRect {
        let topLeftCorner = appKitGlobalPoint(forScreenshotPixelPoint: CGPoint(x: screenshotPixelRect.minX, y: screenshotPixelRect.minY), in: screenCapture)
        let bottomRightCorner = appKitGlobalPoint(forScreenshotPixelPoint: CGPoint(x: screenshotPixelRect.maxX, y: screenshotPixelRect.maxY), in: screenCapture)
        return CGRect(
            x: min(topLeftCorner.x, bottomRightCorner.x),
            y: min(topLeftCorner.y, bottomRightCorner.y),
            width: abs(bottomRightCorner.x - topLeftCorner.x),
            height: abs(bottomRightCorner.y - topLeftCorner.y)
        )
    }

    /// The screenshot the model meant: its screen number if given and
    /// valid, else the cursor's screen, else the first (maybe only) image.
    static func screenCapture(forScreenNumber screenNumber: Int?, among screenCaptures: [CompanionScreenCapture]) -> CompanionScreenCapture? {
        if let screenNumber, screenNumber >= 1 && screenNumber <= screenCaptures.count {
            return screenCaptures[screenNumber - 1]
        }
        return screenCaptures.first(where: { $0.isCursorScreen }) ?? screenCaptures.first
    }
}

@MainActor
final class ScreenDrawingConductor {

    /// Snaps a spot (AppKit global) onto the real control there.
    typealias PointSnapper = (_ modelPointInAppKitCoordinates: CGPoint, _ modelLabel: String?) async -> CGPoint
    /// Snaps a box (AppKit global) onto the real control it is around, or
    /// returns it unchanged.
    typealias RectSnapper = (_ modelRectInAppKitCoordinates: CGRect, _ modelLabel: String?) async -> CGRect
    /// Sends the blue cursor to a spot (AppKit global) on a display.
    typealias CursorPointer = (_ targetInAppKitCoordinates: CGPoint, _ displayFrame: CGRect, _ label: String?) -> Void

    /// One say(...) line and the marks drawn while it is spoken.
    private final class SpokenLineBeat {
        var playbackStartDate: Date?
        var playbackDurationInSeconds: TimeInterval = 0
        var marksWaitingForPlayback: [PlacedMark] = []
        /// The earliest start for the next mark that arrives late.
        var nextLateMarkStartDate = Date.distantPast
    }

    /// A mark mapped to the screen, ready to draw.
    private struct PlacedMark {
        let shape: ScreenDrawingMarkShape
        let displayFrame: CGRect
        /// For point(...): where the cursor flies, and its bubble text.
        let cursorTarget: CGPoint?
        let cursorLabel: String?
    }

    private let speechStream: any BuddySpeechStream
    private let screenCaptures: [CompanionScreenCapture]
    private let screenDrawingCanvas: ScreenDrawingCanvas
    private let snapPointToControl: PointSnapper
    private let snapRectToControl: RectSnapper
    private let pointCursor: CursorPointer

    /// Plain replies (no drawing block) are spoken through this, as before.
    let streamedReplySpeechFeeder: StreamedReplySpeechFeeder

    private var replySplitter = ScreenDrawingReplySplitter()
    private let scriptLineContinuation: AsyncStream<String>.Continuation
    private var scriptLineProcessingTask: Task<Void, Never>?
    private var cursorPointingTasks: [Task<Void, Never>] = []

    private var selectedScreenNumber: Int?
    private var spokenLineBeats: [SpokenLineBeat] = []
    private var marksBeforeFirstSpokenLine: [PlacedMark] = []
    private var spokenLines: [String] = []
    private var markDescriptionsForModel: [String] = []

    /// True once the reply turned out to have a drawing block.
    var isDrawingReply: Bool {
        replySplitter.replyKind == .drawing
    }

    init(
        speechStream: any BuddySpeechStream,
        screenCaptures: [CompanionScreenCapture],
        screenDrawingCanvas: ScreenDrawingCanvas,
        snapPointToControl: @escaping PointSnapper,
        snapRectToControl: @escaping RectSnapper,
        pointCursor: @escaping CursorPointer
    ) {
        self.speechStream = speechStream
        self.screenCaptures = screenCaptures
        self.screenDrawingCanvas = screenDrawingCanvas
        self.snapPointToControl = snapPointToControl
        self.snapRectToControl = snapRectToControl
        self.pointCursor = pointCursor
        self.streamedReplySpeechFeeder = StreamedReplySpeechFeeder(speechStream: speechStream)

        // Lines are handled one at a time, in order, because placing a mark
        // can wait briefly on Accessibility (snapping).
        let (scriptLineStream, scriptLineContinuation) = AsyncStream<String>.makeStream()
        self.scriptLineContinuation = scriptLineContinuation
        scriptLineProcessingTask = Task { [weak self] in
            for await scriptLine in scriptLineStream {
                guard !Task.isCancelled, let self else { break }
                await self.handleScriptLine(scriptLine)
            }
        }
    }

    // MARK: - Streaming

    /// Call with the full reply text received so far.
    func handleAccumulatedReplyText(_ accumulatedReplyText: String) {
        let newBlockLines = replySplitter.takeNewBlockLines(fromAccumulatedReplyText: accumulatedReplyText, isReplyComplete: false)
        // Speech before a block (or a whole plain reply) streams as usual,
        // holding back anything from a "`" or "[" on.
        streamedReplySpeechFeeder.handleAccumulatedReplyText(
            ScreenDrawingReplySplitter.speakablePrefixOfPlainReply(accumulatedReplyText)
        )
        for newBlockLine in newBlockLines {
            scriptLineContinuation.yield(newBlockLine)
        }
    }

    /// For a drawing reply: hands out the last lines, waits until every
    /// line is placed, draws marks that never got a spoken line, and lets
    /// the voice finish. Returns the text for the conversation history.
    /// Plain replies are finished by the caller through
    /// `streamedReplySpeechFeeder` instead.
    func finishDrawingReply(fullResponseText: String) async -> String {
        let lastBlockLines = replySplitter.takeNewBlockLines(fromAccumulatedReplyText: fullResponseText, isReplyComplete: true)
        for lastBlockLine in lastBlockLines {
            scriptLineContinuation.yield(lastBlockLine)
        }
        scriptLineContinuation.finish()
        await scriptLineProcessingTask?.value
        guard !Task.isCancelled else { return "" }

        // A script with marks but no say(...) at all: draw them now.
        if spokenLineBeats.isEmpty && !marksBeforeFirstSpokenLine.isEmpty {
            scheduleMarks(marksBeforeFirstSpokenLine, startingAt: Date(), spacingInSeconds: 0.45)
            marksBeforeFirstSpokenLine.removeAll()
        }

        // Anything said before the block was already pushed; this speaks
        // any part of it that was held back and closes the voice stream.
        streamedReplySpeechFeeder.finishReply(finalSpokenText: replySplitter.spokenTextBeforeBlock)

        print("✏️ Screen drawing: \(spokenLines.count) spoken lines, \(markDescriptionsForModel.count) marks")
        return spokenTextForHistory
    }

    /// Stops drawing (a new question started). Marks already on screen are
    /// erased by the caller.
    func cancel() {
        scriptLineContinuation.finish()
        scriptLineProcessingTask?.cancel()
        for cursorPointingTask in cursorPointingTasks {
            cursorPointingTask.cancel()
        }
        cursorPointingTasks.removeAll()
    }

    /// What was said, plus a short note of what was drawn, so a follow-up
    /// question about "the circled thing" makes sense to the model.
    private var spokenTextForHistory: String {
        let spokenText = ([replySplitter.spokenTextBeforeBlock] + spokenLines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !markDescriptionsForModel.isEmpty else { return spokenText }
        return spokenText + " (drawn on screen: " + markDescriptionsForModel.joined(separator: ", ") + ")"
    }

    // MARK: - Script Lines

    private func handleScriptLine(_ scriptLine: String) async {
        switch ScreenDrawingLineParser.parse(scriptLine) {
        case .ignored(let reason):
            if reason != "blank" {
                print("✏️ Screen drawing: skipped line (\(reason))")
            }
        case .prose(let proseText):
            startSpokenLine(proseText)
        case .command(let command):
            await handleCommand(command)
        }
    }

    private func handleCommand(_ command: ScreenDrawingCommand) async {
        switch command {
        case .say(let spokenText):
            startSpokenLine(spokenText)
        case .onScreen(let screenNumber):
            selectedScreenNumber = screenNumber
        case .clearDrawing:
            screenDrawingCanvas.eraseAllMarks()
        default:
            guard let placedMark = await placeMark(for: command) else { return }
            guard !Task.isCancelled else { return }
            markDescriptionsForModel.append(placedMark.shape.descriptionForModel)
            addPlacedMark(placedMark)
        }
    }

    private func startSpokenLine(_ spokenText: String) {
        let spokenLineBeat = SpokenLineBeat()
        if spokenLineBeats.isEmpty {
            spokenLineBeat.marksWaitingForPlayback = marksBeforeFirstSpokenLine
            marksBeforeFirstSpokenLine.removeAll()
        }
        spokenLineBeats.append(spokenLineBeat)
        spokenLines.append(spokenText)

        speechStream.pushSpokenLine(spokenText) { [weak self, weak spokenLineBeat] playbackStartDate, playbackDurationInSeconds in
            guard let self, let spokenLineBeat else { return }
            self.spokenLinePlaybackScheduled(spokenLineBeat, playbackStartDate: playbackStartDate, playbackDurationInSeconds: playbackDurationInSeconds)
        }
    }

    private func addPlacedMark(_ placedMark: PlacedMark) {
        guard let currentSpokenLineBeat = spokenLineBeats.last else {
            marksBeforeFirstSpokenLine.append(placedMark)
            return
        }
        guard currentSpokenLineBeat.playbackStartDate != nil else {
            currentSpokenLineBeat.marksWaitingForPlayback.append(placedMark)
            return
        }
        // Its line is already being spoken: draw it now, after the previous
        // mark of that line.
        let lateMarkStartDate = max(Date(), currentSpokenLineBeat.nextLateMarkStartDate)
        currentSpokenLineBeat.nextLateMarkStartDate = lateMarkStartDate.addingTimeInterval(0.4)
        scheduleMarks([placedMark], startingAt: lateMarkStartDate, spacingInSeconds: 0)
    }

    private func spokenLinePlaybackScheduled(_ spokenLineBeat: SpokenLineBeat, playbackStartDate: Date, playbackDurationInSeconds: TimeInterval) {
        guard !Task.isCancelled, scriptLineProcessingTask?.isCancelled != true else { return }
        spokenLineBeat.playbackStartDate = playbackStartDate
        spokenLineBeat.playbackDurationInSeconds = playbackDurationInSeconds

        let waitingMarks = spokenLineBeat.marksWaitingForPlayback
        spokenLineBeat.marksWaitingForPlayback.removeAll()
        let markSpacingInSeconds = Self.markSpacing(forMarkCount: waitingMarks.count, spokenLineDurationInSeconds: playbackDurationInSeconds)
        scheduleMarks(waitingMarks, startingAt: playbackStartDate, spacingInSeconds: markSpacingInSeconds)
        spokenLineBeat.nextLateMarkStartDate = playbackStartDate.addingTimeInterval(markSpacingInSeconds * Double(waitingMarks.count))
    }

    /// Marks of one line are spread over most of it, but never so tight
    /// that strokes pile up or so loose that the last one lags far behind.
    nonisolated static func markSpacing(forMarkCount markCount: Int, spokenLineDurationInSeconds: TimeInterval) -> TimeInterval {
        guard markCount > 1 else { return 0 }
        let evenSpacing = spokenLineDurationInSeconds * 0.8 / Double(markCount)
        return min(1.2, max(0.3, evenSpacing))
    }

    private func scheduleMarks(_ placedMarks: [PlacedMark], startingAt firstStartDate: Date, spacingInSeconds: TimeInterval) {
        for (markIndex, placedMark) in placedMarks.enumerated() {
            let markStartDate = firstStartDate.addingTimeInterval(spacingInSeconds * Double(markIndex))

            if let cursorTarget = placedMark.cursorTarget {
                // The cursor flies first; its ring is drawn as it lands.
                let pointCursor = self.pointCursor
                let cursorPointingTask = Task { @MainActor in
                    let secondsUntilStart = markStartDate.timeIntervalSinceNow
                    if secondsUntilStart > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(secondsUntilStart * 1_000_000_000))
                    }
                    guard !Task.isCancelled else { return }
                    pointCursor(cursorTarget, placedMark.displayFrame, placedMark.cursorLabel)
                }
                cursorPointingTasks.append(cursorPointingTask)
                screenDrawingCanvas.addMark(
                    shape: placedMark.shape,
                    drawStartDate: markStartDate.addingTimeInterval(0.6),
                    revealDurationInSeconds: Self.revealDuration(for: placedMark.shape)
                )
            } else {
                screenDrawingCanvas.addMark(
                    shape: placedMark.shape,
                    drawStartDate: markStartDate,
                    revealDurationInSeconds: Self.revealDuration(for: placedMark.shape)
                )
            }
        }
    }

    /// How long the pen takes on each kind of mark.
    nonisolated static func revealDuration(for markShape: ScreenDrawingMarkShape) -> TimeInterval {
        switch markShape {
        case .pointRing:
            return 0.4
        case .ring:
            return 0.65
        case .highlight:
            return 0.5
        case .underline:
            return 0.45
        case .arrow:
            return 0.7
        case .label:
            return 0.5
        case .stepNumber:
            return 0.3
        }
    }

    // MARK: - Placing Marks

    /// Maps a mark's screenshot coordinates onto the screen, and snaps
    /// pointing and rings to the real control. Nil when there is no
    /// screenshot to map from (the model drew without seeing the screen).
    private func placeMark(for command: ScreenDrawingCommand) async -> PlacedMark? {
        guard let screenCapture = ScreenshotCoordinateMapper.screenCapture(forScreenNumber: selectedScreenNumber, among: screenCaptures) else {
            print("✏️ Screen drawing: no screenshot was sent, so the mark was skipped")
            return nil
        }
        let displayFrame = screenCapture.displayFrame

        func mappedPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            ScreenshotCoordinateMapper.appKitGlobalPoint(forScreenshotPixelPoint: CGPoint(x: x, y: y), in: screenCapture)
        }
        func mappedRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            ScreenshotCoordinateMapper.appKitGlobalRect(forScreenshotPixelRect: CGRect(x: x, y: y, width: width, height: height), in: screenCapture)
        }

        switch command {
        case .point(let x, let y, let label):
            let snappedPoint = await snapPointToControl(mappedPoint(x, y), label)
            return PlacedMark(shape: .pointRing(center: snappedPoint), displayFrame: displayFrame, cursorTarget: snappedPoint, cursorLabel: label)

        case .ring(let x, let y, let width, let height, let label):
            let snappedRect = await snapRectToControl(mappedRect(x, y, width, height), label)
            return PlacedMark(shape: .ring(rect: snappedRect, label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .highlight(let x, let y, let width, let height):
            return PlacedMark(shape: .highlight(rect: mappedRect(x, y, width, height)), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .underline(let x, let y, let width):
            let mappedStart = mappedPoint(x, y)
            let mappedEnd = mappedPoint(x + width, y)
            return PlacedMark(shape: .underline(start: mappedStart, width: max(4, mappedEnd.x - mappedStart.x)), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .arrow(let fromX, let fromY, let toX, let toY, let label):
            return PlacedMark(shape: .arrow(from: mappedPoint(fromX, fromY), to: mappedPoint(toX, toY), label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .label(let x, let y, let text):
            return PlacedMark(shape: .label(topLeft: mappedPoint(x, y), text: text), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .stepNumber(let x, let y, let number):
            return PlacedMark(shape: .stepNumber(center: mappedPoint(x, y), number: number), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .say, .onScreen, .clearDrawing:
            return nil
        }
    }
}

/// When a ring the model drew should move onto the control Accessibility
/// found at its center.
nonisolated enum ScreenDrawingRingSnapping {

    /// The control must be centered inside the model's box (with some slack,
    /// since the model's box is rough) and about the same size: not a tiny
    /// icon inside a big ring around a whole panel, and not a whole toolbar
    /// around a small ring.
    static func shouldSnapRing(modelRect: CGRect, toControlFrame controlFrame: CGRect) -> Bool {
        guard modelRect.width > 0, modelRect.height > 0,
              controlFrame.width > 0, controlFrame.height > 0 else {
            return false
        }
        let centerSlack = max(16, max(modelRect.width, modelRect.height) * 0.25)
        let modelRectWithSlack = modelRect.insetBy(dx: -centerSlack, dy: -centerSlack)
        guard modelRectWithSlack.contains(CGPoint(x: controlFrame.midX, y: controlFrame.midY)) else {
            return false
        }
        let modelArea = max(400, modelRect.width * modelRect.height)
        let controlArea = controlFrame.width * controlFrame.height
        let areaRatio = controlArea / modelArea
        return areaRatio >= 0.25 && areaRatio <= 4
    }
}
