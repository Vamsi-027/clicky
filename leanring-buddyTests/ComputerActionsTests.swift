//
//  ComputerActionsTests.swift
//  leanring-buddyTests
//
//  Checks the "do it for me" rules: which requests make Clicky act, the
//  action lines the model writes, key names, which actions need a yes
//  first, and web addresses. No screen, Accessibility or model calls.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct ComputerActionsTests {

    // MARK: Which requests are "do it" requests

    @Test func searchesAndOpensAreActionRequests() {
        #expect(ComputerActionRequestDetector.isActionRequest("Search for the Dune trailer on YouTube and play it"))
        #expect(ComputerActionRequestDetector.isActionRequest("hey clicky, can you open Spotify?"))
        #expect(ComputerActionRequestDetector.isActionRequest("Go to youtube.com"))
        #expect(ComputerActionRequestDetector.isActionRequest("Play the new Avengers trailer"))
        #expect(ComputerActionRequestDetector.isActionRequest("Turn on dark mode"))
        #expect(ComputerActionRequestDetector.isActionRequest("Find the Dune trailer on YouTube"))
        #expect(ComputerActionRequestDetector.isActionRequest("Could you please look up flights to Tokyo"))
        #expect(ComputerActionRequestDetector.isActionRequest("Convert this JPEG image to PNG"))
        #expect(ComputerActionRequestDetector.isActionRequest("can you convert my screenshot to a pdf"))
        #expect(ComputerActionRequestDetector.isActionRequest("Take a screenshot of this window"))
        #expect(ComputerActionRequestDetector.isActionRequest("Make a new folder on my desktop called receipts"))
        #expect(ComputerActionRequestDetector.isActionRequest("Empty the trash"))
    }

    @Test func replyRequestsAreActionRequests() {
        #expect(ComputerActionRequestDetector.isActionRequest("Write a reply to this email"))
        #expect(ComputerActionRequestDetector.isActionRequest("Reply to this saying I'll be there at 5"))
        #expect(ComputerActionRequestDetector.isActionRequest("Send an email to Kelli saying thanks"))
    }

    @Test func questionsStayQuestions() {
        #expect(!ComputerActionRequestDetector.isActionRequest("What is this error?"))
        #expect(!ComputerActionRequestDetector.isActionRequest("How do I open a new tab?"))
        #expect(!ComputerActionRequestDetector.isActionRequest("go ahead and explain this"))
        #expect(!ComputerActionRequestDetector.isActionRequest("look at this code"))
        #expect(!ComputerActionRequestDetector.isActionRequest("find the bug in this code"))
        #expect(!ComputerActionRequestDetector.isActionRequest("write a poem about cats"))
        #expect(!ComputerActionRequestDetector.isActionRequest("turn this into a list"))
        #expect(!ComputerActionRequestDetector.isActionRequest("who is Virat Kohli"))
        #expect(!ComputerActionRequestDetector.isActionRequest("convert 5 miles to kilometers"))
        #expect(!ComputerActionRequestDetector.isActionRequest("change the world"))
    }

    // MARK: What the user says while Clicky acts

    @Test func voiceRepliesAreClassified() {
        #expect(ComputerActionVoiceReply.classify("Yes, send it.") == .yes)
        #expect(ComputerActionVoiceReply.classify("Okay.") == .yes)
        #expect(ComputerActionVoiceReply.classify("ok go ahead") == .yes)
        #expect(ComputerActionVoiceReply.classify("please do") == .yes)
        #expect(ComputerActionVoiceReply.classify("Stop") == .stop)
        #expect(ComputerActionVoiceReply.classify("no") == .no)
        #expect(ComputerActionVoiceReply.classify("no, the second video") == .other("no, the second video"))
    }

    // MARK: Action lines

    @Test func parsesAnActBlock() {
        let modelReply = """
        Sure.
        ```act
        say("on it")
        open_url("https://www.youtube.com/results?search_query=dune+trailer")
        ```
        """
        #expect(ComputerActionReplyParser.actions(fromModelReply: modelReply) == [
            .say(spokenText: "on it"),
            .openURL(address: "https://www.youtube.com/results?search_query=dune+trailer"),
        ])
    }

    @Test func parsesClicksTypingKeysAndScrolls() {
        #expect(ComputerActionReplyParser.parseLine("click(12)") == .click(target: .element(number: 12), clickCount: 1))
        #expect(ComputerActionReplyParser.parseLine("click(640, 380)") == .click(target: .screenshotPoint(x: 640, y: 380), clickCount: 1))
        #expect(ComputerActionReplyParser.parseLine("double_click(3)") == .click(target: .element(number: 3), clickCount: 2))
        #expect(ComputerActionReplyParser.parseLine("type(7, \"dune trailer\")") == .type(target: .element(number: 7), text: "dune trailer"))
        #expect(ComputerActionReplyParser.parseLine("type(\"12\")") == .type(target: nil, text: "12"))
        #expect(ComputerActionReplyParser.parseLine("type(\"hi Kelli,\\nthanks!\")") == .type(target: nil, text: "hi Kelli,\nthanks!"))
        #expect(ComputerActionReplyParser.parseLine("press(\"cmd+l\");") == .press(keyCombination: "cmd+l"))
        #expect(ComputerActionReplyParser.parseLine("scroll(\"down\")") == .scroll(target: nil, direction: .down))
        #expect(ComputerActionReplyParser.parseLine("scroll(12, \"up\")") == .scroll(target: .element(number: 12), direction: .up))
        #expect(ComputerActionReplyParser.parseLine("wait(2)") == .wait(seconds: 2))
        #expect(ComputerActionReplyParser.parseLine("open_app(\"Spotify\")") == .openApp(applicationName: "Spotify"))
        #expect(ComputerActionReplyParser.parseLine("rm(\"-rf\")") == nil)
        #expect(ComputerActionReplyParser.parseLine("I'll click the first video.") == nil)
    }

    @Test func stopsAtDoneAndCapsTheBatch() {
        let doneReply = "click(4)\ndone(\"it's playing\")\nclick(5)"
        #expect(ComputerActionReplyParser.actions(fromModelReply: doneReply) == [
            .click(target: .element(number: 4), clickCount: 1),
            .done(summary: "it's playing"),
        ])
        let longReply = (1...9).map { "click(\($0))" }.joined(separator: "\n")
        #expect(ComputerActionReplyParser.actions(fromModelReply: longReply).count == ComputerActionReplyParser.maximumActionsPerReply)
    }

    // MARK: Acting while the reply streams in

    /// Feeds a reply in small pieces, like the model's stream, and collects
    /// what the splitter hands out along the way.
    private func actionsHandedOutWhileStreaming(_ modelReply: String, pieceLength: Int) -> [[ComputerAction]] {
        var streamingSplitter = ComputerActionReplyStreamingSplitter()
        var actionsPerPiece: [[ComputerAction]] = []
        var accumulatedReplyText = ""
        var remainingCharacters = Array(modelReply)
        while !remainingCharacters.isEmpty {
            let nextPiece = remainingCharacters.prefix(pieceLength)
            remainingCharacters.removeFirst(nextPiece.count)
            accumulatedReplyText += String(nextPiece)
            actionsPerPiece.append(streamingSplitter.takeNewActions(fromAccumulatedReplyText: accumulatedReplyText, isReplyComplete: false))
        }
        actionsPerPiece.append(streamingSplitter.takeNewActions(fromAccumulatedReplyText: accumulatedReplyText, isReplyComplete: true))
        return actionsPerPiece
    }

    @Test func streamingHandsOutTheFirstActionBeforeTheReplyEnds() {
        let modelReply = "```act\nsay(\"on it\")\nopen_url(\"youtube.com\")\nclick(3)\n```"
        let actionsPerPiece = actionsHandedOutWhileStreaming(modelReply, pieceLength: 4)
        // The say line is ready long before the last piece arrives.
        let firstPieceWithAnAction = actionsPerPiece.firstIndex { !$0.isEmpty }
        #expect(firstPieceWithAnAction != nil)
        #expect(firstPieceWithAnAction! < actionsPerPiece.count - 3)
        #expect(actionsPerPiece.flatMap { $0 } == ComputerActionReplyParser.actions(fromModelReply: modelReply))
    }

    @Test func streamingMatchesTheWholeReplyParser() {
        let replies = [
            "click(4)\ndone(\"it's playing\")\nclick(5)",
            (1...9).map { "click(\($0))" }.joined(separator: "\n"),
            "Sure, here you go.\n```act\npress(\"cmd+l\")\ntype(\"youtube.com\\n\")\n```\nclick(9)",
            "```act\nscroll(\"down\")",
            "no actions at all here",
        ]
        for modelReply in replies {
            for pieceLength in [1, 3, 7, 1000] {
                let streamedActions = actionsHandedOutWhileStreaming(modelReply, pieceLength: pieceLength).flatMap { $0 }
                #expect(streamedActions == ComputerActionReplyParser.actions(fromModelReply: modelReply))
            }
        }
    }

    // MARK: Keys

    @Test func parsesKeyCombinations() {
        let commandL = ComputerActionKeyCombination.parse("cmd+l")
        #expect(commandL?.keyCode == 37)
        #expect(commandL?.modifierFlags == .maskCommand)
        #expect(commandL?.normalizedName == "cmd+l")
        #expect(ComputerActionKeyCombination.parse("Return")?.keyCode == 36)
        #expect(ComputerActionKeyCombination.parse("enter")?.normalizedName == "return")
        #expect(ComputerActionKeyCombination.parse("⌘⇧T")?.normalizedName == "cmd+shift+t")
        #expect(ComputerActionKeyCombination.parse("command+shift+delete")?.normalizedName == "cmd+shift+delete")
        #expect(ComputerActionKeyCombination.parse("k")?.keyCode == 40)
        #expect(ComputerActionKeyCombination.parse("hyper+x") == nil)
    }

    // MARK: What needs a yes

    @Test func irreversibleClicksNeedAYes() {
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Send", role: "AXButton") != nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Place your order", role: "AXButton") != nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Buy now", role: "AXLink") != nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Move to Trash", role: "AXMenuItem") != nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Reply", role: "AXButton") == nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Search", role: "AXButton") == nil)
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "Sender", role: "AXButton") == nil)
        // A long link is a page title, like a video called "How I delete apps fast".
        #expect(ComputerActionSafety.confirmationReason(forClickOnControlNamed: "How I delete apps fast on my Mac", role: "AXLink") == nil)
    }

    @Test func sendingKeysNeedAYes() {
        let returnKey = ComputerActionKeyCombination.parse("return")!
        #expect(ComputerActionSafety.confirmationReason(forKeyCombination: returnKey, focusedElementRole: "AXTextField", focusedElementIsMultiLineTextInput: false) == nil)
        #expect(ComputerActionSafety.confirmationReason(forKeyCombination: returnKey, focusedElementRole: "AXTextArea", focusedElementIsMultiLineTextInput: true) != nil)
        #expect(ComputerActionSafety.confirmationReason(forKeyCombination: returnKey, focusedElementRole: "AXButton", focusedElementIsMultiLineTextInput: false) != nil)
        let commandReturn = ComputerActionKeyCombination.parse("cmd+return")!
        #expect(ComputerActionSafety.confirmationReason(forKeyCombination: commandReturn, focusedElementRole: nil, focusedElementIsMultiLineTextInput: false) != nil)
        let commandL = ComputerActionKeyCombination.parse("cmd+l")!
        #expect(ComputerActionSafety.confirmationReason(forKeyCombination: commandL, focusedElementRole: nil, focusedElementIsMultiLineTextInput: false) == nil)
    }

    @Test func privateLookingTextNeedsAYes() {
        #expect(ComputerActionSafety.confirmationReason(forTypedText: "4242 4242 4242 4242") != nil)
        #expect(ComputerActionSafety.confirmationReason(forTypedText: "dune part two trailer") == nil)
    }

    // MARK: Web addresses

    @Test func onlyWebAddressesOpen() {
        #expect(ComputerActionAddressRules.webAddress(from: "youtube.com")?.absoluteString == "https://youtube.com")
        #expect(ComputerActionAddressRules.webAddress(from: "https://www.google.com/search?q=dune")?.host == "www.google.com")
        #expect(ComputerActionAddressRules.webAddress(from: "javascript:alert(1)") == nil)
        #expect(ComputerActionAddressRules.webAddress(from: "file:///etc/hosts") == nil)
        #expect(ComputerActionAddressRules.webAddress(from: "dune trailer") == nil)
    }

    // MARK: Prompt

    @Test func stepPromptCarriesGoalStepsAndOutline() {
        let stepPrompt = ComputerActionPrompt.stepPrompt(
            goal: "play the dune trailer",
            windowOutline: "App: Safari\n[1] search field \u{201C}Search\u{201D}",
            stepsSoFar: ["opened https://www.youtube.com"],
            userNotes: ["the second one"],
            stepNumber: 2,
            maximumStepCount: 20,
            screenshotNote: nil
        )
        #expect(stepPrompt.contains("play the dune trailer"))
        #expect(stepPrompt.contains("1. opened https://www.youtube.com"))
        #expect(stepPrompt.contains("- the second one"))
        #expect(stepPrompt.contains("[1] search field"))
        #expect(stepPrompt.contains("turn 2 of at most 20"))
    }

    @Test func lookLineAsksForTheScreenAndEndsTheBlock() {
        let parsedActions = ComputerActionReplyParser.actions(fromModelReply: "```act\nlook()\nclick(3)\n```")
        #expect(parsedActions.first == .look)
        #expect(ComputerAction.look.changesTheScreen)
        #expect(!ComputerAction.look.endsTheRun)
    }
}
