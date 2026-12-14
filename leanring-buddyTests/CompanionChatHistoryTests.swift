//
//  CompanionChatHistoryTests.swift
//  leanring-buddyTests
//
//  Checks what the typing card shows for a reply (plain or drawing, while
//  streaming and finished) and how the history keeps, stops and saves
//  answers.
//

import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct CompanionChatHistoryTests {

    // MARK: - Readable answer text

    @Test func plainReplyDropsThePointTag() {
        let readableText = CompanionChatHistoryAnswerText.readableTextSoFar(
            fromPartialReplyText: "click the blue button up top. [POINT:120,40:save]"
        )
        #expect(readableText == "click the blue button up top.")
    }

    @Test func drawingReplyShowsOnlyItsSayLines() {
        let replyText = """
        ```draw
        say("see the source control menu up top?")
        ring(262, 2, 100, 18, "source control")
        say("click it, then hit commit")
        point(300, 64, "commit")
        ```

        """
        let readableText = CompanionChatHistoryAnswerText.readableTextSoFar(fromPartialReplyText: replyText)
        #expect(readableText == "see the source control menu up top? click it, then hit commit")
    }

    @Test func halfWrittenDrawingLineIsNotShownYet() {
        let partialReplyText = "```draw\nsay(\"first line\")\nsay(\"second li"
        let readableText = CompanionChatHistoryAnswerText.readableTextSoFar(fromPartialReplyText: partialReplyText)
        #expect(readableText == "first line")
    }

    @Test func wordsBeforeTheDrawingBlockAreKept() {
        let replyText = "sure, here you go.\n```draw\nsay(\"this is the menu\")\n"
        let readableText = CompanionChatHistoryAnswerText.readableTextSoFar(fromPartialReplyText: replyText)
        #expect(readableText == "sure, here you go. this is the menu")
    }

    @Test func drawnOnScreenDescriptionIsSplitOff() {
        let splitAnswer = CompanionChatHistoryAnswerText.splittingDrawnOnScreenDescription(
            from: "click it, then hit commit (drawn on screen: circled \"source control\", pointed at \"commit\")"
        )
        #expect(splitAnswer.answerText == "click it, then hit commit")
        #expect(splitAnswer.drawnOnScreenDescription == "circled \"source control\", pointed at \"commit\"")
    }

    @Test func plainAnswerHasNoDrawnOnScreenDescription() {
        let splitAnswer = CompanionChatHistoryAnswerText.splittingDrawnOnScreenDescription(from: "it's a supersonic jet (a fast one)")
        #expect(splitAnswer.answerText == "it's a supersonic jet (a fast one)")
        #expect(splitAnswer.drawnOnScreenDescription == nil)
    }

    // MARK: - Store

    private func makeStoreInTemporaryFolder() -> (store: CompanionChatHistoryStore, historyFileURL: URL) {
        let historyFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("clicky-chat-history-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Chat history.json")
        return (CompanionChatHistoryStore(historyFileURL: historyFileURL), historyFileURL)
    }

    @Test func newQuestionStopsTheAnswerStillStreaming() {
        let (store, _) = makeStoreInTemporaryFolder()
        let firstEntryIdentifier = store.addQuestion("what is this?", wasTypedInPanel: true)
        store.updateAnswerWhileStreaming(forEntryWithIdentifier: firstEntryIdentifier, partialReplyText: "that's the ")
        store.addQuestion("never mind, what's that?", wasTypedInPanel: false)

        #expect(store.entries.count == 2)
        #expect(store.entries[0].answerState == .stopped)
        #expect(store.entries[0].answerText == "that's the")
        #expect(store.entries[1].answerState == .answering)
    }

    @Test func finishedAnswersAreSavedAndLoadedAgain() {
        let (store, historyFileURL) = makeStoreInTemporaryFolder()
        let entryIdentifier = store.addQuestion("how do i commit?", wasTypedInPanel: true)
        store.finishAnswer(
            forEntryWithIdentifier: entryIdentifier,
            spokenTextForHistory: "hit commit (drawn on screen: pointed at \"commit\")"
        )

        let reloadedStore = CompanionChatHistoryStore(historyFileURL: historyFileURL)
        #expect(reloadedStore.entries.count == 1)
        #expect(reloadedStore.entries[0].questionText == "how do i commit?")
        #expect(reloadedStore.entries[0].answerText == "hit commit")
        #expect(reloadedStore.entries[0].drawnOnScreenDescription == "pointed at \"commit\"")
        #expect(reloadedStore.entries[0].wasTypedInPanel)
    }

    @Test func failedRequestSaysWhyInTheAnswer() {
        let (store, _) = makeStoreInTemporaryFolder()
        store.addQuestion("what's on my screen?", wasTypedInPanel: true)
        store.markUnfinishedAnswersFailed(explanation: "Sign in with ChatGPT first.")
        #expect(store.entries[0].answerState == .failed)
        #expect(store.entries[0].answerText == "Sign in with ChatGPT first.")
    }

    @Test func onlyTheNewestEntriesAreKept() {
        let (store, _) = makeStoreInTemporaryFolder()
        for questionNumber in 1...(CompanionChatHistoryStore.maximumKeptEntryCount + 5) {
            store.addQuestion("question \(questionNumber)", wasTypedInPanel: true)
        }
        #expect(store.entries.count == CompanionChatHistoryStore.maximumKeptEntryCount)
        #expect(store.entries.first?.questionText == "question 6")
    }

    @Test func clearingRemovesEverything() {
        let (store, historyFileURL) = makeStoreInTemporaryFolder()
        let entryIdentifier = store.addQuestion("hi", wasTypedInPanel: true)
        store.finishAnswer(forEntryWithIdentifier: entryIdentifier, spokenTextForHistory: "hey!")
        store.removeAllEntries()
        #expect(store.entries.isEmpty)
        #expect(CompanionChatHistoryStore(historyFileURL: historyFileURL).entries.isEmpty)
    }
}
