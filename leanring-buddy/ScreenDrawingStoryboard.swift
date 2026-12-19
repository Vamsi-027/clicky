//
//  ScreenDrawingStoryboard.swift
//  leanring-buddy
//
//  Storyboard explainers. Instead of placing every box, link and mark
//  itself, the model can write a short storyboard:
//
//      story("why a wider aperture makes a brighter photo",
//            template: "cause", things: "sun, lens = f/11, photo (dim)")
//      beat("light from the sun has to pass through the lens", show: "sun, lens", note: "lens: the opening")
//      beat("open it to f/2 and thirty times more light gets in", zoom: "lens", change: "lens: f/2")
//      beat("so the same photo comes out bright", change: "photo (bright)", ring: "photo")
//
//  The compiler here turns those lines, on device, into the board lines
//  the conductor already plays (board, node, link, flow, change, note,
//  point, ring, focus, zoom). The template decides where each thing sits
//  (named slots on the board grid) and which things are linked, so the
//  model never writes coordinates or cells, and every beat is checked for
//  something to see. Code2Video's planner + anchor grid idea, applied to
//  Clicky's own whiteboard.
//
//  Lines are parsed, never run. Anything that isn't story(...),
//  beat(...) or endStory() passes through untouched, so a storyboard can
//  mix with ordinary drawing lines.
//

import Foundation

// MARK: - Templates

/// The shape of an explanation. Each one owns a layout of slots on the
/// board grid and the links it draws by itself.
nonisolated enum ScreenDrawingStoryTemplate: String, Equatable, Sendable, CaseIterable {
    /// A causes B causes C, left to right ("why does a wider aperture
    /// make a brighter photo").
    case causeAndEffect = "cause"
    /// Steps in order, left to right, wrapping to a second row past five
    /// ("how a website loads").
    case process
    /// Steps that come back to the start, clockwise ("the water cycle").
    case cycle
    /// One whole thing in the middle with its parts around it ("parts of
    /// a cell").
    case partsOfAThing = "parts"
    /// Things side by side, no links ("ssd vs hard drive", before/after).
    case comparison = "compare"

    /// The most things one storyboard places. More than this crowds a
    /// board (the annotation study found people use three to five marks).
    static let maximumThingCount = 6

    /// Reads the template name the model wrote, loosely. Unknown names are
    /// cause and effect, the most common explainer.
    static func named(_ templateName: String?) -> ScreenDrawingStoryTemplate {
        let normalizedName = (templateName ?? "")
            .lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch normalizedName {
        case "process", "pipeline", "steps", "flow", "sequence", "timeline", "how it works", "journey":
            return .process
        case "cycle", "loop", "circle", "round trip":
            return .cycle
        case "parts", "parts of a thing", "anatomy", "inside", "structure", "whole and parts", "zoom into", "zoom into scale":
            return .partsOfAThing
        case "compare", "comparison", "versus", "vs", "before after", "before and after", "difference", "contrast":
            return .comparison
        default:
            return .causeAndEffect
        }
    }

    /// Columns and rows of the board grid for this many things.
    func gridSize(forThingCount thingCount: Int) -> (columnCount: Int, rowCount: Int) {
        let clampedThingCount = max(1, min(thingCount, Self.maximumThingCount))
        switch self {
        case .causeAndEffect, .process:
            // One row reads best; six things wrap into two rows of three.
            return clampedThingCount <= 5 ? (clampedThingCount, 1) : (3, 2)
        case .cycle:
            if clampedThingCount <= 2 { return (2, 1) }
            return clampedThingCount <= 4 ? (2, 2) : (3, 2)
        case .partsOfAThing:
            if clampedThingCount <= 3 { return (3, 1) }
            return (3, 2)
        case .comparison:
            return clampedThingCount <= 3 ? (clampedThingCount, 1) : (3, 2)
        }
    }

    /// The grid cell (columns and rows from 1) of the thing at this place
    /// in the story's list of things.
    func slot(forThingIndex thingIndex: Int, thingCount: Int) -> (column: Int, row: Int) {
        let clampedThingCount = max(1, min(thingCount, Self.maximumThingCount))
        let gridSize = gridSize(forThingCount: clampedThingCount)
        switch self {
        case .cycle where clampedThingCount >= 3:
            // Clockwise round the grid, so the last step sits next to the
            // first and the closing link is short.
            let clockwiseSlotsForTwoByTwo: [(Int, Int)] = [(1, 1), (2, 1), (2, 2), (1, 2)]
            let clockwiseSlotsForThreeByTwo: [(Int, Int)] = [(1, 1), (2, 1), (3, 1), (3, 2), (2, 2), (1, 2)]
            let clockwiseSlots = gridSize.columnCount == 2 ? clockwiseSlotsForTwoByTwo : clockwiseSlotsForThreeByTwo
            let slot = clockwiseSlots[min(thingIndex, clockwiseSlots.count - 1)]
            return (slot.0, slot.1)
        case .partsOfAThing:
            // The whole sits in the middle of the top row; its parts fill
            // the cells around it.
            if clampedThingCount <= 3 {
                let slotsForOneRow: [(Int, Int)] = [(2, 1), (1, 1), (3, 1)]
                let slot = slotsForOneRow[min(thingIndex, slotsForOneRow.count - 1)]
                return (slot.0, slot.1)
            }
            let slotsForTwoRows: [(Int, Int)] = [(2, 1), (1, 1), (3, 1), (1, 2), (3, 2), (2, 2)]
            let slot = slotsForTwoRows[min(thingIndex, slotsForTwoRows.count - 1)]
            return (slot.0, slot.1)
        default:
            // Reading order: left to right, then the next row.
            let readingOrderIndex = min(thingIndex, gridSize.columnCount * gridSize.rowCount - 1)
            return (readingOrderIndex % gridSize.columnCount + 1, readingOrderIndex / gridSize.columnCount + 1)
        }
    }

    /// The links the template draws by itself, as pairs of places in the
    /// list of things. Each is drawn once both of its things are shown.
    func automaticLinks(forThingCount thingCount: Int) -> [(fromIndex: Int, toIndex: Int)] {
        let clampedThingCount = max(1, min(thingCount, Self.maximumThingCount))
        guard clampedThingCount >= 2 else { return [] }
        switch self {
        case .causeAndEffect, .process:
            return (0..<(clampedThingCount - 1)).map { ($0, $0 + 1) }
        case .cycle:
            let chainLinks = (0..<(clampedThingCount - 1)).map { (fromIndex: $0, toIndex: $0 + 1) }
            return clampedThingCount >= 3 ? chainLinks + [(clampedThingCount - 1, 0)] : chainLinks
        case .partsOfAThing:
            return (1..<clampedThingCount).map { (0, $0) }
        case .comparison:
            return []
        }
    }
}

// MARK: - Things

/// One thing in a storyboard's cast: the sun, the lens, the photo.
nonisolated struct ScreenDrawingStoryThing: Equatable, Sendable {
    /// The short name beats use to refer to it ("lens").
    let name: String
    /// The words written under its picture ("f/11"); the name when none.
    let words: String
    /// The picture word for the library ("lens"). Clicky finds a hand-made
    /// or library picture for it, or draws one on the side.
    let iconWord: String
    /// How the picture starts ("dim"), if given.
    let look: String?

    /// Reads one entry of story(..., things: "sun, lens [aperture] = f/11, photo (dim)"):
    /// `name`, `name = words`, an optional `[picture word]` when the
    /// picture isn't the name itself, and an optional `(look)` at the end.
    static func parse(_ entryText: String) -> ScreenDrawingStoryThing? {
        var remainingText = entryText.trimmingCharacters(in: .whitespacesAndNewlines)
        var iconWord: String?
        if let openBracketIndex = remainingText.firstIndex(of: "["),
           let closeBracketIndex = remainingText[openBracketIndex...].firstIndex(of: "]") {
            let bracketWord = remainingText[remainingText.index(after: openBracketIndex)..<closeBracketIndex]
                .trimmingCharacters(in: .whitespaces)
            iconWord = bracketWord.isEmpty ? nil : bracketWord
            remainingText.removeSubrange(openBracketIndex...closeBracketIndex)
            remainingText = remainingText.trimmingCharacters(in: .whitespaces)
        }
        let look = ScreenDrawingStoryboardText.trailingParenthesisWord(of: &remainingText)
        var words: String?
        if let equalsRange = remainingText.range(of: "=") {
            words = remainingText[equalsRange.upperBound...].trimmingCharacters(in: .whitespaces)
            remainingText = remainingText[..<equalsRange.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        let name = remainingText.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        guard !name.isEmpty else { return nil }
        let wordsToWrite = (words?.isEmpty == false ? words! : name)
        return ScreenDrawingStoryThing(
            name: name,
            words: ScreenDrawingStoryboardText.limitedToWordCount(wordsToWrite, maximumWordCount: 4),
            iconWord: iconWord ?? name,
            look: look
        )
    }
}

// MARK: - Text Helpers

/// Small text rules shared by the storyboard parts.
nonisolated enum ScreenDrawingStoryboardText {

    /// Names match loosely: case, spaces, dashes and a leading "the".
    static func normalizedName(_ name: String) -> String {
        var normalized = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("the ") {
            normalized = String(normalized.dropFirst(4))
        }
        return normalized
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// "photo (bright)" → removes and returns "bright", leaving "photo".
    static func trailingParenthesisWord(of text: inout String) -> String? {
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        guard trimmedText.hasSuffix(")"),
              let openParenthesisIndex = trimmedText.lastIndex(of: "(") else {
            return nil
        }
        let insideText = trimmedText[trimmedText.index(after: openParenthesisIndex)..<trimmedText.index(before: trimmedText.endIndex)]
            .trimmingCharacters(in: .whitespaces)
        text = trimmedText[..<openParenthesisIndex].trimmingCharacters(in: .whitespaces)
        return insideText.isEmpty ? nil : insideText
    }

    /// Splits a list the model wrote with commas, semicolons or bars.
    static func splitList(_ listText: String, separators: Set<Character> = [",", ";", "|"]) -> [String] {
        listText
            .split(whereSeparator: { separators.contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// "lens: lets light in" → ("lens", "lets light in"). Nil without a
    /// name before the colon.
    static func splitNameAndWords(_ entryText: String) -> (name: String, words: String)? {
        guard let colonRange = entryText.range(of: ":") else { return nil }
        let name = entryText[..<colonRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let words = entryText[colonRange.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return (name, words)
    }

    /// Keeps the first few words. Written words repeat at most a few key
    /// words of what is spoken (Mayer's redundancy principle).
    static func limitedToWordCount(_ text: String, maximumWordCount: Int) -> String {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" })
        guard words.count > maximumWordCount else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return words.prefix(maximumWordCount).joined(separator: " ")
    }

    /// A quoted argument for a generated script line.
    static func quoted(_ text: String) -> String {
        let escapedText = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"" + escapedText + "\""
    }

    /// Board titles stay short: the first six words of the goal, without
    /// a dangling little word at the end ("why a wider aperture makes a").
    static func boardTitle(fromGoal goalText: String) -> String {
        var titleWords = limitedToWordCount(goalText, maximumWordCount: 6)
            .split(separator: " ")
            .map(String.init)
        let danglingWords: Set<String> = ["a", "an", "the", "of", "to", "and", "or", "in", "on", "for", "with", "makes", "is", "are", "so"]
        while titleWords.count > 2, let lastWord = titleWords.last, danglingWords.contains(lastWord.lowercased()) {
            titleWords.removeLast()
        }
        return titleWords.joined(separator: " ")
    }
}

// MARK: - Beats

/// One beat of a storyboard: a spoken line and the one or two visual
/// things that happen while it is said.
nonisolated struct ScreenDrawingStoryBeat: Equatable, Sendable {
    var spokenText: String = ""
    var namesToShow: [String] = []
    var links: [(fromName: String, toName: String, label: String?)] = []
    var flows: [(fromName: String, toName: String, label: String?)] = []
    var changes: [(name: String, words: String?, look: String?)] = []
    var notes: [(name: String, words: String)] = []
    var pointName: (name: String, label: String?)?
    var ringName: String?
    var zoomName: String?
    var litName: String?

    static func == (left: ScreenDrawingStoryBeat, right: ScreenDrawingStoryBeat) -> Bool {
        left.spokenText == right.spokenText
            && left.namesToShow == right.namesToShow
            && left.links.map { "\($0.fromName)>\($0.toName):\($0.label ?? "")" } == right.links.map { "\($0.fromName)>\($0.toName):\($0.label ?? "")" }
            && left.flows.map { "\($0.fromName)>\($0.toName):\($0.label ?? "")" } == right.flows.map { "\($0.fromName)>\($0.toName):\($0.label ?? "")" }
            && left.changes.map { "\($0.name):\($0.words ?? ""):\($0.look ?? "")" } == right.changes.map { "\($0.name):\($0.words ?? ""):\($0.look ?? "")" }
            && left.notes.map { "\($0.name):\($0.words)" } == right.notes.map { "\($0.name):\($0.words)" }
            && left.pointName?.name == right.pointName?.name
            && left.pointName?.label == right.pointName?.label
            && left.ringName == right.ringName
            && left.zoomName == right.zoomName
            && left.litName == right.litName
    }

    /// Reads beat("words", show:, link:, flow:, change:, note:, point:,
    /// ring:, zoom:, lit:) from its split arguments.
    static func parse(arguments: [(name: String?, argument: ScreenDrawingArgument)]) -> ScreenDrawingStoryBeat {
        var beat = ScreenDrawingStoryBeat()
        for (argumentName, argument) in arguments {
            let valueText = argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let argumentName = argumentName?.lowercased() else {
                // The first unnamed argument is what is said.
                if beat.spokenText.isEmpty {
                    beat.spokenText = valueText
                }
                continue
            }
            guard !valueText.isEmpty else { continue }
            switch argumentName {
            case "say", "words", "line", "text":
                beat.spokenText = valueText
            case "show", "add", "draw", "things", "thing":
                beat.namesToShow += ScreenDrawingStoryboardText.splitList(valueText)
            case "link", "links", "connect":
                beat.links += parseArrows(valueText)
            case "flow", "flows", "send", "move", "moves":
                beat.flows += parseArrows(valueText)
            case "change", "changes", "become", "becomes":
                beat.changes += parseChanges(valueText)
            case "note", "notes", "jot":
                beat.notes += ScreenDrawingStoryboardText.splitList(valueText, separators: [";", "|"]).compactMap { noteEntry -> (name: String, words: String)? in
                    guard let nameAndWords = ScreenDrawingStoryboardText.splitNameAndWords(noteEntry),
                          !nameAndWords.words.isEmpty else { return nil }
                    return (nameAndWords.name, ScreenDrawingStoryboardText.limitedToWordCount(nameAndWords.words, maximumWordCount: 6))
                }
            case "point", "pointat":
                if let nameAndWords = ScreenDrawingStoryboardText.splitNameAndWords(valueText) {
                    beat.pointName = (nameAndWords.name, nameAndWords.words.isEmpty ? nil : ScreenDrawingStoryboardText.limitedToWordCount(nameAndWords.words, maximumWordCount: 4))
                } else {
                    beat.pointName = (valueText, nil)
                }
            case "ring", "circle":
                beat.ringName = valueText
            case "zoom", "push", "closeup", "camera":
                beat.zoomName = valueText
            case "lit", "light", "focus", "highlight":
                beat.litName = ScreenDrawingStoryboardText.splitList(valueText).first
            default:
                break
            }
        }
        return beat
    }

    /// "sun > lens: light; lens > photo" → two arrows, the first labeled.
    static func parseArrows(_ arrowsText: String) -> [(fromName: String, toName: String, label: String?)] {
        ScreenDrawingStoryboardText.splitList(arrowsText, separators: [";", "|", ","]).compactMap { arrowEntry -> (fromName: String, toName: String, label: String?)? in
            var arrowText = arrowEntry
            var label: String?
            // The label follows the last colon after the arrow.
            if let arrowRange = arrowText.range(of: ">"),
               let colonRange = arrowText.range(of: ":", range: arrowRange.upperBound..<arrowText.endIndex) {
                let labelText = arrowText[colonRange.upperBound...].trimmingCharacters(in: .whitespaces)
                label = labelText.isEmpty ? nil : ScreenDrawingStoryboardText.limitedToWordCount(labelText, maximumWordCount: 3)
                arrowText = String(arrowText[..<colonRange.lowerBound])
            }
            let arrowParts = arrowText
                .replacingOccurrences(of: "->", with: ">")
                .replacingOccurrences(of: "→", with: ">")
                .split(separator: ">")
                .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
                .filter { !$0.isEmpty }
            guard arrowParts.count == 2 else { return nil }
            return (arrowParts[0], arrowParts[1], label)
        }
    }

    /// "lens: f/2 (open); photo (bright)" → the lens's words become f/2
    /// and it opens; the photo brightens.
    static func parseChanges(_ changesText: String) -> [(name: String, words: String?, look: String?)] {
        ScreenDrawingStoryboardText.splitList(changesText, separators: [";", "|"]).compactMap { changeEntry -> (name: String, words: String?, look: String?)? in
            var changeText = changeEntry
            let look = ScreenDrawingStoryboardText.trailingParenthesisWord(of: &changeText)
            if let nameAndWords = ScreenDrawingStoryboardText.splitNameAndWords(changeText) {
                let words = nameAndWords.words.isEmpty ? nil : ScreenDrawingStoryboardText.limitedToWordCount(nameAndWords.words, maximumWordCount: 4)
                guard words != nil || look != nil else { return nil }
                return (nameAndWords.name, words, look)
            }
            let name = changeText.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, look != nil else { return nil }
            return (name, nil, look)
        }
    }

    /// The words of a beat(...) line, or nil when the line isn't a beat.
    static func spokenText(ofScriptLine scriptLine: String) -> String? {
        let line = scriptLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let callParts = ScreenDrawingLineParser.splitCall(line),
              ["beat", "scene"].contains(callParts.functionName.lowercased()),
              let arguments = ScreenDrawingLineParser.splitArgumentsKeepingNames(callParts.argumentsText) else {
            return nil
        }
        return parse(arguments: arguments).spokenText
    }

    /// True when the beat asks for anything to be seen, not only heard.
    var hasVisualStep: Bool {
        !namesToShow.isEmpty || !links.isEmpty || !flows.isEmpty || !changes.isEmpty
            || !notes.isEmpty || pointName != nil || ringName != nil || zoomName != nil || litName != nil
    }
}

// MARK: - Compiler

/// Turns story(...) and beat(...) lines into the board lines the conductor
/// plays. One per reply; keeps what has been shown so far.
nonisolated final class ScreenDrawingStoryboardCompiler {

    private(set) var template: ScreenDrawingStoryTemplate = .causeAndEffect
    private(set) var things: [ScreenDrawingStoryThing] = []
    /// Normalized names of the things already on the board, in order.
    private(set) var shownThingNames: [String] = []
    /// "a>b" for every link or flow already drawn, both ways.
    private var drawnLinkKeys: Set<String> = []
    /// Normalized names of things added by beats beyond the story's list.
    private var extraThingNames: [String] = []
    private var cameraIsPushedIn = false
    private(set) var isStoryOpen = false
    private(set) var beatCount = 0

    /// Picture words already handed to the conductor to fetch early.
    private var iconWordsHandedOut: Set<String> = []

    /// The picture words of things the story listed (or a beat added)
    /// since the last call, so their pictures can be found or drawn before
    /// their beat comes up.
    func takeIconWordsOfNewThings() -> [String] {
        var newIconWords: [String] = []
        for thing in things {
            let normalizedIconWord = ScreenDrawingStoryboardText.normalizedName(thing.iconWord)
            guard !normalizedIconWord.isEmpty, !iconWordsHandedOut.contains(normalizedIconWord) else { continue }
            iconWordsHandedOut.insert(normalizedIconWord)
            newIconWords.append(thing.iconWord)
        }
        return newIconWords
    }

    /// Notes that each beat broke a rule and was fixed (for the log and
    /// tests): a beat with nothing to see, a thing past the limit.
    private(set) var fixNotes: [String] = []

    /// The board lines for one script line, or nil when the line isn't a
    /// storyboard line (it is then played as written).
    func expandedScriptLines(forScriptLine scriptLine: String) -> [String]? {
        var line = scriptLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("- ") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        while line.hasSuffix(";") {
            line = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard let callParts = ScreenDrawingLineParser.splitCall(line) else { return nil }
        let functionName = callParts.functionName.lowercased()
        guard ["story", "storyboard", "beat", "scene", "endstory", "predict", "guess"].contains(functionName) else {
            return nil
        }
        guard let arguments = ScreenDrawingLineParser.splitArgumentsKeepingNames(callParts.argumentsText) else {
            return []
        }
        switch functionName {
        case "story", "storyboard":
            return startStory(arguments: arguments)
        case "predict", "guess":
            return predictLines(arguments: arguments)
        case "endstory":
            guard isStoryOpen else { return [] }
            isStoryOpen = false
            return cameraIsPushedIn ? ["zoomOut()", "endBoard()"] : ["endBoard()"]
        default:
            return beatLines(for: ScreenDrawingStoryBeat.parse(arguments: arguments))
        }
    }

    // MARK: Story

    private func startStory(arguments: [(name: String?, argument: ScreenDrawingArgument)]) -> [String] {
        var goalText = ""
        var titleText: String?
        var templateName: String?
        var thingsText = ""
        for (argumentName, argument) in arguments {
            let valueText = argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch argumentName?.lowercased() {
            case nil:
                if goalText.isEmpty { goalText = valueText }
            case "goal":
                goalText = valueText
            case "title":
                titleText = valueText
            case "template", "kind", "type", "shape":
                templateName = valueText
            case "things", "cast", "parts", "show":
                thingsText = valueText
            default:
                // metaphor, tone and the like guide the model's own words;
                // nothing to draw for them.
                break
            }
        }

        template = ScreenDrawingStoryTemplate.named(templateName)
        var parsedThings: [ScreenDrawingStoryThing] = []
        var seenThingNames: Set<String> = []
        for thingEntry in ScreenDrawingStoryboardText.splitList(thingsText) {
            guard let thing = ScreenDrawingStoryThing.parse(thingEntry) else { continue }
            let normalizedThingName = ScreenDrawingStoryboardText.normalizedName(thing.name)
            guard !seenThingNames.contains(normalizedThingName) else { continue }
            guard parsedThings.count < ScreenDrawingStoryTemplate.maximumThingCount else {
                fixNotes.append("left out \(thing.name): more than \(ScreenDrawingStoryTemplate.maximumThingCount) things")
                continue
            }
            seenThingNames.insert(normalizedThingName)
            parsedThings.append(thing)
        }
        things = parsedThings
        shownThingNames = []
        extraThingNames = []
        drawnLinkKeys = []
        cameraIsPushedIn = false
        beatCount = 0
        isStoryOpen = true

        let boardTitle = titleText.map { ScreenDrawingStoryboardText.limitedToWordCount($0, maximumWordCount: 6) }
            ?? ScreenDrawingStoryboardText.boardTitle(fromGoal: goalText)
        let gridSize = template.gridSize(forThingCount: max(things.count, 1))
        return [
            "board(\(ScreenDrawingStoryboardText.quoted(boardTitle)), cols: \(gridSize.columnCount), rows: \(gridSize.rowCount))"
        ]
    }

    // MARK: Beats

    private func beatLines(for beat: ScreenDrawingStoryBeat) -> [String] {
        // A beat before any story opens an untitled board with the things
        // it names, so nothing is lost.
        var lines: [String] = []
        if !isStoryOpen {
            var impliedThingNames: [String] = beat.namesToShow
            impliedThingNames += beat.changes.map { $0.name }
            for flow in beat.flows { impliedThingNames += [flow.fromName, flow.toName] }
            let impliedThingsText = impliedThingNames.joined(separator: ", ")
            lines += startStory(arguments: [(nil, .text("")), ("things", .text(impliedThingsText))])
        }
        beatCount += 1

        if !beat.spokenText.isEmpty {
            lines.append("say(\(ScreenDrawingStoryboardText.quoted(beat.spokenText)))")
            // From the second beat on, earlier notes and call-outs dim as
            // this line starts, so only the new beat is bright.
            if beatCount > 1 {
                lines.append("dimEarlierNotes()")
            }
        }

        // The camera pulls back on the beat after a push, unless this beat
        // pushes again, so the effect is shown in context.
        if cameraIsPushedIn && beat.zoomName == nil {
            lines.append("zoomOut()")
            cameraIsPushedIn = false
        }

        var visualLineCount = 0

        // Everything the beat touches is shown first, in the order named.
        var namesTouched: [String] = beat.namesToShow
        if let zoomName = beat.zoomName { namesTouched.append(zoomName) }
        for link in beat.links { namesTouched += [link.fromName, link.toName] }
        for flow in beat.flows { namesTouched += [flow.fromName, flow.toName] }
        namesTouched += beat.changes.map { $0.name }
        namesTouched += beat.notes.map { $0.name }
        if let pointName = beat.pointName { namesTouched.append(pointName.name) }
        if let ringName = beat.ringName { namesTouched.append(ringName) }
        if let litName = beat.litName { namesTouched.append(litName) }
        for touchedName in namesTouched {
            let showLines = linesToShowThing(named: touchedName)
            visualLineCount += showLines.count
            lines += showLines
        }

        let zoomTargetName = beat.zoomName.flatMap { resolvedThingName($0) }
        if let zoomTargetName {
            lines.append("zoom(\(ScreenDrawingStoryboardText.quoted(zoomTargetName)))")
            cameraIsPushedIn = true
            visualLineCount += 1
        }

        for link in beat.links {
            guard let fromName = resolvedThingName(link.fromName), let toName = resolvedThingName(link.toName),
                  fromName != toName else { continue }
            let linkKey = Self.linkKey(fromName, toName)
            if drawnLinkKeys.contains(linkKey) && link.label == nil { continue }
            drawnLinkKeys.insert(linkKey)
            var linkLine = "link(\(ScreenDrawingStoryboardText.quoted(fromName)), \(ScreenDrawingStoryboardText.quoted(toName))"
            if let label = link.label {
                linkLine += ", \(ScreenDrawingStoryboardText.quoted(label))"
            }
            lines.append(linkLine + ")")
            visualLineCount += 1
        }

        for flow in beat.flows {
            guard let fromName = resolvedThingName(flow.fromName), let toName = resolvedThingName(flow.toName),
                  fromName != toName else { continue }
            // A flow draws its own link when there is none.
            drawnLinkKeys.insert(Self.linkKey(fromName, toName))
            let flowLabel = flow.label ?? ""
            lines.append("flow(\(ScreenDrawingStoryboardText.quoted(fromName)), \(ScreenDrawingStoryboardText.quoted(toName)), \(ScreenDrawingStoryboardText.quoted(flowLabel)))")
            visualLineCount += 1
        }

        for change in beat.changes {
            guard let thingName = resolvedThingName(change.name) else { continue }
            var changeLine = "change(\(ScreenDrawingStoryboardText.quoted(thingName))"
            if let words = change.words {
                changeLine += ", \(ScreenDrawingStoryboardText.quoted(words))"
            }
            if let look = change.look {
                changeLine += ", look: \(ScreenDrawingStoryboardText.quoted(look))"
            }
            lines.append(changeLine + ")")
            visualLineCount += 1
        }

        for note in beat.notes {
            guard let thingName = resolvedThingName(note.name) else { continue }
            lines.append("note(\(ScreenDrawingStoryboardText.quoted(thingName)), \(ScreenDrawingStoryboardText.quoted(note.words)))")
            visualLineCount += 1
        }

        var namesAlreadyCalledOut: Set<String> = []
        if let pointName = beat.pointName, let thingName = resolvedThingName(pointName.name) {
            let pointLabel = pointName.label ?? ""
            lines.append("point(\(ScreenDrawingStoryboardText.quoted(thingName)), \(ScreenDrawingStoryboardText.quoted(pointLabel)))")
            namesAlreadyCalledOut.insert(thingName)
            visualLineCount += 1
        }
        if let ringName = beat.ringName, let thingName = resolvedThingName(ringName),
           !namesAlreadyCalledOut.contains(thingName) {
            lines.append("ring(\(ScreenDrawingStoryboardText.quoted(thingName)))")
            namesAlreadyCalledOut.insert(thingName)
            visualLineCount += 1
        }
        if let zoomTargetName { namesAlreadyCalledOut.insert(zoomTargetName) }

        // Signaling: at most one thing lit per beat.
        if let litName = beat.litName, let thingName = resolvedThingName(litName),
           !namesAlreadyCalledOut.contains(thingName) {
            lines.append("focus(\(ScreenDrawingStoryboardText.quoted(thingName)))")
            visualLineCount += 1
        }

        // Every beat shows something: a beat that would only be heard
        // lights the thing its words mention (or the newest thing).
        if visualLineCount == 0, let fallbackName = thingMentioned(inSpokenText: beat.spokenText) ?? shownThingNames.last.map({ displayName(forNormalizedName: $0) }) {
            lines.append("focus(\(ScreenDrawingStoryboardText.quoted(fallbackName)))")
            fixNotes.append("beat \(beatCount) had nothing to see: lit \(fallbackName)")
        }
        return lines
    }

    /// predict("what happens at f/22?", about: "lens", answer: "even less
    /// light, a darker photo", wait: 3): asks, rings what it's about, leaves
    /// a few seconds to think (Mayer's generative activity), then answers.
    private func predictLines(arguments: [(name: String?, argument: ScreenDrawingArgument)]) -> [String] {
        var questionText = ""
        var answerText = ""
        var aboutName: String?
        var waitSeconds: Double = 3
        for (argumentName, argument) in arguments {
            let valueText = argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch argumentName?.lowercased() {
            case nil:
                if questionText.isEmpty { questionText = valueText } else if answerText.isEmpty { answerText = valueText }
            case "question", "ask":
                questionText = valueText
            case "answer", "then", "reveal":
                answerText = valueText
            case "about", "thing", "ring":
                aboutName = valueText
            case "wait", "pause", "seconds":
                if let seconds = argument.numberValue { waitSeconds = min(6, max(1, seconds)) }
            default:
                break
            }
        }
        guard !questionText.isEmpty else { return [] }
        var beat = ScreenDrawingStoryBeat()
        beat.spokenText = questionText
        beat.ringName = aboutName
        var lines = beatLines(for: beat)
        lines.append("pause(\(Int(waitSeconds.rounded())))")
        if !answerText.isEmpty {
            lines.append("say(\(ScreenDrawingStoryboardText.quoted(answerText)))")
        }
        return lines
    }

    /// The node line for a thing not yet shown, plus any template links
    /// that now have both ends. Empty when it is already shown, or when
    /// the board is full.
    private func linesToShowThing(named rawName: String) -> [String] {
        let normalizedThingName = ScreenDrawingStoryboardText.normalizedName(rawName)
        guard !normalizedThingName.isEmpty, !shownThingNames.contains(normalizedThingName) else { return [] }

        var thingIndex = things.firstIndex { ScreenDrawingStoryboardText.normalizedName($0.name) == normalizedThingName }
        if thingIndex == nil {
            // A thing the story didn't list joins the cast if there's room.
            guard things.count < ScreenDrawingStoryTemplate.maximumThingCount,
                  let newThing = ScreenDrawingStoryThing.parse(rawName) else {
                fixNotes.append("left out \(rawName): the board is full")
                return []
            }
            things.append(newThing)
            extraThingNames.append(normalizedThingName)
            thingIndex = things.count - 1
            fixNotes.append("added \(rawName), which the story didn't list")
        }
        guard let thingIndex else { return [] }
        let thing = things[thingIndex]
        shownThingNames.append(normalizedThingName)

        // Slots come from the story's own count, so things added later
        // take the next cells without moving anything already drawn.
        let slotThingCount = max(things.count - extraThingNames.count, 1)
        let gridSize = template.gridSize(forThingCount: slotThingCount)
        let slot = thingIndex < slotThingCount
            ? template.slot(forThingIndex: thingIndex, thingCount: slotThingCount)
            : nil

        var nodeLine = "node(\(ScreenDrawingStoryboardText.quoted(thing.name)), \(ScreenDrawingStoryboardText.quoted(thing.words))"
        if let slot, slot.column <= gridSize.columnCount, slot.row <= gridSize.rowCount {
            nodeLine += ", col: \(slot.column), row: \(slot.row)"
        }
        nodeLine += ", icon: \(ScreenDrawingStoryboardText.quoted(thing.iconWord))"
        if let look = thing.look {
            nodeLine += ", look: \(ScreenDrawingStoryboardText.quoted(look))"
        }
        var lines = [nodeLine + ")"]

        for automaticLink in template.automaticLinks(forThingCount: slotThingCount) {
            guard automaticLink.fromIndex < things.count, automaticLink.toIndex < things.count else { continue }
            let fromName = things[automaticLink.fromIndex].name
            let toName = things[automaticLink.toIndex].name
            guard automaticLink.fromIndex == thingIndex || automaticLink.toIndex == thingIndex,
                  isShown(fromName), isShown(toName) else { continue }
            let linkKey = Self.linkKey(fromName, toName)
            guard !drawnLinkKeys.contains(linkKey) else { continue }
            drawnLinkKeys.insert(linkKey)
            lines.append("link(\(ScreenDrawingStoryboardText.quoted(fromName)), \(ScreenDrawingStoryboardText.quoted(toName)))")
        }
        return lines
    }

    // MARK: Names

    private func isShown(_ name: String) -> Bool {
        shownThingNames.contains(ScreenDrawingStoryboardText.normalizedName(name))
    }

    /// The thing's own name as the story wrote it, if it is on the board.
    private func resolvedThingName(_ rawName: String) -> String? {
        let normalizedThingName = ScreenDrawingStoryboardText.normalizedName(rawName)
        guard shownThingNames.contains(normalizedThingName) else { return nil }
        return displayName(forNormalizedName: normalizedThingName)
    }

    private func displayName(forNormalizedName normalizedThingName: String) -> String {
        things.first { ScreenDrawingStoryboardText.normalizedName($0.name) == normalizedThingName }?.name ?? normalizedThingName
    }

    /// The shown thing whose name the spoken words mention, latest first.
    private func thingMentioned(inSpokenText spokenText: String) -> String? {
        let normalizedSpokenText = " " + ScreenDrawingStoryboardText.normalizedName(spokenText)
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(.whitespaces).inverted)
            .joined() + " "
        for shownName in shownThingNames.reversed() where normalizedSpokenText.contains(" " + shownName + " ") {
            return displayName(forNormalizedName: shownName)
        }
        return nil
    }

    /// The same key for a→b and b→a, so a link is never drawn twice.
    private static func linkKey(_ firstName: String, _ secondName: String) -> String {
        let names = [ScreenDrawingStoryboardText.normalizedName(firstName), ScreenDrawingStoryboardText.normalizedName(secondName)].sorted()
        return names[0] + ">" + names[1]
    }
}
