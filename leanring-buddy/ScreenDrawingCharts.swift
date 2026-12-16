//
//  ScreenDrawingCharts.swift
//  leanring-buddy
//
//  Charts and math on whiteboard cards: bar, line and pie charts drawn
//  piece by piece while Clicky talks, compare tables written row by row,
//  and formulas set neatly (superscripts, subscripts, real symbols).
//
//  The model only gives labels and numbers (bars("cpu", 40, "memory",
//  75)); Clicky does every bit of geometry here, in plain functions that
//  are tested without a screen. Coordinates in this file are view
//  coordinates (top-left origin, y down), the way the overlay draws.
//

import CoreGraphics
import Foundation

// MARK: - Data

nonisolated enum ScreenDrawingChartKind: String, Equatable, Sendable {
    case bar
    case line
    case pie
}

/// One labeled number of a chart.
nonisolated struct ScreenDrawingChartItem: Equatable, Sendable {
    let label: String
    let value: Double
}

// MARK: - Reading Chart Lines

nonisolated enum ScreenDrawingChartArguments {

    /// The most bars or points one chart shows; more would be unreadable
    /// on a card.
    static let largestItemCount = 12

    /// Reads `("title", "label", 3, "label", 5, ...)`: a label followed by
    /// a number is one item. A leading text that is followed by another
    /// text (not a number) is the chart's title.
    static func titleAndItems(from arguments: [ScreenDrawingArgument]) -> (title: String?, items: [ScreenDrawingChartItem]) {
        var title: String?
        var items: [ScreenDrawingChartItem] = []
        var pendingLabel: String?
        for argument in arguments {
            if case .number(let numberValue) = argument {
                guard numberValue.isFinite else { continue }
                let itemLabel = pendingLabel ?? "\(items.count + 1)"
                items.append(ScreenDrawingChartItem(label: itemLabel, value: numberValue))
                pendingLabel = nil
                continue
            }
            let textValue = argument.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numberInText = Double(textValue), numberInText.isFinite {
                let itemLabel = pendingLabel ?? "\(items.count + 1)"
                items.append(ScreenDrawingChartItem(label: itemLabel, value: numberInText))
                pendingLabel = nil
                continue
            }
            guard !textValue.isEmpty else { continue }
            if let earlierLabel = pendingLabel, items.isEmpty, title == nil {
                // Two words in a row before any number: the first was a title.
                title = earlierLabel
            }
            pendingLabel = textValue
        }
        return (title, Array(items.prefix(largestItemCount)))
    }

    /// table("plan | price | storage", "free | $0 | 5 GB", ...): each
    /// argument is a row, its cells split at "|". At most 7 rows of 4.
    static func tableRows(from arguments: [ScreenDrawingArgument]) -> [[String]] {
        let rows = arguments.compactMap { argument -> [String]? in
            let cells = argument.textValue
                .split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cells.contains(where: { !$0.isEmpty }) else { return nil }
            return Array(cells.prefix(4))
        }
        return Array(rows.prefix(7))
    }
}

// MARK: - Chart Geometry

nonisolated enum ScreenDrawingChartLayout {

    /// Where a chart, table or formula goes on the board, in board units:
    /// its grid cell when one is given, else the whole board.
    static func areaInBoardUnits(column: Int?, row: Int?, columnCount: Int, rowCount: Int) -> CGRect {
        guard column != nil || row != nil else {
            return CGRect(x: 16, y: 12, width: ScreenDrawingBoard.widthInUnits - 32, height: ScreenDrawingBoard.heightInUnits - 24)
        }
        let cellWidth = ScreenDrawingBoard.widthInUnits / CGFloat(columnCount)
        let cellHeight = ScreenDrawingBoard.heightInUnits / CGFloat(rowCount)
        let clampedColumn = min(max(1, column ?? 1), columnCount)
        let clampedRow = min(max(1, row ?? 1), rowCount)
        return CGRect(
            x: CGFloat(clampedColumn - 1) * cellWidth,
            y: CGFloat(clampedRow - 1) * cellHeight,
            width: cellWidth,
            height: cellHeight
        ).insetBy(dx: 10, dy: 10)
    }

    /// Room above the bars for their numbers.
    static let valueLabelRoom: CGFloat = 22
    /// Room under the bars for their names.
    static let categoryLabelRoom: CGFloat = 24

    /// The part of a chart's area the bars or line live in.
    static func plotRect(in chartRect: CGRect) -> CGRect {
        CGRect(
            x: chartRect.minX,
            y: chartRect.minY + valueLabelRoom,
            width: chartRect.width,
            height: max(10, chartRect.height - valueLabelRoom - categoryLabelRoom)
        )
    }

    /// One bar per value, on a shared baseline at the plot's bottom, as
    /// tall as its share of the largest value (negative values draw as 0).
    static func barFrames(for values: [Double], in chartRect: CGRect) -> [CGRect] {
        guard !values.isEmpty else { return [] }
        let plot = plotRect(in: chartRect)
        let largestValue = max(0, values.max() ?? 0)
        let slotWidth = plot.width / CGFloat(values.count)
        let barWidth = min(slotWidth * 0.625, 64)
        return values.enumerated().map { valueIndex, value in
            let barHeight = largestValue > 0 ? plot.height * CGFloat(max(0, value) / largestValue) : 0
            return CGRect(
                x: plot.minX + slotWidth * (CGFloat(valueIndex) + 0.5) - barWidth / 2,
                y: plot.maxY - barHeight,
                width: barWidth,
                height: barHeight
            )
        }
    }

    /// The points of a line chart, spread evenly across the plot, the
    /// lowest value at its bottom and the highest at its top (all in the
    /// middle when every value is the same).
    static func linePoints(for values: [Double], in chartRect: CGRect) -> [CGPoint] {
        guard !values.isEmpty else { return [] }
        let plot = plotRect(in: chartRect).insetBy(dx: 16, dy: 0)
        let lowestValue = values.min() ?? 0
        let highestValue = values.max() ?? 0
        let valueSpan = highestValue - lowestValue
        return values.enumerated().map { valueIndex, value in
            let x = values.count == 1
                ? plot.midX
                : plot.minX + plot.width * CGFloat(valueIndex) / CGFloat(values.count - 1)
            let heightFraction = valueSpan > 0 ? CGFloat((value - lowestValue) / valueSpan) : 0.5
            return CGPoint(x: x, y: plot.maxY - plot.height * heightFraction)
        }
    }

    /// Pie slices as angles (radians, clockwise on screen from 12 o'clock).
    /// Negative values count as 0; nothing at all gives no slices.
    static func pieSliceAngles(for values: [Double]) -> [(start: Double, end: Double)] {
        let positiveValues = values.map { max(0, $0) }
        let total = positiveValues.reduce(0, +)
        guard total > 0 else { return [] }
        var sliceStart = -Double.pi / 2
        return positiveValues.map { value in
            let sliceEnd = sliceStart + value / total * 2 * Double.pi
            defer { sliceStart = sliceEnd }
            return (sliceStart, sliceEnd)
        }
    }

    /// The pie's center and radius inside a chart area, leaving room on
    /// the sides for the slice names.
    static func pieCircle(in chartRect: CGRect) -> (center: CGPoint, radius: CGFloat) {
        let radius = max(24, min(chartRect.height / 2 - 16, chartRect.width / 2 - 70))
        return (CGPoint(x: chartRect.midX, y: chartRect.midY), radius)
    }

    /// Pies with many slices are unreadable: past `largestSliceCount`, the
    /// smallest fold into one "other" slice.
    static func foldedPieItems(_ items: [ScreenDrawingChartItem], largestSliceCount: Int = 6) -> [ScreenDrawingChartItem] {
        guard items.count > largestSliceCount else { return items }
        let itemsLargestFirst = items.sorted { $0.value > $1.value }
        let keptItems = Set(itemsLargestFirst.prefix(largestSliceCount - 1).map(\.label))
        var foldedItems = items.filter { keptItems.contains($0.label) }
        let otherTotal = items.filter { !keptItems.contains($0.label) }.reduce(0) { $0 + max(0, $1.value) }
        foldedItems.append(ScreenDrawingChartItem(label: "other", value: otherTotal))
        return foldedItems
    }

    /// How far piece `index` of `count` is drawn (0 to 1) at a reveal
    /// progress: the pieces take turns, one after another.
    static func pieceProgress(index pieceIndex: Int, count pieceCount: Int, revealProgress: Double) -> Double {
        guard pieceCount > 0 else { return 0 }
        return min(1, max(0, revealProgress * Double(pieceCount) - Double(pieceIndex)))
    }

    /// A value as people say it: "40", "2.5", with its unit ("40%",
    /// "$12", "3 GB").
    static func valueText(_ value: Double, unit: String?) -> String {
        let numberText: String
        if value.rounded() == value && abs(value) < 1e12 {
            numberText = String(Int(value))
        } else {
            numberText = String(format: "%.1f", value)
        }
        guard let unit = unit?.trimmingCharacters(in: .whitespaces), !unit.isEmpty else { return numberText }
        if ["$", "€", "£", "¥", "₹"].contains(unit) {
            return unit + numberText
        }
        if unit == "%" {
            return numberText + "%"
        }
        return numberText + " " + unit
    }

    /// True for a cell that only says yes (✓, yes, y, true), false for one
    /// that only says no (✗, x, no, n, false), nil for anything else.
    static func yesOrNoAnswer(in cellText: String) -> Bool? {
        switch cellText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "✓", "✔", "yes", "y", "true", "check": return true
        case "✗", "✘", "x", "no", "n", "false", "cross": return false
        default: return nil
        }
    }

    /// Rows of a table inside its area: equal heights up to 40 points,
    /// the table centered top to bottom in the area.
    static func tableRowFrames(rowCount: Int, in tableArea: CGRect) -> [CGRect] {
        guard rowCount > 0 else { return [] }
        let rowHeight = min(40, tableArea.height / CGFloat(rowCount))
        let tableTop = tableArea.midY - rowHeight * CGFloat(rowCount) / 2
        return (0..<rowCount).map { rowIndex in
            CGRect(x: tableArea.minX, y: tableTop + rowHeight * CGFloat(rowIndex), width: tableArea.width, height: rowHeight)
        }
    }
}

// MARK: - Formulas

/// Turns what the model types ("a^2 + b^2 = c^2", "sqrt(x) >= 0") into
/// pieces set like math: superscripts, subscripts and real symbols.
nonisolated enum ScreenDrawingFormulaText {

    enum PiecePosition: Equatable, Sendable {
        case normal
        case superscript
        case `subscript`
    }

    struct Piece: Equatable, Sendable {
        let text: String
        let position: PiecePosition
    }

    /// Symbols typed with plain keys.
    private static let symbolReplacements: [(typed: String, symbol: String)] = [
        ("<=", "≤"), (">=", "≥"), ("!=", "≠"), ("+-", "±"), ("->", "→"), ("~=", "≈"), ("*", "×"),
    ]

    /// Whole words that are symbols.
    private static let wordReplacements: [String: String] = [
        "sqrt": "√", "pi": "π", "theta": "θ", "alpha": "α", "beta": "β", "gamma": "γ",
        "lambda": "λ", "sigma": "σ", "mu": "μ", "delta": "δ", "Delta": "Δ", "sum": "Σ",
        "infinity": "∞", "inf": "∞", "approx": "≈", "degrees": "°",
    ]

    static func replacingSymbols(in formulaText: String) -> String {
        var replacedText = formulaText
        for replacement in symbolReplacements {
            replacedText = replacedText.replacingOccurrences(of: replacement.typed, with: replacement.symbol)
        }
        // Words only where they stand alone: "pi" but not "pin".
        var rebuiltText = ""
        var currentWord = ""
        func finishWord() {
            rebuiltText += wordReplacements[currentWord] ?? currentWord
            currentWord = ""
        }
        for character in replacedText {
            if character.isLetter {
                currentWord.append(character)
            } else {
                finishWord()
                rebuiltText.append(character)
            }
        }
        finishWord()
        return rebuiltText
    }

    /// "x^2" raises "2"; "x^{n+1}" raises "n+1"; "a_1" lowers "1". After ^
    /// or _ without braces: a run of digits, or one other character.
    static func pieces(from formulaText: String) -> [Piece] {
        let characters = Array(replacingSymbols(in: formulaText))
        var pieces: [Piece] = []
        var normalText = ""
        var characterIndex = 0
        func finishNormalText() {
            if !normalText.isEmpty {
                pieces.append(Piece(text: normalText, position: .normal))
                normalText = ""
            }
        }
        while characterIndex < characters.count {
            let character = characters[characterIndex]
            guard character == "^" || character == "_", characterIndex + 1 < characters.count else {
                normalText.append(character)
                characterIndex += 1
                continue
            }
            let position: PiecePosition = character == "^" ? .superscript : .subscript
            var raisedText = ""
            var readIndex = characterIndex + 1
            if characters[readIndex] == "{" {
                readIndex += 1
                while readIndex < characters.count && characters[readIndex] != "}" {
                    raisedText.append(characters[readIndex])
                    readIndex += 1
                }
                readIndex += 1
            } else if characters[readIndex].isNumber {
                while readIndex < characters.count && characters[readIndex].isNumber {
                    raisedText.append(characters[readIndex])
                    readIndex += 1
                }
            } else {
                raisedText.append(characters[readIndex])
                readIndex += 1
            }
            finishNormalText()
            if !raisedText.isEmpty {
                pieces.append(Piece(text: raisedText, position: position))
            }
            characterIndex = readIndex
        }
        finishNormalText()
        return pieces
    }
}
