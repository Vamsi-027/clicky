//
//  InstantCommandsTests.swift
//  leanring-buddyTests
//
//  Checks which spoken requests run instantly without a model call
//  (scroll, tabs, zoom, browser keys, opening an app or a web address),
//  and that longer requests, Return and other risky keys still go to the
//  model. No keys are pressed and nothing is opened.
//

import Foundation
import Testing
@testable import leanring_buddy

struct InstantCommandsTests {

    @Test func scrollRequestsAreInstant() {
        #expect(InstantCommandParser.instantCommand(forTranscript: "Scroll down.") == .scroll(direction: .down, scrollStepCount: 5))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Hey Clicky, scroll up a bit please.") == .scroll(direction: .up, scrollStepCount: 2))
        #expect(InstantCommandParser.instantCommand(forTranscript: "can you scroll down a lot?") == .scroll(direction: .down, scrollStepCount: 12))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Page down") == .scroll(direction: .down, scrollStepCount: 5))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Scroll to the top.") == .pressKeys(keyCombinationText: "cmd+up", onlyInWebBrowser: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "again") == .repeatLastScroll(isHalfAsMuch: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "A little more.") == .repeatLastScroll(isHalfAsMuch: true))
    }

    @Test func tabZoomAndBrowserKeysAreInstant() {
        #expect(InstantCommandParser.instantCommand(forTranscript: "Next tab.") == .pressKeys(keyCombinationText: "ctrl+tab", onlyInWebBrowser: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "go to the previous tab") == .pressKeys(keyCombinationText: "ctrl+shift+tab", onlyInWebBrowser: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Zoom in") == .pressKeys(keyCombinationText: "cmd+=", onlyInWebBrowser: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Go back.") == .pressKeys(keyCombinationText: "cmd+[", onlyInWebBrowser: true))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Refresh the page") == .pressKeys(keyCombinationText: "cmd+r", onlyInWebBrowser: true))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open a new tab") == .pressKeys(keyCombinationText: "cmd+t", onlyInWebBrowser: true))
        #expect(InstantCommandParser.instantCommand(forTranscript: "undo that") == .pressKeys(keyCombinationText: "cmd+z", onlyInWebBrowser: false))
    }

    @Test func pressedKeysAreInstantUnlessRisky() {
        #expect(InstantCommandParser.instantCommand(forTranscript: "Press command shift T.") == .pressKeys(keyCombinationText: "cmd+shift+t", onlyInWebBrowser: false))
        #expect(InstantCommandParser.instantCommand(forTranscript: "press escape") == .pressKeys(keyCombinationText: "escape", onlyInWebBrowser: false))
        // Return may send a message; these can't be undone or may trash
        // something: they go to the model, which asks for a yes.
        #expect(InstantCommandParser.instantCommand(forTranscript: "press return") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "press enter") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "press command Q") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "press delete") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "press tab and then type hello") == nil)
    }

    @Test func openingAnAppOrAddressIsInstant() {
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open Safari.") == .openApplication(spokenApplicationName: "safari"))
        #expect(InstantCommandParser.instantCommand(forTranscript: "please launch visual studio code") == .openApplication(spokenApplicationName: "visual studio code"))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Switch to Slack") == .openApplication(spokenApplicationName: "slack"))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open the Notes app") == .openApplication(spokenApplicationName: "notes"))
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open YouTube.com") == .openWebAddress(addressText: "youtube.com"))
        #expect(InstantCommandParser.instantCommand(forTranscript: "go to github.com/trending") == .openWebAddress(addressText: "github.com/trending"))
    }

    @Test func longerOrVagueRequestsGoToTheModel() {
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open the settings and turn on dark mode") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "Open the email from Anna") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "open it") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "open a new document") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "go to settings") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "scroll to the pricing section") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "What is this button?") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "tell me more") == nil)
        #expect(InstantCommandParser.instantCommand(forTranscript: "") == nil)
    }

    @Test func againOnlyRepeatsARecentScroll() {
        let now = Date()
        let recentScroll = InstantCommandParser.scrollToRepeat(
            lastScrollDirection: .down, lastScrollStepCount: 5, lastScrollDate: now.addingTimeInterval(-3), isHalfAsMuch: true, now: now
        )
        #expect(recentScroll?.direction == .down)
        #expect(recentScroll?.scrollStepCount == 2)
        let oldScroll = InstantCommandParser.scrollToRepeat(
            lastScrollDirection: .down, lastScrollStepCount: 5, lastScrollDate: now.addingTimeInterval(-30), isHalfAsMuch: false, now: now
        )
        #expect(oldScroll == nil)
        #expect(InstantCommandParser.scrollToRepeat(lastScrollDirection: nil, lastScrollStepCount: 5, lastScrollDate: nil, isHalfAsMuch: false, now: now) == nil)
    }
}
