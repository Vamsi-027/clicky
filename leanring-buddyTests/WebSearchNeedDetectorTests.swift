//
//  WebSearchNeedDetectorTests.swift
//  leanring-buddyTests
//
//  Checks which questions turn on the chat provider's web search: news and
//  other things that change over time do, questions about the screen or
//  about things that don't change don't.
//

import Foundation
import Testing
@testable import leanring_buddy

struct WebSearchNeedDetectorTests {

    /// A fixed "now" so the year rule doesn't depend on when tests run.
    private let decemberTwentyTwentySix = Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2026, month: 12, day: 14)
    )!

    @Test func newsAndCurrentEventsTurnOnWebSearch() {
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("What's the latest news on SpaceX?", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("any news about the election", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("who won the game last night", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("what's the weather in Dallas", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("bitcoin price right now", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("what happened with OpenAI this week", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("when does GTA 6 come out", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("can you look up the Lakers score", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("What\u{2019}s new in macOS?", now: decemberTwentyTwentySix))
    }

    @Test func recentYearsTurnOnWebSearch() {
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("best laptops of 2026", now: decemberTwentyTwentySix))
        #expect(WebSearchNeedDetector.isAskingForCurrentInformation("who won the 2025 world series", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("tell me about the 1998 world cup", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("why did people fear the year 2000 bug", now: decemberTwentyTwentySix))
    }

    @Test func screenAndTimelessQuestionsLeaveWebSearchOff() {
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("how do I fix this error", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("what does this button do", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("explain recursion to me", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("he has offered to help", now: decemberTwentyTwentySix))
        #expect(!WebSearchNeedDetector.isAskingForCurrentInformation("", now: decemberTwentyTwentySix))
    }
}
