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
    /// A dashed box around a whole area (a panel, a section), with an
    /// optional name above it.
    case frame(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, label: String?)
    /// A smooth line through several spots, to outline an odd shape or
    /// follow a chart line.
    case trace(points: [CGPoint], label: String?)
    /// Longer handwriting in empty space, written letter by letter.
    case write(x: CGFloat, y: CGFloat, text: String)
    /// A small note card pinned at a spot (its top-left corner).
    case sticky(x: CGFloat, y: CGFloat, text: String)
    /// A check mark centered on a spot (right, done).
    case check(x: CGFloat, y: CGFloat)
    /// A cross centered on a spot (wrong, the mistake).
    case cross(x: CGFloat, y: CGFloat)
    /// Dims every screen except this box.
    case spotlight(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)
    /// Erases one mark drawn earlier with `id: "name"`.
    case eraseMark(markIdentifier: String)
    /// Changes the color of one mark drawn earlier with `id: "name"`.
    case recolorMark(markIdentifier: String, inkColor: ScreenDrawingInkColor)
    /// Erase everything drawn so far.
    case clearDrawing
    /// Page tour: scroll the page back to where screenshot N was taken,
    /// erase earlier marks, and draw the following marks on screenshot N.
    case scrollToPageScreen(screenNumber: Int)
    /// Walkthrough: rings a control (like ring) and then waits for the user
    /// to click it. After the click Clicky looks again and asks for the
    /// next step (see ClickAlongWalkthrough.swift).
    case clickTarget(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, label: String?)
    /// Walkthrough: a step the user does by hand (typing, dragging). Waits
    /// until they press Return or say "next" / "done".
    case waitForUser(hint: String?)
    /// Walkthrough: the task is finished. The words, if any, are spoken.
    case finishWalkthrough(spokenText: String?)
    /// Whiteboard: opens a white card on calm space (Clicky picks where),
    /// with an optional title. Marks after it use the board's own
    /// coordinates (`ScreenDrawingBoard.widthInUnits` x `heightInUnits`,
    /// top-left origin) until endBoard(), onScreen(n) or scrollTo(n). Works
    /// without a screenshot, for explaining an idea.
    case board(title: String?)
    /// Whiteboard: a rounded box with words in it, like a node in a
    /// diagram (x, y = its top-left corner, in board units).
    case boardNode(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, text: String)
    /// Whiteboard: marks after this go back on the screenshot.
    case endBoard

    var isMark: Bool {
        switch self {
        case .say, .onScreen, .clearDrawing, .eraseMark, .recolorMark, .scrollToPageScreen,
             .waitForUser, .finishWalkthrough, .endBoard:
            return false
        case .point, .ring, .highlight, .underline, .arrow, .label, .stepNumber,
             .frame, .trace, .write, .sticky, .check, .cross, .spotlight, .clickTarget,
             .board, .boardNode:
            return true
        }
    }
}

/// Pen colors the model can pick by name. Blue (the cursor's color) is the
/// default; red is for problems, green for what's right.
nonisolated enum ScreenDrawingInkColor: String, Equatable, Sendable, CaseIterable {
    case blue
    case red
    case green
    case orange
    case purple
    case yellow

    /// Accepts the plain color names models use, and a few near words.
    static func named(_ colorName: String) -> ScreenDrawingInkColor? {
        let normalizedColorName = colorName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exactColor = ScreenDrawingInkColor(rawValue: normalizedColorName) {
            return exactColor
        }
        switch normalizedColorName {
        case "accent", "default", "cursor":
            return .blue
        case "pink", "danger", "error":
            return .red
        case "success", "ok":
            return .green
        case "amber", "warning":
            return .orange
        case "violet":
            return .purple
        case "gold":
            return .yellow
        default:
            return nil
        }
    }
}

/// Extra named arguments any mark may carry, like
/// `ring(10, 20, 80, 24, "save", id: "save", color: "red", screen: 2)`.
nonisolated struct ScreenDrawingMarkOptions: Equatable, Sendable {
    /// A name the model gives a mark so it can erase or recolor it later.
    var markIdentifier: String?
    var inkColor: ScreenDrawingInkColor?
    /// Screen image number for just this mark (instead of onScreen(n)).
    var screenNumber: Int?

    /// Argument names that set options instead of being part of the call.
    static let optionArgumentNames: Set<String> = ["id", "name", "color", "colour", "screen"]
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
        case command(ScreenDrawingCommand, options: ScreenDrawingMarkOptions = ScreenDrawingMarkOptions())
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

        guard let namedArguments = splitArgumentsKeepingNames(callParts.argumentsText) else {
            return .ignored(reason: "unbalanced quotes: \(line.prefix(40))")
        }

        // Option arguments (id, color, screen) are pulled out; everything
        // else is read by position, as before.
        var markOptions = ScreenDrawingMarkOptions()
        var positionalArguments: [ScreenDrawingArgument] = []
        for namedArgument in namedArguments {
            guard let argumentName = namedArgument.name?.lowercased(),
                  ScreenDrawingMarkOptions.optionArgumentNames.contains(argumentName) else {
                positionalArguments.append(namedArgument.argument)
                continue
            }
            switch argumentName {
            case "id", "name":
                let markIdentifier = namedArgument.argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                markOptions.markIdentifier = markIdentifier.isEmpty ? nil : markIdentifier
            case "color", "colour":
                markOptions.inkColor = ScreenDrawingInkColor.named(namedArgument.argument.textValue)
            case "screen":
                if let screenNumber = namedArgument.argument.numberValue, screenNumber >= 1 {
                    markOptions.screenNumber = Int(screenNumber)
                }
            default:
                break
            }
        }

        guard let command = makeCommand(
            functionName: callParts.functionName,
            arguments: positionalArguments,
            markOptions: markOptions
        ) else {
            return .ignored(reason: "unsupported or malformed call: \(line.prefix(40))")
        }
        // Options only mean something on marks (onScreen and erase already
        // used theirs above).
        return .command(command, options: command.isMark ? markOptions : ScreenDrawingMarkOptions())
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
    /// with backslash escapes. Returns each argument with its name when it
    /// was written as `name: value` or `name = value`. Nil if a quote is
    /// never closed.
    static func splitArgumentsKeepingNames(_ argumentsText: String) -> [(name: String?, argument: ScreenDrawingArgument)]? {
        var namedArguments: [(name: String?, argument: ScreenDrawingArgument)] = []
        var currentArgumentText = ""
        var currentArgumentName: String?
        var currentArgumentWasQuoted = false
        var openQuoteCharacter: Character?
        var isEscapingNextCharacter = false

        func finishCurrentArgument() {
            let trimmedArgumentText = currentArgumentText.trimmingCharacters(in: .whitespaces)
            if currentArgumentWasQuoted {
                namedArguments.append((currentArgumentName, .text(currentArgumentText)))
            } else if !trimmedArgumentText.isEmpty {
                let nameAndValue = splitArgumentName(trimmedArgumentText)
                if let numberValue = Double(nameAndValue.valueText) {
                    namedArguments.append((nameAndValue.name, .number(numberValue)))
                } else {
                    namedArguments.append((nameAndValue.name, .text(nameAndValue.valueText)))
                }
            }
            currentArgumentText = ""
            currentArgumentName = nil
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
                // is the argument's name, not part of the value.
                // "_" stands in for the value, so a bare `id:` still splits
                // into a name.
                currentArgumentName = splitArgumentName(currentArgumentText.trimmingCharacters(in: .whitespaces) + "_").name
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
        return namedArguments
    }

    /// `screen: 2` or `screen=2` → ("screen", "2"). Only a leading
    /// identifier counts as a name, so text like "10:30" stays whole.
    private static func splitArgumentName(_ argumentText: String) -> (name: String?, valueText: String) {
        for separator in [":", "="] {
            if let separatorRange = argumentText.range(of: separator) {
                let possibleName = argumentText[..<separatorRange.lowerBound].trimmingCharacters(in: .whitespaces)
                if !possibleName.isEmpty, possibleName.allSatisfy({ $0.isLetter || $0 == "_" }) {
                    return (possibleName, argumentText[separatorRange.upperBound...].trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return (nil, argumentText)
    }

    /// True for lines that read like code rather than speech (so they are
    /// skipped, not spoken).
    private static func looksLikeCode(_ line: String) -> Bool {
        let codeCharacters: Set<Character> = ["(", ")", "{", "}", "=", ";", "[", "]", "`", "<", ">"]
        return line.contains(where: { codeCharacters.contains($0) })
    }

    // MARK: - Commands

    private static func makeCommand(
        functionName: String,
        arguments: [ScreenDrawingArgument],
        markOptions: ScreenDrawingMarkOptions
    ) -> ScreenDrawingCommand? {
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
            if let screenNumber = number(at: 0), screenNumber >= 1 {
                return .onScreen(screenNumber: Int(screenNumber))
            }
            // Written as onScreen(screen: 2).
            guard let screenNumberFromOption = markOptions.screenNumber else { return nil }
            return .onScreen(screenNumber: screenNumberFromOption)

        case "scrollto", "scroll", "scrolltoscreen", "gotoscreen":
            if let screenNumber = number(at: 0), screenNumber >= 1 {
                return .scrollToPageScreen(screenNumber: Int(screenNumber))
            }
            guard let screenNumberFromOption = markOptions.screenNumber else { return nil }
            return .scrollToPageScreen(screenNumber: screenNumberFromOption)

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

        case "frame", "box", "outline":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .frame(x: x, y: y, width: width, height: height, label: label(from: 4))

        case "trace", "path", "line":
            // x1, y1, x2, y2, ... then an optional label. An odd number of
            // coordinates drops the last one.
            var tracePoints: [CGPoint] = []
            var coordinateIndex = 0
            while let traceX = number(at: coordinateIndex), let traceY = number(at: coordinateIndex + 1) {
                tracePoints.append(CGPoint(x: traceX, y: traceY))
                coordinateIndex += 2
            }
            guard tracePoints.count >= 2 else { return nil }
            return .trace(points: tracePoints, label: label(from: coordinateIndex))

        case "write", "handwrite":
            guard let x = number(at: 0), let y = number(at: 1),
                  let writtenText = label(from: 2) else { return nil }
            return .write(x: x, y: y, text: writtenText)

        case "sticky", "stickynote", "card":
            guard let x = number(at: 0), let y = number(at: 1),
                  let noteText = label(from: 2) else { return nil }
            return .sticky(x: x, y: y, text: noteText)

        case "check", "tick", "checkmark":
            guard let x = number(at: 0), let y = number(at: 1) else { return nil }
            return .check(x: x, y: y)

        case "cross", "x", "wrong":
            guard let x = number(at: 0), let y = number(at: 1) else { return nil }
            return .cross(x: x, y: y)

        case "spotlight", "focus":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .spotlight(x: x, y: y, width: width, height: height)

        case "color", "recolor", "colour":
            // color("save", "red")
            let textArguments = arguments.map(\.textValue).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard textArguments.count >= 2,
                  !textArguments[0].isEmpty,
                  let inkColor = ScreenDrawingInkColor.named(textArguments[1]) else { return nil }
            return .recolorMark(markIdentifier: textArguments[0], inkColor: inkColor)

        case "erase", "remove", "undraw":
            // erase("save") erases one mark; erase() erases everything.
            if let markIdentifier = arguments.first?.textValue.trimmingCharacters(in: .whitespacesAndNewlines),
               !markIdentifier.isEmpty {
                return .eraseMark(markIdentifier: markIdentifier)
            }
            if let markIdentifierFromOption = markOptions.markIdentifier {
                return .eraseMark(markIdentifier: markIdentifierFromOption)
            }
            return .clearDrawing

        case "clear", "startover", "clearall":
            return .clearDrawing

        case "target", "clicktarget", "waitforclick", "clickhere":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .clickTarget(x: x, y: y, width: width, height: height, label: label(from: 4))

        case "waitforuser", "waitforme", "wait":
            return .waitForUser(hint: label(from: 0))

        case "done", "finish", "finished", "complete", "enddone":
            return .finishWalkthrough(spokenText: label(from: 0))

        case "board", "whiteboard", "paper", "diagram":
            return .board(title: label(from: 0))

        case "node", "bubble":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0,
                  let nodeText = label(from: 4) else { return nil }
            return .boardNode(x: x, y: y, width: width, height: height, text: nodeText)

        case "endboard", "closeboard", "endpaper", "enddiagram":
            return .endBoard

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
