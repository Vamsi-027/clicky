//
//  InstantCommands.swift
//  leanring-buddy
//
//  Instant commands: short spoken requests like "scroll down", "next tab",
//  "zoom in", "go back" or "open Safari" run right away, with no model call
//  and no screenshot, in about a millisecond instead of a few seconds.
//  Anything longer or less certain ("open the settings and turn on dark
//  mode", "scroll to the pricing section") is not matched and goes to the
//  model as before.
//
//  Ported from Freefall's instant command grammar (src/freefall/instant.py,
//  https://github.com/walidboulanouar/freefall, MIT, credited in
//  Acknowledgements.txt), trimmed to what Clicky can already do safely:
//  keys go through `ComputerActionKeyCombination` and never include a key
//  that `ComputerActionSafety` asks a yes for, and Return is never pressed.
//

import Foundation

/// One instant command, already resolved to what to do.
nonisolated enum InstantCommand: Equatable {
    /// Scroll whatever is under the mouse. `scrollStepCount` steps of
    /// 120 pixels (5 is about two thirds of a screen).
    case scroll(direction: ComputerActionScrollDirection, scrollStepCount: Int)
    /// Press a key combination like "ctrl+tab" or "cmd+=".
    /// `onlyInWebBrowser` keeps browser shortcuts (cmd+[ is "back" in a
    /// browser but "outdent" in a text editor) out of other apps.
    case pressKeys(keyCombinationText: String, onlyInWebBrowser: Bool)
    /// Open or bring forward an app by the name the user said.
    case openApplication(spokenApplicationName: String)
    /// Open a web address the user said ("open youtube.com").
    case openWebAddress(addressText: String)
    /// "again", "a little more": the last scroll again (or half of it).
    case repeatLastScroll(isHalfAsMuch: Bool)

    /// What Clicky says it did, for the console and the chat history.
    var shortDescription: String {
        switch self {
        case .scroll(let direction, let scrollStepCount):
            return "scrolled \(direction.rawValue) (\(scrollStepCount) steps)"
        case .pressKeys(let keyCombinationText, _):
            return "pressed \(keyCombinationText)"
        case .openApplication(let spokenApplicationName):
            return "opened \(spokenApplicationName)"
        case .openWebAddress(let addressText):
            return "opened \(addressText)"
        case .repeatLastScroll(let isHalfAsMuch):
            return isHalfAsMuch ? "scrolled a little more" : "scrolled again"
        }
    }
}

nonisolated enum InstantCommandParser {

    /// "again" only repeats a scroll made this recently.
    static let secondsToRepeatLastScroll: TimeInterval = 15
    /// About two thirds of a screen, like Do it for me's scroll.
    static let defaultScrollStepCount = 5
    static let smallScrollStepCount = 2
    static let largeScrollStepCount = 12
    /// Longest app name accepted after "open".
    static let maximumApplicationNameLength = 40

    /// Words that turn "open X" or "press X" into a task for the model
    /// ("open the settings and turn on dark mode", "open mail to Anna").
    /// From Freefall's `_TASKY` pattern.
    private static let taskWordsPattern = #"\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]"#

    /// Returns the instant command these words ask for, or nil when the
    /// words should go to the model.
    static func instantCommand(forTranscript transcript: String) -> InstantCommand? {
        let request = cleanedRequest(transcript)
        guard !request.isEmpty, request.count <= 60 else { return nil }

        if let scrollCommand = scrollCommand(forRequest: request) {
            return scrollCommand
        }
        if let keyCommand = keyCommand(forRequest: request) {
            return keyCommand
        }
        if let openCommand = openCommand(forRequest: request) {
            return openCommand
        }
        return nil
    }

    /// Lowercased, without "hey clicky", "please", "can you" and the
    /// full stop speech-to-text adds at the end.
    static func cleanedRequest(_ transcript: String) -> String {
        var request = transcript
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let lastCharacter = request.last, ".!?".contains(lastCharacter) {
            request.removeLast()
        }
        let leadingPolitePattern = #"^((please|hey clicky|hi clicky|ok clicky|okay clicky|clicky|can you|could you|would you|will you)[,\s]+)+"#
        request = request.replacingOccurrences(of: leadingPolitePattern, with: "", options: .regularExpression)
        request = request.replacingOccurrences(of: #"[,\s]+please$"#, with: "", options: .regularExpression)
        request = request.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return request.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Scrolling

    private static func scrollCommand(forRequest request: String) -> InstantCommand? {
        switch request {
        case "again", "do that again", "scroll again", "keep scrolling", "another page", "one more page":
            return .repeatLastScroll(isHalfAsMuch: false)
        case "a little more", "a bit more", "little more", "bit more", "a tiny bit more":
            return .repeatLastScroll(isHalfAsMuch: true)
        case "page down", "next page":
            return .scroll(direction: .down, scrollStepCount: defaultScrollStepCount)
        case "page up", "previous page":
            return .scroll(direction: .up, scrollStepCount: defaultScrollStepCount)
        case "scroll to the top", "scroll all the way up", "go to the top", "back to the top", "scroll to top":
            return .pressKeys(keyCombinationText: "cmd+up", onlyInWebBrowser: false)
        case "scroll to the bottom", "scroll all the way down", "go to the bottom", "scroll to bottom":
            return .pressKeys(keyCombinationText: "cmd+down", onlyInWebBrowser: false)
        default:
            break
        }

        // "scroll down", "scroll up a bit", "scroll down a lot",
        // "scroll down a page", "scroll right".
        let scrollPattern = #"^scroll (up|down|left|right)( (a bit|a little|a little bit|slightly|a tiny bit|a lot|way more|a page|one page|half a page))?$"#
        guard request.range(of: scrollPattern, options: .regularExpression) != nil else { return nil }
        let requestWords = request.split(separator: " ").map(String.init)
        guard requestWords.count >= 2,
              let scrollDirection = ComputerActionScrollDirection(rawValue: requestWords[1]) else { return nil }
        let amountText = requestWords.dropFirst(2).joined(separator: " ")
        let scrollStepCount: Int
        switch amountText {
        case "a bit", "a little", "a little bit", "slightly", "a tiny bit", "half a page":
            scrollStepCount = smallScrollStepCount
        case "a lot", "way more":
            scrollStepCount = largeScrollStepCount
        default:
            scrollStepCount = defaultScrollStepCount
        }
        return .scroll(direction: scrollDirection, scrollStepCount: scrollStepCount)
    }

    // MARK: - Keys

    /// Fixed phrases and the keys they press. Browser-only ones mean
    /// something else (or nothing) outside a browser.
    private static let keyPhrases: [(phrases: [String], keyCombinationText: String, onlyInWebBrowser: Bool)] = [
        (["next tab", "go to the next tab", "switch to the next tab"], "ctrl+tab", false),
        (["previous tab", "go to the previous tab", "switch to the previous tab"], "ctrl+shift+tab", false),
        (["zoom in"], "cmd+=", false),
        (["zoom out"], "cmd+-", false),
        (["undo", "undo that"], "cmd+z", false),
        (["redo", "redo that"], "cmd+shift+z", false),
        (["go back", "go back a page"], "cmd+[", true),
        (["go forward", "go forward a page"], "cmd+]", true),
        (["reload", "refresh", "reload the page", "refresh the page", "reload this page", "refresh this page"], "cmd+r", true),
        (["new tab", "open a new tab", "open new tab"], "cmd+t", true),
        (["reopen the tab", "reopen closed tab", "reopen the closed tab", "bring back the tab"], "cmd+shift+t", true),
        (["find on page", "find on this page", "open the find bar", "search this page"], "cmd+f", true),
    ]

    private static func keyCommand(forRequest request: String) -> InstantCommand? {
        for keyPhrase in keyPhrases where keyPhrase.phrases.contains(request) {
            return .pressKeys(keyCombinationText: keyPhrase.keyCombinationText, onlyInWebBrowser: keyPhrase.onlyInWebBrowser)
        }

        // "press command t", "press escape", "hit cmd+shift+t".
        guard let pressRange = request.range(of: #"^(press|hit) (the )?"#, options: .regularExpression) else { return nil }
        var keyCombinationText = String(request[pressRange.upperBound...])
        keyCombinationText = keyCombinationText.replacingOccurrences(of: #" key$"#, with: "", options: .regularExpression)
        guard keyCombinationText.range(of: taskWordsPattern, options: .regularExpression) == nil else { return nil }
        // Spoken separators: "command shift t", "command plus t".
        keyCombinationText = keyCombinationText
            .replacingOccurrences(of: " plus ", with: "+")
            .replacingOccurrences(of: " ", with: "+")
        guard let keyCombination = ComputerActionKeyCombination.parse(keyCombinationText) else { return nil }
        // Return may send a message and these keys can't be undone: those
        // go to the model, which asks for a yes first.
        // Delete alone moves a selected message or photo to the trash in
        // some apps, so it goes to the model too.
        if ["return", "delete", "backspace", "forwarddelete"].contains(keyCombination.keyName) { return nil }
        if ComputerActionSafety.irreversibleKeyCombinations.contains(keyCombination.normalizedName) { return nil }
        return .pressKeys(keyCombinationText: keyCombination.normalizedName, onlyInWebBrowser: false)
    }

    // MARK: - Opening apps and pages

    private static func openCommand(forRequest request: String) -> InstantCommand? {
        guard let openRange = request.range(of: #"^(open|launch|switch to|go to) (up )?"#, options: .regularExpression) else { return nil }
        var targetText = String(request[openRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        targetText = targetText.replacingOccurrences(of: #"^(the|my) "#, with: "", options: .regularExpression)
        targetText = targetText.replacingOccurrences(of: #" (app|application)$"#, with: "", options: .regularExpression)
        guard !targetText.isEmpty, targetText.count <= maximumApplicationNameLength else { return nil }

        // "open youtube.com", "go to github.com/trending".
        let webAddressPattern = #"^(https?://)?[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,6}(/[^\s]*)?$"#
        if targetText.range(of: webAddressPattern, options: .regularExpression) != nil {
            guard ComputerActionAddressRules.webAddress(from: targetText) != nil else { return nil }
            return .openWebAddress(addressText: targetText)
        }

        // "go to the next tab" is handled above; "go to settings" is
        // ambiguous (a page or the app), so "go to" only opens addresses.
        if request.hasPrefix("go to ") { return nil }

        // "open Safari", "launch Visual Studio Code". Not "open the email
        // from Anna" or "open a new document in Pages".
        guard targetText.range(of: taskWordsPattern, options: .regularExpression) == nil,
              targetText.range(of: #"^[\p{L}\p{N} .'&+-]+$"#, options: .regularExpression) != nil,
              targetText.split(separator: " ").count <= 4 else { return nil }
        let wordsThatAreNotAppNames: Set<String> = [
            "it", "this", "that", "a", "an", "new", "file", "folder", "link", "email", "message", "document",
            "window", "tab", "menu", "settings page", "page", "downloads", "last", "next", "previous",
        ]
        let firstTargetWord = targetText.split(separator: " ").first.map(String.init) ?? ""
        guard !wordsThatAreNotAppNames.contains(targetText), !wordsThatAreNotAppNames.contains(firstTargetWord) else { return nil }
        return .openApplication(spokenApplicationName: targetText)
    }

    // MARK: - Repeating a scroll

    /// The scroll "again" repeats, or nil when the last scroll is too old.
    static func scrollToRepeat(
        lastScrollDirection: ComputerActionScrollDirection?,
        lastScrollStepCount: Int,
        lastScrollDate: Date?,
        isHalfAsMuch: Bool,
        now: Date = Date()
    ) -> (direction: ComputerActionScrollDirection, scrollStepCount: Int)? {
        guard let lastScrollDirection, let lastScrollDate,
              now.timeIntervalSince(lastScrollDate) <= secondsToRepeatLastScroll else { return nil }
        let scrollStepCount = isHalfAsMuch ? max(1, lastScrollStepCount / 2) : lastScrollStepCount
        return (direction: lastScrollDirection, scrollStepCount: scrollStepCount)
    }
}
