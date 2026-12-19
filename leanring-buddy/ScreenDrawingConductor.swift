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
//  Accessibility (PrecisePointingSnapper), when one fits; highlight(...) and
//  underline(...) snap onto the real line of text, and notes move off what
//  is already marked (ScreenDrawingPlacement.swift).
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
    static func screenCapture(forScreenNumber screenNumber: Int?, among allScreenCaptures: [CompanionScreenCapture]) -> CompanionScreenCapture? {
        // A recorded reference picture is not a place on screen.
        let screenCaptures = allScreenCaptures.filter { !$0.isRecordedReferencePicture }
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
    /// Page tour: scrolls the page back to where a screenshot was taken.
    /// Returns how far the page still sits from its screenshot once it
    /// settled (points; positive = page further down).
    typealias PageScroller = (_ pageTourScrollPosition: PageTourScrollPosition) async -> CGFloat

    /// How long marks wait after a scrollTo(n) starts, so they appear once
    /// the page has arrived (scrolling plus a check takes about this long).
    static let marksWaitAfterPageScrollInSeconds: TimeInterval = 0.9

    /// One say(...) line and the marks drawn while it is spoken.
    private final class SpokenLineBeat {
        var playbackStartDate: Date?
        var playbackDurationInSeconds: TimeInterval = 0
        var marksWaitingForPlayback: [PlacedMark] = []
        /// The earliest start for the next mark that arrives late.
        var nextLateMarkStartDate = Date.distantPast
        /// The words, for guessing how long they take to say.
        var spokenText = ""
        /// Whiteboard lines draw their marks one after another instead of
        /// squeezing them into the words, and the next line waits for them.
        var hasBoardMarks = false
        /// Every mark of this line in order (also ones drawn late), for
        /// working out how long its drawing takes.
        var allPlacedMarks: [PlacedMark] = []
        /// A storyboard beat: earlier notes dim when this line starts.
        var dimsEarlierNotesAtStart = false
    }

    /// A mark mapped to the screen, ready to draw, or a change to marks
    /// already drawn (erase or recolor one), timed like a mark.
    private struct PlacedMark {
        /// Nil for a change to marks already drawn.
        let shape: ScreenDrawingMarkShape?

        /// How long the pen takes on it (a short beat for a change).
        var revealSeconds: TimeInterval {
            guard let shape else { return 0.15 }
            return ScreenDrawingConductor.revealDuration(for: shape)
        }

        var revealAndHoldSeconds: TimeInterval {
            revealSeconds + holdsFollowingMarksForSeconds
        }
        let displayFrame: CGRect
        /// For point(...): where the cursor flies, and its bubble text.
        let cursorTarget: CGPoint?
        let cursorLabel: String?
        var inkColor: ScreenDrawingInkColor = .blue
        /// Any color beyond the six inks (`color: "#0FA3A3"`).
        var customInkColor: ScreenDrawingRGBColor? = nil
        /// The name the model gave the mark (`id: "save"`), if any.
        var markIdentifier: String? = nil
        /// For erase("id") and color("id", "red"): runs on the canvas when
        /// this step's turn comes.
        var canvasActionAtStart: ((ScreenDrawingCanvas) -> Void)? = nil
        /// For scrollTo(n): the part of the page to bring back when this
        /// step's turn comes.
        var pageScrollPositionAtStart: PageTourScrollPosition? = nil
        /// The marks after this step wait this long (a scroll in progress).
        var holdsFollowingMarksForSeconds: TimeInterval = 0
        /// Drawn on a page tour screenshot: placed only once the page has
        /// scrolled there (moved by where it really landed, then snapped
        /// to the real control, which is on screen by then).
        var isOnPageTourScreen = false
        /// A walkthrough target(...): the drawing stays up until the user
        /// clicks (or the walkthrough ends) instead of fading after 3 s.
        var isWalkthroughClickTarget = false
        /// On a whiteboard: the cursor flies beside the thing Clicky is
        /// talking about (no bubble) while it is drawn, like in the launch
        /// video, instead of the pen waiting for a point(...) flight.
        var cursorRidesAlong = false
        /// On a whiteboard: the board's drawing area, so the camera and a
        /// page turn move this mark with the board.
        var boardContentFrame: CGRect? = nil
        /// A thing on a turned page: it slides in from the right.
        var slidesInWithPageTurn = false
        /// The question pill and the soft scene behind the card stay when
        /// the lesson turns its page.
        var staysThroughPageTurns = false
    }

    private let speechStream: any BuddySpeechStream
    private let screenCaptures: [CompanionScreenCapture]
    private let screenDrawingCanvas: ScreenDrawingCanvas
    private let snapPointToControl: PointSnapper
    private let snapRectToControl: RectSnapper
    private let pointCursor: CursorPointer
    /// Read when each mark starts, so flipping the panel switch mid-answer
    /// takes effect right away.
    private let shouldPlayPenSounds: () -> Bool
    /// Nil unless this answer is a page tour.
    private let scrollPageToPosition: PageScroller?

    /// Plain replies (no drawing block) are spoken through this, as before.
    let streamedReplySpeechFeeder: StreamedReplySpeechFeeder

    private var replySplitter = ScreenDrawingReplySplitter()
    /// Seconds added before the next spoken line (pause(...)).
    private var extraPauseBeforeNextSpokenLineInSeconds: TimeInterval = 0
    /// Turns story(...) and beat(...) lines into board lines
    /// (ScreenDrawingStoryboard.swift).
    private let storyboardCompiler = ScreenDrawingStoryboardCompiler()
    private let scriptLineContinuation: AsyncStream<String>.Continuation
    private var scriptLineProcessingTask: Task<Void, Never>?
    /// Cursor flights, sounds and erase/recolor changes waiting for their
    /// moment in the voice.
    private var scheduledStepTasks: [Task<Void, Never>] = []
    /// The latest page tour scroll; its result says how far the page
    /// landed from its screenshot. Page tour marks wait for it.
    private var pageScrollTaskInFlight: Task<CGFloat, Never>?

    private var selectedScreenNumber: Int?
    private var spokenLineBeats: [SpokenLineBeat] = []
    private var marksBeforeFirstSpokenLine: [PlacedMark] = []
    /// After a scrollTo(n), the scroll and the marks of that part of the
    /// page wait for the next say line, so they play with the words about
    /// it instead of during the previous line.
    private var isNewPageSectionWaitingForSpokenLine = false
    private var marksWaitingForNewPageSectionLine: [PlacedMark] = []
    private var spokenLines: [String] = []
    private var markDescriptionsForModel: [String] = []
    /// What this reply has marked so far (AppKit global), so notes placed
    /// later go beside those things instead of over them.
    private var occupiedMarkFrames: [CGRect] = []
    /// The whiteboard card open right now: marks after board(...) are
    /// placed in its units until endBoard(), onScreen(n), scrollTo(n) or
    /// clear().
    private var activeBoardLayout: ScreenDrawingBoardLayout?
    /// The open board's grid for named boxes, and the boxes so far (AppKit
    /// global frames by the name the model gave them).
    private var activeBoardGrid = ScreenDrawingBoardDiagramLayout.gridSize(columnCount: nil, rowCount: nil)
    private var boardBoxFramesByName: [String: CGRect] = [:]
    private var boardBoxTextsByName: [String: String] = [:]
    /// What each named box looks like now, so change(...) knows what it
    /// changes from (and keeps what it leaves out).
    private var boardBoxShapesByName: [String: ScreenDrawingMarkShape] = [:]
    private var boardBoxNamesInOrder: [String] = []
    private var usedBoardGridCells: Set<ScreenDrawingBoardGridCell> = []
    /// Longer lessons: which page of the board this is, and how many the
    /// lesson said it would have.
    private var boardPageNumber = 1
    private var boardPageCount: Int?
    /// The open step list's badge centers (AppKit), for tick(n).
    private var stepListBadgeCenters: [CGPoint] = []
    /// Callouts: how many were drawn (their numbers count up), and the
    /// legend card's reserved column (AppKit) with how many rows are used.
    private var calloutCount = 0
    private var calloutLegendColumnFrame: CGRect?
    private var calloutLegendDisplayFrame: CGRect?
    private var calloutLegendRowsUsed = 0
    /// "from→to" for every link drawn on the open board, so flow(...)
    /// draws the link first only when there isn't one.
    private var linkedBoardBoxPairs: Set<String> = []
    /// Draws a picture of a thing with the model, text only (set by the
    /// companion; nil turns side drawing off, e.g. in the onboarding).
    var drawPictureWithModel: ((String) async -> ScreenDrawingDrawnPicture?)?
    private var pictureDrawingRequestsStarted = 0
    private var pictureWordsBeingDrawn: Set<String> = []
    /// Picture words drawn ahead of their box (a storyboard named them
    /// first), and the boxes waiting for each.
    private var pictureWordsBeingPrefetched: Set<String> = []
    private var boxesWaitingForPrefetchedPicture: [String: [(name: String, shape: ScreenDrawingMarkShape)]] = [:]
    static let maximumPictureDrawingRequestsPerReply = 4
    static let pictureDrawingTimeoutInSeconds: TimeInterval = 25
    /// ask("...") written before board(...): shown when the board opens.
    private var pendingQuestionText: String?
    /// The person's own question, set by the companion for a normal answer:
    /// shown above the reply's first board when the model wrote no ask(...),
    /// so every explainer gets its question pill, not only the ones the
    /// model remembers to ask for.
    var userQuestionForFirstBoard: String?
    /// True once this reply showed a question pill (the model's or the
    /// person's), so a late ask(...) doesn't add a second one.
    private var hasShownQuestionPill = false
    /// picture("heron") … endPicture(): the picture being written, its
    /// checked layers, and how many layers failed the checks.
    private var pictureBeingDrawn: (name: String, checkedLayers: [ScreenDrawingDrawnPicture.Layer], rejectedLayerCount: Int)?
    /// Pictures the model drew in this reply (they win over the library).
    private var drawnPictureNamesThisReply: Set<String> = []
    /// The box the board's camera is pushed into (AppKit), so the cursor
    /// rides beside things where they appear through the camera.
    private var boardCameraTargetFrame: CGRect?

    /// Walkthrough: the control this reply's target(...) rings, which the
    /// user is asked to click next. The last target in a reply wins.
    private var walkthroughClickTarget: WalkthroughClickTarget?
    /// Walkthrough: set by waitForUser(...), with the model's hint if any.
    private var walkthroughManualStepHint: String?
    private var hasWalkthroughManualStep = false
    /// Walkthrough: set by done(...).
    private var isWalkthroughFinished = false

    /// How this reply ends a walkthrough step, if it is one: finished, wait
    /// for a click on a target, or wait for the user to do something by
    /// hand. Nil for an ordinary drawing. Read after `finishDrawingReply`.
    var walkthroughStepEnding: WalkthroughStepEnding? {
        if isWalkthroughFinished {
            return .finished
        }
        if let walkthroughClickTarget {
            return .waitForClick(walkthroughClickTarget)
        }
        if hasWalkthroughManualStep {
            return .waitForUser(hint: walkthroughManualStepHint)
        }
        return nil
    }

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
        pointCursor: @escaping CursorPointer,
        shouldPlayPenSounds: @escaping () -> Bool,
        scrollPageToPosition: PageScroller? = nil
    ) {
        self.speechStream = speechStream
        self.screenCaptures = screenCaptures
        self.screenDrawingCanvas = screenDrawingCanvas
        self.snapPointToControl = snapPointToControl
        self.snapRectToControl = snapRectToControl
        self.pointCursor = pointCursor
        self.shouldPlayPenSounds = shouldPlayPenSounds
        self.scrollPageToPosition = scrollPageToPosition
        self.streamedReplySpeechFeeder = StreamedReplySpeechFeeder(speechStream: speechStream)
        // The picture library is read once, in the background, before the
        // first board needs it.
        ScreenDrawingPictureLibrary.shared.preloadInBackground()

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
        finishDrawnPictureIfAny()

        // A script with marks but no say(...) at all: draw them now.
        if spokenLineBeats.isEmpty && !marksBeforeFirstSpokenLine.isEmpty {
            scheduleMarks(marksBeforeFirstSpokenLine, startingAt: Date(), spacingInSeconds: 0.45)
            marksBeforeFirstSpokenLine.removeAll()
        }
        // A last scrollTo(n), page() or recap(...) with no words after it:
        // play it once the last line has been spoken and its drawing is
        // done. The last line's voice is often still queued behind earlier
        // lines here, so this waits for it to be scheduled first; turning
        // the page right away would erase only what is already drawn, and
        // the pictures of the lines still to come would land on the new page.
        if !marksWaitingForNewPageSectionLine.isEmpty {
            let trailingPageSectionMarks = marksWaitingForNewPageSectionLine
            marksWaitingForNewPageSectionLine.removeAll()
            isNewPageSectionWaitingForSpokenLine = false
            let lastSpokenLineBeat = spokenLineBeats.last
            let trailingPageSectionTask = Task { [weak self] in
                let waitingStartDate = Date()
                while let lastSpokenLineBeat, lastSpokenLineBeat.playbackStartDate == nil {
                    guard !Task.isCancelled else { return }
                    // Speech that never starts (it failed) shouldn't hold the page forever.
                    if Date().timeIntervalSince(waitingStartDate) > Self.trailingPageSectionLongestWaitInSeconds { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                guard !Task.isCancelled, let self else { return }
                let trailingPageSectionStartDate = Self.trailingPageSectionStartDate(
                    lastLinePlaybackStartDate: lastSpokenLineBeat?.playbackStartDate,
                    lastLinePlaybackDurationInSeconds: lastSpokenLineBeat?.playbackDurationInSeconds ?? 0,
                    lastLineDrawingEndDate: lastSpokenLineBeat?.nextLateMarkStartDate ?? .distantPast,
                    now: Date()
                )
                self.scheduleMarks(trailingPageSectionMarks, startingAt: trailingPageSectionStartDate, spacingInSeconds: 0.45)
            }
            scheduledStepTasks.append(trailingPageSectionTask)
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
        for scheduledStepTask in scheduledStepTasks {
            scheduledStepTask.cancel()
        }
        scheduledStepTasks.removeAll()
        pageScrollTaskInFlight?.cancel()
        pageScrollTaskInFlight = nil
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
        // A storyboard line becomes the board lines it stands for, played
        // one by one like lines the model wrote itself.
        let fixNoteCountBefore = storyboardCompiler.fixNotes.count
        if let storyboardLines = storyboardCompiler.expandedScriptLines(forScriptLine: scriptLine) {
            print("✏️ Screen drawing: storyboard line → \(storyboardLines.count) board lines")
            for fixNote in storyboardCompiler.fixNotes.dropFirst(fixNoteCountBefore) {
                print("✏️ Screen drawing: storyboard fix: \(fixNote)")
            }
            // Pictures ready early: every thing the story names gets its
            // picture found, or drawn on the side, before its beat.
            for iconWord in storyboardCompiler.takeIconWordsOfNewThings() {
                prefetchPictureIfMissing(forIconWord: iconWord)
            }
            for storyboardLine in storyboardLines {
                await handleParsedScriptLine(storyboardLine)
            }
            return
        }
        await handleParsedScriptLine(scriptLine)
    }

    private func handleParsedScriptLine(_ scriptLine: String) async {
        switch ScreenDrawingLineParser.parse(scriptLine) {
        case .ignored(let reason):
            if reason != "blank" {
                print("✏️ Screen drawing: skipped line (\(reason))")
            }
        case .prose(let proseText):
            startSpokenLine(proseText)
        case .command(let command, let markOptions):
            await handleCommand(command, markOptions: markOptions)
        }
    }

    private func handleCommand(_ command: ScreenDrawingCommand, markOptions: ScreenDrawingMarkOptions) async {
        // A picture the model forgot to close ends at the next other line.
        switch command {
        case .pictureLayer, .pictureEnd:
            break
        default:
            finishDrawnPictureIfAny()
        }

        switch command {
        case .pictureStart(let pictureName):
            pictureBeingDrawn = (pictureName, [], 0)
        case .pictureLayer(let colorText, let pathData, let strokeWidth):
            guard var currentPicture = pictureBeingDrawn else {
                print("✏️ Screen drawing: layer(...) outside picture(...) was skipped")
                return
            }
            if currentPicture.checkedLayers.count >= ScreenDrawingDrawnPictureRules.maximumLayerCount {
                currentPicture.rejectedLayerCount += 1
            } else if let checkedLayer = ScreenDrawingDrawnPictureRules.validatedLayer(
                colorText: colorText,
                pathData: pathData,
                strokeWidth: strokeWidth
            ) {
                currentPicture.checkedLayers.append(checkedLayer)
            } else {
                currentPicture.rejectedLayerCount += 1
            }
            pictureBeingDrawn = currentPicture
        case .pictureEnd:
            finishDrawnPictureIfAny()
        case .boardQuestion(let questionText):
            let cleanedQuestion = ScreenDrawingQuestionPillLayout.cleanedQuestion(questionText)
            guard !cleanedQuestion.isEmpty else { return }
            if let activeBoardLayout {
                // The board already shows the person's question.
                guard !hasShownQuestionPill else { return }
                addQuestionPill(cleanedQuestion, boardLayout: activeBoardLayout)
            } else {
                pendingQuestionText = cleanedQuestion
            }
        case .boardCameraPush(let boxName):
            moveBoardCamera(intoBoxNamed: boxName)
        case .boardCameraPullBack:
            moveBoardCamera(intoBoxNamed: nil)
        case .say(let spokenText):
            startSpokenLine(spokenText)
        case .onScreen(let screenNumber):
            selectedScreenNumber = screenNumber
            closeBoard()
        case .endBoard:
            closeBoard()
        case .scrollToPageScreen(let screenNumber):
            // The marks after it are drawn on that screenshot either way.
            selectedScreenNumber = screenNumber
            closeBoard()
            // The earlier part's marks fade, so they no longer take space.
            occupiedMarkFrames.removeAll()
            resetCallouts()
            guard scrollPageToPosition != nil,
                  screenCaptures.indices.contains(screenNumber - 1),
                  let pageTourScrollPosition = screenCaptures[screenNumber - 1].pageTourScrollPosition else {
                print("✏️ Screen drawing: scrollTo(\(screenNumber)) has no page position to scroll to; treated as onScreen")
                return
            }
            isNewPageSectionWaitingForSpokenLine = true
            addPlacedMark(PlacedMark(
                shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
                canvasActionAtStart: { screenDrawingCanvas in
                    // The earlier marks belong to the part of the page that
                    // is scrolling away.
                    screenDrawingCanvas.eraseMarksAlreadyStarted()
                },
                pageScrollPositionAtStart: pageTourScrollPosition,
                holdsFollowingMarksForSeconds: Self.marksWaitAfterPageScrollInSeconds
            ))
        case .clearDrawing:
            screenDrawingCanvas.eraseAllMarks()
            occupiedMarkFrames.removeAll()
            resetCallouts()
            closeBoard()
        case .waitForUser(let hint):
            hasWalkthroughManualStep = true
            walkthroughManualStepHint = hint
        case .finishWalkthrough(let spokenText):
            isWalkthroughFinished = true
            if let spokenText, !spokenText.isEmpty {
                startSpokenLine(spokenText)
            }
        case .eraseMark(let markIdentifier):
            addPlacedMark(PlacedMark(
                shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
                canvasActionAtStart: { screenDrawingCanvas in
                    if !screenDrawingCanvas.eraseMark(withIdentifier: markIdentifier) {
                        print("✏️ Screen drawing: erase(\"\(markIdentifier)\") found no mark with that id")
                    }
                }
            ))
        case .thinkingPause(let seconds):
            extraPauseBeforeNextSpokenLineInSeconds += seconds
        case .dimEarlierNotes:
            // Dims when the current line starts speaking, so the new beat's
            // marks are the only bright ones (no wait added to the drawing).
            guard activeBoardLayout != nil, let currentSpokenLineBeat = spokenLineBeats.last else { return }
            if currentSpokenLineBeat.playbackStartDate == nil {
                currentSpokenLineBeat.dimsEarlierNotesAtStart = true
            } else {
                screenDrawingCanvas.dimBoardNoteMarks(startedBefore: Date())
            }
        case .recolorMark(let markIdentifier, let inkColor, let customColor):
            addPlacedMark(PlacedMark(
                shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
                canvasActionAtStart: { screenDrawingCanvas in
                    if !screenDrawingCanvas.recolorMark(withIdentifier: markIdentifier, to: inkColor, customColor: customColor) {
                        print("✏️ Screen drawing: color(\"\(markIdentifier)\") found no mark with that id")
                    }
                }
            ))
        case .boardChart(_, let chartTitle, _, _, _, _) where activeBoardLayout == nil:
            // A chart needs a board: open one named after the chart.
            await placeAndAddMark(for: .board(title: chartTitle), markOptions: ScreenDrawingMarkOptions())
            await placeAndAddMark(for: command, markOptions: markOptions)
        case .boardPage(let title, let columnCount, let rowCount):
            await openNextBoardPage(title: title, columnCount: columnCount, rowCount: rowCount)
        case .boardChange(let name, let newText, let newIconWord, let newLookWord):
            changeBoardBox(named: name, newText: newText, newIconWord: newIconWord, newLookWord: newLookWord)
        case .boardRecap:
            await openNextBoardPage(title: "recap", columnCount: nil, rowCount: nil)
            await placeAndAddMark(for: command, markOptions: markOptions)
        case .boardSteps where activeBoardLayout == nil:
            await placeAndAddMark(for: .board(title: nil), markOptions: ScreenDrawingMarkOptions())
            await placeAndAddMark(for: command, markOptions: markOptions)
        case .boardTable where activeBoardLayout == nil:
            await placeAndAddMark(for: .board(title: nil), markOptions: ScreenDrawingMarkOptions())
            await placeAndAddMark(for: command, markOptions: markOptions)
        case .boardFormula where activeBoardLayout == nil:
            await placeAndAddMark(for: .board(title: nil), markOptions: ScreenDrawingMarkOptions())
            await placeAndAddMark(for: command, markOptions: markOptions)
        case .boardFlow(let fromName, let toName, _) where activeBoardLayout != nil && !hasBoardLink(between: fromName, and: toName):
            // Something can only flow along a line: draw it first.
            await placeAndAddMark(for: .boardLink(fromName: fromName, toName: toName, label: nil), markOptions: markOptions)
            await placeAndAddMark(for: command, markOptions: markOptions)
        default:
            await placeAndAddMark(for: command, markOptions: markOptions)
        }
    }

    /// Places a mark command (screenshot or board coordinates) and queues
    /// it with the spoken line it belongs to.
    private func placeAndAddMark(for command: ScreenDrawingCommand, markOptions: ScreenDrawingMarkOptions) async {
        guard var placedMark = await placeMark(for: command, screenNumberForThisMark: markOptions.screenNumber) else { return }
        guard !Task.isCancelled, let placedShape = placedMark.shape else { return }
        let isWhiteboardMark = activeBoardLayout != nil
        placedMark.isOnPageTourScreen = !isWhiteboardMark && ScreenshotCoordinateMapper.screenCapture(
            forScreenNumber: markOptions.screenNumber ?? selectedScreenNumber,
            among: screenCaptures
        )?.pageTourScrollPosition != nil
        placedMark.inkColor = markOptions.inkColor ?? Self.defaultInkColor(for: placedShape)
        placedMark.customInkColor = markOptions.customColor
        // Free words without a color are Clicky's navy, readable on a board
        // and (with their white casing) on any screen.
        if case .styledText = placedShape, markOptions.inkColor == nil, markOptions.customColor == nil {
            placedMark.customInkColor = .navy
        }
        placedMark.markIdentifier = markOptions.markIdentifier
        if case .boardNote = command {
            placedMark.markIdentifier = ScreenDrawingBoardCaptionStrip.markIdentifier
        }
        if let activeBoardLayout, Self.movesWithBoardCamera(placedShape) {
            placedMark.boardContentFrame = activeBoardLayout.drawingAreaFrame
            placedMark.slidesInWithPageTurn = boardPageNumber > 1
        }
        if case .clickTarget(_, _, _, _, let targetLabel) = command,
           case .ring(let targetRect, _) = placedShape {
            walkthroughClickTarget = WalkthroughClickTarget(
                rectInAppKitCoordinates: targetRect,
                label: targetLabel,
                displayFrame: placedMark.displayFrame
            )
            print("🧭 Walkthrough: target \"\(targetLabel ?? "control")\" placed")
        }
        markDescriptionsForModel.append(placedShape.descriptionForModel)
        addPlacedMark(placedMark)

        // The question written before the board goes up with it.
        if case .board = placedShape, let activeBoardLayout {
            if let pendingQuestionText {
                self.pendingQuestionText = nil
                addQuestionPill(pendingQuestionText, boardLayout: activeBoardLayout)
            } else if !hasShownQuestionPill, let userQuestionForFirstBoard {
                // No ask(...): the first board shows what the person asked.
                let cleanedQuestion = ScreenDrawingQuestionPillLayout.cleanedQuestion(userQuestionForFirstBoard)
                if !cleanedQuestion.isEmpty {
                    addQuestionPill(cleanedQuestion, boardLayout: activeBoardLayout)
                }
            }
        }
    }

    /// Things drawn inside the board's drawing area move with its camera
    /// and its page turns; the card itself, its question, the soft scene
    /// behind it and a tie (which points out at the real screen) don't.
    nonisolated static func movesWithBoardCamera(_ markShape: ScreenDrawingMarkShape) -> Bool {
        switch markShape {
        case .board, .questionPill, .boardBackdrop, .tie, .spotlight:
            return false
        default:
            return true
        }
    }

    /// ask("..."): the question in a navy pill above the open card.
    private func addQuestionPill(_ questionText: String, boardLayout: ScreenDrawingBoardLayout) {
        let pillShape = ScreenDrawingMarkShape.questionPill(
            rect: ScreenDrawingQuestionPillLayout.frame(
                forQuestion: questionText,
                cardFrame: boardLayout.cardFrame,
                displayFrame: boardLayout.displayFrame
            ),
            text: questionText
        )
        hasShownQuestionPill = true
        markDescriptionsForModel.append(pillShape.descriptionForModel)
        var pillMark = PlacedMark(shape: pillShape, displayFrame: boardLayout.displayFrame, cursorTarget: nil, cursorLabel: nil)
        pillMark.staysThroughPageTurns = true
        addPlacedMark(pillMark)
        print("✏️ Screen drawing: question pill \"\(questionText.prefix(40))\"")
    }

    /// zoom("lens") pushes the camera into that box when its turn in the
    /// voice comes; zoomOut() (nil) pulls back to the whole board.
    private func moveBoardCamera(intoBoxNamed boxName: String?) {
        guard let activeBoardLayout else {
            print("✏️ Screen drawing: a camera move outside a board was skipped")
            return
        }
        var targetBoxFrame: CGRect?
        if let boxName {
            guard let targetBox = boardBoxFrame(named: boxName) else { return }
            targetBoxFrame = targetBox.frame
            markDescriptionsForModel.append("zoomed in on \"\(targetBox.name)\"")
        } else {
            markDescriptionsForModel.append("zoomed back out")
        }
        let boardContentFrame = activeBoardLayout.drawingAreaFrame
        boardCameraTargetFrame = targetBoxFrame
        addPlacedMark(PlacedMark(
            shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
            canvasActionAtStart: { screenDrawingCanvas in
                screenDrawingCanvas.moveBoardCamera(boardContentRect: boardContentFrame, toTargetRect: targetBoxFrame)
            },
            // The next thing waits for the camera to arrive.
            holdsFollowingMarksForSeconds: ScreenDrawingBoardCamera.moveDurationInSeconds * 0.6
        ))
        print("✏️ Screen drawing: camera \(boxName.map { "pushes into \"\($0)\"" } ?? "pulls back")")
    }

    /// Where a spot on the open board appears once the camera has moved
    /// (unchanged when it isn't pushed in).
    private func spotThroughBoardCamera(_ boardSpot: CGPoint) -> CGPoint {
        guard let activeBoardLayout, let boardCameraTargetFrame else { return boardSpot }
        let boardContentFrame = activeBoardLayout.drawingAreaFrame
        let settledShot = ScreenDrawingBoardCamera.settledShot(
            for: ScreenDrawingBoardCameraMove(boardContentRect: boardContentFrame, targetRect: boardCameraTargetFrame, startDate: Date()),
            boardContentRect: boardContentFrame
        )
        return ScreenDrawingBoardCamera.pointThroughCamera(boardSpot, shot: settledShot, boardContentRect: boardContentFrame)
    }

    /// endPicture(): keeps the picture if enough of it passed the checks,
    /// for this reply and later ones.
    private func finishDrawnPictureIfAny() {
        guard let finishedDrawing = pictureBeingDrawn else { return }
        pictureBeingDrawn = nil
        guard let drawnPicture = ScreenDrawingDrawnPictureRules.finishedPicture(
            name: finishedDrawing.name,
            checkedLayers: finishedDrawing.checkedLayers
        ) else {
            print("✏️ Screen drawing: drawn picture \"\(finishedDrawing.name)\" skipped (\(finishedDrawing.checkedLayers.count) good layers, \(finishedDrawing.rejectedLayerCount) failed the checks)")
            return
        }
        ScreenDrawingDrawnPictureStore.shared.save(drawnPicture)
        drawnPictureNamesThisReply.insert(drawnPicture.name)
        print("✏️ Screen drawing: drew a picture \"\(drawnPicture.name)\" (\(drawnPicture.layers.count) layers, \(finishedDrawing.rejectedLayerCount) dropped)")
    }

    /// Where a box's picture comes from (hero, this reply's drawing, the
    /// library, an earlier drawing, then an SF Symbol), as the node stores it.
    private func pictureStoredName(forIconWord iconWord: String?, boxStyle: ScreenDrawingBoardBoxStyle? = nil) -> String? {
        // A diamond keeps its shape and shows a small symbol beside its
        // words, so it only takes an SF Symbol this Mac has.
        if boxStyle == .diamond {
            return ScreenDrawingBoardIcons.symbolName(forIconWord: iconWord)
                .flatMap { symbolName in NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) == nil ? nil : symbolName }
        }
        return ScreenDrawingPictureLookup.pictureReference(
            forIconWord: iconWord,
            drawnThisReply: drawnPictureNamesThisReply,
            libraryPictureName: { ScreenDrawingPictureLibrary.shared.pictureName(forIconWord: $0) },
            hasCachedDrawnPicture: { ScreenDrawingDrawnPictureStore.shared.hasPicture(named: $0) },
            symbolExists: { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
        )?.storedName
    }

    /// True when a box's icon word has no detailed picture (no hand-made
    /// one, nothing in the library, nothing drawn before) and Clicky can
    /// still ask for one in this reply.
    private func shouldAskModelToDrawPicture(forIconWord iconWord: String, currentStoredName: String?) -> Bool {
        guard drawPictureWithModel != nil,
              pictureDrawingRequestsStarted < Self.maximumPictureDrawingRequestsPerReply else { return false }
        let normalizedWord = ScreenDrawingDrawnPictureRules.normalizedName(iconWord)
        guard !normalizedWord.isEmpty, !pictureWordsBeingDrawn.contains(normalizedWord) else { return false }
        guard let currentStoredName else { return true }
        // Only a plain SF Symbol is replaced; hero, library and drawn
        // pictures already have the detail.
        guard case .symbol(let symbolName) = ScreenDrawingPictureReference(storedName: currentStoredName) else { return false }
        return ScreenDrawingIllustrations.illustrationName(forSymbolName: symbolName) == nil
    }

    /// Asks the model (text only, off the voice's path) to draw the thing,
    /// checks and saves the picture, then changes the box to it in place if
    /// the box is still on the board. The drawing is held up meanwhile.
    private func askModelToDrawPicture(forIconWord iconWord: String, boxName: String, boxShape: ScreenDrawingMarkShape) {
        guard case .node(let boxFrame, _, _, _, _) = boxShape else { return }
        guard let drawPictureWithModel else { return }
        let normalizedWord = ScreenDrawingDrawnPictureRules.normalizedName(iconWord)
        pictureDrawingRequestsStarted += 1
        pictureWordsBeingDrawn.insert(normalizedWord)
        screenDrawingCanvas.holdAutomaticErase(forReason: "picture-\(normalizedWord)", atMostSeconds: Self.pictureDrawingTimeoutInSeconds)
        print("✏️ Screen drawing: asking the model to draw \"\(iconWord)\"")
        let pictureDrawingTask = Task { [weak self] in
            let drawnPicture = await drawPictureWithModel(iconWord)
            guard let self else { return }
            self.pictureWordsBeingDrawn.remove(normalizedWord)
            defer { self.screenDrawingCanvas.releaseAutomaticEraseHold(forReason: "picture-\(normalizedWord)") }
            guard !Task.isCancelled, let drawnPicture else {
                print("✏️ Screen drawing: no usable picture came back for \"\(iconWord)\"; the box keeps its look")
                return
            }
            ScreenDrawingDrawnPictureStore.shared.save(drawnPicture)
            self.drawnPictureNamesThisReply.insert(drawnPicture.name)
            print("✏️ Screen drawing: drew a picture \"\(drawnPicture.name)\" (\(drawnPicture.layers.count) layers)")
            // The board is still open: change the box like change(...) does.
            if case .node(let currentBoxFrame, _, _, _, _)? = self.boardBoxShapesByName[boxName], currentBoxFrame == boxFrame {
                self.changeBoardBox(named: boxName, newText: nil, newIconWord: drawnPicture.name, newLookWord: nil)
                return
            }
            // The reply usually ends its board (endBoard) before the picture
            // comes back, but the card is still drawn: swap the picture into
            // the box mark on the canvas right away.
            guard case .node(let boxRect, let boxText, let boxStyle, _, let boxLook) = boxShape,
                  let drawnPictureStoredName = self.pictureStoredName(forIconWord: drawnPicture.name, boxStyle: boxStyle) else { return }
            let boxShapeWithDrawnPicture = ScreenDrawingMarkShape.node(
                rect: boxRect,
                text: boxText,
                style: boxStyle,
                iconSymbolName: drawnPictureStoredName,
                look: boxLook
            )
            if self.screenDrawingCanvas.changeBoardBoxMark(at: boxRect, to: boxShapeWithDrawnPicture) {
                print("✏️ Screen drawing: swapped the drawn \"\(drawnPicture.name)\" into its box")
            } else {
                print("✏️ Screen drawing: the box for \"\(drawnPicture.name)\" was already gone or changed, picture kept for next time")
            }
        }
        scheduledStepTasks.append(pictureDrawingTask)
    }

    /// Starts drawing a storyboard thing's picture before its box exists,
    /// when it has no detailed picture yet. Boxes placed meanwhile show an
    /// empty picture spot and get the picture when it comes back.
    private func prefetchPictureIfMissing(forIconWord iconWord: String) {
        guard shouldAskModelToDrawPicture(forIconWord: iconWord, currentStoredName: pictureStoredName(forIconWord: iconWord)),
              let drawPictureWithModel else { return }
        let normalizedWord = ScreenDrawingDrawnPictureRules.normalizedName(iconWord)
        pictureDrawingRequestsStarted += 1
        pictureWordsBeingDrawn.insert(normalizedWord)
        pictureWordsBeingPrefetched.insert(normalizedWord)
        screenDrawingCanvas.holdAutomaticErase(forReason: "picture-\(normalizedWord)", atMostSeconds: Self.pictureDrawingTimeoutInSeconds)
        print("✏️ Screen drawing: asking the model to draw \"\(iconWord)\" ahead of its beat")
        let pictureDrawingTask = Task { [weak self] in
            let drawnPicture = await drawPictureWithModel(iconWord)
            guard let self else { return }
            self.pictureWordsBeingDrawn.remove(normalizedWord)
            self.pictureWordsBeingPrefetched.remove(normalizedWord)
            let waitingBoxes = self.boxesWaitingForPrefetchedPicture.removeValue(forKey: normalizedWord) ?? []
            defer { self.screenDrawingCanvas.releaseAutomaticEraseHold(forReason: "picture-\(normalizedWord)") }
            guard !Task.isCancelled, let drawnPicture else {
                print("✏️ Screen drawing: no usable picture came back for \"\(iconWord)\"")
                return
            }
            ScreenDrawingDrawnPictureStore.shared.save(drawnPicture)
            self.drawnPictureNamesThisReply.insert(drawnPicture.name)
            print("✏️ Screen drawing: drew a picture \"\(drawnPicture.name)\" ahead of its beat (\(drawnPicture.layers.count) layers)")
            for waitingBox in waitingBoxes {
                guard case .node(let boxRect, let boxText, let boxStyle, _, let boxLook) = waitingBox.shape else { continue }
                if case .node(let currentBoxRect, _, _, _, _)? = self.boardBoxShapesByName[waitingBox.name], currentBoxRect == boxRect {
                    self.changeBoardBox(named: waitingBox.name, newText: nil, newIconWord: drawnPicture.name, newLookWord: nil)
                    continue
                }
                guard let drawnPictureStoredName = self.pictureStoredName(forIconWord: drawnPicture.name, boxStyle: boxStyle) else { continue }
                let boxShapeWithDrawnPicture = ScreenDrawingMarkShape.node(
                    rect: boxRect,
                    text: boxText,
                    style: boxStyle,
                    iconSymbolName: drawnPictureStoredName,
                    look: boxLook
                )
                _ = self.screenDrawingCanvas.changeBoardBoxMark(at: boxRect, to: boxShapeWithDrawnPicture)
            }
        }
        scheduledStepTasks.append(pictureDrawingTask)
    }

    /// Check marks are green and crosses red unless the model picks a
    /// color; everything else uses the cursor's blue.
    nonisolated static func defaultInkColor(for markShape: ScreenDrawingMarkShape) -> ScreenDrawingInkColor {
        switch markShape {
        case .check:
            return .green
        case .cross:
            return .red
        default:
            return .blue
        }
    }

    private func startSpokenLine(_ spokenText: String) {
        // On a whiteboard, the previous line's drawing gets to finish (plus
        // a breath) before this line is spoken, so the explainer never
        // rushes ahead of its pictures.
        var pauseBeforeInSeconds: TimeInterval = 0
        if let previousSpokenLineBeat = spokenLineBeats.last, previousSpokenLineBeat.hasBoardMarks {
            pauseBeforeInSeconds = Self.pauseBeforeNextBoardLine(
                previousLineDrawingSeconds: Self.sequentialDrawingDuration(of: previousSpokenLineBeat.allPlacedMarks.map { $0.revealAndHoldSeconds }),
                previousLineSpeakingSeconds: SentenceBySentenceSpeechStream.estimatedSpeakingDuration(of: previousSpokenLineBeat.spokenText)
            )
        }
        // A predict beat asked a question: time to think before the answer.
        pauseBeforeInSeconds += extraPauseBeforeNextSpokenLineInSeconds
        extraPauseBeforeNextSpokenLineInSeconds = 0
        let spokenLineBeat = SpokenLineBeat()
        spokenLineBeat.spokenText = spokenText
        if spokenLineBeats.isEmpty {
            spokenLineBeat.marksWaitingForPlayback = marksBeforeFirstSpokenLine
            marksBeforeFirstSpokenLine.removeAll()
        }
        if isNewPageSectionWaitingForSpokenLine {
            spokenLineBeat.marksWaitingForPlayback += marksWaitingForNewPageSectionLine
            marksWaitingForNewPageSectionLine.removeAll()
            isNewPageSectionWaitingForSpokenLine = false
        }
        // Marks carried over from before this line belong to its drawing.
        spokenLineBeat.allPlacedMarks = spokenLineBeat.marksWaitingForPlayback
        if activeBoardLayout != nil && !spokenLineBeat.marksWaitingForPlayback.isEmpty {
            spokenLineBeat.hasBoardMarks = true
        }
        spokenLineBeats.append(spokenLineBeat)
        spokenLines.append(spokenText)

        speechStream.pushSpokenLine(spokenText, pauseBeforeInSeconds: pauseBeforeInSeconds) { [weak self, weak spokenLineBeat] playbackStartDate, playbackDurationInSeconds in
            guard let self, let spokenLineBeat else { return }
            self.spokenLinePlaybackScheduled(spokenLineBeat, playbackStartDate: playbackStartDate, playbackDurationInSeconds: playbackDurationInSeconds)
        }
    }

    private func addPlacedMark(_ placedMark: PlacedMark) {
        if isNewPageSectionWaitingForSpokenLine {
            marksWaitingForNewPageSectionLine.append(placedMark)
            return
        }
        guard let currentSpokenLineBeat = spokenLineBeats.last else {
            marksBeforeFirstSpokenLine.append(placedMark)
            return
        }
        currentSpokenLineBeat.allPlacedMarks.append(placedMark)
        if activeBoardLayout != nil {
            currentSpokenLineBeat.hasBoardMarks = true
        }
        guard currentSpokenLineBeat.playbackStartDate != nil else {
            currentSpokenLineBeat.marksWaitingForPlayback.append(placedMark)
            return
        }
        // Its line is already being spoken: draw it now, after the previous
        // mark of that line.
        let lateMarkStartDate = max(Date(), currentSpokenLineBeat.nextLateMarkStartDate)
        let lateMarkStepInSeconds = currentSpokenLineBeat.hasBoardMarks
            ? Self.sequentialMarkStep(revealSeconds: placedMark.revealSeconds)
            : 0.4
        currentSpokenLineBeat.nextLateMarkStartDate = lateMarkStartDate.addingTimeInterval(lateMarkStepInSeconds + placedMark.holdsFollowingMarksForSeconds)
        scheduleMarks([placedMark], startingAt: lateMarkStartDate, spacingInSeconds: 0)
    }

    private func spokenLinePlaybackScheduled(_ spokenLineBeat: SpokenLineBeat, playbackStartDate: Date, playbackDurationInSeconds: TimeInterval) {
        guard !Task.isCancelled, scriptLineProcessingTask?.isCancelled != true else { return }
        spokenLineBeat.playbackStartDate = playbackStartDate
        spokenLineBeat.playbackDurationInSeconds = playbackDurationInSeconds

        if spokenLineBeat.dimsEarlierNotesAtStart {
            let dimmingTask = Task { [weak self] in
                let secondsUntilLineStarts = playbackStartDate.timeIntervalSinceNow
                if secondsUntilLineStarts > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(secondsUntilLineStarts * 1_000_000_000))
                }
                guard !Task.isCancelled, let self else { return }
                self.screenDrawingCanvas.dimBoardNoteMarks(startedBefore: playbackStartDate)
            }
            scheduledStepTasks.append(dimmingTask)
        }

        let waitingMarks = spokenLineBeat.marksWaitingForPlayback
        spokenLineBeat.marksWaitingForPlayback.removeAll()
        let totalHoldInSeconds = waitingMarks.reduce(0) { holdSoFar, waitingMark in holdSoFar + waitingMark.holdsFollowingMarksForSeconds }
        if spokenLineBeat.hasBoardMarks || activeBoardLayout != nil {
            // Whiteboard: one thing at a time, each starting once most of
            // the one before it is drawn.
            let markStartOffsets = Self.sequentialMarkStartOffsets(revealSeconds: waitingMarks.map(\.revealSeconds))
            scheduleMarks(waitingMarks, startingAt: playbackStartDate, spacingInSeconds: 0, markStartOffsetsInSeconds: markStartOffsets)
            let stepsInSeconds = waitingMarks.reduce(0) { stepsSoFar, waitingMark in stepsSoFar + Self.sequentialMarkStep(revealSeconds: waitingMark.revealSeconds) }
            spokenLineBeat.nextLateMarkStartDate = playbackStartDate.addingTimeInterval(stepsInSeconds + totalHoldInSeconds)
            return
        }
        let markSpacingInSeconds = Self.markSpacing(forMarkCount: waitingMarks.count, spokenLineDurationInSeconds: playbackDurationInSeconds)
        scheduleMarks(waitingMarks, startingAt: playbackStartDate, spacingInSeconds: markSpacingInSeconds)
        spokenLineBeat.nextLateMarkStartDate = playbackStartDate.addingTimeInterval(markSpacingInSeconds * Double(waitingMarks.count) + totalHoldInSeconds)
    }

    /// On a whiteboard the next mark starts once most of this one is drawn
    /// (pictures build in, names are written), never sooner than 0.45 s
    /// and never more than 1.5 s later.
    nonisolated static func sequentialMarkStep(revealSeconds: TimeInterval) -> TimeInterval {
        min(1.5, max(0.45, revealSeconds * 0.8))
    }

    /// Start offsets for marks drawn one after another on a whiteboard.
    nonisolated static func sequentialMarkStartOffsets(revealSeconds: [TimeInterval]) -> [TimeInterval] {
        var markStartOffsets: [TimeInterval] = []
        var nextMarkStartOffset: TimeInterval = 0
        for markRevealSeconds in revealSeconds {
            markStartOffsets.append(nextMarkStartOffset)
            nextMarkStartOffset += sequentialMarkStep(revealSeconds: markRevealSeconds)
        }
        return markStartOffsets
    }

    /// How long a line's marks take drawn one after another: every step,
    /// then the rest of the last mark. Each entry is a mark's reveal plus
    /// any wait it holds the following marks for.
    nonisolated static func sequentialDrawingDuration(of revealAndHoldSeconds: [TimeInterval]) -> TimeInterval {
        guard let lastMarkSeconds = revealAndHoldSeconds.last else { return 0 }
        let stepsBeforeLastMark = revealAndHoldSeconds.dropLast().reduce(0) { stepsSoFar, markSeconds in
            stepsSoFar + sequentialMarkStep(revealSeconds: markSeconds)
        }
        return stepsBeforeLastMark + lastMarkSeconds
    }

    /// Silence before a whiteboard line: whatever the previous line's
    /// drawing still needs once its words end, plus a short breath so the
    /// picture can land, at most 3 s.
    /// How long a trailing page turn waits for the last line's voice to be
    /// scheduled before it goes ahead anyway.
    nonisolated static let trailingPageSectionLongestWaitInSeconds: TimeInterval = 60

    /// When a page turn with no words after it (a last `recap(...)`,
    /// `page()` or `scrollTo(n)`) starts: after the last line has been
    /// spoken and its drawing is done, plus a short breath, and never in
    /// the past.
    nonisolated static func trailingPageSectionStartDate(
        lastLinePlaybackStartDate: Date?,
        lastLinePlaybackDurationInSeconds: TimeInterval,
        lastLineDrawingEndDate: Date,
        now: Date
    ) -> Date {
        guard let lastLinePlaybackStartDate else { return now }
        let lastLineSpeakingEndDate = lastLinePlaybackStartDate.addingTimeInterval(lastLinePlaybackDurationInSeconds)
        let lastLineFinishedDate = max(lastLineSpeakingEndDate, lastLineDrawingEndDate)
        return max(now, lastLineFinishedDate.addingTimeInterval(trailingPageSectionBreathInSeconds))
    }

    /// The breath between the last line and a trailing page turn.
    nonisolated static let trailingPageSectionBreathInSeconds: TimeInterval = 0.45

    nonisolated static func pauseBeforeNextBoardLine(previousLineDrawingSeconds: TimeInterval, previousLineSpeakingSeconds: TimeInterval) -> TimeInterval {
        let breathInSeconds: TimeInterval = 0.45
        let drawingStillNeededInSeconds = max(0, previousLineDrawingSeconds - previousLineSpeakingSeconds)
        return min(3, breathInSeconds + drawingStillNeededInSeconds)
    }

    /// Marks of one line are spread over most of it, but never so tight
    /// that strokes pile up or so loose that the last one lags far behind.
    nonisolated static func markSpacing(forMarkCount markCount: Int, spokenLineDurationInSeconds: TimeInterval) -> TimeInterval {
        guard markCount > 1 else { return 0 }
        let evenSpacing = spokenLineDurationInSeconds * 0.8 / Double(markCount)
        return min(1.2, max(0.3, evenSpacing))
    }

    /// `markStartOffsetsInSeconds`, when given, sets each mark's start from
    /// `firstStartDate` instead of the even spacing.
    private func scheduleMarks(
        _ placedMarks: [PlacedMark],
        startingAt firstStartDate: Date,
        spacingInSeconds: TimeInterval,
        markStartOffsetsInSeconds: [TimeInterval]? = nil
    ) {
        // Time added by scrolls earlier in this list (marks after a scroll
        // wait for the page to arrive).
        var heldTimeInSeconds: TimeInterval = 0
        for (markIndex, placedMark) in placedMarks.enumerated() {
            let markStartOffsetInSeconds: TimeInterval
            if let markStartOffsetsInSeconds, markIndex < markStartOffsetsInSeconds.count {
                markStartOffsetInSeconds = markStartOffsetsInSeconds[markIndex]
            } else {
                markStartOffsetInSeconds = spacingInSeconds * Double(markIndex)
            }
            let markStartDate = firstStartDate.addingTimeInterval(markStartOffsetInSeconds + heldTimeInSeconds)
            heldTimeInSeconds += placedMark.holdsFollowingMarksForSeconds

            // An erase or recolor of a mark already drawn, or a page scroll.
            guard let markShape = placedMark.shape else {
                if let canvasActionAtStart = placedMark.canvasActionAtStart {
                    let screenDrawingCanvas = self.screenDrawingCanvas
                    runStep(at: markStartDate) {
                        canvasActionAtStart(screenDrawingCanvas)
                    }
                }
                if let pageScrollPositionAtStart = placedMark.pageScrollPositionAtStart,
                   let scrollPageToPosition = self.scrollPageToPosition {
                    runStep(at: markStartDate) {
                        self.pageScrollTaskInFlight = Task { @MainActor in
                            await scrollPageToPosition(pageScrollPositionAtStart)
                        }
                    }
                }
                continue
            }

            if placedMark.isOnPageTourScreen {
                runAsyncStep(at: markStartDate) {
                    await self.drawPageTourMark(placedMark, markShape: markShape)
                }
                continue
            }

            var penStartDate = markStartDate
            if let cursorTarget = placedMark.cursorTarget {
                // The cursor flies first; its ring is drawn as it lands. On
                // a board it just rides along while the picture appears.
                let pointCursor = self.pointCursor
                runStep(at: markStartDate) {
                    pointCursor(cursorTarget, placedMark.displayFrame, placedMark.cursorLabel)
                }
                if !placedMark.cursorRidesAlong {
                    penStartDate = markStartDate.addingTimeInterval(0.6)
                }
            }

            screenDrawingCanvas.addMark(
                shape: markShape,
                drawStartDate: penStartDate,
                revealDurationInSeconds: Self.revealDuration(for: markShape),
                inkColor: placedMark.inkColor,
                markIdentifier: placedMark.markIdentifier,
                boardContentRect: placedMark.boardContentFrame,
                slidesInWithPageTurn: placedMark.slidesInWithPageTurn,
                staysThroughPageTurns: placedMark.staysThroughPageTurns,
                customInkColor: placedMark.customInkColor
            )
            if placedMark.isWalkthroughClickTarget {
                screenDrawingCanvas.keepsMarksUntilErased = true
            }

            let shouldPlayPenSounds = self.shouldPlayPenSounds
            runStep(at: penStartDate) {
                if shouldPlayPenSounds() {
                    ScreenDrawingPenSound.play(for: markShape)
                }
            }
        }
    }

    /// Runs a step when the voice reaches it. Cancelled with the drawing.
    private func runStep(at stepStartDate: Date, _ step: @escaping () -> Void) {
        let scheduledStepTask = Task { @MainActor in
            let secondsUntilStart = stepStartDate.timeIntervalSinceNow
            if secondsUntilStart > 0 {
                try? await Task.sleep(nanoseconds: UInt64(secondsUntilStart * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            step()
        }
        scheduledStepTasks.append(scheduledStepTask)
    }

    /// Like `runStep`, for a step that awaits (the page scroll, snapping).
    private func runAsyncStep(at stepStartDate: Date, _ step: @escaping () async -> Void) {
        let scheduledStepTask = Task { @MainActor in
            let secondsUntilStart = stepStartDate.timeIntervalSinceNow
            if secondsUntilStart > 0 {
                try? await Task.sleep(nanoseconds: UInt64(secondsUntilStart * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await step()
        }
        scheduledStepTasks.append(scheduledStepTask)
    }

    /// Draws a mark from a page tour screenshot once its part of the page is
    /// really on screen: waits for the scroll to settle, moves the mark by
    /// however far the page landed from where the screenshot was taken, and
    /// then snaps point/ring onto the real link or button like any other
    /// drawing (not possible earlier, when that part wasn't on screen).
    private func drawPageTourMark(_ placedMark: PlacedMark, markShape: ScreenDrawingMarkShape) async {
        let pageLandedOffByInPoints = await pageScrollTaskInFlight?.value ?? 0
        guard !Task.isCancelled else { return }

        // The page sits further down than in its screenshot, so its content
        // is higher on screen; AppKit's y grows upward.
        var adjustedShape = markShape
        var cursorTarget = placedMark.cursorTarget
        if abs(pageLandedOffByInPoints) > 1 {
            adjustedShape = markShape.offsetBy(dx: 0, dy: pageLandedOffByInPoints)
            cursorTarget = cursorTarget.map { CGPoint(x: $0.x, y: $0.y + pageLandedOffByInPoints) }
        }

        switch adjustedShape {
        case .pointRing(let center):
            let snappedCenter = await snapPointToControl(center, placedMark.cursorLabel)
            adjustedShape = .pointRing(center: snappedCenter)
            cursorTarget = snappedCenter
        case .ring(let rect, let label):
            let snappedRect = await snapRectToControl(rect, label)
            adjustedShape = .ring(rect: snappedRect, label: label)
        default:
            break
        }
        guard !Task.isCancelled else { return }

        var penStartDate = Date()
        if let cursorTarget {
            pointCursor(cursorTarget, placedMark.displayFrame, placedMark.cursorLabel)
            penStartDate = penStartDate.addingTimeInterval(0.6)
        }
        screenDrawingCanvas.addMark(
            shape: adjustedShape,
            drawStartDate: penStartDate,
            revealDurationInSeconds: Self.revealDuration(for: adjustedShape),
            inkColor: placedMark.inkColor,
            markIdentifier: placedMark.markIdentifier,
            customInkColor: placedMark.customInkColor
        )
        let shouldPlayPenSounds = self.shouldPlayPenSounds
        runStep(at: penStartDate) {
            if shouldPlayPenSounds() {
                ScreenDrawingPenSound.play(for: adjustedShape)
            }
        }
    }

    /// Free words' size in points: the model's size in its own units
    /// (screenshot pixels or board units) scaled to the screen, or the
    /// default (bigger for titles), within readable limits.
    /// Handwritten notes beside whiteboard boxes: a little smaller than
    /// box names, so they read as side notes.
    nonisolated static func boardNoteFontSizeInPoints(pointsPerUnit: CGFloat) -> CGFloat {
        min(18, max(12, 17 * pointsPerUnit))
    }

    /// Where a note about a box goes (the top middle of its words, AppKit
    /// coordinates, y up): just under the box when it fits inside the
    /// board's drawing area, else just above it, kept inside the area
    /// side to side.
    nonisolated static func boardNoteTopCenter(besideBoxFrame boxFrame: CGRect, noteSize: CGSize, drawingAreaFrame: CGRect) -> CGPoint {
        let gapInPoints: CGFloat = 4
        let halfNoteWidth = min(noteSize.width, drawingAreaFrame.width) / 2
        let noteCenterX = min(max(boxFrame.midX, drawingAreaFrame.minX + halfNoteWidth), drawingAreaFrame.maxX - halfNoteWidth)
        let topBelowBox = boxFrame.minY - gapInPoints
        if topBelowBox - noteSize.height >= drawingAreaFrame.minY {
            return CGPoint(x: noteCenterX, y: topBelowBox)
        }
        let topAboveBox = min(drawingAreaFrame.maxY, boxFrame.maxY + gapInPoints + noteSize.height)
        return CGPoint(x: noteCenterX, y: topAboveBox)
    }

    nonisolated static func styledTextSizeInPoints(style: ScreenDrawingTextStyle, pointsPerUnit: CGFloat) -> CGFloat {
        let sizeInPoints: CGFloat
        if let sizeInModelUnits = style.size {
            sizeInPoints = sizeInModelUnits * max(0.3, pointsPerUnit)
        } else {
            let defaultSize = style.isTitle ? ScreenDrawingTextStyle.titleSizeInPoints : ScreenDrawingTextStyle.defaultSizeInPoints
            sizeInPoints = defaultSize * min(1, max(0.5, pointsPerUnit))
        }
        return min(ScreenDrawingTextStyle.sizeRangeInPoints.upperBound, max(ScreenDrawingTextStyle.sizeRangeInPoints.lowerBound, sizeInPoints))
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
        case .frame:
            return 0.8
        case .trace(let points, _):
            return min(1.6, max(0.6, 0.2 * Double(points.count)))
        case .write(_, let text):
            // About twenty letters a second, like quick handwriting.
            return min(3.0, max(0.6, 0.05 * Double(text.count)))
        case .sticky:
            return 0.35
        case .check:
            return 0.35
        case .cross:
            return 0.4
        case .spotlight:
            return 0.4
        case .board(_, let title, _):
            // The card appears at once; the title is written letter by letter.
            return min(2.2, max(0.45, 0.3 + 0.045 * Double(title?.count ?? 0)))
        case .node(_, let text, let style, let iconSymbolName, _):
            // A picture builds up layer by layer, then its name is written.
            if ScreenDrawingBoardPictureNode.isPicture(style: style, hasIcon: iconSymbolName != nil) {
                return min(1.8, 1.2 + 0.02 * Double(text.count))
            }
            return min(1.2, 0.5 + 0.02 * Double(text.count))
        case .group:
            return 0.7
        case .link:
            return 0.5
        case .flowDot:
            return ScreenDrawingFlowTiming.flowDurationInSeconds
        case .boxGlow:
            return ScreenDrawingFlowTiming.boxGlowDurationInSeconds
        case .tie:
            return 1.1
        case .chart(let kind, _, let items, _):
            // Each bar or slice gets its own beat; a line is one stroke.
            switch kind {
            case .bar: return min(4, 0.4 + 0.35 * Double(items.count))
            case .pie: return min(3.5, 0.4 + 0.4 * Double(min(items.count, 6)))
            case .line: return min(3, 1 + 0.15 * Double(items.count))
            }
        case .table(_, let rows):
            return min(4.5, 0.6 * Double(rows.count))
        case .formula(_, let text, _):
            return min(2.5, max(0.8, 0.05 * Double(text.count)))
        case .zoom:
            return 1.4
        case .callout:
            return 1.1
        case .stepList(_, let items, _, _):
            return min(4, 0.6 * Double(items.count))
        case .questionPill(_, let text):
            return ScreenDrawingQuestionPillLayout.revealDuration(forQuestion: text)
        case .boardBackdrop:
            return ScreenDrawingBoardBackdrop.fadeInDurationInSeconds
        case .freeShape(_, let elements, let style, _):
            // A fill-only shape just washes in.
            return style.hasOutline ? ScreenDrawingFreeShapeTiming.revealDuration(forElementCount: elements.count) : 0.5
        case .styledText(_, let text, _):
            return ScreenDrawingFreeShapeTiming.revealDuration(forText: text)
        }
    }

    // MARK: - Placing Marks

    /// Maps a mark's screenshot coordinates onto the screen, and snaps
    /// pointing and rings to the real control. Nil when there is no
    /// screenshot to map from (the model drew without seeing the screen).
    private func placeMark(for command: ScreenDrawingCommand, screenNumberForThisMark: Int?) async -> PlacedMark? {
        // A whiteboard needs no screenshot: it goes on calm space, or the
        // middle of the display under the mouse.
        if case .board(let title, let columnCount, let rowCount, let pageCount) = command {
            closeBoard()
            activeBoardGrid = ScreenDrawingBoardDiagramLayout.gridSize(columnCount: columnCount, rowCount: rowCount)
            boardPageNumber = 1
            boardPageCount = pageCount
            let screenCaptureForBoard = ScreenshotCoordinateMapper.screenCapture(
                forScreenNumber: screenNumberForThisMark ?? selectedScreenNumber,
                among: screenCaptures
            )
            let boardLayout = await ScreenDrawingBoardPlacer.layoutForNewBoard(
                screenCapture: screenCaptureForBoard,
                occupiedFramesInAppKit: occupiedMarkFrames
            )
            activeBoardLayout = boardLayout
            occupiedMarkFrames.append(boardLayout.cardFrame)
            if let screenCaptureForBoard, var backdropMark = await boardBackdropMark(boardLayout: boardLayout, screenCapture: screenCaptureForBoard) {
                backdropMark.staysThroughPageTurns = true
                addPlacedMark(backdropMark)
            }
            return PlacedMark(
                shape: .board(
                    rect: boardLayout.cardFrame,
                    title: title,
                    pageLabel: ScreenDrawingLessonLayout.pageLabel(pageNumber: 1, pageCount: pageCount)
                ),
                displayFrame: boardLayout.displayFrame,
                cursorTarget: nil,
                cursorLabel: nil
            )
        }
        if let activeBoardLayout {
            if case .boardTie(let boxName, let x, let y, let width, let height, let label) = command {
                return await placeBoardTie(
                    boxName: boxName,
                    screenshotRect: CGRect(x: x, y: y, width: width, height: height),
                    label: label,
                    screenNumberForThisMark: screenNumberForThisMark,
                    boardLayout: activeBoardLayout
                )
            }
            return placeMarkOnBoard(for: command, boardLayout: activeBoardLayout)
        }
        switch command {
        case .boardNode, .boardBox, .boardGroup, .boardLink, .boardFlow, .boardFocus, .boardChange, .boardTie,
             .boardNote, .boardPoint, .boardRing,
             .boardChart, .boardTable, .boardFormula, .boardPage, .boardSteps, .boardTick, .boardRecap:
            print("✏️ Screen drawing: a whiteboard line outside a board was skipped")
            return nil
        default:
            break
        }

        guard let screenCapture = ScreenshotCoordinateMapper.screenCapture(
            forScreenNumber: screenNumberForThisMark ?? selectedScreenNumber,
            among: screenCaptures
        ) else {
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

        // A page tour screenshot shows a part of the page that may not be on
        // screen yet (it scrolls there later), so Accessibility can't be
        // asked about it now: snapping waits for the scroll
        // (`drawPageTourMark`).
        let isPageTourScreen = screenCapture.pageTourScrollPosition != nil

        switch command {
        case .point(let x, let y, let label):
            let snappedPoint: CGPoint
            if isPageTourScreen {
                snappedPoint = mappedPoint(x, y)
            } else {
                snappedPoint = await snapPointToControl(mappedPoint(x, y), label)
            }
            return rememberedPlacedMark(PlacedMark(shape: .pointRing(center: snappedPoint), displayFrame: displayFrame, cursorTarget: snappedPoint, cursorLabel: label))

        case .ring(let x, let y, let width, let height, let label):
            let snappedRect: CGRect
            if isPageTourScreen {
                snappedRect = mappedRect(x, y, width, height)
            } else {
                snappedRect = await snapRectToControl(mappedRect(x, y, width, height), label)
            }
            // A control that runs past the screen edge (a row in a window
            // half off screen) is ringed where it can be seen.
            let visibleRect = snappedRect.intersection(displayFrame)
            let ringedRect = (visibleRect.isNull || visibleRect.width < 4 || visibleRect.height < 4) ? snappedRect : visibleRect
            return rememberedPlacedMark(PlacedMark(shape: .ring(rect: ringedRect, label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .clickTarget(let x, let y, let width, let height, let label):
            // Same as ring, snapped onto the real control so the click
            // check below uses the control's true frame.
            let snappedRect: CGRect
            if isPageTourScreen {
                snappedRect = mappedRect(x, y, width, height)
            } else {
                snappedRect = await snapRectToControl(mappedRect(x, y, width, height), label)
            }
            var placedTargetMark = PlacedMark(shape: .ring(rect: snappedRect, label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)
            placedTargetMark.isWalkthroughClickTarget = true
            return rememberedPlacedMark(placedTargetMark)

        case .highlight(let x, let y, let width, let height):
            let modelRect = mappedRect(x, y, width, height)
            var highlightedRect = modelRect
            // A page tour screen may be scrolled away right now, but its
            // picture is what the model saw, so reading it is still right.
            let textLineFrames = await ScreenDrawingTextLineReader.textLineFrames(near: modelRect, in: screenCapture)
            if let snappedRect = ScreenDrawingTextSnapping.snappedHighlightRect(modelRect: modelRect, textLineFrames: textLineFrames) {
                highlightedRect = snappedRect
                print("✏️ Screen drawing: highlight snapped onto the text (moved \(Int(hypot(snappedRect.midX - modelRect.midX, snappedRect.midY - modelRect.midY))) pt)")
            } else {
                print("✏️ Screen drawing: highlight kept where the model put it (no line of text fits)")
            }
            return rememberedPlacedMark(PlacedMark(shape: .highlight(rect: highlightedRect), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .underline(let x, let y, let width):
            let mappedStart = mappedPoint(x, y)
            let mappedEnd = mappedPoint(x + width, y)
            var underlineStart = mappedStart
            var underlineWidth = max(4, mappedEnd.x - mappedStart.x)
            let areaAroundUnderline = CGRect(x: underlineStart.x, y: underlineStart.y, width: underlineWidth, height: 20)
            let textLineFrames = await ScreenDrawingTextLineReader.textLineFrames(near: areaAroundUnderline, in: screenCapture)
            if let snappedUnderline = ScreenDrawingTextSnapping.snappedUnderline(modelStart: underlineStart, modelWidth: underlineWidth, textLineFrames: textLineFrames) {
                print("✏️ Screen drawing: underline snapped under the text (moved \(Int(hypot(snappedUnderline.start.x - underlineStart.x, snappedUnderline.start.y - underlineStart.y))) pt)")
                underlineStart = snappedUnderline.start
                underlineWidth = snappedUnderline.width
            } else {
                print("✏️ Screen drawing: underline kept where the model put it (no line of text fits)")
            }
            return rememberedPlacedMark(PlacedMark(shape: .underline(start: underlineStart, width: underlineWidth), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .arrow(let fromX, let fromY, let toX, let toY, let label):
            return PlacedMark(shape: .arrow(from: mappedPoint(fromX, fromY), to: mappedPoint(toX, toY), label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .label(let x, let y, let text):
            return placedNoteMark(.label(topLeft: mappedPoint(x, y), text: text), displayFrame: displayFrame)

        case .stepNumber(let x, let y, let number):
            return rememberedPlacedMark(PlacedMark(shape: .stepNumber(center: mappedPoint(x, y), number: number), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .frame(let x, let y, let width, let height, let label):
            // Not remembered as taken: a note inside a frame is usually about
            // that area.
            return PlacedMark(shape: .frame(rect: mappedRect(x, y, width, height), label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .trace(let points, let label):
            let mappedPoints = points.map { mappedPoint($0.x, $0.y) }
            return PlacedMark(shape: .trace(points: mappedPoints, label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .write(let x, let y, let text):
            return placedNoteMark(.write(topLeft: mappedPoint(x, y), text: text), displayFrame: displayFrame)

        case .sticky(let x, let y, let text):
            return placedNoteMark(.sticky(topLeft: mappedPoint(x, y), text: text), displayFrame: displayFrame)

        case .check(let x, let y):
            return rememberedPlacedMark(PlacedMark(shape: .check(center: mappedPoint(x, y)), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .cross(let x, let y):
            return rememberedPlacedMark(PlacedMark(shape: .cross(center: mappedPoint(x, y)), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil))

        case .spotlight(let x, let y, let width, let height):
            return PlacedMark(shape: .spotlight(rect: mappedRect(x, y, width, height)), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .freeShape(let kindName, let elements, let style, let label):
            // Drawn exactly where the model put it: free drawing isn't
            // snapped to controls.
            let mappedElements = elements.map { element in element.mapped { mappedPoint($0.x, $0.y) } }
            return PlacedMark(shape: .freeShape(kindName: kindName, elements: mappedElements, style: style, label: label), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .styledText(let x, let y, let text, var style):
            // A size in screenshot pixels grows with the screenshot's scale,
            // so it matches the text the model saw next to it.
            let screenshotPointsPerPixel = hypot(mappedPoint(100, 0).x - mappedPoint(0, 0).x, mappedPoint(100, 0).y - mappedPoint(0, 0).y) / 100
            style.size = Self.styledTextSizeInPoints(style: style, pointsPerUnit: screenshotPointsPerPixel)
            return PlacedMark(shape: .styledText(origin: mappedPoint(x, y), text: text, style: style), displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)

        case .zoom(let x, let y, let width, let height, let label):
            return placeZoom(
                modelRect: mappedRect(x, y, width, height),
                label: label,
                screenCapture: screenCapture
            )

        case .callout(let x, let y, let width, let height, let text):
            let calloutRect: CGRect
            if isPageTourScreen {
                calloutRect = mappedRect(x, y, width, height)
            } else {
                calloutRect = await snapRectToControl(mappedRect(x, y, width, height), text)
            }
            return await placeCallout(calloutRect: calloutRect, text: text, screenCapture: screenCapture)

        case .say, .onScreen, .clearDrawing, .eraseMark, .recolorMark, .scrollToPageScreen, .dimEarlierNotes, .thinkingPause,
             .waitForUser, .finishWalkthrough, .board, .boardNode, .endBoard,
             .boardBox, .boardGroup, .boardLink, .boardFlow, .boardFocus, .boardChange, .boardTie,
             .boardNote, .boardPoint, .boardRing,
             .boardChart, .boardTable, .boardFormula, .boardPage, .boardSteps, .boardTick, .boardRecap,
             .boardQuestion, .boardCameraPush, .boardCameraPullBack, .pictureStart, .pictureLayer, .pictureEnd:
            return nil
        }
    }

    /// The soft scene behind a new board: the screenshot around the card,
    /// blurred, dimmed and feathered off the main thread. Nil when the
    /// screenshot doesn't cover that spot.
    private func boardBackdropMark(boardLayout: ScreenDrawingBoardLayout, screenCapture: CompanionScreenCapture) async -> PlacedMark? {
        let displayFrame = screenCapture.displayFrame
        let backdropArea = ScreenDrawingBoardBackdrop.areaAroundCard(boardLayout.cardFrame, displayFrame: displayFrame)
        guard !backdropArea.isNull, backdropArea.width > 20, backdropArea.height > 20,
              let sharpestPicture = ScreenDrawingTextLineReader.sharpestPicture(of: screenCapture) else { return nil }
        let backdropAreaInDisplayPoints = CGRect(
            x: backdropArea.minX - displayFrame.minX,
            y: displayFrame.maxY - backdropArea.maxY,
            width: backdropArea.width,
            height: backdropArea.height
        )
        guard let cropInPixels = ScreenDrawingZoomLayout.pixelRect(
            forDisplayPointsRect: backdropAreaInDisplayPoints,
            pictureRegion: sharpestPicture.regionInDisplayPoints,
            pictureSize: CGSize(width: sharpestPicture.picture.width, height: sharpestPicture.picture.height)
        ), let croppedPicture = sharpestPicture.picture.cropping(to: cropInPixels) else { return nil }
        // The part of the display the crop really shows (it may be cut by
        // the screenshot's own edges), back in AppKit coordinates.
        let pixelsPerPointHorizontally = CGFloat(sharpestPicture.picture.width) / max(1, sharpestPicture.regionInDisplayPoints.width)
        let pixelsPerPointVertically = CGFloat(sharpestPicture.picture.height) / max(1, sharpestPicture.regionInDisplayPoints.height)
        let croppedAreaInDisplayPoints = CGRect(
            x: sharpestPicture.regionInDisplayPoints.minX + cropInPixels.minX / pixelsPerPointHorizontally,
            y: sharpestPicture.regionInDisplayPoints.minY + cropInPixels.minY / pixelsPerPointVertically,
            width: cropInPixels.width / pixelsPerPointHorizontally,
            height: cropInPixels.height / pixelsPerPointVertically
        )
        let croppedAreaInAppKit = CGRect(
            x: displayFrame.minX + croppedAreaInDisplayPoints.minX,
            y: displayFrame.maxY - croppedAreaInDisplayPoints.maxY,
            width: croppedAreaInDisplayPoints.width,
            height: croppedAreaInDisplayPoints.height
        )
        let croppedPictureBox = SkillPictureBox(image: croppedPicture)
        let softScenePictureBox = await Task.detached(priority: .userInitiated) { () -> SkillPictureBox? in
            ScreenDrawingBoardBackdrop.softScenePicture(from: croppedPictureBox.image).map { SkillPictureBox(image: $0) }
        }.value
        guard !Task.isCancelled, let softScenePictureBox else { return nil }
        let pictureIdentifier = ScreenDrawingZoomPictureStore.store(softScenePictureBox.image)
        return PlacedMark(
            shape: .boardBackdrop(rect: croppedAreaInAppKit, pictureIdentifier: pictureIdentifier),
            displayFrame: displayFrame,
            cursorTarget: nil,
            cursorLabel: nil
        )
    }

    /// zoom(...): crops the sharp screenshot around the box and puts the
    /// enlarged picture in a lens beside it, on the same display, clear of
    /// what is already marked.
    private func placeZoom(modelRect: CGRect, label: String?, screenCapture: CompanionScreenCapture) -> PlacedMark? {
        let displayFrame = screenCapture.displayFrame
        let sourceRect = ScreenDrawingZoomLayout.clampedSourceRect(modelRect)
        guard let sharpestPicture = ScreenDrawingTextLineReader.sharpestPicture(of: screenCapture) else {
            print("✏️ Screen drawing: zoom skipped (no picture of that screen)")
            return nil
        }
        let sourceInDisplayPoints = CGRect(
            x: sourceRect.minX - displayFrame.minX,
            y: displayFrame.maxY - sourceRect.maxY,
            width: sourceRect.width,
            height: sourceRect.height
        )
        guard let cropInPixels = ScreenDrawingZoomLayout.pixelRect(
            forDisplayPointsRect: sourceInDisplayPoints,
            pictureRegion: sharpestPicture.regionInDisplayPoints,
            pictureSize: CGSize(width: sharpestPicture.picture.width, height: sharpestPicture.picture.height)
        ), let zoomedPicture = sharpestPicture.picture.cropping(to: cropInPixels) else {
            print("✏️ Screen drawing: zoom skipped (the box is outside the screenshot)")
            return nil
        }
        let lensSize = ScreenDrawingZoomLayout.lensSize(forSourceSize: sourceRect.size)
        let lensFrame = ScreenDrawingZoomLayout.lensFrame(
            sourceRect: sourceRect,
            lensSize: lensSize,
            displayFrame: displayFrame,
            occupiedFrames: occupiedMarkFrames
        )
        let pictureIdentifier = ScreenDrawingZoomPictureStore.store(zoomedPicture)
        occupiedMarkFrames.append(sourceRect)
        occupiedMarkFrames.append(lensFrame)
        print("✏️ Screen drawing: zoomed \(Int(sourceRect.width))x\(Int(sourceRect.height)) pt \(String(format: "%.1f", ScreenDrawingZoomLayout.magnification(forSourceSize: sourceRect.size)))x into a lens")
        return PlacedMark(
            shape: .zoom(sourceRect: sourceRect, lensRect: lensFrame, pictureIdentifier: pictureIdentifier, label: label),
            displayFrame: displayFrame,
            cursorTarget: nil,
            cursorLabel: nil
        )
    }

    /// callout(...): the next number on the box, and a row in the legend.
    /// The legend's column is reserved on calm space of that display when
    /// its first callout is drawn (near it), so later rows never land on
    /// something.
    private func placeCallout(calloutRect: CGRect, text: String, screenCapture: CompanionScreenCapture) async -> PlacedMark {
        let displayFrame = screenCapture.displayFrame
        calloutCount += 1
        occupiedMarkFrames.append(calloutRect)
        if calloutLegendColumnFrame == nil || calloutLegendDisplayFrame != displayFrame {
            let legendColumnSize = ScreenDrawingZoomLayout.legendColumnSize
            let calmestSpot = await ScreenDrawingBoardPlacer.calmestTopLeft(
                cardSize: legendColumnSize,
                displayFrame: displayFrame,
                screenCapture: screenCapture,
                occupiedFramesInAppKit: occupiedMarkFrames,
                preferredCenterInDisplayPoints: CGPoint(
                    x: calloutRect.midX - displayFrame.minX,
                    y: displayFrame.maxY - calloutRect.midY
                )
            )
            let legendColumnFrame = CGRect(
                x: displayFrame.minX + calmestSpot.topLeftInDisplayPoints.x,
                y: displayFrame.maxY - calmestSpot.topLeftInDisplayPoints.y - legendColumnSize.height,
                width: legendColumnSize.width,
                height: legendColumnSize.height
            )
            calloutLegendColumnFrame = legendColumnFrame
            calloutLegendDisplayFrame = displayFrame
            calloutLegendRowsUsed = 0
            occupiedMarkFrames.append(legendColumnFrame)
            print("✏️ Screen drawing: callout legend placed at \(Int(calmestSpot.topLeftInDisplayPoints.x)), \(Int(calmestSpot.topLeftInDisplayPoints.y))")
        }
        var legendRowRect: CGRect?
        if let calloutLegendColumnFrame, calloutLegendRowsUsed < ScreenDrawingZoomLayout.maximumLegendRowCount {
            legendRowRect = ScreenDrawingZoomLayout.legendRowFrame(index: calloutLegendRowsUsed, columnFrame: calloutLegendColumnFrame)
            calloutLegendRowsUsed += 1
        } else {
            print("✏️ Screen drawing: callout \(calloutCount) has no room in the legend (badge only)")
        }
        return PlacedMark(
            shape: .callout(rect: calloutRect, number: calloutCount, text: text, legendRowRect: legendRowRect),
            displayFrame: displayFrame,
            cursorTarget: nil,
            cursorLabel: nil
        )
    }

    private func resetCallouts() {
        calloutCount = 0
        calloutLegendColumnFrame = nil
        calloutLegendDisplayFrame = nil
        calloutLegendRowsUsed = 0
    }

    /// tie("name", x, y, w, h, "label"): rings the real thing on screen
    /// (snapped like ring) and draws an arrow to it from the named box.
    private func placeBoardTie(
        boxName: String,
        screenshotRect: CGRect,
        label: String?,
        screenNumberForThisMark: Int?,
        boardLayout: ScreenDrawingBoardLayout
    ) async -> PlacedMark? {
        guard let tiedBox = boardBoxFrame(named: boxName) else { return nil }
        guard let screenCapture = ScreenshotCoordinateMapper.screenCapture(
            forScreenNumber: screenNumberForThisMark ?? selectedScreenNumber,
            among: screenCaptures
        ) else {
            print("✏️ Screen drawing: tie(...) needs a screenshot, skipped")
            return nil
        }
        let mappedRect = ScreenshotCoordinateMapper.appKitGlobalRect(forScreenshotPixelRect: screenshotRect, in: screenCapture)
        let ringedRect: CGRect
        if screenCapture.pageTourScrollPosition != nil {
            ringedRect = mappedRect
        } else {
            ringedRect = await snapRectToControl(mappedRect, label)
        }
        // The arrow stops at the loop, which sits a little outside the box.
        let ringLoopGeometry = ScreenDrawingMarkPathBuilder.ringLoopGeometry(hugging: ringedRect)
        let loopBounds = CGRect(
            x: ringLoopGeometry.center.x - ringLoopGeometry.radiusX,
            y: ringLoopGeometry.center.y - ringLoopGeometry.radiusY,
            width: ringLoopGeometry.radiusX * 2,
            height: ringLoopGeometry.radiusY * 2
        )
        let arrowEnds = ScreenDrawingBoardDiagramLayout.linkEndpoints(from: tiedBox.frame, to: loopBounds)
        occupiedMarkFrames.append(ringedRect)
        print("✏️ Screen drawing: tied box \"\(tiedBox.name)\" to \"\(label ?? "a thing")\" on screen")
        return PlacedMark(
            shape: .tie(from: arrowEnds.start, to: arrowEnds.end, ringRect: ringedRect, label: label),
            displayFrame: screenCapture.displayFrame,
            cursorTarget: nil,
            cursorLabel: nil
        )
    }

    /// Forgets the open board (its card stays drawn): marks after this go
    /// on the screenshot again.
    private func closeBoard() {
        activeBoardLayout = nil
        boardCameraTargetFrame = nil
        boardBoxFramesByName.removeAll()
        boardBoxTextsByName.removeAll()
        boardBoxShapesByName.removeAll()
        boardBoxNamesInOrder.removeAll()
        usedBoardGridCells.removeAll()
        linkedBoardBoxPairs.removeAll()
        stepListBadgeCenters.removeAll()
    }

    /// A step list's rows in board units mapped onto the card, remembering
    /// each badge's center so tick(n) lands on it.
    private func stepListShape(
        items: [String],
        isRecap: Bool,
        in stepListAreaInBoardUnits: CGRect,
        boardLayout: ScreenDrawingBoardLayout
    ) -> ScreenDrawingMarkShape {
        let rowFramesInBoardUnits = ScreenDrawingLessonLayout.stepRowFrames(count: items.count, in: stepListAreaInBoardUnits)
        stepListBadgeCenters = rowFramesInBoardUnits.map { rowFrameInBoardUnits in
            boardLayout.appKitPoint(forBoardUnitPoint: ScreenDrawingLessonLayout.badgeCenter(inStepRow: rowFrameInBoardUnits))
        }
        return .stepList(
            rowFrames: rowFramesInBoardUnits.map { boardLayout.appKitRect(forBoardUnitRect: $0) },
            items: items,
            isRecap: isRecap,
            fontSize: 16 * boardLayout.pointsPerUnit
        )
    }

    /// page("title"): the board's marks fade when the next say line starts,
    /// and a fresh card takes the same spot, with "2 of 3" in its corner.
    /// With no board open it simply opens one.
    private func openNextBoardPage(title: String?, columnCount: Int?, rowCount: Int?) async {
        guard let previousBoardLayout = activeBoardLayout else {
            await placeAndAddMark(for: .board(title: title, columnCount: columnCount, rowCount: rowCount), markOptions: ScreenDrawingMarkOptions())
            return
        }
        let nextPageNumber = boardPageNumber + 1
        let lessonPageCount = boardPageCount
        closeBoard()
        activeBoardLayout = previousBoardLayout
        activeBoardGrid = ScreenDrawingBoardDiagramLayout.gridSize(columnCount: columnCount, rowCount: rowCount)
        boardPageNumber = nextPageNumber
        boardPageCount = lessonPageCount
        occupiedMarkFrames = [previousBoardLayout.cardFrame]

        // Like a page tour's scrollTo: the turn happens with the next say
        // line, so the old page stays up while its last line is spoken.
        isNewPageSectionWaitingForSpokenLine = true
        let previousBoardContentFrame = previousBoardLayout.drawingAreaFrame
        boardCameraTargetFrame = nil
        addPlacedMark(PlacedMark(
            shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
            canvasActionAtStart: { screenDrawingCanvas in
                // The old page pans off to the left (and the camera eases
                // back out if it was pushed in).
                screenDrawingCanvas.eraseMarksAlreadyStarted(slidingBoardContentAway: true)
                screenDrawingCanvas.moveBoardCamera(boardContentRect: previousBoardContentFrame, toTargetRect: nil)
            },
            holdsFollowingMarksForSeconds: Self.boardPageTurnPauseInSeconds
        ))
        let nextPageShape = ScreenDrawingMarkShape.board(
            rect: previousBoardLayout.cardFrame,
            title: title,
            pageLabel: ScreenDrawingLessonLayout.pageLabel(pageNumber: nextPageNumber, pageCount: lessonPageCount)
        )
        markDescriptionsForModel.append(nextPageShape.descriptionForModel)
        addPlacedMark(PlacedMark(
            shape: nextPageShape,
            displayFrame: previousBoardLayout.displayFrame,
            cursorTarget: nil,
            cursorLabel: nil
        ))
        print("✏️ Screen drawing: board page \(nextPageNumber) \"\(title ?? "")\"")
    }

    /// The old page fades (0.45 s) before the new card comes in.
    private static let boardPageTurnPauseInSeconds: TimeInterval = 0.5

    /// change("lens", "f/2"): the named box changes in place when its turn
    /// in the voice comes (old look fades, new one pops in), with the
    /// cursor beside it. Its frame stays, so links and focus still fit.
    private func changeBoardBox(named requestedName: String, newText: String?, newIconWord: String?, newLookWord: String?) {
        guard let activeBoardLayout else {
            print("✏️ Screen drawing: change(...) outside a board was skipped")
            return
        }
        guard let changedBox = boardBoxFrame(named: requestedName),
              case .node(let boxFrame, let oldText, let boxStyle, let oldIconSymbolName, let oldLook)? = boardBoxShapesByName[changedBox.name] else {
            return
        }
        // Only a picture that exists; otherwise the old picture stays.
        let newIconSymbolName = pictureStoredName(forIconWord: newIconWord, boxStyle: boxStyle)
        let changedShape = ScreenDrawingMarkShape.node(
            rect: boxFrame,
            text: newText ?? oldText,
            style: boxStyle,
            iconSymbolName: newIconSymbolName ?? oldIconSymbolName,
            look: ScreenDrawingBoardPictureLook.named(newLookWord) ?? oldLook
        )
        boardBoxShapesByName[changedBox.name] = changedShape
        if let newText {
            boardBoxTextsByName[changedBox.name] = newText
        }
        markDescriptionsForModel.append("changed \"\(oldText.prefix(40))\"" + (newText.map { " to \"\($0.prefix(40))\"" } ?? ""))

        let pointCursor = self.pointCursor
        let cursorSpot = spotThroughBoardCamera(ScreenDrawingBoardPictureNode.cursorSpot(besideBoxFrame: boxFrame))
        let displayFrame = activeBoardLayout.displayFrame
        addPlacedMark(PlacedMark(
            shape: nil, displayFrame: .zero, cursorTarget: nil, cursorLabel: nil,
            canvasActionAtStart: { screenDrawingCanvas in
                pointCursor(cursorSpot, displayFrame, "")
                if !screenDrawingCanvas.changeBoardBoxMark(at: boxFrame, to: changedShape) {
                    print("✏️ Screen drawing: change(\"\(requestedName)\") found the box gone, skipped")
                }
            }
        ))
        print("✏️ Screen drawing: change \"\(changedBox.name)\"")
    }

    /// The frame of the box the model named, matched loosely (case, spaces,
    /// or the box's own words). Logs and returns nil when there's none.
    private func boardBoxFrame(named requestedName: String) -> (name: String, frame: CGRect)? {
        guard let matchedName = ScreenDrawingBoardDiagramLayout.boxName(
            matching: requestedName,
            namesInOrder: boardBoxNamesInOrder,
            textsByName: boardBoxTextsByName
        ), let boxFrame = boardBoxFramesByName[matchedName] else {
            print("✏️ Screen drawing: no box named \"\(requestedName)\" on the board, skipped")
            return nil
        }
        return (matchedName, boxFrame)
    }

    /// The line between two boxes: straight when nothing is in the way,
    /// otherwise bent around the other boxes on the board.
    private func boardLinkRoute(from fromBox: (name: String, frame: CGRect), to toBox: (name: String, frame: CGRect)) -> [CGPoint] {
        let otherBoxFrames = boardBoxNamesInOrder
            .filter { $0 != fromBox.name && $0 != toBox.name }
            .compactMap { boardBoxFramesByName[$0] }
        return ScreenDrawingBoardDiagramLayout.linkRoute(from: fromBox.frame, to: toBox.frame, avoiding: otherBoxFrames)
    }

    private func hasBoardLink(between firstName: String, and secondName: String) -> Bool {
        guard let firstBox = boardBoxFrame(named: firstName), let secondBox = boardBoxFrame(named: secondName) else {
            return true
        }
        return linkedBoardBoxPairs.contains("\(firstBox.name)→\(secondBox.name)")
            || linkedBoardBoxPairs.contains("\(secondBox.name)→\(firstBox.name)")
    }

    /// A mark drawn on the open whiteboard: board units mapped onto the
    /// card. Nothing is snapped (there are no real controls on a board), and
    /// the cursor flies to point(...) as usual.
    private func placeMarkOnBoard(for command: ScreenDrawingCommand, boardLayout: ScreenDrawingBoardLayout) -> PlacedMark? {
        let displayFrame = boardLayout.displayFrame
        func boardPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            boardLayout.appKitPoint(forBoardUnitPoint: CGPoint(x: x, y: y))
        }
        func boardRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            boardLayout.appKitRect(forBoardUnitRect: CGRect(x: x, y: y, width: width, height: height))
        }
        func boardMark(_ shape: ScreenDrawingMarkShape) -> PlacedMark {
            PlacedMark(shape: shape, displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)
        }
        /// A mark about one box: Clicky's cursor flies beside the box (no
        /// bubble) as it is drawn.
        func boardMarkWithCursorBeside(_ shape: ScreenDrawingMarkShape, boxFrame: CGRect) -> PlacedMark {
            var placedMark = PlacedMark(
                shape: shape,
                displayFrame: displayFrame,
                cursorTarget: spotThroughBoardCamera(ScreenDrawingBoardPictureNode.cursorSpot(besideBoxFrame: boxFrame)),
                cursorLabel: ""
            )
            placedMark.cursorRidesAlong = true
            return placedMark
        }

        switch command {
        case .freeShape(let kindName, let elements, let style, let label):
            let boardElements = elements.map { element in element.mapped { boardPoint($0.x, $0.y) } }
            return boardMark(.freeShape(kindName: kindName, elements: boardElements, style: style, label: label))
        case .styledText(let x, let y, let text, var style):
            style.size = Self.styledTextSizeInPoints(style: style, pointsPerUnit: boardLayout.pointsPerUnit)
            return boardMark(.styledText(origin: boardPoint(x, y), text: text, style: style))
        case .boardNode(let x, let y, let width, let height, let text):
            return boardMark(.node(rect: boardRect(x, y, width, height), text: text))
        case .point(let x, let y, let label):
            let pointOnBoard = boardPoint(x, y)
            return PlacedMark(shape: .pointRing(center: pointOnBoard), displayFrame: displayFrame, cursorTarget: pointOnBoard, cursorLabel: label)
        case .ring(let x, let y, let width, let height, let label):
            return boardMark(.ring(rect: boardRect(x, y, width, height), label: label))
        case .highlight(let x, let y, let width, let height):
            return boardMark(.highlight(rect: boardRect(x, y, width, height)))
        case .underline(let x, let y, let width):
            let underlineStart = boardPoint(x, y)
            let underlineEnd = boardPoint(x + width, y)
            return boardMark(.underline(start: underlineStart, width: max(4, underlineEnd.x - underlineStart.x)))
        case .arrow(let fromX, let fromY, let toX, let toY, let label):
            return boardMark(.arrow(from: boardPoint(fromX, fromY), to: boardPoint(toX, toY), label: label))
        case .label(let x, let y, let text):
            return boardMark(.label(topLeft: boardPoint(x, y), text: text))
        case .stepNumber(let x, let y, let number):
            return boardMark(.stepNumber(center: boardPoint(x, y), number: number))
        case .frame(let x, let y, let width, let height, let label):
            return boardMark(.frame(rect: boardRect(x, y, width, height), label: label))
        case .trace(let points, let label):
            return boardMark(.trace(points: points.map { boardPoint($0.x, $0.y) }, label: label))
        case .write(let x, let y, let text):
            return boardMark(.write(topLeft: boardPoint(x, y), text: text))
        case .sticky(let x, let y, let text):
            return boardMark(.sticky(topLeft: boardPoint(x, y), text: text))
        case .check(let x, let y):
            return boardMark(.check(center: boardPoint(x, y)))
        case .cross(let x, let y):
            return boardMark(.cross(center: boardPoint(x, y)))
        case .spotlight(let x, let y, let width, let height):
            return boardMark(.spotlight(rect: boardRect(x, y, width, height)))
        case .boardBox(let name, let text, let column, let row, let styleName, let iconWord, let lookWord):
            let boxStyle = ScreenDrawingBoardBoxStyle.named(styleName)
            // A hero picture, a drawn one, a library one or a symbol this
            // Mac has: a box with nothing to show stays a box instead of an
            // empty picture.
            var iconSymbolName = pictureStoredName(forIconWord: iconWord ?? boxStyle.defaultIconWord, boxStyle: boxStyle)
            // No detailed picture for this thing (only a plain symbol, or
            // nothing): Clicky asks the model to draw one on the side and
            // swaps it in when it arrives. Meanwhile the symbol shows, or an
            // empty picture spot so the box already has its picture layout.
            var pictureWordToDraw: String?
            // Its picture is already being drawn ahead (a storyboard named
            // it): an empty picture spot now, the picture when it arrives.
            let prefetchedPictureWord = iconWord
                .map { ScreenDrawingDrawnPictureRules.normalizedName($0) }
                .flatMap { pictureWordsBeingPrefetched.contains($0) ? $0 : nil }
            if let prefetchedPictureWord, boxStyle != .diamond, iconSymbolName == nil {
                iconSymbolName = ScreenDrawingPictureReference.pendingDrawnPrefix + prefetchedPictureWord
            }
            if let iconWord, boxStyle != .diamond, shouldAskModelToDrawPicture(forIconWord: iconWord, currentStoredName: iconSymbolName) {
                pictureWordToDraw = iconWord
                if iconSymbolName == nil {
                    iconSymbolName = ScreenDrawingPictureReference.pendingDrawnPrefix + ScreenDrawingDrawnPictureRules.normalizedName(iconWord)
                }
            }
            let boxCell = ScreenDrawingBoardDiagramLayout.cell(
                requestedColumn: column,
                requestedRow: row,
                usedCells: usedBoardGridCells,
                columnCount: activeBoardGrid.columnCount,
                rowCount: activeBoardGrid.rowCount
            )
            usedBoardGridCells.insert(boxCell)
            let boxFrameInUnits = ScreenDrawingBoardDiagramLayout.boxFrameInBoardUnits(
                text: text,
                cell: boxCell,
                columnCount: activeBoardGrid.columnCount,
                rowCount: activeBoardGrid.rowCount,
                hasIcon: iconSymbolName != nil,
                style: boxStyle
            )
            let boxFrame = boardLayout.appKitRect(forBoardUnitRect: boxFrameInUnits)
            if boardBoxFramesByName[name] == nil {
                boardBoxNamesInOrder.append(name)
            }
            boardBoxFramesByName[name] = boxFrame
            boardBoxTextsByName[name] = text
            let boxShape = ScreenDrawingMarkShape.node(
                rect: boxFrame,
                text: text,
                style: boxStyle,
                iconSymbolName: iconSymbolName,
                look: ScreenDrawingBoardPictureLook.named(lookWord) ?? .normal
            )
            boardBoxShapesByName[name] = boxShape
            if let prefetchedPictureWord, boxStyle != .diamond {
                boxesWaitingForPrefetchedPicture[prefetchedPictureWord, default: []].append((name, boxShape))
            }
            if let pictureWordToDraw {
                askModelToDrawPicture(forIconWord: pictureWordToDraw, boxName: name, boxShape: boxShape)
            }
            return boardMarkWithCursorBeside(boxShape, boxFrame: boxFrame)
        case .boardGroup(let label, let memberNames):
            let memberFrames = memberNames.compactMap { boardBoxFrame(named: $0)?.frame }
            // AppKit's y goes up, so the group's top edge is its maxY.
            guard let groupFrame = ScreenDrawingBoardDiagramLayout.groupFrame(aroundBoxFrames: memberFrames, isTopEdgeAtMaxY: true) else {
                return nil
            }
            return boardMark(.group(rect: groupFrame, label: label))
        case .boardLink(let fromName, let toName, let label):
            guard let fromBox = boardBoxFrame(named: fromName), let toBox = boardBoxFrame(named: toName),
                  fromBox.name != toBox.name else { return nil }
            linkedBoardBoxPairs.insert("\(fromBox.name)→\(toBox.name)")
            return boardMark(.link(points: boardLinkRoute(from: fromBox, to: toBox), label: label))
        case .boardFlow(let fromName, let toName, let label):
            guard let fromBox = boardBoxFrame(named: fromName), let toBox = boardBoxFrame(named: toName),
                  fromBox.name != toBox.name else { return nil }
            // The same route as the link, so the dot rides along the line,
            // and the cursor goes ahead to where it arrives.
            return boardMarkWithCursorBeside(
                .flowDot(points: boardLinkRoute(from: fromBox, to: toBox), destinationRect: toBox.frame, label: label),
                boxFrame: toBox.frame
            )
        case .boardFocus(let name):
            guard let focusedBox = boardBoxFrame(named: name) else { return nil }
            return boardMarkWithCursorBeside(.boxGlow(rect: focusedBox.frame), boxFrame: focusedBox.frame)
        case .boardNote(let name, let text):
            guard let annotatedBox = boardBoxFrame(named: name) else { return nil }
            // A caption in the strip under the drawing, not words squeezed
            // under the picture (they ran into links and other pictures);
            // the cursor still goes to the picture it's about, and the
            // next caption fades this one (see `placeAndAddMark`).
            var captionStyle = ScreenDrawingTextStyle()
            captionStyle.alignment = .center
            captionStyle.fontName = ScreenDrawingBoardTheme.captionFontName
            captionStyle.size = ScreenDrawingBoardCaptionStrip.fontSizeInPoints(pointsPerUnit: boardLayout.pointsPerUnit)
            let captionText = ScreenDrawingStoryboardText.limitedToWordCount(text, maximumWordCount: ScreenDrawingBoardCaptionStrip.maximumWordCount)
            let captionSize = ScreenDrawingStyledTextLayout.estimatedSize(of: captionText, style: captionStyle)
            let captionTopCenter = ScreenDrawingBoardCaptionStrip.captionTopCenter(
                captionStripFrame: boardLayout.captionStripFrame,
                captionHeightInPoints: captionSize.height
            )
            return boardMarkWithCursorBeside(.styledText(origin: captionTopCenter, text: captionText, style: captionStyle), boxFrame: annotatedBox.frame)
        case .boardPoint(let name, let label):
            guard let pointedBox = boardBoxFrame(named: name) else { return nil }
            // Not riding along: the cursor flies there first, with its
            // bubble, and the small ring lands as it arrives.
            let pointedSpot = spotThroughBoardCamera(ScreenDrawingBoardPictureNode.cursorSpot(besideBoxFrame: pointedBox.frame))
            return PlacedMark(shape: .pointRing(center: pointedSpot), displayFrame: displayFrame, cursorTarget: pointedSpot, cursorLabel: label ?? "")
        case .boardRing(let name, let label):
            guard let ringedBox = boardBoxFrame(named: name) else { return nil }
            return boardMarkWithCursorBeside(.ring(rect: ringedBox.frame.insetBy(dx: -6, dy: -6), label: label), boxFrame: ringedBox.frame)
        case .boardChart(let kind, _, let items, let unit, let column, let row):
            let chartArea = ScreenDrawingChartLayout.areaInBoardUnits(
                column: column, row: row,
                columnCount: activeBoardGrid.columnCount, rowCount: activeBoardGrid.rowCount
            )
            return boardMark(.chart(kind: kind, rect: boardLayout.appKitRect(forBoardUnitRect: chartArea), items: items, unit: unit))
        case .boardTable(let rows, let column, let row):
            let tableArea = ScreenDrawingChartLayout.areaInBoardUnits(
                column: column, row: row,
                columnCount: activeBoardGrid.columnCount, rowCount: activeBoardGrid.rowCount
            )
            return boardMark(.table(rect: boardLayout.appKitRect(forBoardUnitRect: tableArea), rows: rows))
        case .boardFormula(let text, let x, let y, let column, let row):
            let formulaCenter: CGPoint
            if let x, let y {
                formulaCenter = boardPoint(x, y)
            } else {
                let formulaArea = ScreenDrawingChartLayout.areaInBoardUnits(
                    column: column, row: row,
                    columnCount: activeBoardGrid.columnCount, rowCount: activeBoardGrid.rowCount
                )
                formulaCenter = boardPoint(formulaArea.midX, formulaArea.midY)
            }
            // The formula shrinks with the board on a small display.
            return boardMark(.formula(center: formulaCenter, text: text, fontSize: 28 * boardLayout.pointsPerUnit))
        case .clickTarget:
            // Nothing on a board can be clicked.
            print("✏️ Screen drawing: target(...) on a board was skipped")
            return nil
        case .zoom, .callout:
            // They are about the real screen; the board is Clicky's own.
            print("✏️ Screen drawing: zoom or callout on a board was skipped (use endBoard() first)")
            return nil
        case .board, .say, .onScreen, .clearDrawing, .eraseMark, .recolorMark, .scrollToPageScreen, .dimEarlierNotes, .thinkingPause,
             .waitForUser, .finishWalkthrough, .endBoard, .boardTie, .boardPage, .boardChange,
             .boardQuestion, .boardCameraPush, .boardCameraPullBack, .pictureStart, .pictureLayer, .pictureEnd:
            return nil
        case .boardSteps(let items, let column, let row):
            let stepListArea = ScreenDrawingChartLayout.areaInBoardUnits(
                column: column, row: row,
                columnCount: activeBoardGrid.columnCount, rowCount: activeBoardGrid.rowCount
            )
            return boardMark(stepListShape(items: items, isRecap: false, in: stepListArea, boardLayout: boardLayout))
        case .boardTick(let stepNumber):
            guard stepListBadgeCenters.indices.contains(stepNumber - 1) else {
                print("✏️ Screen drawing: tick(\(stepNumber)) has no such step on the board, skipped")
                return nil
            }
            return boardMark(.check(center: stepListBadgeCenters[stepNumber - 1]))
        case .boardRecap(let items):
            let recapArea = ScreenDrawingChartLayout.areaInBoardUnits(
                column: nil, row: nil,
                columnCount: activeBoardGrid.columnCount, rowCount: activeBoardGrid.rowCount
            )
            return boardMark(stepListShape(items: items, isRecap: true, in: recapArea, boardLayout: boardLayout))
        }
    }

    /// Notes what a mark sits on, so later notes stay off it.
    private func rememberedPlacedMark(_ placedMark: PlacedMark) -> PlacedMark {
        if let shape = placedMark.shape,
           let anchoredFrame = ScreenDrawingScreenChangeRules.anchoredFrame(of: shape) {
            occupiedMarkFrames.append(anchoredFrame)
        }
        return placedMark
    }

    /// A sticky, write or label note, moved beside what it would cover and
    /// kept on its display. The note itself is then taken space too, so
    /// two notes don't stack.
    private func placedNoteMark(_ noteShape: ScreenDrawingMarkShape, displayFrame: CGRect) -> PlacedMark {
        guard let estimatedNoteSize = ScreenDrawingNotePlacement.estimatedNoteSize(for: noteShape) else {
            return PlacedMark(shape: noteShape, displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)
        }
        let proposedTopLeft: CGPoint
        switch noteShape {
        case .sticky(let topLeft, _), .write(let topLeft, _), .label(let topLeft, _):
            proposedTopLeft = topLeft
        default:
            return PlacedMark(shape: noteShape, displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)
        }
        let proposedFrame = ScreenDrawingNotePlacement.noteFrame(topLeft: proposedTopLeft, size: estimatedNoteSize)
        let placedFrame = ScreenDrawingNotePlacement.placedNoteFrame(
            proposedFrame: proposedFrame,
            avoiding: occupiedMarkFrames,
            within: displayFrame
        )
        occupiedMarkFrames.append(placedFrame)
        let placedTopLeft = ScreenDrawingNotePlacement.topLeft(ofNoteFrame: placedFrame)
        if hypot(placedTopLeft.x - proposedTopLeft.x, placedTopLeft.y - proposedTopLeft.y) > 1 {
            print("✏️ Screen drawing: moved a note \(Int(hypot(placedTopLeft.x - proposedTopLeft.x, placedTopLeft.y - proposedTopLeft.y))) pt so it doesn't cover a marked thing or run off the screen")
        }

        let placedShape: ScreenDrawingMarkShape
        switch noteShape {
        case .sticky(_, let text):
            placedShape = .sticky(topLeft: placedTopLeft, text: text)
        case .write(_, let text):
            placedShape = .write(topLeft: placedTopLeft, text: text)
        case .label(_, let text):
            placedShape = .label(topLeft: placedTopLeft, text: text)
        default:
            placedShape = noteShape
        }
        return PlacedMark(shape: placedShape, displayFrame: displayFrame, cursorTarget: nil, cursorLabel: nil)
    }
}

/// Optional soft sounds as marks appear (panel switch "Drawing sounds",
/// off by default). Uses sounds that ship with macOS, quietly.
@MainActor
enum ScreenDrawingPenSound {
    static let soundVolume: Float = 0.15

    static func play(for markShape: ScreenDrawingMarkShape) {
        let systemSoundName: String
        switch markShape {
        case .sticky, .stepNumber, .label, .write:
            systemSoundName = "Tink"
        case .spotlight:
            systemSoundName = "Bottle"
        default:
            systemSoundName = "Pop"
        }
        // A copy, so marks close together each get their own sound instead
        // of cutting the previous one off.
        guard let penSound = NSSound(named: NSSound.Name(systemSoundName))?.copy() as? NSSound else { return }
        penSound.volume = soundVolume
        penSound.play()
    }
}

/// When a ring the model drew should move onto the control Accessibility
/// found at its center.
nonisolated enum ScreenDrawingRingSnapping {

    /// The control must be centered inside the model's box (with some slack,
    /// since the model's box is rough) and about the same size: not a tiny
    /// icon inside a big ring around a whole panel, and not a whole toolbar
    /// around a small ring.
    ///
    /// A control whose name matches the ring's label well (found by name in
    /// the window, the model's box being off) is the thing meant: the ring
    /// goes around it wherever it is, unless it is far bigger than the box.
    static func shouldSnapRing(modelRect: CGRect, toControlFrame controlFrame: CGRect, labelMatchScore: Double = 0) -> Bool {
        guard modelRect.width > 0, modelRect.height > 0,
              controlFrame.width > 0, controlFrame.height > 0 else {
            return false
        }
        if labelMatchScore >= PrecisePointingSnapper.windowLabelSearchMinimumMatchScore {
            let modelArea = max(400, modelRect.width * modelRect.height)
            return controlFrame.width * controlFrame.height / modelArea <= 9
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
