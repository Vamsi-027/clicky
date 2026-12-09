//
//  ScreenDrawingScript.swift
//  leanring-buddy
//
//  Screen drawing, phase 1: the model can answer with a short script that
//  the voice reads and the overlay draws, like a teacher talking while
//  sketching on a whiteboard:
//
//      ```draw
//      say("open the source control menu up top")
//      ring(285, 11, 120, 22, "Source Control")
//      say("then hit commit")
//      arrow(285, 30, 300, 64, "Commit")
//      point(300, 64, "Commit")
//      ```
//
//  The script is parsed line by line as it streams in. It is never run as
//  code: each line must be one of the calls below, anything else is spoken
//  (plain prose) or skipped. Coordinates are pixels of the screenshot the
//  model saw, exactly like [POINT:x,y], and are mapped to the real screen by
//  ScreenDrawingConductor.
//
//  Everything here is plain value types with no UI or system calls, so it
//  is unit tested in leanring-buddyTests/ScreenDrawingScriptTests.swift.
//

import CoreGraphics
import Foundation

/// One line of a drawing script.
nonisolated enum ScreenDrawingCommand: Equatable, Sendable {
    /// Spoken aloud. Marks after it are drawn while it is spoken.
    case say(spokenText: String)
    /// Marks after this go on screen image N (1-based, the "screen N" label).
    case onScreen(screenNumber: Int)
    /// The blue cursor flies to the spot, with a small ring and a name.
    case point(x: CGFloat, y: CGFloat, label: String?)
    /// A hand-drawn loop around a box (x, y = its top-left corner).
    case ring(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, label: String?)
    /// A translucent marker stroke over a box, like a highlighter pen.
    case highlight(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)
    /// A hand-drawn line under text, starting at (x, y) and running right.
    case underline(x: CGFloat, y: CGFloat, width: CGFloat)
    /// A curved arrow from one spot to another, with an optional name at
    /// its tail.
    case arrow(fromX: CGFloat, fromY: CGFloat, toX: CGFloat, toY: CGFloat, label: String?)
    /// Handwritten words at a spot (their top-left corner).
    case label(x: CGFloat, y: CGFloat, text: String)
    /// A numbered step badge centered on a spot.
    case stepNumber(x: CGFloat, y: CGFloat, number: Int)
    /// Erase everything drawn so far.
    case clearDrawing

    var isMark: Bool {
        switch self {
        case .say, .onScreen, .clearDrawing:
            return false
        case .point, .ring, .highlight, .underline, .arrow, .label, .stepNumber:
            return true
        }
    }
}

/// One argument of a call line: a number, or text (quoted or a bare word).
nonisolated enum ScreenDrawingArgument: Equatable, Sendable {
    case number(Double)
    case text(String)

    var numberValue: Double? {
        switch self {
        case .number(let numberValue):
            return numberValue
        case .text(let textValue):
            return Double(textValue.trimmingCharacters(in: .whitespaces))
        }
    }

    var textValue: String {
        switch self {
        case .number(let numberValue):
            // 3.0 reads as "3", for step numbers and labels like "2".
            if numberValue.rounded() == numberValue && abs(numberValue) < 1_000_000 {
                return String(Int(numberValue))
            }
            return String(numberValue)
        case .text(let textValue):
            return textValue
        }
    }
}

/// Turns one script line into a command.
nonisolated enum ScreenDrawingLineParser {

    /// What a line turned out to be.
    enum ParsedLine: Equatable {
        case command(ScreenDrawingCommand)
        /// Words that aren't a call, such as a sentence the model wrote
        /// without say(...). Spoken, so nothing the model said is lost.
        case prose(String)
        /// Blank, a comment, or a call that isn't supported or is malformed.
        case ignored(reason: String)
    }

    static func parse(_ rawLine: String) -> ParsedLine {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty {
            return .ignored(reason: "blank")
        }
        if line.hasPrefix("//") || line.hasPrefix("#") {
            return .ignored(reason: "comment")
        }
        // Models sometimes write a list or end lines like JavaScript.
        if line.hasPrefix("- ") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        while line.hasSuffix(";") {
            line = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if line.hasPrefix("await ") {
            line = String(line.dropFirst("await ".count))
        }

        guard let callParts = splitCall(line) else {
            return looksLikeCode(line) ? .ignored(reason: "not a call: \(line.prefix(40))") : .prose(line)
        }

        guard let arguments = splitArguments(callParts.argumentsText) else {
            return .ignored(reason: "unbalanced quotes: \(line.prefix(40))")
        }

        guard let command = makeCommand(functionName: callParts.functionName, arguments: arguments) else {
            return .ignored(reason: "unsupported or malformed call: \(line.prefix(40))")
        }
        return .command(command)
    }

    // MARK: - Calls

    /// "ring(1, 2, 3, 4, \"x\")" → ("ring", "1, 2, 3, 4, \"x\""). Nil when the
    /// line isn't a single call.
    static func splitCall(_ line: String) -> (functionName: String, argumentsText: String)? {
        guard let openParenthesisIndex = line.firstIndex(of: "("),
              line.hasSuffix(")") else {
            return nil
        }
        let functionName = line[..<openParenthesisIndex].trimmingCharacters(in: .whitespaces)
        guard !functionName.isEmpty,
              functionName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) else {
            return nil
        }
        let argumentsStartIndex = line.index(after: openParenthesisIndex)
        let argumentsEndIndex = line.index(before: line.endIndex)
        guard argumentsStartIndex <= argumentsEndIndex else { return nil }
        return (functionName, String(line[argumentsStartIndex..<argumentsEndIndex]))
    }

    /// Splits on commas outside quotes. Quotes may be "double" or 'single',
    /// with backslash escapes. A named argument like `screen: 2` keeps only
    /// its value. Nil if a quote is never closed.
    static func splitArguments(_ argumentsText: String) -> [ScreenDrawingArgument]? {
        var arguments: [ScreenDrawingArgument] = []
        var currentArgumentText = ""
        var currentArgumentWasQuoted = false
        var openQuoteCharacter: Character?
        var isEscapingNextCharacter = false

        func finishCurrentArgument() {
            let trimmedArgumentText = currentArgumentText.trimmingCharacters(in: .whitespaces)
            if currentArgumentWasQuoted {
                arguments.append(.text(currentArgumentText))
            } else if !trimmedArgumentText.isEmpty {
                let valueText = valueDroppingArgumentName(trimmedArgumentText)
                if let numberValue = Double(valueText) {
                    arguments.append(.number(numberValue))
                } else {
                    arguments.append(.text(valueText))
                }
            }
            currentArgumentText = ""
            currentArgumentWasQuoted = false
        }

        for character in argumentsText {
            if let quoteCharacter = openQuoteCharacter {
                if isEscapingNextCharacter {
                    currentArgumentText.append(character)
                    isEscapingNextCharacter = false
                } else if character == "\\" {
                    isEscapingNextCharacter = true
                } else if character == quoteCharacter {
                    openQuoteCharacter = nil
                } else {
                    currentArgumentText.append(character)
                }
                continue
            }

            if character == "\"" || character == "'" || character == "“" || character == "”" {
                // Opening quote: anything typed before it (like `label: `)
                // is a name, not part of the value.
                openQuoteCharacter = character == "“" ? "”" : character
                currentArgumentText = ""
                currentArgumentWasQuoted = true
            } else if character == "," {
                finishCurrentArgument()
            } else if !currentArgumentWasQuoted {
                currentArgumentText.append(character)
            }
        }

        guard openQuoteCharacter == nil else { return nil }
        finishCurrentArgument()
        return arguments
    }

    private static func valueDroppingArgumentName(_ argumentText: String) -> String {
        // `screen: 2` or `screen=2` → "2". Only a leading identifier counts
        // as a name, so text like "10:30" stays whole.
        for separator in [":", "="] {
            if let separatorRange = argumentText.range(of: separator) {
                let possibleName = argumentText[..<separatorRange.lowerBound].trimmingCharacters(in: .whitespaces)
                if !possibleName.isEmpty, possibleName.allSatisfy({ $0.isLetter || $0 == "_" }) {
                    return argumentText[separatorRange.upperBound...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return argumentText
    }

    /// True for lines that read like code rather than speech (so they are
    /// skipped, not spoken).
    private static func looksLikeCode(_ line: String) -> Bool {
        let codeCharacters: Set<Character> = ["(", ")", "{", "}", "=", ";", "[", "]", "`", "<", ">"]
        return line.contains(where: { codeCharacters.contains($0) })
    }

    // MARK: - Commands

    private static func makeCommand(functionName: String, arguments: [ScreenDrawingArgument]) -> ScreenDrawingCommand? {
        let numbers = arguments.map(\.numberValue)

        func number(at argumentIndex: Int) -> CGFloat? {
            guard argumentIndex < numbers.count, let numberValue = numbers[argumentIndex], numberValue.isFinite else { return nil }
            return CGFloat(numberValue)
        }

        /// The first text argument at or after an index, used for labels.
        /// Numbers there (like a stray screen number) are not labels.
        func label(from argumentIndex: Int) -> String? {
            guard argumentIndex < arguments.count else { return nil }
            for argument in arguments[argumentIndex...] {
                if case .text(let textValue) = argument {
                    let trimmedText = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedText.isEmpty && Double(trimmedText) == nil {
                        return trimmedText
                    }
                }
            }
            return nil
        }

        switch functionName.lowercased() {
        case "say", "speak":
            let spokenText = arguments.map(\.textValue).joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spokenText.isEmpty else { return nil }
            return .say(spokenText: spokenText)

        case "onscreen", "screen", "usescreen":
            guard let screenNumber = number(at: 0), screenNumber >= 1 else { return nil }
            return .onScreen(screenNumber: Int(screenNumber))

        case "point", "pointat":
            guard let x = number(at: 0), let y = number(at: 1) else { return nil }
            return .point(x: x, y: y, label: label(from: 2))

        case "ring", "circle":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .ring(x: x, y: y, width: width, height: height, label: label(from: 4))

        case "highlight", "marker":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .highlight(x: x, y: y, width: width, height: height)

        case "underline":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), width > 0 else { return nil }
            return .underline(x: x, y: y, width: width)

        case "arrow", "connect":
            guard let fromX = number(at: 0), let fromY = number(at: 1),
                  let toX = number(at: 2), let toY = number(at: 3) else { return nil }
            return .arrow(fromX: fromX, fromY: fromY, toX: toX, toY: toY, label: label(from: 4))

        case "label", "text", "note":
            guard let x = number(at: 0), let y = number(at: 1),
                  let labelText = label(from: 2) else { return nil }
            return .label(x: x, y: y, text: labelText)

        case "num", "number", "badge":
            guard let x = number(at: 0), let y = number(at: 1),
                  let stepNumber = number(at: 2), stepNumber >= 0, stepNumber < 100 else { return nil }
            return .stepNumber(x: x, y: y, number: Int(stepNumber))

        case "clear", "startover", "erase":
            return .clearDrawing

        default:
            return nil
        }
    }
}

/// Splits a streaming reply into drawing script lines.
///
/// Chat providers report the whole reply so far on every update. A drawing
/// reply has a fenced block (```draw ... ```). Lines inside it are handed
/// out once each, as soon as the line is complete (its newline arrived),
/// so marks and speech start while the rest is still being written. Text
/// before the block is ordinary speech (the caller speaks it); text after
/// the block is ignored.
nonisolated struct ScreenDrawingReplySplitter {

    /// What kind of reply this is, as far as the text so far shows.
    enum ReplyKind: Equatable {
        /// Not enough text yet (empty, or just "`" / "``").
        case undecided
        /// No drawing block (so far): an ordinary spoken reply.
        case plainSpeech
        /// Has a ```draw block.
        case drawing
    }

    static let fenceMarker = "```"
    /// Fence tags that start a drawing block. "js" because models trained
    /// on similar tools sometimes write that.
    static let drawingFenceLanguageTags: Set<String> = ["draw", "js", "javascript", ""]

    private(set) var replyKind: ReplyKind = .undecided
    private var handedOutBlockLineCount = 0

    /// Plain speech before the drawing block (for the history and so the
    /// caller knows what was already spoken). Empty for most replies.
    private(set) var spokenTextBeforeBlock = ""

    /// Returns the lines of the drawing block that became complete since
    /// the last call. Pass `isReplyComplete` on the last call so a final line
    /// without a newline (or a block never closed) is handed out too.
    mutating func takeNewBlockLines(fromAccumulatedReplyText accumulatedReplyText: String, isReplyComplete: Bool) -> [String] {
        guard let fenceRange = accumulatedReplyText.range(of: Self.fenceMarker) else {
            let trimmedReplyText = accumulatedReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedReplyText.isEmpty || (Self.fenceMarker.hasPrefix(trimmedReplyText) && !isReplyComplete) {
                replyKind = .undecided
            } else {
                replyKind = .plainSpeech
            }
            return []
        }

        // The block starts after the fence line ("```draw", "```js", "```").
        let textAfterFence = accumulatedReplyText[fenceRange.upperBound...]
        guard let fenceLineEndIndex = textAfterFence.firstIndex(of: "\n") else {
            replyKind = isReplyComplete ? .plainSpeech : .undecided
            return []
        }

        // A code block in a plain answer (```swift) is not a drawing.
        let fenceLanguageTag = textAfterFence[..<fenceLineEndIndex]
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard Self.drawingFenceLanguageTags.contains(fenceLanguageTag) else {
            replyKind = .plainSpeech
            return []
        }

        replyKind = .drawing
        spokenTextBeforeBlock = String(accumulatedReplyText[..<fenceRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let blockStartIndex = textAfterFence.index(after: fenceLineEndIndex)
        let textFromBlockStart = accumulatedReplyText[blockStartIndex...]

        let blockText: Substring
        let isBlockClosed: Bool
        if let closingFenceRange = textFromBlockStart.range(of: Self.fenceMarker) {
            blockText = textFromBlockStart[..<closingFenceRange.lowerBound]
            isBlockClosed = true
        } else {
            blockText = textFromBlockStart
            isBlockClosed = false
        }

        var blockLines = blockText.components(separatedBy: "\n")
        // The last piece has no newline yet, so it may still be growing.
        // It's complete once the block is closed or the reply is done.
        if !isBlockClosed && !isReplyComplete {
            blockLines.removeLast()
        }

        guard blockLines.count > handedOutBlockLineCount else { return [] }
        let newBlockLines = Array(blockLines[handedOutBlockLineCount...])
        handedOutBlockLineCount = blockLines.count
        return newBlockLines
    }

    /// The speakable part of plain text that streamed in so far: up to the
    /// first "`" (a fence may be starting) or "[" (a [POINT] or
    /// [NEED_SCREEN] tag may be starting), whichever comes first.
    static func speakablePrefixOfPlainReply(_ accumulatedReplyText: String) -> String {
        guard let firstHeldBackIndex = accumulatedReplyText.firstIndex(where: { $0 == "`" || $0 == "[" }) else {
            return accumulatedReplyText
        }
        return String(accumulatedReplyText[..<firstHeldBackIndex])
    }
}
