//
//  SpeakableReplyTextTests.swift
//  leanring-buddyTests
//
//  Checks that links, citations, URLs and markdown in a reply are never
//  spoken, and that the streaming version only ever grows (the speech feeder
//  can't take back text it already handed to the voice).
//

import Testing
@testable import leanring_buddy

@MainActor
struct SpeakableReplyTextTests {

    // MARK: - Whole replies

    @Test func webSearchCitationInParenthesesIsDropped() {
        let replyText = "it's a different plane from the french mirage. ([gao.gov](https://www.gao.gov/assets/nsiad-97-134.pdf)) it first flew in nineteen ninety."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText)
                == "it's a different plane from the french mirage. it first flew in nineteen ninety.")
    }

    @Test func citationBeforePunctuationLeavesNoStraySpace() {
        let replyText = "that jet is a supersonic strike aircraft ([gao.gov](https://www.gao.gov/x?utm_source=openai))."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText)
                == "that jet is a supersonic strike aircraft.")
    }

    @Test func groupOfSeveralCitationsIsDropped() {
        let replyText = "it was retired in twenty twenty ([nasa.gov](https://nasa.gov/a), [en.wikipedia.org](https://en.wikipedia.org/wiki/Jet_(aircraft)))."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == "it was retired in twenty twenty.")
    }

    @Test func linkWithRealWordsKeepsTheWords() {
        let replyText = "check the [release notes](https://example.com/notes) for details."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == "check the release notes for details.")
    }

    @Test func linkWhoseTextIsASiteNameIsDropped() {
        let replyText = "according to [reuters.com](https://reuters.com/a) it sold out."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == "according to it sold out.")
    }

    @Test func bareAddressesAreDroppedAndPunctuationKept() {
        let replyText = "you can grab it at https://example.com/download. or try www.example.org for docs."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == "you can grab it at. or try for docs.")
    }

    @Test func markdownSymbolsAreRemoved() {
        let replyText = "## quick answer\n**bold** move and `code` here\n- first thing\n* second thing\n> quoted"
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText)
                == "quick answer\nbold move and code here\nfirst thing\nsecond thing\nquoted")
    }

    @Test func pointAndNeedScreenTagsAreRemoved() {
        #expect(SpeakableReplyText.speakableText(fromReplyText: "click save up top. [POINT:120,40:save button]") == "click save up top.")
        #expect(SpeakableReplyText.speakableText(fromReplyText: "[NEED_SCREEN]") == "")
    }

    @Test func chatGPTStyleCitationMarkersAreRemoved() {
        let replyText = "it launched in march \u{E200}cite\u{E202}turn0search0\u{E201}. sales were strong【4†source】."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == "it launched in march. sales were strong.")
    }

    @Test func plainTextIsLeftAlone() {
        let replyText = "c# and e-mail stay as they are (mostly), even with a 2-3 range."
        #expect(SpeakableReplyText.speakableText(fromReplyText: replyText) == replyText)
    }

    @Test func siteNameDetection() {
        #expect(SpeakableReplyText.isOnlyASiteNameOrAddress("gao.gov"))
        #expect(SpeakableReplyText.isOnlyASiteNameOrAddress("en.wikipedia.org"))
        #expect(SpeakableReplyText.isOnlyASiteNameOrAddress("https://x.com/a"))
        #expect(SpeakableReplyText.isOnlyASiteNameOrAddress(""))
        #expect(!SpeakableReplyText.isOnlyASiteNameOrAddress("release notes"))
        #expect(!SpeakableReplyText.isOnlyASiteNameOrAddress("here"))
    }

    // MARK: - Streaming

    /// Feeds the reply one character at a time, like a slow stream, and
    /// checks each speakable result starts with the previous one and the
    /// final result matches the whole-reply cleanup.
    private func expectStreamingOnlyGrows(_ replyText: String, endsWith expectedFinalSpeakableText: String) {
        var previousSpeakableText = ""
        var partialReplyText = ""
        for character in replyText {
            partialReplyText.append(character)
            let speakableTextSoFar = SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: partialReplyText)
            #expect(speakableTextSoFar.hasPrefix(previousSpeakableText),
                    "\"\(speakableTextSoFar)\" no longer starts with \"\(previousSpeakableText)\" after \"\(partialReplyText)\"")
            #expect(!speakableTextSoFar.contains("http"), "spoke an address after \"\(partialReplyText)\"")
            #expect(!speakableTextSoFar.contains("gao.gov"), "spoke a citation after \"\(partialReplyText)\"")
            previousSpeakableText = speakableTextSoFar
        }
        let finalSpeakableText = SpeakableReplyText.speakableText(fromReplyText: replyText)
        #expect(finalSpeakableText.hasPrefix(previousSpeakableText))
        #expect(finalSpeakableText == expectedFinalSpeakableText)
    }

    @Test func streamedCitationIsNeverSpokenAndTextOnlyGrows() {
        expectStreamingOnlyGrows(
            "that camouflaged jet is a strike aircraft ([gao.gov](https://www.gao.gov/assets/nsiad.pdf)). it's different from the mirage ([gao.gov](https://gao.gov/b), [gao.gov](https://gao.gov/c)), built in france.",
            endsWith: "that camouflaged jet is a strike aircraft. it's different from the mirage, built in france."
        )
    }

    @Test func streamedBareAddressAndMarkdownOnlyGrow() {
        expectStreamingOnlyGrows(
            "**sure**, see https://www.gao.gov/x for the report.\n- first point\n- second point [POINT:none]",
            endsWith: "sure, see for the report.\nfirst point\nsecond point"
        )
    }

    @Test func streamingHoldsBackAnUnfinishedLink() {
        #expect(SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: "it's a jet ([gao.gov](https://www.ga") == "it's a jet")
        #expect(SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: "it's a jet. [POINT:12") == "it's a jet. ")
    }

    @Test func streamingKeepsSpaceAfterSentenceEndForTheChunker() {
        #expect(SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: "first sentence. ") == "first sentence. ")
        #expect(SpeakableReplyText.speakableTextSoFar(fromPartialReplyText: "first sentence and ") == "first sentence and")
    }
}
