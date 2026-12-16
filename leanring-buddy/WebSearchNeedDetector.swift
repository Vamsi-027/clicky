//
//  WebSearchNeedDetector.swift
//  leanring-buddy
//
//  Decides, on device and from the words alone, whether a question asks
//  about something that changes over time ("what's the latest news on
//  SpaceX?", "who won the game last night?", "bitcoin price right now").
//  For those questions Clicky turns on the chat provider's own web search
//  tool, because the model's built-in knowledge stops at its training
//  cutoff and it would otherwise answer with old news or say it can't
//  browse. Other questions go out without the tool, so screen questions
//  stay as quick as before.
//
//  Turning the tool on only lets the model search: it still decides for
//  itself whether a search is needed, so a false positive here costs a
//  little extra prompt, not a search.
//

import Foundation

nonisolated enum WebSearchNeedDetector {

    /// Single words that point at fresh or changing information.
    private static let freshInformationWords: Set<String> = [
        "news", "headline", "headlines", "latest", "newest", "recent", "recently",
        "currently", "today", "today's", "tonight", "tonight's", "yesterday",
        "yesterday's", "tomorrow", "tomorrow's", "weather", "forecast",
        "score", "scores", "standings", "stock", "stocks", "price", "prices",
        "election", "elections", "trending", "breaking", "announced",
        "upcoming", "google", "online", "internet"
    ]

    /// Phrases that point at fresh or changing information, or that ask
    /// for a search outright.
    private static let freshInformationPhrases = [
        "right now", "this week", "this weekend", "this month", "this year",
        "last night", "last week", "last weekend", "these days", "so far",
        "as of", "up to date", "who won", "who is winning", "who's winning",
        "what happened", "what's happening", "what is happening",
        "going on with", "what's new", "what is new", "come out", "coming out",
        "search the web", "search online", "search for", "look it up", "look up",
        "find out"
    ]

    /// True when the question asks about something current enough that the
    /// model should be allowed to search the web for it.
    static func isAskingForCurrentInformation(_ question: String, now: Date = Date()) -> Bool {
        let questionWords = words(in: question)
        guard !questionWords.isEmpty else { return false }

        if questionWords.contains(where: { freshInformationWords.contains($0) }) {
            return true
        }

        // Phrases are matched on the cleaned-up words joined by single
        // spaces, padded so "as of" doesn't match inside "has offered".
        let questionWithSingleSpaces = " " + questionWords.joined(separator: " ") + " "
        if freshInformationPhrases.contains(where: { questionWithSingleSpaces.contains(" " + $0 + " ") }) {
            return true
        }

        // A year from last year on ("the 2026 iPhone", "best laptops of
        // 2027") is likely past what the model learned.
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: now)
        let mentionsRecentYear = questionWords.contains { questionWord in
            guard questionWord.count == 4, let mentionedYear = Int(questionWord) else { return false }
            return mentionedYear >= currentYear - 1 && mentionedYear <= currentYear + 5
        }
        return mentionsRecentYear
    }

    /// Lowercased words with punctuation dropped, keeping apostrophes so
    /// "what's" and "today's" stay one word. Curly apostrophes (common in
    /// speech transcripts) count as straight ones.
    private static func words(in question: String) -> [String] {
        let lowercasedQuestion = question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let wordCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'"))
        return lowercasedQuestion
            .components(separatedBy: wordCharacters.inverted)
            // Quotes around a word ('latest') aren't part of it.
            .map { word in word.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { word in !word.isEmpty }
    }
}
