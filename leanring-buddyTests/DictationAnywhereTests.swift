//
//  DictationAnywhereTests.swift
//  leanring-buddyTests
//
//  Checks the dictation rules: the dictation key (hold, tap, double-tap,
//  shortcuts), the on-device clean-up, and which sentences are "write it
//  for me" instructions. No microphone, Accessibility or model calls.
//

import AppKit
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct DictationAnywhereTests {

    // MARK: The dictation key

    private static let rightOptionKeyCode: UInt16 = 61
    private static let leftControlKeyCode: UInt16 = 59
    /// Option (device independent) + the right Option device bit.
    private static let rightOptionDownFlags: UInt64 = CGEventFlags.maskAlternate.rawValue | 0x40
    private static let noFlags: UInt64 = 0

    private func event(
        _ kind: DictationKeyboardEvent.Kind = .flagsChanged,
        keyCode: UInt16 = DictationAnywhereTests.rightOptionKeyCode,
        flags: UInt64,
        at secondsFromStart: TimeInterval
    ) -> DictationKeyboardEvent {
        DictationKeyboardEvent(
            kind: kind,
            keyCode: keyCode,
            rawModifierFlags: flags,
            date: Date(timeIntervalSinceReferenceDate: 1_000 + secondsFromStart)
        )
    }

    @Test func holdingTheKeyListensAndLettingGoTypes() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        #expect(stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0)) == .startListening)
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 1.2)) == .finishListening)
    }

    @Test func aQuickTapIsThrownAway() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        #expect(stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0)) == .startListening)
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 0.1)) == .cancelListening)
    }

    @Test func doubleTapStartsHandsFreeAndTheNextTapTypes() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        _ = stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0))
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 0.1)) == .cancelListening)
        #expect(stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0.25)) == .startListening)
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 0.35)) == .startHandsFreeListening)
        #expect(stateMachine.isListeningHandsFree)

        // Typing while hands-free doesn't stop it (the key isn't held).
        #expect(stateMachine.handle(event(.keyDown, keyCode: 0, flags: Self.noFlags, at: 3)) == .none)

        #expect(stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 8)) == .none)
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 8.1)) == .finishHandsFreeListening)
        #expect(!stateMachine.isListeningHandsFree)
    }

    @Test func twoTapsFarApartAreNotADoubleTap() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        _ = stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0))
        _ = stateMachine.handle(event(flags: Self.noFlags, at: 0.1))
        _ = stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 2))
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 2.1)) == .cancelListening)
        #expect(!stateMachine.isListeningHandsFree)
    }

    @Test func optionWithAnotherKeyIsAShortcutNotDictation() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        _ = stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0))
        // Option+E (for é) while held.
        #expect(stateMachine.handle(event(.keyDown, keyCode: 14, flags: Self.rightOptionDownFlags, at: 0.5)) == .cancelListening)
        // Its release does nothing more.
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 1)) == .none)
    }

    @Test func addingControlMakesItPushToTalkInstead() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        _ = stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0))
        let controlAndRightOptionFlags = Self.rightOptionDownFlags | CGEventFlags.maskControl.rawValue
        #expect(stateMachine.handle(event(keyCode: Self.leftControlKeyCode, flags: controlAndRightOptionFlags, at: 0.05)) == .cancelListening)
    }

    @Test func pressingTheKeyWhileHoldingCommandDoesNothing() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        let commandAndRightOptionFlags = Self.rightOptionDownFlags | CGEventFlags.maskCommand.rawValue
        #expect(stateMachine.handle(event(flags: commandAndRightOptionFlags, at: 0)) == .none)
        #expect(stateMachine.handle(event(flags: CGEventFlags.maskCommand.rawValue, at: 1)) == .none)
    }

    @Test func leftOptionIsNotTheDictationKey() {
        var stateMachine = DictationKeyStateMachine(keyOption: .rightOption)
        let leftOptionKeyCode: UInt16 = 58
        let leftOptionDownFlags = CGEventFlags.maskAlternate.rawValue | 0x20
        #expect(stateMachine.handle(event(keyCode: leftOptionKeyCode, flags: leftOptionDownFlags, at: 0)) == .none)
    }

    @Test func offNeverListens() {
        var stateMachine = DictationKeyStateMachine(keyOption: .off)
        #expect(stateMachine.handle(event(flags: Self.rightOptionDownFlags, at: 0)) == .none)
        #expect(stateMachine.handle(event(flags: Self.noFlags, at: 1)) == .none)
    }

    @Test func functionKeyWorksTheSameWay() {
        var stateMachine = DictationKeyStateMachine(keyOption: .function)
        let functionKeyCode: UInt16 = 63
        #expect(stateMachine.handle(event(keyCode: functionKeyCode, flags: CGEventFlags.maskSecondaryFn.rawValue, at: 0)) == .startListening)
        #expect(stateMachine.handle(event(keyCode: functionKeyCode, flags: Self.noFlags, at: 0.8)) == .finishListening)
    }

    // MARK: On-device clean-up

    @Test func dropsFillerWords() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Um, I think we should uh ship it.", textBeforeInsertionPoint: nil)
            == "I think we should ship it.")
    }

    @Test func spokenNewLineBecomesALineBreak() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Thanks. New line. Best, Vamsi", textBeforeInsertionPoint: nil)
            == "Thanks.\nBest, Vamsi")
        #expect(DictationTextCleanup.cleanedTextForTyping("Hi team new paragraph the build is green", textBeforeInsertionPoint: nil)
            == "Hi team\n\nThe build is green")
    }

    @Test func addsASpaceAfterTheWordBeforeTheCursor() {
        #expect(DictationTextCleanup.cleanedTextForTyping("And then we ship.", textBeforeInsertionPoint: "We test")
            == " and then we ship.")
    }

    @Test func keepsCapitalAfterASentenceEnd() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Then we ship.", textBeforeInsertionPoint: "We test. ")
            == "Then we ship.")
        #expect(DictationTextCleanup.cleanedTextForTyping("Then we ship.", textBeforeInsertionPoint: "We test.")
            == " Then we ship.")
    }

    @Test func noSpaceAtTheStartOfAFieldOrLine() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Hello there.", textBeforeInsertionPoint: "") == "Hello there.")
        #expect(DictationTextCleanup.cleanedTextForTyping("Hello there.", textBeforeInsertionPoint: "Hi\n") == "Hello there.")
    }

    @Test func namesStayCapitalizedMidSentence() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Monday works.", textBeforeInsertionPoint: "Let's meet")
            == " Monday works.")
    }

    @Test func onlyFillerTypesNothing() {
        #expect(DictationTextCleanup.cleanedTextForTyping("Um uh", textBeforeInsertionPoint: nil) == "")
    }

    // MARK: "Write it for me"

    @Test func recognizesWriteInstructions() {
        #expect(DictationWriteRequestDetector.isWriteRequest("Write a reply to this email"))
        #expect(DictationWriteRequestDetector.isWriteRequest("Clicky, draft a response for me."))
        #expect(DictationWriteRequestDetector.isWriteRequest("Can you make this more polite?"))
        #expect(DictationWriteRequestDetector.isWriteRequest("Translate this to Spanish"))
        #expect(DictationWriteRequestDetector.isWriteRequest("Summarize the message"))
    }

    @Test func ordinaryDictationIsNotAnInstruction() {
        #expect(!DictationWriteRequestDetector.isWriteRequest("Hey, are we still on for lunch tomorrow?"))
        #expect(!DictationWriteRequestDetector.isWriteRequest("Make sure you bring the charger."))
        #expect(!DictationWriteRequestDetector.isWriteRequest("I will write the report tonight"))
        #expect(!DictationWriteRequestDetector.isWriteRequest(
            "Write to me when you land and I will pick you up at the airport, it should be easy to find me because I will be right by the door near the coffee place"
        ))
    }

    @Test func stripsChatterAroundTheWrittenText() {
        #expect(DictationWriteRequestDetector.textToType(fromModelReply: "Here's a reply:\n\nSounds good, see you then!")
            == "Sounds good, see you then!")
        #expect(DictationWriteRequestDetector.textToType(fromModelReply: "```\nThanks!\n```") == "Thanks!")
        #expect(DictationWriteRequestDetector.textToType(fromModelReply: "\"On my way.\"") == "On my way.")
    }

    @Test func pushToTalkWriteRequestsUseOnlyClearWritingVerbs() {
        #expect(DictationWriteRequestDetector.isPushToTalkWriteRequest("Write a reply to this email"))
        #expect(DictationWriteRequestDetector.isPushToTalkWriteRequest("Hey Clicky, draft a response to this."))
        #expect(DictationWriteRequestDetector.isPushToTalkWriteRequest("Rewrite this to sound friendlier"))
        #expect(!DictationWriteRequestDetector.isPushToTalkWriteRequest("Fix this error for me"))
        #expect(!DictationWriteRequestDetector.isPushToTalkWriteRequest("Make this work"))
        #expect(!DictationWriteRequestDetector.isPushToTalkWriteRequest("What does this email say?"))
    }

    @Test func replyRequestsAreTheOnesThatMayPressReply() {
        #expect(ReplyRequestDetector.isReplyRequest("Write a reply to this email"))
        #expect(ReplyRequestDetector.isReplyRequest("Reply to this saying I'll be there"))
        #expect(ReplyRequestDetector.isReplyRequest("Draft a response to this mail"))
        #expect(!ReplyRequestDetector.isReplyRequest("Make this more polite"))
        #expect(!ReplyRequestDetector.isReplyRequest("Summarize this email"))
        #expect(ReplyRequestDetector.wantsReplyAll("Reply all to this and say thanks"))
        #expect(ReplyRequestDetector.wantsReplyAll("write a reply to all of them, reply to all"))
        #expect(!ReplyRequestDetector.wantsReplyAll("Write a reply to this email"))
    }

    @Test func replyButtonNamesMatchOnlyReplyControls() {
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Reply", wantsReplyAll: false) == 100)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Reply (r)", wantsReplyAll: false) == 100)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Reply all", wantsReplyAll: false) == nil)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Reply to all", wantsReplyAll: true) == 100)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Reply", wantsReplyAll: true) == 50)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Forward", wantsReplyAll: false) == nil)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Send", wantsReplyAll: false) == nil)
        #expect(ReplyButtonNameMatching.matchScore(forControlName: "Replying to John", wantsReplyAll: false) == nil)
    }
}
