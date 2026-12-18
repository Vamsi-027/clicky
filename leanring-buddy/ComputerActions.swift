//
//  ComputerActions.swift
//  leanring-buddy
//
//  "Do it for me": Clicky acts in any app like a person at the keyboard.
//  "Search for the Dune trailer on YouTube and play it", "reply to this
//  email", "open Spotify and play my liked songs". Each step, Clicky reads
//  the front window through Accessibility (numbered controls plus the
//  window's text), takes a screenshot (never-send windows left out,
//  secrets covered), asks the model for the next action or two, flies the
//  blue cursor there and does it. It never sends, posts, buys or deletes
//  without the user saying yes.
//
//  This file holds the plain rules (testable without a screen): which
//  requests are "do it" requests, the action lines the model writes and
//  how they are parsed, key names, which actions need a yes first, and
//  the prompts. ComputerActionPerformer.swift reads windows and does the
//  actions; CompanionManager runs the loop.
//

import CoreGraphics
import Foundation

// MARK: - Which requests are "do it" requests

nonisolated enum ComputerActionRequestDetector {

    /// Ways people start a request that come before the verb.
    private static let leadingPhrasesToSkip: [String] = [
        "hey clicky", "clicky", "okay", "ok", "hey", "please", "can you please", "could you please",
        "can you", "could you", "would you", "will you", "would you please", "go ahead and",
        "i want you to", "i need you to", "i'd like you to", "id like you to", "just", "now", "and", "then",
    ]

    /// Verbs that ask Clicky to do something in an app, not to explain.
    private static let actionVerbs: Set<String> = [
        "search", "google", "open", "launch", "play", "pause", "resume", "skip", "navigate", "visit",
        "click", "press", "tap", "type", "fill", "send", "email", "message", "close", "create", "add",
        "schedule", "set", "turn", "switch", "mute", "unmute", "put", "watch", "start", "download",
        "save", "copy", "paste", "select", "rename", "move", "bookmark", "subscribe", "like",
        "reply", "respond", "compose", "write", "draft", "go", "look", "find",
        "convert", "export", "import", "resize", "compress", "rotate", "crop", "flip", "duplicate",
        "delete", "remove", "trash", "empty", "print", "share", "upload", "attach", "install",
        "uninstall", "update", "sort", "organize", "zip", "unzip", "extract", "archive", "quit",
        "minimize", "maximize", "hide", "refresh", "reload", "scroll", "zoom", "enable", "disable",
        "change", "edit", "book", "order", "buy", "call", "text", "post", "tweet", "join", "log",
        "sign", "clear", "undo", "redo", "mark", "pin", "star", "forward", "record", "take",
        "make", "new", "sync", "connect", "disconnect", "unsubscribe",
    ]

    /// Verbs that only count with a following word, so "go ahead and
    /// explain" or "look at this" stay questions.
    private static let verbsNeedingAFollowingWord: [String: [String]] = [
        "go": ["to", "back", "forward", "home", "into", "on"],
        "look": ["up", "for"],
        "turn": ["on", "off", "up", "down"],
        "switch": ["to", "on", "off"],
        "take": ["a", "the", "me"],
        "log": ["in", "into", "out", "me"],
        "sign": ["in", "into", "out", "me", "up"],
        "make": ["a", "new"],
    ]

    /// "convert", "change" and "edit" count only when they name a file,
    /// a setting or something on screen: "convert this jpeg to png" is a
    /// job, "convert five miles to kilometers" is a question.
    private static let verbsNeedingAThingOnTheComputer: Set<String> = ["convert", "change", "edit", "export", "import", "compress", "resize"]
    private static let thingsOnTheComputerWords: [String] = [
        " this ", " these ", " that ", " it ", " my ", " file", " image", " photo", " picture", " screenshot",
        " video", " pdf", " document", " folder", " jpeg", " jpg", " png", " heic", " gif", " tiff", " webp",
        " mp3", " mp4", " mov", " wav", " docx", " csv", " xlsx", " pages", " keynote", " wallpaper", " setting",
    ]

    /// Writing verbs: a "do it" request only when it names something to
    /// send or answer, since "write a poem" is a question to answer.
    private static let writingVerbs: Set<String> = ["reply", "respond", "compose", "write", "draft"]

    /// "find" counts only when it says where: "find the trailer on
    /// YouTube", "find me a flight". "Find the bug in this code" is a
    /// question.
    private static let findPlaceWords: [String] = [" on ", " in my ", " in the app", " me "]

    static func isActionRequest(_ transcript: String) -> Bool {
        let normalizedText = textAfterLeadingPhrases(transcript)
        let words = normalizedText.split(separator: " ").map(String.init)
        guard let firstWord = words.first, actionVerbs.contains(firstWord) else { return false }
        // Long speech is dictation or a story, not a command.
        guard words.count <= 40 else { return false }
        let paddedText = " " + normalizedText + " "

        if let requiredFollowingWords = verbsNeedingAFollowingWord[firstWord] {
            guard words.count >= 2, requiredFollowingWords.contains(words[1]) else { return false }
        }
        if verbsNeedingAThingOnTheComputer.contains(firstWord) {
            guard thingsOnTheComputerWords.contains(where: { paddedText.contains($0) }) else { return false }
            // "convert 5 miles to km": numbers with units are questions.
            let wordAfterVerb = words.count >= 2 ? words[1] : ""
            if wordAfterVerb.first?.isNumber == true { return false }
        }
        if firstWord == "find" {
            guard findPlaceWords.contains(where: { paddedText.contains($0) }) else { return false }
        }
        if writingVerbs.contains(firstWord) {
            let namesSomethingToSend = [" email", " mail", " message", " reply", " response", " tweet", " post ", " comment", " this", " that", " it "]
                .contains { paddedText.contains($0) }
            guard namesSomethingToSend else { return false }
        }
        // "show me how", "teach me" are walkthroughs, never "do it".
        if paddedText.contains(" how to ") && (firstWord == "watch" || firstWord == "look") { return false }
        return true
    }

    /// Lowercased words without punctuation (apostrophes kept) and without
    /// "hey clicky, can you please…".
    static func textAfterLeadingPhrases(_ transcript: String) -> String {
        var allowedCharacters = CharacterSet.alphanumerics.union(.whitespaces)
        allowedCharacters.insert(charactersIn: "'’")
        var normalizedText = transcript.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: allowedCharacters.inverted)
            .joined(separator: " ")
            .split(separator: " ")
            .joined(separator: " ")

        let phrasesLongestFirst = leadingPhrasesToSkip.sorted { $0.count > $1.count }
        var didSkipLeadingPhrase = true
        while didSkipLeadingPhrase {
            didSkipLeadingPhrase = false
            for leadingPhrase in phrasesLongestFirst where normalizedText.hasPrefix(leadingPhrase + " ") {
                normalizedText = String(normalizedText.dropFirst(leadingPhrase.count + 1))
                didSkipLeadingPhrase = true
                break
            }
        }
        return normalizedText
    }
}

// MARK: - What the user says while Clicky is acting

nonisolated enum ComputerActionVoiceReply: Equatable {
    case stop
    case yes
    case no
    case other(String)

    private static let stopPhrases: Set<String> = [
        "stop", "stop it", "stop that", "cancel", "abort", "never mind", "nevermind", "forget it",
        "halt", "quit", "that's enough", "thats enough", "enough", "stop stop",
    ]
    private static let yesPhrases: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "do it", "do", "go ahead", "go for it", "send it",
        "yes send it", "yes please", "please do", "confirm", "confirmed", "correct", "post it", "press it",
        "yes do it", "go", "proceed", "absolutely", "of course", "sounds good", "looks good", "it's fine",
    ]
    private static let noPhrases: Set<String> = [
        "no", "nope", "don't", "dont", "do not", "no thanks", "not yet", "wait", "hold on", "don't send it",
        "dont send it", "don't do it", "dont do it", "leave it", "no don't",
    ]

    static func classify(_ transcript: String) -> ComputerActionVoiceReply {
        var normalizedText = ComputerActionRequestDetector.textAfterLeadingPhrases(transcript)
        for politeEnding in [" please", " clicky", " thanks", " thank you"] where normalizedText.hasSuffix(politeEnding) {
            normalizedText = String(normalizedText.dropLast(politeEnding.count))
        }
        if stopPhrases.contains(normalizedText) { return .stop }
        if yesPhrases.contains(normalizedText) { return .yes }
        if noPhrases.contains(normalizedText) { return .no }
        return .other(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - Actions the model can ask for

/// What an action points at: a control from the numbered list, or a spot
/// in the screenshot (for things Accessibility can't see, like a canvas).
nonisolated enum ComputerActionTarget: Equatable, Sendable {
    case element(number: Int)
    case screenshotPoint(x: Double, y: Double)
}

nonisolated enum ComputerActionScrollDirection: String, Equatable, Sendable {
    case up, down, left, right
}

nonisolated enum ComputerAction: Equatable, Sendable {
    case say(spokenText: String)
    case openApp(applicationName: String)
    case openURL(address: String)
    case click(target: ComputerActionTarget, clickCount: Int)
    /// Nil target types into whatever has focus.
    case type(target: ComputerActionTarget?, text: String)
    case press(keyCombination: String)
    case scroll(target: ComputerActionTarget?, direction: ComputerActionScrollDirection)
    case wait(seconds: Double)
    /// Something only the user knows; Clicky asks and waits for their answer.
    case ask(question: String)
    case done(summary: String)
    /// The model wants to see the screen: the next turn sends a screenshot
    /// (later turns on one open connection go without one when the
    /// outline is enough; ComputerActionOutlineChanges.swift).
    case look

    /// After these the screen has probably changed, so the numbers in the
    /// list are stale and the rest of the reply is not run.
    var changesTheScreen: Bool {
        switch self {
        case .openApp, .openURL, .click, .press, .scroll, .look:
            return true
        case .say, .type, .wait, .ask, .done:
            return false
        }
    }

    /// Ends the model's turn: Clicky waits for the user, or is finished.
    var endsTheRun: Bool {
        switch self {
        case .ask, .done:
            return true
        default:
            return false
        }
    }
}

/// Turns the model's reply into actions. The reply holds a ```act block of
/// call lines, parsed (never run as code) with the screen drawing parser's
/// tolerant argument splitter.
nonisolated enum ComputerActionReplyParser {

    /// At most this many actions are run from one reply (Open Voice
    /// Cursor plans up to 6 per look).
    static let maximumActionsPerReply = 6

    /// Stands in for "\n" inside quotes while the line is split, because
    /// the argument splitter drops backslashes.
    private static let lineBreakPlaceholder = "\u{2028}"

    static func actions(fromModelReply modelReply: String) -> [ComputerAction] {
        var parsedActions: [ComputerAction] = []
        for replyLine in linesToParse(in: modelReply) {
            guard let parsedAction = parseLine(replyLine) else { continue }
            parsedActions.append(parsedAction)
            if parsedAction.endsTheRun || parsedActions.count >= maximumActionsPerReply { break }
        }
        return parsedActions
    }

    /// The lines of the first ```act (or any fenced) block, else every line.
    static func linesToParse(in modelReply: String) -> [String] {
        let replyLines = modelReply.components(separatedBy: .newlines)
        var linesInsideBlock: [String] = []
        var isInsideBlock = false
        var sawBlock = false
        for replyLine in replyLines {
            let trimmedLine = replyLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("```") {
                if isInsideBlock { break }
                isInsideBlock = true
                sawBlock = true
                continue
            }
            if isInsideBlock { linesInsideBlock.append(replyLine) }
        }
        return sawBlock ? linesInsideBlock : replyLines
    }

    static func parseLine(_ rawLine: String) -> ComputerAction? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("- ") { line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        while line.hasSuffix(";") { line = String(line.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard !line.isEmpty, !line.hasPrefix("//"), !line.hasPrefix("#") else { return nil }
        line = line.replacingOccurrences(of: "\\n", with: lineBreakPlaceholder)

        guard let callParts = ScreenDrawingLineParser.splitCall(line),
              let namedArguments = ScreenDrawingLineParser.splitArgumentsKeepingNames(callParts.argumentsText) else {
            return nil
        }
        let arguments = namedArguments.map(\.argument)
        let functionName = callParts.functionName.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ".", with: "")

        func textArgument(at argumentIndex: Int) -> String? {
            guard arguments.indices.contains(argumentIndex) else { return nil }
            let textValue = arguments[argumentIndex].textValue
                .replacingOccurrences(of: lineBreakPlaceholder, with: "\n")
            return textValue.isEmpty ? nil : textValue
        }
        func isNumberArgument(at argumentIndex: Int) -> Bool {
            guard arguments.indices.contains(argumentIndex) else { return false }
            if case .number = arguments[argumentIndex] { return true }
            return false
        }

        /// click(12) → element 12; click(640, 300) → screenshot point.
        func leadingTarget() -> (target: ComputerActionTarget, argumentCount: Int)? {
            if isNumberArgument(at: 0), isNumberArgument(at: 1),
               let pointX = arguments[0].numberValue, let pointY = arguments[1].numberValue {
                return (.screenshotPoint(x: pointX, y: pointY), 2)
            }
            if isNumberArgument(at: 0), let elementNumber = arguments[0].numberValue, elementNumber >= 1 {
                return (.element(number: Int(elementNumber)), 1)
            }
            return nil
        }

        switch functionName {
        case "say", "speak", "tell":
            return textArgument(at: 0).map { .say(spokenText: $0) }
        case "openapp", "launch", "launchapp", "activate", "activateapp", "switchtoapp":
            return textArgument(at: 0).map { .openApp(applicationName: $0) }
        case "openurl", "open", "goto", "navigate", "visit", "openlink":
            return textArgument(at: 0).map { .openURL(address: $0) }
        case "click", "tap", "pressbutton", "clickelement":
            return leadingTarget().map { .click(target: $0.target, clickCount: 1) }
        case "doubleclick", "dblclick":
            return leadingTarget().map { .click(target: $0.target, clickCount: 2) }
        case "type", "fill", "typetext", "entertext", "input":
            if let leading = leadingTarget(), let typedText = textArgument(at: leading.argumentCount) {
                return .type(target: leading.target, text: typedText)
            }
            return textArgument(at: 0).map { .type(target: nil, text: $0) }
        case "press", "key", "keypress", "hotkey", "shortcut", "presskey":
            return textArgument(at: 0).map { .press(keyCombination: $0) }
        case "scroll", "scrollpage":
            if let leading = leadingTarget(),
               let direction = textArgument(at: leading.argumentCount).flatMap({ ComputerActionScrollDirection(rawValue: $0.lowercased()) }) {
                return .scroll(target: leading.target, direction: direction)
            }
            let direction = textArgument(at: 0).flatMap { ComputerActionScrollDirection(rawValue: $0.lowercased()) } ?? .down
            return .scroll(target: nil, direction: direction)
        case "wait", "sleep", "pause":
            let waitSeconds = arguments.first?.numberValue ?? 1.5
            return .wait(seconds: min(max(waitSeconds, 0.2), 8))
        case "ask", "askuser", "question":
            return textArgument(at: 0).map { .ask(question: $0) }
        case "look", "lookagain", "screenshot", "see", "showscreen":
            return .look
        case "done", "finish", "finished", "complete", "stop":
            return .done(summary: textArgument(at: 0) ?? "done.")
        default:
            return nil
        }
    }
}

// MARK: - Streaming replies

/// Hands out the actions of a streaming reply as soon as each line is
/// complete, so Do it for me can act on the first line while the model
/// is still writing the rest (Freefall runs each command line the
/// moment it is complete; https://github.com/walidboulanouar/freefall,
/// MIT). Gives the same actions, in the same order and with the same
/// limits, as `actions(fromModelReply:)` on the finished reply.
nonisolated struct ComputerActionReplyStreamingSplitter {
    private var handedOutLineCount = 0
    private(set) var handedOutActionCount = 0
    private(set) var hasHandedOutLastAction = false

    /// The actions whose lines became complete since the last call.
    /// Pass `isReplyComplete` on the last call so a final line without
    /// a newline (or a reply with no ``` block at all) is handed out.
    mutating func takeNewActions(fromAccumulatedReplyText accumulatedReplyText: String, isReplyComplete: Bool) -> [ComputerAction] {
        guard !hasHandedOutLastAction else { return [] }

        // Only whole lines while the reply streams in.
        let textWithCompleteLines: String
        if isReplyComplete {
            textWithCompleteLines = accumulatedReplyText
        } else {
            guard let lastLineBreakIndex = accumulatedReplyText.lastIndex(of: "\n") else { return [] }
            textWithCompleteLines = String(accumulatedReplyText[..<lastLineBreakIndex])
            // Without a ``` block yet, the lines might be plain words
            // before the block: wait for the block (or the whole reply).
            guard textWithCompleteLines.contains("```") else { return [] }
        }

        let linesSoFar = ComputerActionReplyParser.linesToParse(in: textWithCompleteLines)
        guard linesSoFar.count > handedOutLineCount else { return [] }

        var newActions: [ComputerAction] = []
        for replyLine in linesSoFar[handedOutLineCount...] {
            handedOutLineCount += 1
            guard let parsedAction = ComputerActionReplyParser.parseLine(replyLine) else { continue }
            newActions.append(parsedAction)
            handedOutActionCount += 1
            if parsedAction.endsTheRun || handedOutActionCount >= ComputerActionReplyParser.maximumActionsPerReply {
                hasHandedOutLastAction = true
                break
            }
        }
        return newActions
    }
}

// MARK: - Key names

/// "cmd+shift+t", "return", "⌘L", "space" → a key code and modifier flags.
nonisolated struct ComputerActionKeyCombination: Equatable {
    let keyCode: CGKeyCode
    let modifierFlags: CGEventFlags
    /// Lowercased, modifiers first in a fixed order, like "cmd+shift+t".
    let normalizedName: String
    /// The key without modifiers, like "return" or "t".
    let keyName: String

    static let namedKeyCodes: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "spacebar": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "leftarrow": 123, "rightarrow": 124, "downarrow": 125, "uparrow": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    /// US keyboard (ANSI) key codes for single characters.
    static let characterKeyCodes: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50,
    ]

    private static let modifierWords: [String: (flag: CGEventFlags, canonicalName: String)] = [
        "cmd": (.maskCommand, "cmd"), "command": (.maskCommand, "cmd"), "⌘": (.maskCommand, "cmd"), "meta": (.maskCommand, "cmd"),
        "shift": (.maskShift, "shift"), "⇧": (.maskShift, "shift"),
        "option": (.maskAlternate, "option"), "opt": (.maskAlternate, "option"), "alt": (.maskAlternate, "option"), "⌥": (.maskAlternate, "option"),
        "ctrl": (.maskControl, "ctrl"), "control": (.maskControl, "ctrl"), "⌃": (.maskControl, "ctrl"),
    ]
    private static let modifierOrder = ["cmd", "ctrl", "option", "shift"]

    static func parse(_ keyCombinationText: String) -> ComputerActionKeyCombination? {
        var remainingText = keyCombinationText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // "⌘L" has no separator: split the symbols off.
        for symbol in ["⌘", "⇧", "⌥", "⌃"] {
            remainingText = remainingText.replacingOccurrences(of: symbol, with: symbol + "+")
        }
        let keyParts = remainingText
            .split(whereSeparator: { $0 == "+" || $0 == " " })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !keyParts.isEmpty else { return nil }

        var modifierFlags: CGEventFlags = []
        var modifierNames: Set<String> = []
        var keyName: String?
        for keyPart in keyParts {
            if let modifier = modifierWords[keyPart] {
                modifierFlags.insert(modifier.flag)
                modifierNames.insert(modifier.canonicalName)
            } else {
                guard keyName == nil else { return nil }
                keyName = keyPart.replacingOccurrences(of: "_", with: "")
            }
        }
        guard let keyName else { return nil }

        let keyCode: CGKeyCode
        if let namedKeyCode = namedKeyCodes[keyName] {
            keyCode = namedKeyCode
        } else if keyName.count == 1, let characterKeyCode = characterKeyCodes[Character(keyName)] {
            keyCode = characterKeyCode
        } else {
            return nil
        }
        let canonicalKeyName = namedKeyCodes[keyName] == 36 ? "return" : (namedKeyCodes[keyName] == 53 ? "escape" : keyName)
        let normalizedName = (modifierOrder.filter { modifierNames.contains($0) } + [canonicalKeyName]).joined(separator: "+")
        return ComputerActionKeyCombination(
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            normalizedName: normalizedName,
            keyName: canonicalKeyName
        )
    }
}

// MARK: - Which actions need a yes first

/// Clicky never does something that can't be taken back (send, post, buy,
/// delete…) without the user saying yes, whatever the model asks for.
nonisolated enum ComputerActionSafety {

    /// Words on a control that mean "this can't be undone". Whole words
    /// only, so "Postman" or "Sender" don't count.
    static let irreversibleControlWords: Set<String> = [
        "send", "post", "publish", "tweet", "submit", "buy", "purchase", "pay", "order", "checkout",
        "delete", "remove", "trash", "discard", "erase", "transfer", "unsubscribe", "subscribe",
        "confirm", "install", "uninstall", "merge", "deploy", "call", "facetime", "donate", "book",
        "reserve", "accept", "decline", "invite", "logout", "signout", "reset", "wipe",
        "empty", "approve", "reject", "unfollow", "block", "report",
    ]

    /// Shortcuts that send, quit or delete in common apps.
    static let irreversibleKeyCombinations: Set<String> = [
        "cmd+return", "cmd+shift+d", "cmd+q", "cmd+delete", "cmd+shift+delete", "cmd+option+delete",
        "ctrl+return", "cmd+shift+return", "option+cmd+delete",
    ]

    /// Why a click needs a yes, or nil. Links only count with a short
    /// name ("Buy now"), since a video called "I deleted my account" is
    /// just a link to a page.
    static func confirmationReason(forClickOnControlNamed controlName: String?, role: String?) -> String? {
        guard let controlName, !controlName.isEmpty else { return nil }
        let controlWords = words(in: controlName)
        let isLink = role == "AXLink"
        if isLink && controlWords.count > 4 { return nil }
        guard controlWords.contains(where: { irreversibleControlWords.contains($0) }) else { return nil }
        return "press \u{201C}\(controlName.prefix(40))\u{201D}"
    }

    /// Why a key press needs a yes, or nil. Return is fine in a one-line
    /// field (search boxes, address bars) and in a list, but in a message
    /// box it may send the message.
    static func confirmationReason(
        forKeyCombination keyCombination: ComputerActionKeyCombination,
        focusedElementRole: String?,
        focusedElementIsMultiLineTextInput: Bool
    ) -> String? {
        if irreversibleKeyCombinations.contains(keyCombination.normalizedName) {
            return "press \(spokenKeyName(keyCombination.normalizedName))"
        }
        if keyCombination.keyName == "return", focusedElementIsMultiLineTextInput {
            return "press Return in the message box (that may send it)"
        }
        // Return on a focused button (a dialog's Delete or Send) presses it.
        if keyCombination.keyName == "return", let focusedElementRole,
           ["AXButton", "AXMenuItem"].contains(focusedElementRole) {
            return "press Return on the focused button"
        }
        return nil
    }

    /// Typed text that looks like a card number, key or password is never
    /// typed without a yes.
    static func confirmationReason(forTypedText typedText: String) -> String? {
        SensitiveTextFinder.findSensitiveText(in: typedText).isEmpty ? nil : "type something that looks private"
    }

    static func spokenKeyName(_ normalizedName: String) -> String {
        normalizedName
            .replacingOccurrences(of: "cmd", with: "command")
            .replacingOccurrences(of: "ctrl", with: "control")
            .replacingOccurrences(of: "+", with: " ")
    }

    private static func words(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
            .filter { !$0.isEmpty }
    }
}

// MARK: - Addresses

nonisolated enum ComputerActionAddressRules {

    /// Only web pages: no file:, javascript:, or app links. "youtube.com"
    /// without a scheme gets https.
    static func webAddress(from addressText: String) -> URL? {
        var trimmedAddress = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty, !trimmedAddress.contains(" ") else { return nil }
        if !trimmedAddress.lowercased().hasPrefix("http://") && !trimmedAddress.lowercased().hasPrefix("https://") {
            guard !trimmedAddress.contains(":") || trimmedAddress.range(of: #"^[a-z0-9.-]+:\d+"#, options: .regularExpression) != nil,
                  trimmedAddress.contains(".") else { return nil }
            trimmedAddress = "https://" + trimmedAddress
        }
        guard let webAddress = URL(string: trimmedAddress),
              let scheme = webAddress.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = webAddress.host, !host.isEmpty else { return nil }
        return webAddress
    }
}

// MARK: - Prompts

nonisolated enum ComputerActionPrompt {

    static func systemPrompt() -> String {
        """
        You are Clicky, and right now you are using the user's Mac for them, like a careful person sitting at their keyboard. They asked you to do something. Each turn you see a screenshot of the screen and an outline of the front window: its controls, each with a number in brackets, and its text, including parts scrolled out of view. You also see what you already did. Later turns may show only what changed in the outline since your last look, and may come without a screenshot when the outline is enough; a control keeps its number while it stays on screen. Pixels always refer to the newest screenshot you were sent; if you need to see the screen now, reply look(). Decide the next action.

        Reply with only a ```act block of one to six lines, one action per line:
        say("short line spoken to the user, under 12 words")
        open_app("Safari")
        open_url("https://www.youtube.com/results?search_query=dune+trailer")
        click(12)            (a control's number from the outline)
        click(640, 380)      (screenshot pixels, only for things the outline doesn't list)
        double_click(12)
        type(7, "text")      (click into field 7 and type; a one-line field is cleared first)
        type("text")         (into whatever has focus)
        press("return")      (or "tab", "escape", "down", "space", "cmd+l", "k"...)
        scroll("down")       (or scroll(12, "down") to scroll a list)
        wait(2)
        look()               (when a turn came without a screenshot and you need to see the screen)
        ask("question only the user can answer")
        done("one short sentence saying what you did")

        How to work:
        - Use the outline's numbers whenever the control is listed. Use pixels only when it isn't.
        - The fastest way to search the web or a site is open_url with the search address: Google https://www.google.com/search?q=..., YouTube https://www.youtube.com/results?search_query=..., Amazon, Maps, Wikipedia and so on. When the user says to search in the app they are in, use that app's own search box instead.
        - You may plan several steps in one block on controls you can already see, for example click(4), click(9), type(12, "text"), or click a video and then done(...). Before each click or typing on a control, Clicky checks that its spot still looks the way you saw it; if it changed, Clicky stops there and you see the new screen next turn. So never plan a step on something that isn't on screen yet: after open_url, open_app, a key press that opens something, or look(), stop the block. Clicky waits for a page to finish loading before you see it, so use wait(...) only when the screen you see is clearly still loading. type(...) followed by press("return") is fine in one block.
        - The app's menu bar is listed at the end of the outline (the open menu's items under it). Use the app's own menus and dialogs for jobs like converting, exporting, resizing or renaming files: for example select the file in Finder, open it with the right app (open_app or double_click), then File, Export. Work on the file the user means: the selected one, the one on screen, or ask(...) if it's unclear.
        - To play a video or song, click its title or thumbnail and write done(...) right after it in the same block: a video page starts playing by itself, so don't spend a turn checking or waiting. Only if a later screen shows it paused, press keys to play it.
        - To write an email or reply: open the reply or compose box first (find the Reply button), read the whole thread in the outline, then type the full text into the box with type(...), using \\n for new lines. Write it in the user's voice, ready to send, with no placeholders unless you truly don't know a detail.
        - Never press Send, Post, Buy, Pay, Delete or anything that can't be undone unless the user asked for exactly that; Clicky will ask them to confirm first anyway. If they only asked you to write something, stop once it is written and say it's ready for them to check.
        - Never type passwords, card numbers or codes. If a sign-in or payment is needed, ask the user to do it.
        - If something is on the user's never-send list, it is hidden from you; don't try to reach it.
        - Use say(...) rarely: a few words when you start something that takes a while. Speak casually, all lowercase is fine.
        - When the task is finished, done(...). If it can't be done, done(...) saying why in one sentence.
        """
    }

    static func stepPrompt(
        goal: String,
        windowOutline: String,
        stepsSoFar: [String],
        userNotes: [String],
        stepNumber: Int,
        maximumStepCount: Int,
        screenshotNote: String?
    ) -> String {
        var promptSections: [String] = []
        promptSections.append("The user asked: \u{201C}\(goal)\u{201D}")
        if !userNotes.isEmpty {
            promptSections.append("What the user said since:\n" + userNotes.map { "- \($0)" }.joined(separator: "\n"))
        }
        if stepsSoFar.isEmpty {
            promptSections.append("You haven't done anything yet.")
        } else {
            let numberedSteps = stepsSoFar.enumerated().map { stepIndex, stepText in "\(stepIndex + 1). \(stepText)" }
            promptSections.append("What you did so far:\n" + numberedSteps.joined(separator: "\n"))
        }
        if let screenshotNote {
            promptSections.append(screenshotNote)
        }
        promptSections.append("The front window now:\n" + windowOutline)
        promptSections.append("This is turn \(stepNumber) of at most \(maximumStepCount). What's next?")
        return promptSections.joined(separator: "\n\n")
    }
}

// MARK: - One "do it for me" run

/// State of one request Clicky is carrying out in the user's apps.
@MainActor
final class ComputerActionRun {

    enum WaitingState {
        case notWaiting
        /// An action that can't be undone, held until the user says yes.
        case confirmation(pendingAction: ComputerAction, reason: String)
        /// The model asked the user something.
        case answer(question: String)
    }

    /// Model turns per run, so a confused model can't click forever.
    static let maximumModelTurnCount = 20
    static let maximumDurationInSeconds: TimeInterval = 300

    let goal: String
    let startDate = Date()
    var stepsSoFar: [String] = []
    var userNotes: [String] = []
    var modelTurnCount = 0
    var unusableReplyCount = 0
    var waitingState: WaitingState = .notWaiting
    var loopTask: Task<Void, Never>?
    /// What the latest model turn saw; element numbers and screenshot
    /// pixels in its actions refer to these.
    var latestWindowReading: ComputerActionWindowReading?
    var latestScreenCaptures: [CompanionScreenCapture] = []
    /// The screen at this turn's look, sent or not: what the outline the
    /// model got describes. A later action of the same reply runs only if
    /// its spot still looks as it did here (ComputerActionSpotCheck).
    var screenCapturesOfThisLook: [CompanionScreenCapture] = []

    /// Fast or Watch, read when the run starts; the pill's pace button
    /// changes it for the rest of the run too. See ComputerActionSpeed.swift.
    var pace: ComputerActionPace {
        didSet { timingLog.pace = pace }
    }
    /// Per-turn and per-run timing, printed as ⏱️ lines.
    var timingLog: ComputerActionTimingLog
    /// Where the blue cursor last flew to (AppKit global coordinates), so
    /// the next flight's length is known.
    var lastCursorTargetAppKitPoint: CGPoint?
    /// The flight before the action now being done, for the timing log.
    var pendingFlightMilliseconds = 0
    /// What the last look's secrets check read on the sent display, so the
    /// next look reads only what changed (SensitiveTextReuse.swift).
    var lastSensitiveTextReading: SensitiveTextReadingOfDisplay?

    // Clicky Drive phase 2: linked turns (LinkedModelConversation.swift,
    // ComputerActionOutlineChanges.swift).
    /// Control numbers given so far, so a control keeps its number from
    /// one look to the next.
    var elementNumbering = ComputerActionElementNumbering()
    /// The open connection whose turns build on each other; nil when the
    /// provider has none or it failed (then every turn goes in full).
    var linkedModelConversation: (any LinkedModelConversation)?
    /// Set once the linked route failed to connect in this run.
    var linkedModelConversationGaveUp = false
    /// How many of `stepsSoFar` and `userNotes` the model has already been
    /// told, so a linked turn sends only the rest.
    var stepCountTheModelWasTold = 0
    var userNoteCountTheModelWasTold = 0
    /// The whole outline of the model's last look.
    var outlineOfTheModelsLastLook: String?
    /// Looks in a row that sent only outline changes.
    var changeOnlyOutlineLooksInARow = 0
    /// The model replied look(): the next turn sends a screenshot.
    var modelAskedToSeeTheScreen = false
    /// The last turn clicked by screenshot pixels: the next turn sends a
    /// screenshot so the model can check where it landed.
    var lastTurnClickedByPixels = false

    init(goal: String, pace: ComputerActionPace = .defaultPace) {
        self.goal = goal
        self.pace = pace
        self.timingLog = ComputerActionTimingLog(pace: pace)
    }

    var millisecondsSinceStart: Int {
        Int((Date().timeIntervalSince(startDate) * 1000).rounded())
    }

    var isWaitingForUser: Bool {
        if case .notWaiting = waitingState { return false }
        return true
    }
}

/// What happened after one action, for the loop.
nonisolated enum ComputerActionStepOutcome: Equatable {
    /// Run the next action of this reply.
    case keepGoing
    /// The screen changed: look again before anything else.
    case lookAgain
    /// Waiting for the user's yes or answer.
    case waitForUser
    /// The run is over.
    case finished
}
