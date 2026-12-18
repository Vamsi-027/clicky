//
//  ComputerActionOutlineChanges.swift
//  leanring-buddy
//
//  Clicky Drive phase 2: smaller Do it for me requests. When a run's
//  turns are linked on one open connection (the model still has the
//  earlier turns, see LinkedModelConversation.swift), each later turn
//  sends only what changed: the new steps, what the user said since, and
//  the lines of the window outline that changed. For that to work a
//  control has to keep its number from one look to the next, so
//  `ComputerActionElementNumbering` hands out numbers by what a control
//  is (role, name, and which one of its kind it is), not by its place in
//  the list. Pure rules, no Accessibility calls; tested in
//  leanring-buddyTests/ComputerActionOutlineChangesTests.swift.
//

import Foundation

// MARK: - Numbers that stay put

/// Gives each control in the window outline a number that stays the same
/// from one look to the next while the control is still there, so "the
/// same" lines read the same and can be left out of the next request.
/// New controls get numbers no control had before in this run.
nonisolated struct ComputerActionElementNumbering: Sendable, Equatable {

    /// The number given to each control key during this run.
    private(set) var numbersByElementKey: [String: Int] = [:]
    /// The highest number handed out so far in this run.
    private(set) var highestNumberGiven = 0
    /// How many controls with the same role and name were seen in the
    /// look in progress, so the second "Reply" link stays the second.
    private var occurrenceCountsByBaseKeyThisLook: [String: Int] = [:]
    /// Numbers already given in the look in progress (two controls in one
    /// look never share a number).
    private var numbersGivenThisLook: Set<Int> = []

    init() {}

    /// Call before reading a window again.
    mutating func startLook() {
        occurrenceCountsByBaseKeyThisLook = [:]
        numbersGivenThisLook = []
    }

    /// The number for the next control read in this look.
    mutating func number(forRole role: String, subrole: String?, name: String) -> Int {
        let baseElementKey = Self.baseElementKey(role: role, subrole: subrole, name: name)
        let occurrenceIndex = occurrenceCountsByBaseKeyThisLook[baseElementKey, default: 0]
        occurrenceCountsByBaseKeyThisLook[baseElementKey] = occurrenceIndex + 1
        let elementKey = "\(baseElementKey)#\(occurrenceIndex)"

        if let earlierNumber = numbersByElementKey[elementKey], !numbersGivenThisLook.contains(earlierNumber) {
            numbersGivenThisLook.insert(earlierNumber)
            return earlierNumber
        }
        highestNumberGiven += 1
        numbersByElementKey[elementKey] = highestNumberGiven
        numbersGivenThisLook.insert(highestNumberGiven)
        return highestNumberGiven
    }

    /// What a control is, without where it sits: its role, subrole and
    /// name, spaces tidied and case ignored.
    static func baseElementKey(role: String, subrole: String?, name: String) -> String {
        let tidiedName = name
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return "\(role)|\(subrole ?? "")|\(tidiedName.prefix(120))"
    }
}

// MARK: - What changed in the outline

/// Which version of the window outline goes into a linked turn.
nonisolated enum ComputerActionOutlineToSend: Equatable, Sendable {
    /// The whole outline.
    case wholeOutline(text: String, reason: String)
    /// Only the header and the lines that changed since the model's last
    /// look.
    case changesOnly(text: String, changedLineCount: Int)

    var textForPrompt: String {
        switch self {
        case .wholeOutline(let text, _): return text
        case .changesOnly(let text, _): return text
        }
    }

    /// Short words for the ⏱️ timing line.
    var noteForLogs: String {
        switch self {
        case .wholeOutline(_, let reason):
            return "whole outline (\(reason))"
        case .changesOnly(_, let changedLineCount):
            return "outline changes (\(changedLineCount) line\(changedLineCount == 1 ? "" : "s"))"
        }
    }
}

nonisolated enum ComputerActionOutlineChanges {

    /// Header lines the reader puts first; always sent in full.
    static let headerLinePrefixes = ["App: ", "Window: ", "Page address: ", "Has focus: "]
    /// Header lines that, when they change, mean a different window or
    /// page: the whole outline goes again.
    static let placeHeaderLinePrefixes = ["App: ", "Window: ", "Page address: "]
    /// When the changes would be longer than this share of the whole
    /// outline, the whole outline is sent instead (simpler to read, and
    /// barely longer).
    static let largestChangeShareOfWholeOutline = 0.5
    /// After this many looks in a row with only changes, the next look
    /// sends the whole outline again, so the model never has to piece
    /// the window together from a long chain of changes.
    static let maximumChangeOnlyLooksInARow = 3
    /// Gone text lines are listed up to this many, each cut to this many
    /// characters; the rest are only counted.
    static let maximumGoneTextLinesListed = 12
    static let goneTextLineCharacterLimit = 60

    static func isHeaderLine(_ outlineLine: String) -> Bool {
        headerLinePrefixes.contains { outlineLine.hasPrefix($0) }
    }

    /// The control number at the start of an outline line, like 12 in
    /// "[12] button “Search”" (menu items are indented).
    static func controlNumber(inOutlineLine outlineLine: String) -> Int? {
        let trimmedLine = outlineLine.drop(while: { $0 == " " })
        guard trimmedLine.first == "[", let closingBracketIndex = trimmedLine.firstIndex(of: "]") else { return nil }
        return Int(trimmedLine[trimmedLine.index(after: trimmedLine.startIndex)..<closingBracketIndex])
    }

    /// Picks what to send for this look.
    /// - Parameters:
    ///   - previousOutlineSeenByModel: the whole outline of the model's
    ///     last look (whether it got all of it or only its changes), or
    ///     nil when this request doesn't build on an earlier one.
    ///   - changeOnlyLooksInARow: looks in a row that sent only changes.
    static func outlineToSend(
        previousOutlineSeenByModel: String?,
        currentOutline: String,
        changeOnlyLooksInARow: Int
    ) -> ComputerActionOutlineToSend {
        guard let previousOutlineSeenByModel else {
            return .wholeOutline(text: currentOutline, reason: "first look")
        }
        if changeOnlyLooksInARow >= maximumChangeOnlyLooksInARow {
            return .wholeOutline(text: currentOutline, reason: "refresh")
        }

        let previousLines = previousOutlineSeenByModel.components(separatedBy: "\n")
        let currentLines = currentOutline.components(separatedBy: "\n")
        let previousHeaderLines = previousLines.filter(isHeaderLine)
        let currentHeaderLines = currentLines.filter(isHeaderLine)
        for placePrefix in placeHeaderLinePrefixes {
            let previousPlaceLine = previousHeaderLines.first { $0.hasPrefix(placePrefix) }
            let currentPlaceLine = currentHeaderLines.first { $0.hasPrefix(placePrefix) }
            if previousPlaceLine != currentPlaceLine {
                return .wholeOutline(text: currentOutline, reason: "new window or page")
            }
        }

        // Lines are compared as a multiset: a line that is in both looks
        // (as often) is unchanged, wherever it moved.
        let previousBodyLines = previousLines.filter { !isHeaderLine($0) }
        let currentBodyLines = currentLines.filter { !isHeaderLine($0) }
        var remainingPreviousLineCounts: [String: Int] = [:]
        for previousLine in previousBodyLines {
            remainingPreviousLineCounts[previousLine, default: 0] += 1
        }
        var newOrChangedLines: [String] = []
        for currentLine in currentBodyLines {
            if let remainingCount = remainingPreviousLineCounts[currentLine], remainingCount > 0 {
                remainingPreviousLineCounts[currentLine] = remainingCount - 1
            } else {
                newOrChangedLines.append(currentLine)
            }
        }
        // What's left of the old look is gone (or changed, and then its
        // new version is in the new-or-changed lines).
        var goneLines: [String] = []
        var countedGoneLines: [String: Int] = [:]
        for previousLine in previousBodyLines {
            let goneCount = remainingPreviousLineCounts[previousLine, default: 0]
            guard goneCount > 0 else { continue }
            let alreadyListedCount = countedGoneLines[previousLine, default: 0]
            guard alreadyListedCount < goneCount else { continue }
            countedGoneLines[previousLine] = alreadyListedCount + 1
            goneLines.append(previousLine)
        }

        // A control whose line changed keeps its number; it is listed once,
        // under new or changed, not also as gone.
        let numbersStillThere = Set(currentBodyLines.compactMap(controlNumber(inOutlineLine:)))
        let goneControlNumbers = goneLines
            .compactMap(controlNumber(inOutlineLine:))
            .filter { !numbersStillThere.contains($0) }
        let goneTextLines = goneLines.filter { controlNumber(inOutlineLine: $0) == nil }

        var changeLines: [String] = currentHeaderLines
        if newOrChangedLines.isEmpty && goneControlNumbers.isEmpty && goneTextLines.isEmpty {
            changeLines.append("(nothing else changed since your last look)")
        } else {
            if !goneControlNumbers.isEmpty {
                changeLines.append("Gone: " + goneControlNumbers.map { "[\($0)]" }.joined(separator: " "))
            }
            if !goneTextLines.isEmpty {
                changeLines.append("Text gone:")
                for goneTextLine in goneTextLines.prefix(maximumGoneTextLinesListed) {
                    let trimmedGoneText = goneTextLine.trimmingCharacters(in: .whitespaces)
                    let shortenedGoneText = trimmedGoneText.count > goneTextLineCharacterLimit
                        ? String(trimmedGoneText.prefix(goneTextLineCharacterLimit)) + "…"
                        : trimmedGoneText
                    changeLines.append("  " + shortenedGoneText)
                }
                if goneTextLines.count > maximumGoneTextLinesListed {
                    changeLines.append("  (and \(goneTextLines.count - maximumGoneTextLinesListed) more lines)")
                }
            }
            if !newOrChangedLines.isEmpty {
                changeLines.append("New or changed:")
                changeLines.append(contentsOf: newOrChangedLines)
            }
        }
        let changesText = changeLines.joined(separator: "\n")
        if Double(changesText.count) > Double(currentOutline.count) * largestChangeShareOfWholeOutline {
            return .wholeOutline(text: currentOutline, reason: "most of it changed")
        }
        return .changesOnly(text: changesText, changedLineCount: newOrChangedLines.count + goneLines.count)
    }
}

// MARK: - When a linked turn needs a screenshot

/// The screenshot is almost all of a request's bytes, and on one open
/// connection every picture sent stays in the conversation, so each later
/// turn costs more. A linked turn sends one only when the outline isn't
/// enough to go on.
nonisolated enum ComputerActionScreenshotRule {

    /// Fewer numbered controls than this, and the outline is too thin to
    /// drive by (canvases, games, custom-drawn apps): send the picture.
    static let thinOutlineControlCount = 6

    static func linkedTurnNeedsScreenshot(
        outlineToSend: ComputerActionOutlineToSend,
        numberedControlCount: Int,
        modelAskedToSeeTheScreen: Bool,
        lastTurnClickedByPixels: Bool
    ) -> (needsScreenshot: Bool, reason: String) {
        if modelAskedToSeeTheScreen { return (true, "the model asked to look") }
        if lastTurnClickedByPixels { return (true, "last click was by pixels") }
        if numberedControlCount < thinOutlineControlCount { return (true, "thin outline") }
        if case .wholeOutline(_, let reason) = outlineToSend, reason != "refresh" {
            return (true, reason)
        }
        return (false, "outline is enough")
    }
}

// MARK: - The prompt for a linked turn

extension ComputerActionPrompt {

    /// What a turn sends when the model still has the earlier turns on
    /// the open connection: only what is new since its last reply.
    static func linkedStepPrompt(
        newStepsSinceLastReply: [String],
        newUserNotesSinceLastReply: [String],
        outlineToSend: ComputerActionOutlineToSend,
        stepNumber: Int,
        maximumStepCount: Int,
        screenshotNote: String?
    ) -> String {
        var promptSections: [String] = []
        if newUserNotesSinceLastReply.isEmpty == false {
            promptSections.append("What the user said since:\n" + newUserNotesSinceLastReply.map { "- \($0)" }.joined(separator: "\n"))
        }
        if newStepsSinceLastReply.isEmpty {
            promptSections.append("Nothing was done since your last reply.")
        } else {
            promptSections.append(
                "Done since your last reply (only these; anything else in that reply was skipped because the screen changed):\n"
                    + newStepsSinceLastReply.map { "- \($0)" }.joined(separator: "\n")
            )
        }
        if let screenshotNote {
            promptSections.append(screenshotNote + " Use only this newest screenshot for pixels.")
        } else {
            promptSections.append("No screenshot this turn: the outline is enough to go on. Reply look() if you need to see the screen.")
        }
        switch outlineToSend {
        case .wholeOutline(let text, _):
            promptSections.append("The front window now:\n" + text)
        case .changesOnly(let text, _):
            promptSections.append(
                "The front window now, only what changed since your last look. Controls not listed are still there with the same numbers:\n" + text
            )
        }
        promptSections.append("This is turn \(stepNumber) of at most \(maximumStepCount). What's next?")
        return promptSections.joined(separator: "\n\n")
    }
}
