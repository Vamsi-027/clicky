//
//  ComputerActionOutlineChangesTests.swift
//  leanring-buddyTests
//
//  Clicky Drive phase 2: control numbers that stay put between looks,
//  sending only the outline lines that changed, the linked turn's prompt,
//  and reading the Responses WebSocket's events. No window is read and
//  nothing is sent.
//

import Foundation
import Testing
@testable import leanring_buddy

struct ComputerActionOutlineChangesTests {

    // MARK: Numbers that stay put

    @Test func controlKeepsItsNumberWhenOthersAppearBeforeIt() {
        var elementNumbering = ComputerActionElementNumbering()
        elementNumbering.startLook()
        let searchNumber = elementNumbering.number(forRole: "AXTextField", subrole: "AXSearchField", name: "Search")
        let playNumber = elementNumbering.number(forRole: "AXButton", subrole: nil, name: "Play")
        #expect(searchNumber == 1)
        #expect(playNumber == 2)

        elementNumbering.startLook()
        let newBannerNumber = elementNumbering.number(forRole: "AXButton", subrole: nil, name: "Close banner")
        let searchNumberAgain = elementNumbering.number(forRole: "AXTextField", subrole: "AXSearchField", name: "Search")
        let playNumberAgain = elementNumbering.number(forRole: "AXButton", subrole: nil, name: "Play")
        #expect(newBannerNumber == 3)
        #expect(searchNumberAgain == 1)
        #expect(playNumberAgain == 2)
    }

    @Test func sameNamedControlsKeepTheirOrderAndNeverShareANumber() {
        var elementNumbering = ComputerActionElementNumbering()
        elementNumbering.startLook()
        let firstReply = elementNumbering.number(forRole: "AXLink", subrole: nil, name: "Reply")
        let secondReply = elementNumbering.number(forRole: "AXLink", subrole: nil, name: "Reply")
        #expect(firstReply != secondReply)

        elementNumbering.startLook()
        #expect(elementNumbering.number(forRole: "AXLink", subrole: nil, name: "Reply") == firstReply)
        #expect(elementNumbering.number(forRole: "AXLink", subrole: nil, name: "Reply") == secondReply)
        // A third one is new.
        #expect(elementNumbering.number(forRole: "AXLink", subrole: nil, name: "Reply") == 3)
    }

    @Test func nameCaseAndSpacesDontMakeANewControl() {
        #expect(
            ComputerActionElementNumbering.baseElementKey(role: "AXButton", subrole: nil, name: "  Sign   In ")
                == ComputerActionElementNumbering.baseElementKey(role: "AXButton", subrole: nil, name: "sign in")
        )
    }

    // MARK: What changed

    private let youTubeResultsOutline = """
    App: Safari
    Window: dune trailer - YouTube
    Page address: https://www.youtube.com/results?search_query=dune+trailer
    Has focus: [1]
    [1] search field “Search” value: “dune trailer”
    [2] button “Search”
    [3] link “Dune: Part Three | Official Trailer”
    [4] link “Dune trailer reaction”
      1.2M views
      3 days ago
    [5] link “Shorts”
    [6] link “Subscriptions”
    [7] link “History”
    [8] link “Watch later”
    [9] link “Liked videos”
    [10] link “Your videos”
    Menu bar:
    [11] menu “Safari”
    [12] menu “File”
    """

    @Test func firstLookSendsTheWholeOutline() {
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: nil,
            currentOutline: youTubeResultsOutline,
            changeOnlyLooksInARow: 0
        )
        #expect(outlineToSend == .wholeOutline(text: youTubeResultsOutline, reason: "first look"))
    }

    @Test func smallChangeSendsOnlyTheChangedLines() {
        let currentOutline = youTubeResultsOutline
            .replacingOccurrences(of: "Has focus: [1]", with: "Has focus: [2]")
            .replacingOccurrences(of: "[4] link “Dune trailer reaction”\n  1.2M views\n", with: "")
            .replacingOccurrences(of: "[2] button “Search”", with: "[2] button “Search” (focused)")
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: youTubeResultsOutline,
            currentOutline: currentOutline,
            changeOnlyLooksInARow: 0
        )
        guard case .changesOnly(let changesText, _) = outlineToSend else {
            Issue.record("expected only the changes, got \(outlineToSend)")
            return
        }
        #expect(changesText.contains("Has focus: [2]"))
        #expect(changesText.contains("Window: dune trailer - YouTube"))
        #expect(changesText.contains("Gone: [4]"))
        #expect(changesText.contains("1.2M views"))
        #expect(changesText.contains("New or changed:\n[2] button “Search” (focused)"))
        // A changed control is listed once, not also as gone.
        #expect(!changesText.contains("Gone: [2]"))
        #expect(!changesText.contains("[6] link"))
    }

    @Test func nothingChangedSaysSo() {
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: youTubeResultsOutline,
            currentOutline: youTubeResultsOutline,
            changeOnlyLooksInARow: 0
        )
        guard case .changesOnly(let changesText, let changedLineCount) = outlineToSend else {
            Issue.record("expected only the changes, got \(outlineToSend)")
            return
        }
        #expect(changedLineCount == 0)
        #expect(changesText.contains("(nothing else changed since your last look)"))
    }

    @Test func newPageSendsTheWholeOutline() {
        let watchPageOutline = youTubeResultsOutline.replacingOccurrences(
            of: "https://www.youtube.com/results?search_query=dune+trailer",
            with: "https://www.youtube.com/watch?v=abc"
        )
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: youTubeResultsOutline,
            currentOutline: watchPageOutline,
            changeOnlyLooksInARow: 0
        )
        #expect(outlineToSend == .wholeOutline(text: watchPageOutline, reason: "new window or page"))
    }

    @Test func mostlyChangedOutlineSendsTheWholeOutline() {
        let rewrittenOutline = youTubeResultsOutline
            .components(separatedBy: "\n")
            .map { ComputerActionOutlineChanges.isHeaderLine($0) ? $0 : $0 + " (off screen)" }
            .joined(separator: "\n")
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: youTubeResultsOutline,
            currentOutline: rewrittenOutline,
            changeOnlyLooksInARow: 0
        )
        #expect(outlineToSend == .wholeOutline(text: rewrittenOutline, reason: "most of it changed"))
    }

    @Test func wholeOutlineAgainAfterAFewChangeOnlyLooks() {
        let outlineToSend = ComputerActionOutlineChanges.outlineToSend(
            previousOutlineSeenByModel: youTubeResultsOutline,
            currentOutline: youTubeResultsOutline,
            changeOnlyLooksInARow: ComputerActionOutlineChanges.maximumChangeOnlyLooksInARow
        )
        #expect(outlineToSend == .wholeOutline(text: youTubeResultsOutline, reason: "refresh"))
    }

    @Test func controlNumberIsReadFromIndentedMenuLines() {
        #expect(ComputerActionOutlineChanges.controlNumber(inOutlineLine: "  [42] menu item “Export…”") == 42)
        #expect(ComputerActionOutlineChanges.controlNumber(inOutlineLine: "  some text [3]") == nil)
    }

    // MARK: The linked turn's prompt

    @Test func linkedPromptCarriesOnlyWhatsNew() {
        let linkedPrompt = ComputerActionPrompt.linkedStepPrompt(
            newStepsSinceLastReply: ["clicked [3] link “Dune: Part Three | Official Trailer”"],
            newUserNotesSinceLastReply: [],
            outlineToSend: .changesOnly(text: "App: Safari\nNew or changed:\n[13] button “Pause”", changedLineCount: 1),
            stepNumber: 3,
            maximumStepCount: 20,
            screenshotNote: "The screenshot is 1024x640 pixels."
        )
        #expect(linkedPrompt.contains("Done since your last reply"))
        #expect(linkedPrompt.contains("- clicked [3]"))
        #expect(linkedPrompt.contains("only what changed since your last look"))
        #expect(linkedPrompt.contains("[13] button “Pause”"))
        #expect(linkedPrompt.contains("newest screenshot"))
        #expect(linkedPrompt.contains("turn 3 of at most 20"))
        // The goal and older steps are already in the conversation.
        #expect(!linkedPrompt.contains("The user asked"))
        #expect(!linkedPrompt.contains("What the user said since"))
    }

    @Test func linkedPromptWithoutAScreenshotSaysHowToLook() {
        let linkedPrompt = ComputerActionPrompt.linkedStepPrompt(
            newStepsSinceLastReply: [],
            newUserNotesSinceLastReply: [],
            outlineToSend: .changesOnly(text: "App: Safari", changedLineCount: 0),
            stepNumber: 4,
            maximumStepCount: 20,
            screenshotNote: nil
        )
        #expect(linkedPrompt.contains("No screenshot this turn"))
        #expect(linkedPrompt.contains("look()"))
    }

    // MARK: When a linked turn sends a screenshot

    @Test func smallChangesGoWithoutAScreenshot() {
        let decision = ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(
            outlineToSend: .changesOnly(text: "App: Safari", changedLineCount: 4),
            numberedControlCount: 100,
            modelAskedToSeeTheScreen: false,
            lastTurnClickedByPixels: false
        )
        #expect(decision.needsScreenshot == false)
        // A routine refresh of the outline text needs no picture either.
        #expect(ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(
            outlineToSend: .wholeOutline(text: "App: Safari", reason: "refresh"),
            numberedControlCount: 100,
            modelAskedToSeeTheScreen: false,
            lastTurnClickedByPixels: false
        ).needsScreenshot == false)
    }

    @Test func screenshotGoesWhenTheOutlineIsntEnough() {
        let changes = ComputerActionOutlineToSend.changesOnly(text: "App: Safari", changedLineCount: 1)
        #expect(ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(outlineToSend: changes, numberedControlCount: 100, modelAskedToSeeTheScreen: true, lastTurnClickedByPixels: false).needsScreenshot)
        #expect(ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(outlineToSend: changes, numberedControlCount: 100, modelAskedToSeeTheScreen: false, lastTurnClickedByPixels: true).needsScreenshot)
        #expect(ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(outlineToSend: changes, numberedControlCount: 3, modelAskedToSeeTheScreen: false, lastTurnClickedByPixels: false).needsScreenshot)
        #expect(ComputerActionScreenshotRule.linkedTurnNeedsScreenshot(
            outlineToSend: .wholeOutline(text: "App: Safari", reason: "new window or page"),
            numberedControlCount: 100,
            modelAskedToSeeTheScreen: false,
            lastTurnClickedByPixels: false
        ).needsScreenshot)
    }

    // MARK: WebSocket events

    @Test func webSocketEventsAreRead() {
        #expect(ResponsesWebSocketEvent.parse(["type": "response.created", "response": ["id": "resp_1"]]) == .responseCreated(responseIdentifier: "resp_1"))
        #expect(ResponsesWebSocketEvent.parse(["type": "response.output_text.delta", "delta": "```act"]) == .textDelta("```act"))
        #expect(ResponsesWebSocketEvent.parse(["type": "response.completed", "response": ["id": "resp_1"]]) == .responseFinished(responseIdentifier: "resp_1"))
        #expect(ResponsesWebSocketEvent.parse(["type": "response.incomplete", "response": ["id": "resp_2"]]) == .responseFinished(responseIdentifier: "resp_2"))
        #expect(ResponsesWebSocketEvent.parse([
            "type": "error",
            "status": 400,
            "error": ["type": "invalid_request_error", "code": "previous_response_not_found", "message": "Previous response not found."]
        ]) == .error(statusCode: 400, errorCode: "previous_response_not_found", message: "Previous response not found."))
        #expect(ResponsesWebSocketEvent.parse(["type": "response.output_item.added"]) == .other)
        #expect(ResponsesWebSocketEvent.errorMeansEarlierTurnsAreLost(errorCode: "previous_response_not_found"))
        #expect(!ResponsesWebSocketEvent.errorMeansEarlierTurnsAreLost(errorCode: "rate_limit_exceeded"))
    }

    @Test func timingLineSaysHowTheRequestWentOut() {
        var timingLog = ComputerActionTimingLog(pace: .fast)
        timingLog.startTurn(turnNumber: 1)
        timingLog.noteModelRequest("WebSocket, builds on the last reply, outline changes (3 lines)")
        #expect(timingLog.summaryLine(forTurnNumber: 1)?.contains("sent WebSocket, builds on the last reply, outline changes (3 lines)") == true)
    }
}
