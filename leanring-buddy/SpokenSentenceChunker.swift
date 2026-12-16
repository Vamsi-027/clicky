//
//  SpokenSentenceChunker.swift
//  leanring-buddy
//
//  Splits a reply that is still streaming in into pieces that can be spoken
//  on their own. The voice model needs a whole sentence (or clause) before it can
//  make audio, because it plans the timing and intonation of the full piece
//  at once, so we hand it one finished sentence at a time instead of waiting
//  for the whole reply. Same idea as the sentence chunker inside Google
//  MediaPipe's TtsStream.
//

import Foundation

struct SpokenSentenceChunker {
    /// Text that has arrived but has not been handed out as a chunk yet.
    private var bufferedReplyText = ""

    /// The first chunk may also end at a comma, colon or semicolon so the
    /// voice starts sooner, but only once it has at least this many words
    /// (shorter clauses sound clipped when spoken on their own).
    private static let minimumWordCountForEarlyFirstClauseBreak = 3

    /// Safety valve for a very long run of text with no punctuation: break
    /// at the last space instead of waiting forever.
    private static let maximumBufferedCharacterCountBeforeForcedBreak = 280

    /// Words ending in a period that usually don't end a sentence.
    private static let abbreviationsThatDoNotEndSentences: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "vs", "etc", "e.g", "i.e", "jr", "sr", "no"
    ]

    private static let sentenceEndingPunctuation: Set<Character> = [".", "!", "?", "…"]
    private static let clauseEndingPunctuation: Set<Character> = [",", ";", ":"]
    /// Characters that can sit between the sentence punctuation and the
    /// following space, like the quote in `he said "hi."`.
    private static let closingCharactersAfterPunctuation: Set<Character> = ["\"", "'", ")", "”", "’", "]"]

    private var hasHandedOutFirstChunk = false

    /// Adds newly arrived text and returns every chunk that is now complete,
    /// in order. Incomplete trailing text stays buffered.
    mutating func appendTextAndTakeCompletedChunks(_ newlyArrivedText: String) -> [String] {
        bufferedReplyText += newlyArrivedText

        var completedChunks: [String] = []
        while let chunkEndIndex = findEndOfNextCompleteChunk() {
            let chunkText = String(bufferedReplyText[..<chunkEndIndex])
            bufferedReplyText = String(bufferedReplyText[chunkEndIndex...])
            if let speakableChunk = Self.speakableVersion(of: chunkText) {
                completedChunks.append(speakableChunk)
                hasHandedOutFirstChunk = true
            }
        }
        return completedChunks
    }

    /// Called when the reply has finished: returns whatever partial sentence
    /// is left, or nil if nothing speakable remains.
    mutating func takeRemainingTextAsFinalChunk() -> String? {
        let remainingText = bufferedReplyText
        bufferedReplyText = ""
        return Self.speakableVersion(of: remainingText)
    }

    /// Returns the index just past the end of the next complete chunk in the
    /// buffer, or nil if the buffer doesn't hold a complete chunk yet.
    private func findEndOfNextCompleteChunk() -> String.Index? {
        let text = bufferedReplyText
        var wordCountSoFar = 0
        var previousCharacterWasWhitespace = true
        var currentIndex = text.startIndex

        while currentIndex < text.endIndex {
            let currentCharacter = text[currentIndex]

            if currentCharacter.isWhitespace {
                previousCharacterWasWhitespace = true
            } else if previousCharacterWasWhitespace {
                wordCountSoFar += 1
                previousCharacterWasWhitespace = false
            }

            // A line break always ends a chunk (lists, separate thoughts).
            if currentCharacter.isNewline {
                return text.index(after: currentIndex)
            }

            if Self.sentenceEndingPunctuation.contains(currentCharacter) {
                if let chunkEndIndex = indexAfterPunctuationIfFollowedBySpace(in: text, punctuationIndex: currentIndex),
                   !isPeriodEndingAnAbbreviation(in: text, punctuationIndex: currentIndex) {
                    return chunkEndIndex
                }
            }

            if !hasHandedOutFirstChunk,
               Self.clauseEndingPunctuation.contains(currentCharacter),
               wordCountSoFar >= Self.minimumWordCountForEarlyFirstClauseBreak,
               let chunkEndIndex = indexAfterPunctuationIfFollowedBySpace(in: text, punctuationIndex: currentIndex) {
                return chunkEndIndex
            }

            currentIndex = text.index(after: currentIndex)
        }

        if text.count > Self.maximumBufferedCharacterCountBeforeForcedBreak,
           let lastSpaceIndex = text.lastIndex(of: " ") {
            return text.index(after: lastSpaceIndex)
        }

        return nil
    }

    /// Punctuation only ends a chunk once we can see the space after it.
    /// Until then it might be "3.5" or "example.com", so we wait for more text.
    /// Returns the index just past the punctuation and any closing quotes.
    private func indexAfterPunctuationIfFollowedBySpace(in text: String, punctuationIndex: String.Index) -> String.Index? {
        var lookaheadIndex = text.index(after: punctuationIndex)
        while lookaheadIndex < text.endIndex,
              Self.closingCharactersAfterPunctuation.contains(text[lookaheadIndex])
                || Self.sentenceEndingPunctuation.contains(text[lookaheadIndex]) {
            lookaheadIndex = text.index(after: lookaheadIndex)
        }
        guard lookaheadIndex < text.endIndex, text[lookaheadIndex].isWhitespace else {
            return nil
        }
        return lookaheadIndex
    }

    private func isPeriodEndingAnAbbreviation(in text: String, punctuationIndex: String.Index) -> Bool {
        guard text[punctuationIndex] == "." else { return false }
        let textBeforePeriod = text[..<punctuationIndex]
        let lastWordBeforePeriod = textBeforePeriod
            .split(whereSeparator: { $0.isWhitespace })
            .last
            .map { String($0).lowercased() } ?? ""
        let lastWordWithoutOpeningPunctuation = lastWordBeforePeriod.trimmingCharacters(in: CharacterSet(charactersIn: "(\"'“‘"))
        // A single letter followed by a period is usually an initial ("J. Smith").
        if lastWordWithoutOpeningPunctuation.count == 1,
           lastWordWithoutOpeningPunctuation.first?.isLetter == true {
            return true
        }
        return Self.abbreviationsThatDoNotEndSentences.contains(lastWordWithoutOpeningPunctuation)
    }

    /// Trims the chunk and drops it if it has nothing to say (only spaces or
    /// punctuation), since the voice would produce silence for it anyway.
    private static func speakableVersion(of chunkText: String) -> String? {
        let trimmedChunkText = chunkText.trimmingCharacters(in: .whitespacesAndNewlines)
        let containsLetterOrDigit = trimmedChunkText.contains { $0.isLetter || $0.isNumber }
        return containsLetterOrDigit ? trimmedChunkText : nil
    }
}
