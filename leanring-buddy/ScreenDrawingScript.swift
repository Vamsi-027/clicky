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
    /// An enlarged picture of a small box of the screen (a tiny icon, fine
    /// print) in a lens card beside it, joined to it by a line.
    case zoom(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, label: String?)
    /// A numbered badge on a box of the screen; its words go in a legend
    /// card on calm space. Numbers count up through the reply.
    case callout(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, text: String)
    /// Erases one mark drawn earlier with `id: "name"`.
    case eraseMark(markIdentifier: String)
    /// Changes the color of one mark drawn earlier with `id: "name"`.
    /// `customColor` is set for any color beyond the six inks ("#0FA3A3",
    /// "teal"); `inkColor` is then the closest default.
    case recolorMark(markIdentifier: String, inkColor: ScreenDrawingInkColor, customColor: ScreenDrawingRGBColor? = nil)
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
    /// `columnCount` x `rowCount` is the grid that named boxes
    /// (`boardBox`) are laid out on; Clicky picks a grid when left out.
    /// `pageCount` is how many pages the lesson will have, for the "1 of 3"
    /// note in the corner.
    case board(title: String?, columnCount: Int? = nil, rowCount: Int? = nil, pageCount: Int? = nil)
    /// Whiteboard: the next page of a lesson. The current board's marks
    /// fade and a fresh card with this title takes its place, in the same
    /// spot. Opens a board when none is open.
    case boardPage(title: String?, columnCount: Int?, rowCount: Int?)
    /// Whiteboard: a numbered list of steps, written one after another.
    case boardSteps(items: [String], column: Int?, row: Int?)
    /// Whiteboard: ticks off step `stepNumber` (from 1) of the step list.
    case boardTick(stepNumber: Int)
    /// Whiteboard: a last page titled "recap" listing the key points, each
    /// with a check.
    case boardRecap(items: [String])
    /// Whiteboard: a rounded box with words in it, like a node in a
    /// diagram (x, y = its top-left corner, in board units).
    case boardNode(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, text: String)
    /// Whiteboard: a named box Clicky lays out itself, in the board's grid
    /// cell (`column`, `row`, from 1) or the next free cell. Links, flows
    /// and focus refer to it by `name`.
    /// `style` is the box's shape word (cloud, database, person…, see
    /// `ScreenDrawingBoardBoxStyle.named`) and `iconWord` a small icon
    /// drawn beside the words (see `ScreenDrawingBoardIcons`).
    /// `look` "dim" draws its picture faded (a dark photo, a closed lens)
    /// until a change(...) brightens it.
    case boardBox(name: String, text: String, column: Int?, row: Int?, style: String? = nil, iconWord: String? = nil, look: String? = nil)
    /// Whiteboard: a dashed area around named boxes that belong together
    /// ("your Mac", "the internet"), with its name in the corner.
    case boardGroup(label: String?, memberNames: [String])
    /// Whiteboard: an arrow from one named box to another.
    case boardLink(fromName: String, toName: String, label: String?)
    /// Whiteboard: a dot travels along the link between two named boxes
    /// (drawing the link first if there is none), and the box it reaches
    /// lights up as it arrives.
    case boardFlow(fromName: String, toName: String, label: String?)
    /// Whiteboard: a named box lights up for a moment (what is being
    /// talked about now).
    case boardFocus(name: String)
    /// Whiteboard: short handwritten words beside a named box (under it,
    /// or above it when the box sits at the bottom of the board), so the
    /// model can annotate a picture without knowing where it was laid out.
    case boardNote(name: String, text: String)
    /// Whiteboard: Clicky's cursor flies to a named box and points at it,
    /// with `label` in its bubble.
    case boardPoint(name: String, label: String?)
    /// Whiteboard: a hand-drawn loop around a named box.
    case boardRing(name: String, label: String?)
    /// Whiteboard: a named box changes in place while Clicky talks (the
    /// lens goes from "f/11" to "f/2", the photo brightens): new words, a
    /// new picture, or a new look; what is left out stays.
    case boardChange(name: String, text: String?, iconWord: String?, look: String?)
    /// Whiteboard: an arrow from a named box to the real thing on screen
    /// (screenshot pixels, like ring), which is ringed. Ties the idea to
    /// the user's own app.
    case boardTie(name: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, label: String?)
    /// Whiteboard: a bar, line or pie chart of labeled numbers, drawn piece
    /// by piece, in a grid cell or across the whole board. Opens a board
    /// (titled `title`) when none is open.
    case boardChart(kind: ScreenDrawingChartKind, title: String?, items: [ScreenDrawingChartItem], unit: String?, column: Int?, row: Int?)
    /// Whiteboard: a table written row by row; the first row is the header.
    case boardTable(rows: [[String]], column: Int?, row: Int?)
    /// Whiteboard: a formula set neatly ("a^2 + b^2 = c^2"), centered on
    /// `x`, `y` (board units) or its cell, else the board's middle.
    case boardFormula(text: String, x: CGFloat?, y: CGFloat?, column: Int?, row: Int?)
    /// Whiteboard: marks after this go back on the screenshot.
    case endBoard
    /// Whiteboard: the question being answered, in a pill above the card.
    case boardQuestion(text: String)
    /// Whiteboard: the camera pushes into the named box (zoom("lens")).
    case boardCameraPush(name: String)
    /// Whiteboard: the camera pulls back to the whole board.
    case boardCameraPullBack
    /// A picture the model draws itself: picture("heron") starts it,
    /// layer("#hex", "M… path", width) adds a filled shape (or a line when
    /// a width is given), endPicture() finishes it. Read and checked,
    /// never run (`ScreenDrawingDrawnPictureRules`).
    case pictureStart(name: String)
    case pictureLayer(colorText: String, pathData: String, strokeWidth: Double?)
    case pictureEnd

    /// Free drawing (ScreenDrawingFreeShapes.swift): any outline (triangle,
    /// polygon, star, arc, smooth curve, Bézier, SVG path…) in screenshot
    /// pixels or board units, with its fill, line width and dashes.
    /// `kindName` ("triangle", "star") is for the history.
    case freeShape(kindName: String, elements: [ScreenDrawingPathElement], style: ScreenDrawingShapeStyle, label: String?)
    /// Words at x, y (their top-left, or top center/right with align:) in
    /// any font and size.
    case styledText(x: CGFloat, y: CGFloat, text: String, style: ScreenDrawingTextStyle)
    /// Storyboard beats: as the next line starts, the notes, points and
    /// rings of earlier beats on the board dim to 40%, so the new beat's
    /// marks stand out (one lit thing at a time).
    case dimEarlierNotes
    /// A moment to think (a storyboard's predict beat): the next spoken
    /// line waits this many extra seconds, 1 to 6.
    case thinkingPause(seconds: Double)

    var isMark: Bool {
        switch self {
        case .say, .onScreen, .clearDrawing, .eraseMark, .recolorMark, .scrollToPageScreen, .dimEarlierNotes, .thinkingPause,
             .waitForUser, .finishWalkthrough, .endBoard, .boardQuestion, .boardCameraPush, .boardCameraPullBack,
             .pictureStart, .pictureLayer, .pictureEnd:
            return false
        case .point, .ring, .highlight, .underline, .arrow, .label, .stepNumber,
             .frame, .trace, .write, .sticky, .check, .cross, .spotlight, .zoom, .callout, .clickTarget,
             .board, .boardNode, .boardBox, .boardGroup, .boardLink, .boardFlow, .boardFocus, .boardChange, .boardTie,
             .boardNote, .boardPoint, .boardRing,
             .boardChart, .boardTable, .boardFormula, .boardPage, .boardSteps, .boardTick, .boardRecap,
             .freeShape, .styledText:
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
    /// Any other color (`color: "#0FA3A3"`, `color: "teal"`), used in
    /// place of the ink.
    var customColor: ScreenDrawingRGBColor?
    /// Screen image number for just this mark (instead of onScreen(n)).
    var screenNumber: Int?

    /// Argument names that set options instead of being part of the call.
    static let optionArgumentNames: Set<String> = ["id", "name", "color", "colour", "screen"]
    /// Whiteboard grid arguments (`board("…", cols: 3, rows: 2)`,
    /// `node("dns", "DNS", col: 2, row: 1)`), read by name.
    static let boardGridArgumentNames: Set<String> = ["cols", "columns", "rows", "col", "column", "row", "pages"]
    /// Whiteboard box words read by name (`node("db", "Orders", shape:
    /// "database", icon: "lock")`).
    static let boardTextArgumentNames: Set<String> = ["shape", "kind", "style", "icon", "unit", "units", "look", "tone"]
    /// Free drawing options, read by name with "_" and "-" dropped
    /// (`fill: "#FFD166"`, `thickness: 6`, `dash: "dotted"`, `font: "serif"`,
    /// `size: 40`, `rotate: 30`…).
    static let freeDrawingArgumentNames: Set<String> = [
        "fill", "stroke", "outline", "thickness", "linewidth", "strokewidth", "lineweight", "pen",
        "dash", "dashed", "dashes", "opacity", "alpha", "rotate", "rotation", "turn",
        "font", "fontname", "family", "typeface", "size", "fontsize", "textsize", "bold", "italic", "weight",
        "background", "bg", "backgroundcolor", "align", "alignment",
        "corner", "corners", "rounded", "radius", "r", "sides", "points", "tips", "inner", "closed", "close",
    ]

    /// "line_width" and "line-width" read as "linewidth".
    static func normalizedFreeDrawingArgumentName(_ argumentName: String) -> String {
        argumentName.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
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
        var boardGridNumbers: [String: Int] = [:]
        var boardTextOptions: [String: String] = [:]
        var freeDrawingOptions: [String: ScreenDrawingArgument] = [:]
        for namedArgument in namedArguments {
            if let argumentName = namedArgument.name,
               ScreenDrawingMarkOptions.freeDrawingArgumentNames.contains(
                   ScreenDrawingMarkOptions.normalizedFreeDrawingArgumentName(argumentName)
               ) {
                freeDrawingOptions[ScreenDrawingMarkOptions.normalizedFreeDrawingArgumentName(argumentName)] = namedArgument.argument
                continue
            }
            if let argumentName = namedArgument.name?.lowercased(),
               ScreenDrawingMarkOptions.boardTextArgumentNames.contains(argumentName) {
                let optionText = namedArgument.argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !optionText.isEmpty {
                    // "shape", "kind" and "style" all mean the box's shape.
                    // A chart's unit ("%", "$", "GB") is read the same way.
                    switch argumentName {
                    case "icon": boardTextOptions["icon"] = optionText
                    case "unit", "units": boardTextOptions["unit"] = optionText
                    case "look", "tone": boardTextOptions["look"] = optionText
                    default: boardTextOptions["shape"] = optionText
                    }
                }
                continue
            }
            if let argumentName = namedArgument.name?.lowercased(),
               ScreenDrawingMarkOptions.boardGridArgumentNames.contains(argumentName) {
                if let gridNumber = namedArgument.argument.numberValue, gridNumber >= 1, gridNumber < 100 {
                    // "column"/"col" and "columns"/"cols" read the same way.
                    switch argumentName {
                    case "cols", "columns": boardGridNumbers["columns"] = Int(gridNumber)
                    case "rows": boardGridNumbers["rows"] = Int(gridNumber)
                    case "pages": boardGridNumbers["pages"] = Int(gridNumber)
                    case "col", "column": boardGridNumbers["column"] = Int(gridNumber)
                    default: boardGridNumbers["row"] = Int(gridNumber)
                    }
                }
                continue
            }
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
                // The six inks by their own names keep their tuned look;
                // any other name or hex code is used as written.
                let colorText = namedArgument.argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let exactInkColor = ScreenDrawingInkColor(rawValue: colorText.lowercased()) {
                    markOptions.inkColor = exactInkColor
                } else if let customColor = ScreenDrawingRGBColor.parse(colorText) {
                    markOptions.customColor = customColor
                } else {
                    markOptions.inkColor = ScreenDrawingInkColor.named(colorText)
                }
            case "screen":
                if let screenNumber = namedArgument.argument.numberValue, screenNumber >= 1 {
                    markOptions.screenNumber = Int(screenNumber)
                }
            default:
                break
            }
        }

        // stroke: "#hex" is the line's color when color: wasn't given.
        if markOptions.inkColor == nil, markOptions.customColor == nil,
           let strokeColorText = freeDrawingOptions["stroke"]?.textValue,
           let strokeColor = ScreenDrawingRGBColor.parse(strokeColorText) {
            if let exactInkColor = ScreenDrawingInkColor(rawValue: strokeColorText.lowercased().trimmingCharacters(in: .whitespaces)) {
                markOptions.inkColor = exactInkColor
            } else {
                markOptions.customColor = strokeColor
            }
        }

        guard let command = makeCommand(
            functionName: callParts.functionName,
            arguments: positionalArguments,
            markOptions: markOptions,
            boardGridNumbers: boardGridNumbers,
            boardTextOptions: boardTextOptions,
            freeDrawingOptions: freeDrawingOptions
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
        markOptions: ScreenDrawingMarkOptions,
        boardGridNumbers: [String: Int] = [:],
        boardTextOptions: [String: String] = [:],
        freeDrawingOptions: [String: ScreenDrawingArgument] = [:]
    ) -> ScreenDrawingCommand? {
        let numbers = arguments.map(\.numberValue)

        /// True when the call starts with a name rather than a number, like
        /// connect("browser", "dns") instead of connect(10, 20, 80, 40):
        /// the whiteboard's named-box form of the same word.
        let startsWithName = !arguments.isEmpty && numbers[0] == nil

        /// The text of the first `count` arguments, when they are all
        /// non-empty words (box names).
        func names(count nameCount: Int) -> [String]? {
            guard arguments.count >= nameCount else { return nil }
            let leadingNames = arguments.prefix(nameCount).map { $0.textValue.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard leadingNames.allSatisfy({ !$0.isEmpty }) else { return nil }
            return leadingNames
        }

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

        /// node("dns", "DNS server", col: 2, row: 1): a name, the words in
        /// the box (the name itself when left out), and an optional cell.
        /// node(name: "dns", "DNS server") works too.
        func namedBoardBox() -> ScreenDrawingCommand? {
            let textArguments = arguments
                .map { $0.textValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let boxName: String
            let boxText: String
            if let nameFromOption = markOptions.markIdentifier, textArguments.count <= 1 {
                boxName = nameFromOption
                boxText = textArguments.first ?? nameFromOption
            } else {
                guard let firstText = textArguments.first else { return nil }
                boxName = firstText
                boxText = textArguments.count >= 2 ? textArguments[1] : firstText
            }
            return .boardBox(
                name: boxName,
                text: boxText,
                column: boardGridNumbers["column"],
                row: boardGridNumbers["row"],
                style: boardTextOptions["shape"],
                iconWord: boardTextOptions["icon"],
                look: boardTextOptions["look"]
            )
        }

        if let freeDrawingCommand = makeFreeDrawingCommand(
            functionName: functionName.lowercased(),
            arguments: arguments,
            freeDrawingOptions: freeDrawingOptions
        ) {
            return freeDrawingCommand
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

        case "point" where startsWithName, "pointat" where startsWithName:
            // point("lens", "the opening"): at a box on the whiteboard.
            guard let boxNames = names(count: 1) else { return nil }
            return .boardPoint(name: boxNames[0], label: label(from: 1))

        case "ring" where startsWithName, "circle" where startsWithName:
            guard let boxNames = names(count: 1) else { return nil }
            return .boardRing(name: boxNames[0], label: label(from: 1))

        case "note" where startsWithName, "label" where startsWithName,
             "write" where startsWithName, "handwrite" where startsWithName, "jot" where startsWithName:
            // note("lens", "the opening"): words beside a box.
            guard let boxNames = names(count: 1), let noteText = label(from: 1) else { return nil }
            return .boardNote(name: boxNames[0], text: noteText)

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

        case "zoom" where startsWithName, "zoomin" where startsWithName, "closeup" where startsWithName,
             "push", "pushin", "zoomto", "camera":
            // On a board, zoom("lens") is a camera push into that box.
            guard let boxNames = names(count: 1) else { return nil }
            return .boardCameraPush(name: boxNames[0])

        case "zoomout", "pullback", "wideshot", "zoomback", "unzoom":
            return .boardCameraPullBack

        case "ask", "question", "asks":
            let questionText = arguments
                .map(\.textValue)
                .joined(separator: ", ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !questionText.isEmpty else { return nil }
            return .boardQuestion(text: questionText)

        case "picture", "drawpicture", "illustration":
            guard let pictureNames = names(count: 1) else { return nil }
            return .pictureStart(name: pictureNames[0])

        case "layer", "fillpath", "pictureshape":
            // layer("#4a6fa5", "M10 10 L90 10 L50 80 Z") or with a line
            // width as a third argument for a stroke.
            let textArguments = arguments.compactMap { argument -> String? in
                if case .text(let textValue) = argument { return textValue }
                return nil
            }
            guard textArguments.count >= 2 else { return nil }
            let strokeWidth = arguments.compactMap(\.numberValue).first
            return .pictureLayer(colorText: textArguments[0], pathData: textArguments[1], strokeWidth: strokeWidth)

        case "endpicture", "endillustration", "closepicture":
            return .pictureEnd

        case "zoom", "zoomin", "magnify", "magnifier", "closeup", "lens":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .zoom(x: x, y: y, width: width, height: height, label: label(from: 4))

        case "callout", "annotate", "numbered":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0,
                  let calloutText = label(from: 4) else { return nil }
            return .callout(x: x, y: y, width: width, height: height, text: calloutText)

        case "underline":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), width > 0 else { return nil }
            return .underline(x: x, y: y, width: width)

        case "bars", "bar", "barchart", "columns", "trend", "linechart", "plot", "graph", "pie", "piechart", "donut":
            let chartKind: ScreenDrawingChartKind
            switch functionName.lowercased() {
            case "trend", "linechart", "plot", "graph": chartKind = .line
            case "pie", "piechart", "donut": chartKind = .pie
            default: chartKind = .bar
            }
            let titleAndItems = ScreenDrawingChartArguments.titleAndItems(from: arguments)
            guard !titleAndItems.items.isEmpty else { return nil }
            return .boardChart(
                kind: chartKind,
                title: titleAndItems.title,
                items: titleAndItems.items,
                unit: boardTextOptions["unit"],
                column: boardGridNumbers["column"],
                row: boardGridNumbers["row"]
            )

        case "table", "compare", "versus":
            let tableRows = ScreenDrawingChartArguments.tableRows(from: arguments)
            guard !tableRows.isEmpty else { return nil }
            return .boardTable(rows: tableRows, column: boardGridNumbers["column"], row: boardGridNumbers["row"])

        case "formula", "math", "equation":
            // formula("E = mc^2") or formula(300, 120, "E = mc^2").
            let formulaX = number(at: 0)
            let formulaY = formulaX == nil ? nil : number(at: 1)
            let formulaTextIndex = formulaY == nil ? 0 : 2
            guard formulaTextIndex < arguments.count else { return nil }
            let formulaText = arguments[formulaTextIndex...]
                .map(\.textValue)
                .joined(separator: ", ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formulaText.isEmpty else { return nil }
            return .boardFormula(
                text: formulaText,
                x: formulaY == nil ? nil : formulaX,
                y: formulaY,
                column: boardGridNumbers["column"],
                row: boardGridNumbers["row"]
            )

        case "group", "cluster", "area":
            // group("your Mac", "browser", "dns"): the area's name, then
            // the boxes in it.
            let groupWords = arguments
                .map { $0.textValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard groupWords.count >= 2 else { return nil }
            return .boardGroup(label: groupWords[0], memberNames: Array(groupWords.dropFirst()))

        case "link", "join", "edge":
            guard let boxNames = names(count: 2) else { return nil }
            return .boardLink(fromName: boxNames[0], toName: boxNames[1], label: label(from: 2))

        case "flow", "send", "travel":
            guard let boxNames = names(count: 2) else { return nil }
            return .boardFlow(fromName: boxNames[0], toName: boxNames[1], label: label(from: 2))

        case "light", "glow", "active", "lightup":
            guard let boxNames = names(count: 1) else { return nil }
            return .boardFocus(name: boxNames[0])

        case "change", "become", "morph", "turninto", "swap":
            // change("lens", "f/2"), change("photo", look: "bright"),
            // change("lens", icon: "sun"): at least one thing must change.
            guard let boxNames = names(count: 1) else { return nil }
            let newText = label(from: 1)
            let newIconWord = boardTextOptions["icon"]
            let newLook = boardTextOptions["look"]
            guard newText != nil || newIconWord != nil || newLook != nil else { return nil }
            return .boardChange(name: boxNames[0], text: newText, iconWord: newIconWord, look: newLook)

        case "tie", "pointout", "showonscreen", "tieto":
            guard let boxNames = names(count: 1),
                  let x = number(at: 1), let y = number(at: 2),
                  let width = number(at: 3), let height = number(at: 4),
                  width > 0, height > 0 else { return nil }
            return .boardTie(name: boxNames[0], x: x, y: y, width: width, height: height, label: label(from: 5))

        case "connect" where startsWithName:
            guard let boxNames = names(count: 2) else { return nil }
            return .boardLink(fromName: boxNames[0], toName: boxNames[1], label: label(from: 2))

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

        case "box" where startsWithName:
            return namedBoardBox()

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

        case "focus" where startsWithName:
            guard let boxNames = names(count: 1) else { return nil }
            return .boardFocus(name: boxNames[0])

        case "spotlight", "focus":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3),
                  width > 0, height > 0 else { return nil }
            return .spotlight(x: x, y: y, width: width, height: height)

        case "color", "recolor", "colour":
            // color("save", "red")
            let textArguments = arguments.map(\.textValue).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard textArguments.count >= 2, !textArguments[0].isEmpty else { return nil }
            if let exactInkColor = ScreenDrawingInkColor(rawValue: textArguments[1].lowercased()) {
                return .recolorMark(markIdentifier: textArguments[0], inkColor: exactInkColor)
            }
            if let customColor = ScreenDrawingRGBColor.parse(textArguments[1]) {
                return .recolorMark(markIdentifier: textArguments[0], inkColor: .blue, customColor: customColor)
            }
            guard let inkColor = ScreenDrawingInkColor.named(textArguments[1]) else { return nil }
            return .recolorMark(markIdentifier: textArguments[0], inkColor: inkColor)

        case "dimearliernotes", "dimearlier", "dimnotes", "settle":
            return .dimEarlierNotes

        case "pause", "thinkpause", "thinkingpause", "think":
            // pause(3): a few seconds to think before the next line.
            let pauseSeconds = arguments.first?.numberValue ?? 3
            return .thinkingPause(seconds: min(6, max(1, pauseSeconds)))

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
            return .board(
                title: label(from: 0),
                columnCount: boardGridNumbers["columns"],
                rowCount: boardGridNumbers["rows"],
                pageCount: boardGridNumbers["pages"]
            )

        case "page", "nextpage", "newpage", "slide":
            return .boardPage(title: label(from: 0), columnCount: boardGridNumbers["columns"], rowCount: boardGridNumbers["rows"])

        case "steps", "checklist", "todo", "plan":
            let stepTexts = ScreenDrawingLessonLayout.stepTexts(from: arguments)
            guard !stepTexts.isEmpty else { return nil }
            return .boardSteps(items: stepTexts, column: boardGridNumbers["column"], row: boardGridNumbers["row"])

        case "tick", "checkoff", "stepdone", "tickoff":
            guard let stepNumber = number(at: 0), stepNumber >= 1, stepNumber < 100 else { return nil }
            return .boardTick(stepNumber: Int(stepNumber))

        case "recap", "summary", "takeaways":
            let recapTexts = ScreenDrawingLessonLayout.stepTexts(from: arguments)
            guard !recapTexts.isEmpty else { return nil }
            return .boardRecap(items: recapTexts)

        case "node", "bubble":
            if startsWithName {
                return namedBoardBox()
            }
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
