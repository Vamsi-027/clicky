//
//  SpeakableReplyText.swift
//  leanring-buddy
//
//  Turns a chat reply into the text the voice should say. Replies can carry
//  things that are meant for the eye, not the ear: markdown links and inline
//  citations added by web search (OpenAI's web_search writes them as
//  "([gao.gov](https://www.gao.gov/...))"), bare URLs, bold and headings,
//  bullet markers, and Clicky's own [POINT:...] and [NEED_SCREEN] tags.
//  The voice would read all of that out loud, so it is removed here, before
//  SpokenSentenceChunker cuts the text into sentences. The full reply text
//  (links included) is left untouched everywhere else.
//

import Foundation

enum SpeakableReplyText {

    // MARK: - Whole Text

    /// The address inside a markdown link's "(...)". Addresses may contain
    /// one level of balanced brackets, like Wikipedia's "Jet_(aircraft)".
    private static let linkAddressPattern = "(?:[^()\\s]|\\([^()\\s]*\\))*"

    /// The speakable version of a complete piece of reply text.
    /// Citations and links whose text is only a site name or address are
    /// dropped; other links keep their text; bare URLs are dropped;
    /// markdown symbols are removed.
    static func speakableText(fromReplyText replyText: String) -> String {
        var text = replyText

        // ChatGPT-style citation markers: private-use characters around
        // "cite turn0search0" and 【5†source】 brackets. Never speakable.
        text = replacingMatches(of: "\\s*\u{E200}[^\u{E201}]*\u{E201}", in: text, with: "")
        var textWithoutPrivateUseMarkers = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !(0xE200...0xE2FF).contains(scalar.value) {
            textWithoutPrivateUseMarkers.append(scalar)
        }
        text = String(textWithoutPrivateUseMarkers)
        text = replacingMatches(of: "\\s*【[^】]*】", in: text, with: "")

        // Clicky's own tags.
        text = replacingMatches(of: "\\s*\\[POINT:[^\\]]*\\]", in: text, with: "")
        text = replacingMatches(of: "\\s*\\[NEED_SCREEN\\]", in: text, with: "")
        text = replacingMatches(of: "\\s*\\[DO_IT\\]", in: text, with: "")

        // A parenthesized group made only of links, like
        // " ([gao.gov](https://...), [nasa.gov](https://...))". That is how
        // web search cites its sources inline.
        text = replacingMatches(
            of: "\\s*\\((?:\\s*\\[[^\\]]*\\]\\(" + linkAddressPattern + "\\)\\s*[,;]?)+\\s*\\)",
            in: text,
            with: ""
        )

        // Any other markdown link: keep its words, unless the words are only
        // a site name or an address (a citation), which is dropped.
        text = replacingMarkdownLinks(in: text)

        // Numbered footnotes like [1].
        text = replacingMatches(of: "\\s*\\[\\d+\\]", in: text, with: "")

        // Bare addresses. Trailing sentence punctuation stays.
        text = replacingMatches(
            of: "\\s*(?:https?://|www\\.)[^\\s<>()\\[\\]]*[^\\s<>()\\[\\].,;:!?'\"]",
            in: text,
            with: ""
        )

        // Markdown formatting symbols.
        // Line-start markers first, so a "* " bullet is recognized before
        // the emphasis asterisks are removed.
        text = replacingMatches(of: "(?m)^[ \\t]*#+[ \\t]*", in: text, with: "")
        text = replacingMatches(of: "(?m)^[ \\t]*>[ \\t]*", in: text, with: "")
        text = replacingMatches(of: "(?m)^[ \\t]*[-+*•][ \\t]+", in: text, with: "")
        text = text.replacingOccurrences(of: "*", with: "")
        text = text.replacingOccurrences(of: "`", with: "")

        // Brackets left empty by the removals above.
        text = replacingMatches(of: "\\s*\\(\\s*\\)", in: text, with: "")

        return text
    }

    // MARK: - Streaming

    /// The speakable version of a reply that is still streaming in.
    ///
    /// Only the part that can no longer change is returned: anything from
    /// an unfinished link, tag or bracket onward is held back, as are a
    /// trailing word that may be the start of an address, a lone bullet
    /// marker at the start of a line, and trailing spaces (unless they follow
    /// punctuation, so the sentence chunker can still find sentence ends).
    /// That way each result starts with the previous one, which is what the
    /// speech feeder needs, and removing a citation never leaves a stray
    /// space before the punctuation that follows it.
    static func speakableTextSoFar(fromPartialReplyText partialReplyText: String) -> String {
        let settledReplyText = String(partialReplyText[..<endOfSettledText(in: partialReplyText)])
        let speakableSettledText = speakableText(fromReplyText: settledReplyText)
        return trimmingTrailingSpacesThatMayBeRemovedLater(speakableSettledText)
    }

    /// Where the part of a streaming reply that cannot change anymore ends.
    static func endOfSettledText(in partialReplyText: String) -> String.Index {
        var endOfSettledText = partialReplyText.endIndex

        if let startOfUnfinishedConstruct = startOfFirstUnfinishedConstruct(in: partialReplyText) {
            endOfSettledText = min(endOfSettledText, startOfUnfinishedConstruct)
        }

        let textBeforeHeldBackPart = partialReplyText[..<endOfSettledText]
        if let startOfLastWord = startOfTrailingWordThatMayBeAnAddress(in: textBeforeHeldBackPart) {
            endOfSettledText = min(endOfSettledText, startOfLastWord)
        }

        let textBeforeBulletCheck = partialReplyText[..<endOfSettledText]
        if let startOfBulletMarker = startOfTrailingLoneBulletMarker(in: textBeforeBulletCheck) {
            endOfSettledText = min(endOfSettledText, startOfBulletMarker)
        }

        return endOfSettledText
    }

    /// The first opening bracket whose link, tag or citation hasn't finished
    /// arriving. "[" counts as unfinished until its "]" has arrived and the
    /// character after it shows whether a "(address)" follows; a "](" link
    /// is unfinished until its ")" arrives.
    private static func startOfFirstUnfinishedConstruct(in text: String) -> String.Index? {
        var currentIndex = text.startIndex
        while currentIndex < text.endIndex {
            let character = text[currentIndex]
            let textAfterOpener = text[text.index(after: currentIndex)...]

            switch character {
            case "[":
                guard let closingBracketIndex = textAfterOpener.firstIndex(of: "]") else {
                    return currentIndex
                }
                let indexAfterClosingBracket = text.index(after: closingBracketIndex)
                if indexAfterClosingBracket == text.endIndex {
                    // Can't tell yet whether "(address)" follows.
                    return currentIndex
                }
                if text[indexAfterClosingBracket] == "(" {
                    let textAfterLinkOpener = text[text.index(after: indexAfterClosingBracket)...]
                    if !hasMatchingClosingParenthesis(textAfterLinkOpener) {
                        return currentIndex
                    }
                }
            case "(":
                // Plain asides are held until they close too, because an
                // opening "(" may be the start of a "([site](address))" citation.
                if !hasMatchingClosingParenthesis(textAfterOpener) {
                    return currentIndex
                }
            case "【":
                if !textAfterOpener.contains("】") {
                    return currentIndex
                }
            case "\u{E200}":
                if !textAfterOpener.contains("\u{E201}") {
                    return currentIndex
                }
            default:
                break
            }
            currentIndex = text.index(after: currentIndex)
        }
        return nil
    }

    /// Whether the "(" just before this text has its own ")" yet, counting
    /// nested pairs, so a link's "(address)" inside it doesn't count.
    private static func hasMatchingClosingParenthesis(_ textAfterOpeningParenthesis: Substring) -> Bool {
        var nestingDepth = 1
        for character in textAfterOpeningParenthesis {
            if character == "(" {
                nestingDepth += 1
            } else if character == ")" {
                nestingDepth -= 1
                if nestingDepth == 0 { return true }
            }
        }
        return false
    }

    /// A last word (no space after it yet) that is, or may grow into, an
    /// address, like "h", "http", "https://gao" or "www.".
    private static func startOfTrailingWordThatMayBeAnAddress(in text: Substring) -> String.Index? {
        guard let lastCharacter = text.last, !lastCharacter.isWhitespace else { return nil }
        let startOfLastWord = text.lastIndex(where: { $0.isWhitespace }).map { text.index(after: $0) } ?? text.startIndex
        let lastWord = text[startOfLastWord...].lowercased()

        let addressBeginnings = ["https://", "http://", "www."]
        let lastWordIsOrMayBecomeAnAddress = addressBeginnings.contains { addressBeginning in
            lastWord.hasPrefix(addressBeginning) || addressBeginning.hasPrefix(lastWord)
        }
        return lastWordIsOrMayBecomeAnAddress ? startOfLastWord : nil
    }

    /// A "-" or "+" alone at the start of the last line: it may be a bullet
    /// marker (removed once its space arrives) or the start of a word.
    private static func startOfTrailingLoneBulletMarker(in text: Substring) -> String.Index? {
        guard let lastCharacter = text.last, lastCharacter == "-" || lastCharacter == "+" else { return nil }
        let startOfLastLine = text.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lastLine = text[startOfLastLine...]
        let lastLineWithoutIndent = lastLine.drop(while: { $0 == " " || $0 == "\t" })
        return lastLineWithoutIndent.count == 1 ? lastLineWithoutIndent.startIndex : nil
    }

    /// Trailing spaces are held back unless they follow punctuation or a
    /// line break: a citation that arrives next would take the space with
    /// it ("claim ([site](address))." becomes "claim.").
    private static func trimmingTrailingSpacesThatMayBeRemovedLater(_ text: String) -> String {
        guard let lastNonSpaceIndex = text.lastIndex(where: { $0 != " " && $0 != "\t" }) else {
            return ""
        }
        let lastNonSpaceCharacter = text[lastNonSpaceIndex]
        let charactersAfterWhichSpacesAreSafe: Set<Character> = [".", "!", "?", ",", ";", ":", "\n"]
        if charactersAfterWhichSpacesAreSafe.contains(lastNonSpaceCharacter) {
            return text
        }
        return String(text[...lastNonSpaceIndex])
    }

    // MARK: - Helpers

    private static func replacingMarkdownLinks(in text: String) -> String {
        guard let markdownLinkExpression = try? NSRegularExpression(
            pattern: "(\\s*)\\[([^\\]]*)\\]\\((" + linkAddressPattern + ")\\)"
        ) else {
            return text
        }
        let mutableText = NSMutableString(string: text)
        let matches = markdownLinkExpression.matches(in: text, range: NSRange(location: 0, length: mutableText.length))
        // Replace from the end so earlier ranges stay valid.
        for match in matches.reversed() {
            let leadingSpaces = mutableText.substring(with: match.range(at: 1))
            let linkWords = mutableText.substring(with: match.range(at: 2))
            let replacement = isOnlyASiteNameOrAddress(linkWords) ? "" : leadingSpaces + linkWords
            mutableText.replaceCharacters(in: match.range, with: replacement)
        }
        return mutableText as String
    }

    /// True for link text like "gao.gov", "en.wikipedia.org", "https://x.com/a"
    /// or nothing at all: a citation, not words that belong in the sentence.
    static func isOnlyASiteNameOrAddress(_ linkWords: String) -> Bool {
        let trimmedLinkWords = linkWords.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLinkWords.isEmpty { return true }
        if trimmedLinkWords.contains("://") { return true }
        if trimmedLinkWords.contains(where: { $0.isWhitespace }) { return false }
        // One word with a dot followed by letters, like "gao.gov".
        return trimmedLinkWords.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}(/\\S*)?$", options: .regularExpression) != nil
    }

    private static func replacingMatches(of pattern: String, in text: String, with replacement: String) -> String {
        return text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
}
