//
//  ScreenDrawingBoard.swift
//  leanring-buddy
//
//  Whiteboard cards: for "how does X work" questions the model can open a
//  board, a white card Clicky puts on calm space of the screen, and draw a
//  small diagram on it while it talks: boxes with words (node), arrows,
//  labels, check marks, a traced line for a chart. It works without a
//  screenshot too, since explaining an idea doesn't need the screen.
//
//  The model draws in the board's own units (600 x 360, top-left origin),
//  so it never has to know where the card ends up. Clicky picks the place:
//  the calmest part of the display (least texture in the screenshot it
//  already has, never over what this reply marked), else the middle of the
//  display under the mouse.
//

import AppKit
import Foundation

// MARK: - Layout

/// Where one board sits on screen and how its units map to points.
nonisolated struct ScreenDrawingBoardLayout: Equatable, Sendable {
    /// The whole white card (AppKit global, bottom-left origin).
    let cardFrame: CGRect
    /// The part of the card the model draws in, below the title.
    let drawingAreaFrame: CGRect
    /// Points per board unit.
    let pointsPerUnit: CGFloat
    /// The display the card is on (AppKit global).
    let displayFrame: CGRect

    /// The strip along the bottom of the card, under the drawing area,
    /// where captions go one at a time (`ScreenDrawingBoardCaptionStrip`).
    var captionStripFrame: CGRect {
        let stripBottom = cardFrame.minY + ScreenDrawingBoard.cardPaddingInPoints / 2
        return CGRect(
            x: drawingAreaFrame.minX,
            y: stripBottom,
            width: drawingAreaFrame.width,
            height: max(1, drawingAreaFrame.minY - stripBottom)
        )
    }

    /// Board units (top-left origin, clamped to the board) → AppKit global.
    func appKitPoint(forBoardUnitPoint boardUnitPoint: CGPoint) -> CGPoint {
        let clampedX = min(max(0, boardUnitPoint.x), ScreenDrawingBoard.widthInUnits)
        let clampedY = min(max(0, boardUnitPoint.y), ScreenDrawingBoard.heightInUnits)
        return CGPoint(
            x: drawingAreaFrame.minX + clampedX * pointsPerUnit,
            y: drawingAreaFrame.maxY - clampedY * pointsPerUnit
        )
    }

    /// A box in board units (top-left corner, size) → AppKit global rect.
    func appKitRect(forBoardUnitRect boardUnitRect: CGRect) -> CGRect {
        let topLeftCorner = appKitPoint(forBoardUnitPoint: CGPoint(x: boardUnitRect.minX, y: boardUnitRect.minY))
        let bottomRightCorner = appKitPoint(forBoardUnitPoint: CGPoint(x: boardUnitRect.maxX, y: boardUnitRect.maxY))
        return CGRect(
            x: topLeftCorner.x,
            y: bottomRightCorner.y,
            width: max(1, bottomRightCorner.x - topLeftCorner.x),
            height: max(1, topLeftCorner.y - bottomRightCorner.y)
        )
    }
}

nonisolated enum ScreenDrawingBoard {

    /// The board's coordinate space, as the model is told.
    static let widthInUnits: CGFloat = 600
    static let heightInUnits: CGFloat = 360

    static let cardPaddingInPoints: CGFloat = 16
    /// Room for the title above the drawing area.
    static let titleHeightInPoints: CGFloat = 40
    /// Room under the drawing area for the caption strip, at one point per
    /// unit; it shrinks with the board, but not below 70%.
    static let captionStripHeightInPoints: CGFloat = 46

    static func captionStripHeight(pointsPerUnit: CGFloat) -> CGFloat {
        captionStripHeightInPoints * max(0.7, pointsPerUnit)
    }

    /// Room kept between the card and the display's edges.
    static let displayMarginInPoints: CGFloat = 24

    /// The board is drawn at one point per unit on a big display, and
    /// shrinks to at most about half of a small display's width.
    static func pointsPerUnit(forDisplaySize displaySize: CGSize) -> CGFloat {
        let widthLimitedScale = (displaySize.width * 0.5 - cardPaddingInPoints * 2) / widthInUnits
        let heightLimitedScale = (displaySize.height * 0.6 - cardPaddingInPoints * 2 - titleHeightInPoints - captionStripHeightInPoints) / heightInUnits
        return max(0.5, min(1, widthLimitedScale, heightLimitedScale))
    }

    static func cardSize(pointsPerUnit: CGFloat) -> CGSize {
        CGSize(
            width: widthInUnits * pointsPerUnit + cardPaddingInPoints * 2,
            height: heightInUnits * pointsPerUnit + cardPaddingInPoints * 2 + titleHeightInPoints
                + captionStripHeight(pointsPerUnit: pointsPerUnit)
        )
    }

    /// The layout for a card whose top-left corner sits at
    /// `cardTopLeftInDisplayPoints` (display points, top-left origin).
    static func layout(
        cardTopLeftInDisplayPoints: CGPoint,
        pointsPerUnit: CGFloat,
        displayFrame: CGRect
    ) -> ScreenDrawingBoardLayout {
        let cardSize = cardSize(pointsPerUnit: pointsPerUnit)
        let cardFrame = CGRect(
            x: displayFrame.minX + cardTopLeftInDisplayPoints.x,
            y: displayFrame.maxY - cardTopLeftInDisplayPoints.y - cardSize.height,
            width: cardSize.width,
            height: cardSize.height
        )
        let drawingAreaFrame = CGRect(
            x: cardFrame.minX + cardPaddingInPoints,
            y: cardFrame.minY + cardPaddingInPoints + captionStripHeight(pointsPerUnit: pointsPerUnit),
            width: widthInUnits * pointsPerUnit,
            height: heightInUnits * pointsPerUnit
        )
        return ScreenDrawingBoardLayout(
            cardFrame: cardFrame,
            drawingAreaFrame: drawingAreaFrame,
            pointsPerUnit: pointsPerUnit,
            displayFrame: displayFrame
        )
    }
}

// MARK: - Laying Out Named Boxes

/// One cell of a board's grid, counted from 1 (left to right, top down).
nonisolated struct ScreenDrawingBoardGridCell: Hashable, Sendable {
    let column: Int
    let row: Int
}

/// Living diagrams: the model names boxes and the links between them, and
/// Clicky does the geometry: boxes sized to their words and centered in
/// grid cells, arrows from edge to edge, so nothing overlaps or misses.
nonisolated enum ScreenDrawingBoardDiagramLayout {

    /// Used when board(...) gives no grid: three across, two down fits
    /// most "how does X work" diagrams.
    static let defaultColumnCount = 3
    static let defaultRowCount = 2
    static let largestGridSide = 6

    /// About how wide one letter of box text is, in board units (Clicky's
    /// hand at 16 pt on a 1 point per unit board).
    static let letterWidthInUnits: CGFloat = 9
    static let lineHeightInUnits: CGFloat = 21
    /// Space kept between a link's end and the box edge.
    static let linkGapInPoints: CGFloat = 6

    static func gridSize(columnCount: Int?, rowCount: Int?) -> (columnCount: Int, rowCount: Int) {
        (
            min(largestGridSide, max(1, columnCount ?? defaultColumnCount)),
            min(largestGridSide, max(1, rowCount ?? defaultRowCount))
        )
    }

    /// The cell a box goes in: the one the model named (kept on the grid),
    /// else the first free cell in reading order, else the last cell.
    static func cell(
        requestedColumn: Int?,
        requestedRow: Int?,
        usedCells: Set<ScreenDrawingBoardGridCell>,
        columnCount: Int,
        rowCount: Int
    ) -> ScreenDrawingBoardGridCell {
        if requestedColumn != nil || requestedRow != nil {
            return ScreenDrawingBoardGridCell(
                column: min(columnCount, max(1, requestedColumn ?? 1)),
                row: min(rowCount, max(1, requestedRow ?? 1))
            )
        }
        for row in 1...rowCount {
            for column in 1...columnCount {
                let candidateCell = ScreenDrawingBoardGridCell(column: column, row: row)
                if !usedCells.contains(candidateCell) {
                    return candidateCell
                }
            }
        }
        return ScreenDrawingBoardGridCell(column: columnCount, row: rowCount)
    }

    /// The box for `text` in `cell`, in board units (top-left origin):
    /// as wide as its words need (wrapping onto up to three lines), never
    /// wider or taller than its cell allows, centered in the cell.
    static func boxFrameInBoardUnits(
        text: String,
        cell: ScreenDrawingBoardGridCell,
        columnCount: Int,
        rowCount: Int,
        hasIcon: Bool = false,
        style: ScreenDrawingBoardBoxStyle = .box
    ) -> CGRect {
        if ScreenDrawingBoardPictureNode.isPicture(style: style, hasIcon: hasIcon) {
            return ScreenDrawingBoardPictureNode.frameInBoardUnits(
                text: text,
                cell: cell,
                columnCount: columnCount,
                rowCount: rowCount
            )
        }
        let cellWidth = ScreenDrawingBoard.widthInUnits / CGFloat(columnCount)
        let cellHeight = ScreenDrawingBoard.heightInUnits / CGFloat(rowCount)
        // Room between neighbouring boxes for an arrow and its name.
        let widestBox = max(60, cellWidth - 36)
        let tallestBox = max(36, cellHeight - 36)

        let textPadding: CGFloat = 28 + (hasIcon ? iconAllowanceInUnits : 0)
        let lettersPerLine = max(4, Int((widestBox - textPadding) / letterWidthInUnits))
        let letterCount = max(1, text.count)
        let lineCount = min(3, Int(ceil(Double(letterCount) / Double(lettersPerLine))))
        let lettersOnLongestLine = min(letterCount, lettersPerLine)
        var boxWidth = min(widestBox, max(96, CGFloat(lettersOnLongestLine) * letterWidthInUnits + textPadding))
        var boxHeight = min(tallestBox, max(44, CGFloat(lineCount) * lineHeightInUnits + 22))
        // Pointed and round shapes lose their corners, so their words need
        // a bigger outline (kept inside the cell).
        let growth: (width: CGFloat, height: CGFloat)
        switch style {
        case .diamond: growth = (1.4, 1.7)
        case .circle, .cloud: growth = (1.15, 1.35)
        case .database: growth = (1, 1.3)
        case .box, .pill, .document, .person: growth = (1, 1)
        }
        boxWidth = min(max(boxWidth, cellWidth - 16), boxWidth * growth.width)
        boxHeight = min(max(boxHeight, cellHeight - 16), boxHeight * growth.height)

        let cellCenter = CGPoint(
            x: (CGFloat(cell.column) - 0.5) * cellWidth,
            y: (CGFloat(cell.row) - 0.5) * cellHeight
        )
        return CGRect(
            x: cellCenter.x - boxWidth / 2,
            y: cellCenter.y - boxHeight / 2,
            width: boxWidth,
            height: boxHeight
        )
    }

    /// Where the straight line from `rect`'s center toward `targetPoint`
    /// leaves the rect, pushed `gap` further out.
    static func pointOnEdge(of rect: CGRect, toward targetPoint: CGPoint, gap: CGFloat) -> CGPoint {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let deltaX = targetPoint.x - center.x
        let deltaY = targetPoint.y - center.y
        let distance = hypot(deltaX, deltaY)
        guard distance > 0.001 else { return center }
        let horizontalReach = deltaX == 0 ? CGFloat.infinity : (rect.width / 2) / abs(deltaX)
        let verticalReach = deltaY == 0 ? CGFloat.infinity : (rect.height / 2) / abs(deltaY)
        let reachToEdge = min(horizontalReach, verticalReach)
        let gapAlongLine = gap / distance
        return CGPoint(
            x: center.x + deltaX * (reachToEdge + gapAlongLine),
            y: center.y + deltaY * (reachToEdge + gapAlongLine)
        )
    }

    /// A link from box to box: from the edge of the first facing the
    /// second to the edge of the second facing the first.
    static func linkEndpoints(from fromRect: CGRect, to toRect: CGRect, gap: CGFloat = linkGapInPoints) -> (start: CGPoint, end: CGPoint) {
        (
            pointOnEdge(of: fromRect, toward: CGPoint(x: toRect.midX, y: toRect.midY), gap: gap),
            pointOnEdge(of: toRect, toward: CGPoint(x: fromRect.midX, y: fromRect.midY), gap: gap)
        )
    }

    /// Finds a box by the name the model used: exactly, ignoring case and
    /// spaces, then by the words shown in it (models sometimes link by
    /// the box's text instead of its name).
    static func boxName(
        matching requestedName: String,
        namesInOrder: [String],
        textsByName: [String: String]
    ) -> String? {
        func simplified(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let simplifiedRequestedName = simplified(requestedName)
        guard !simplifiedRequestedName.isEmpty else { return nil }
        if let exactName = namesInOrder.first(where: { simplified($0) == simplifiedRequestedName }) {
            return exactName
        }
        return namesInOrder.first { boxName in
            textsByName[boxName].map { simplified($0) == simplifiedRequestedName } ?? false
        }
    }
}

// MARK: - Box Shapes, Icons, Groups And Routes

/// What a box on the board looks like. The model names it with
/// `shape: "database"`; anything unknown is a plain box.
nonisolated enum ScreenDrawingBoardBoxStyle: String, Equatable, Sendable, CaseIterable {
    case box
    case pill
    case circle
    case diamond
    case cloud
    case database
    case document
    case person

    static func named(_ styleName: String?) -> ScreenDrawingBoardBoxStyle {
        guard let styleName else { return .box }
        let simplifiedStyleName = styleName.lowercased().filter { $0.isLetter }
        if let exactStyle = ScreenDrawingBoardBoxStyle(rawValue: simplifiedStyleName) {
            return exactStyle
        }
        switch simplifiedStyleName {
        case "rounded", "capsule", "step", "action": return .pill
        case "oval", "ellipse", "dot", "node": return .circle
        case "decision", "choice", "question", "rhombus": return .diamond
        case "internet", "web", "online", "network": return .cloud
        case "db", "storage", "store", "table", "data", "cylinder": return .database
        case "doc", "file", "page", "paper", "note": return .document
        case "user", "you", "human", "people", "actor": return .person
        default: return .box
        }
    }

    /// The icon a style brings by itself when the model gives none.
    var defaultIconWord: String? {
        switch self {
        case .person: return "person"
        case .cloud: return "cloud"
        case .database: return "database"
        case .document: return "file"
        default: return nil
        }
    }
}

/// Small icons inside boxes: plain words the model may use, mapped to SF
/// Symbols that ship with macOS.
nonisolated enum ScreenDrawingBoardIcons {
    static let symbolNamesByWord: [String: String] = [
        "person": "person.fill", "user": "person.fill", "you": "person.fill",
        "people": "person.2.fill", "team": "person.2.fill",
        "server": "server.rack", "computer": "desktopcomputer", "mac": "desktopcomputer",
        "laptop": "laptopcomputer", "phone": "iphone", "mobile": "iphone", "app": "app.fill",
        "browser": "safari", "web": "globe", "globe": "globe", "internet": "globe",
        "cloud": "cloud.fill", "database": "cylinder.split.1x2", "db": "cylinder.split.1x2", "storage": "externaldrive.fill",
        "file": "doc.fill", "doc": "doc.fill", "document": "doc.fill", "folder": "folder.fill",
        "lock": "lock.fill", "secure": "lock.fill", "key": "key.fill", "password": "key.fill", "shield": "checkmark.shield.fill",
        "mail": "envelope.fill", "email": "envelope.fill", "message": "bubble.left.fill", "chat": "bubble.left.fill",
        "settings": "gearshape.fill", "gear": "gearshape.fill", "code": "chevron.left.forwardslash.chevron.right",
        "cart": "cart.fill", "shop": "cart.fill", "money": "dollarsign.circle.fill", "payment": "creditcard.fill", "card": "creditcard.fill",
        "wifi": "wifi", "router": "wifi.router.fill", "network": "network", "signal": "antenna.radiowaves.left.and.right",
        "clock": "clock.fill", "time": "clock.fill", "calendar": "calendar",
        "bolt": "bolt.fill", "fast": "bolt.fill", "power": "bolt.fill", "battery": "battery.100",
        "chart": "chart.bar.fill", "graph": "chart.line.uptrend.xyaxis", "search": "magnifyingglass",
        "image": "photo.fill", "photo": "photo.fill", "picture": "photo.fill", "landscape": "photo.fill", "mountain": "photo.fill", "video": "play.rectangle.fill", "music": "music.note",
        "brain": "brain.head.profile", "ai": "sparkles", "idea": "lightbulb.fill", "book": "book.fill",
        "home": "house.fill", "house": "house.fill", "location": "mappin.and.ellipse", "map": "map.fill",
        "check": "checkmark.circle.fill", "warning": "exclamationmark.triangle.fill", "error": "xmark.octagon.fill",
        "download": "arrow.down.circle.fill", "upload": "arrow.up.circle.fill", "sync": "arrow.triangle.2.circlepath",
        "printer": "printer.fill", "camera": "camera.fill", "mic": "mic.fill", "speaker": "speaker.wave.2.fill",
        "sun": "sun.max.fill", "light": "sun.max.fill", "sunlight": "sun.max.fill", "day": "sun.max.fill",
        "bulb": "lightbulb.fill", "lightbulb": "lightbulb.fill", "lamp": "lightbulb.fill", "moon": "moon.fill", "night": "moon.fill", "star": "star.fill",
        "aperture": "camera.aperture", "lens": "camera.aperture", "shutter": "camera.aperture", "eye": "eye.fill", "see": "eye.fill",
        "water": "drop.fill", "drop": "drop.fill", "rain": "cloud.rain.fill", "snow": "snowflake", "wind": "wind",
        "leaf": "leaf.fill", "plant": "leaf.fill", "tree": "tree.fill", "flower": "camera.macro",
        "fire": "flame.fill", "heat": "flame.fill", "flame": "flame.fill", "energy": "bolt.fill",
        "heart": "heart.fill", "love": "heart.fill", "health": "heart.fill", "bird": "bird.fill", "heron": "bird.fill", "fish": "fish.fill", "animal": "pawprint.fill",
        "earth": "globe.americas.fill", "world": "globe.americas.fill", "planet": "globe.americas.fill",
        "atom": "atom", "science": "atom", "lab": "flask.fill", "flask": "flask.fill", "temperature": "thermometer.medium",
        "car": "car.fill", "plane": "airplane", "train": "tram.fill", "bike": "bicycle", "truck": "box.truck.fill", "package": "shippingbox.fill", "box": "shippingbox.fill",
        "bank": "building.columns.fill", "building": "building.2.fill", "factory": "building.2.fill", "school": "graduationcap.fill",
        "sound": "waveform", "wave": "waveform", "voice": "waveform", "puzzle": "puzzlepiece.fill", "gift": "gift.fill",
        "trash": "trash.fill", "bug": "ladybug.fill", "list": "list.bullet", "screen": "display", "monitor": "display",
        "game": "gamecontroller.fill", "ticket": "ticket.fill", "food": "fork.knife", "coffee": "cup.and.saucer.fill",
    ]

    /// The SF Symbol for an icon word, or the word itself when it already
    /// looks like a symbol name ("tray.full"). Nil for nothing usable.
    static func symbolName(forIconWord iconWord: String?) -> String? {
        guard let iconWord else { return nil }
        let trimmedIconWord = iconWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedIconWord.isEmpty else { return nil }
        if let mappedSymbolName = symbolNamesByWord[trimmedIconWord] {
            return mappedSymbolName
        }
        if trimmedIconWord.contains(".") && !trimmedIconWord.contains(" ") {
            return trimmedIconWord
        }
        // "the server" or "servers" still find "server".
        let iconWords = trimmedIconWord.split(separator: " ").map(String.init)
        for word in iconWords.reversed() {
            if let mappedSymbolName = symbolNamesByWord[word] ?? symbolNamesByWord[String(word.dropLast())] {
                return mappedSymbolName
            }
        }
        return nil
    }
}

/// The explainer look: a box with an icon is drawn as a big picture with
/// its name written under it, like a teacher's sketch (a sun, a lens, a
/// photo), with no outline around it. Decisions keep their diamond.
nonisolated enum ScreenDrawingBoardPictureNode {

    /// The picture's size on a full-size board, in board units.
    static let pictureSizeInUnits: CGFloat = 84
    /// Space between the picture and its name.
    static let nameGapInUnits: CGFloat = 8

    static func isPicture(style: ScreenDrawingBoardBoxStyle, hasIcon: Bool) -> Bool {
        hasIcon && style != .diamond
    }

    /// As wide as the name needs (up to three lines), as tall as the
    /// picture plus the name, kept inside its cell and centered in it.
    static func frameInBoardUnits(
        text: String,
        cell: ScreenDrawingBoardGridCell,
        columnCount: Int,
        rowCount: Int
    ) -> CGRect {
        let cellWidth = ScreenDrawingBoard.widthInUnits / CGFloat(columnCount)
        let cellHeight = ScreenDrawingBoard.heightInUnits / CGFloat(rowCount)
        let widestFrame = max(60, cellWidth - 36)
        let tallestFrame = max(36, cellHeight - 36)
        let sidePadding: CGFloat = 16
        let letterWidth = ScreenDrawingBoardDiagramLayout.letterWidthInUnits
        let lettersPerLine = max(4, Int((widestFrame - sidePadding) / letterWidth))
        let letterCount = max(1, text.count)
        let lineCount = min(3, Int(ceil(Double(letterCount) / Double(lettersPerLine))))
        let lettersOnLongestLine = min(letterCount, lettersPerLine)
        let frameWidth = min(widestFrame, max(96, CGFloat(lettersOnLongestLine) * letterWidth + sidePadding))
        let nameHeight = CGFloat(lineCount) * ScreenDrawingBoardDiagramLayout.lineHeightInUnits
        let frameHeight = min(tallestFrame, pictureSizeInUnits + nameGapInUnits + nameHeight + 6)
        let cellCenter = CGPoint(
            x: (CGFloat(cell.column) - 0.5) * cellWidth,
            y: (CGFloat(cell.row) - 0.5) * cellHeight
        )
        return CGRect(
            x: cellCenter.x - frameWidth / 2,
            y: cellCenter.y - frameHeight / 2,
            width: frameWidth,
            height: frameHeight
        )
    }

    /// Where the picture and the name go inside a picture box (view
    /// coordinates, y down): the name along the bottom, the picture a
    /// square centered in the room above it, at most two thirds of the
    /// box's height so it shrinks with a small board.
    static func parts(of rect: CGRect, nameHeight: CGFloat, gap: CGFloat) -> (picture: CGRect, name: CGRect) {
        let nameRect = CGRect(x: rect.minX, y: rect.maxY - nameHeight, width: rect.width, height: nameHeight)
        let roomAbove = max(0, nameRect.minY - gap - rect.minY)
        let pictureSize = max(12, min(rect.width, roomAbove, rect.height * 0.66))
        let pictureRect = CGRect(
            x: rect.midX - pictureSize / 2,
            y: rect.minY + (roomAbove - pictureSize) / 2,
            width: pictureSize,
            height: pictureSize
        )
        return (pictureRect, nameRect)
    }

    /// Pictures of things with a natural color get it (a yellow sun, a
    /// green leaf); everything else is drawn in Clicky's navy ink. A hex
    /// color, or nil for navy.
    static func naturalColorHex(forSymbolName symbolName: String) -> String? {
        let warmSymbols = ["sun", "lightbulb", "star", "bolt", "sparkles"]
        if warmSymbols.contains(where: { symbolName.hasPrefix($0) }) { return "#F2A93B" }
        if symbolName.hasPrefix("flame") { return "#F47230" }
        if ["leaf", "tree", "camera.macro"].contains(where: { symbolName.hasPrefix($0) }) { return "#2E9E5B" }
        if ["drop", "cloud.rain", "snowflake", "fish"].contains(where: { symbolName.hasPrefix($0) }) { return "#3380FF" }
        if symbolName.hasPrefix("heart") || symbolName.hasPrefix("ladybug") { return "#E5484D" }
        return nil
    }

    /// Where Clicky's cursor flies while it talks about a box on the board:
    /// just inside its right edge, a little above the middle (AppKit
    /// coordinates, y up). The overlay sets the cursor 8 pt right and 12 pt
    /// below its target, so it lands by the picture's lower right, like in
    /// the launch video, without covering the picture or its name.
    static func cursorSpot(besideBoxFrame boxFrame: CGRect) -> CGPoint {
        CGPoint(x: boxFrame.maxX - 4, y: boxFrame.midY + boxFrame.height * 0.1)
    }
}

/// How a picture on the board looks: as drawn, or faded (a dark photo, a
/// closed lens), so a change(...) can brighten it while Clicky explains.
nonisolated enum ScreenDrawingBoardPictureLook: String, Equatable, Sendable {
    case normal
    case dim

    /// The words models use for each look; nil for anything else.
    static func named(_ lookWord: String?) -> ScreenDrawingBoardPictureLook? {
        guard let lookWord = lookWord?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !lookWord.isEmpty else {
            return nil
        }
        let dimWords: Set<String> = ["dim", "dark", "darker", "faded", "fade", "off", "closed", "low", "gray", "grey", "shadow", "dull"]
        let normalWords: Set<String> = ["normal", "bright", "brighter", "lit", "on", "open", "full", "light", "clear", "sunny", "vivid"]
        if dimWords.contains(lookWord) { return .dim }
        if normalWords.contains(lookWord) { return .normal }
        return nil
    }

    /// How strongly the picture is drawn.
    var pictureOpacity: Double {
        switch self {
        case .normal: return 1
        case .dim: return 0.3
        }
    }
}

/// A box changing in place (change("lens", "f/2")): the old look fades out
/// over the first part while the new one pops in and its name is written
/// in again, so the change reads as one movement, without a bounce.
nonisolated enum ScreenDrawingBoardChangeTiming {
    static let durationInSeconds: TimeInterval = 0.9
    /// The old look is gone by this fraction of the change.
    static let oldShapeFadeFraction: Double = 0.4
    /// The new look starts here, overlapping the fade a little.
    static let newShapeStartFraction: Double = 0.25

    /// 0 when the change starts, 1 when it is done.
    static func progress(secondsSinceChange: TimeInterval) -> Double {
        min(1, max(0, secondsSinceChange / durationInSeconds))
    }

    static func oldShapeOpacity(changeProgress: Double) -> Double {
        max(0, 1 - changeProgress / oldShapeFadeFraction)
    }

    /// The new look's reveal (picture pop, then its name written in).
    static func newShapeRevealProgress(changeProgress: Double) -> Double {
        min(1, max(0, (changeProgress - newShapeStartFraction) / (1 - newShapeStartFraction)))
    }
}

nonisolated extension ScreenDrawingBoardDiagramLayout {

    /// Room an icon takes beside a box's words, in board units.
    static let iconAllowanceInUnits: CGFloat = 26

    /// A group drawn around boxes ("your Mac", "the internet"): their
    /// frames together with room around them and for the group's name
    /// above them. `isTopEdgeAtMaxY` is true in AppKit coordinates
    /// (y up), where the name's room goes at maxY.
    static func groupFrame(aroundBoxFrames boxFrames: [CGRect], isTopEdgeAtMaxY: Bool) -> CGRect? {
        guard let firstBoxFrame = boxFrames.first else { return nil }
        let unionOfBoxes = boxFrames.dropFirst().reduce(firstBoxFrame) { $0.union($1) }
        let paddedFrame = unionOfBoxes.insetBy(dx: -14, dy: -14)
        let roomForName: CGFloat = 20
        if isTopEdgeAtMaxY {
            return CGRect(x: paddedFrame.minX, y: paddedFrame.minY, width: paddedFrame.width, height: paddedFrame.height + roomForName)
        }
        return CGRect(x: paddedFrame.minX, y: paddedFrame.minY - roomForName, width: paddedFrame.width, height: paddedFrame.height + roomForName)
    }

    /// True when the segment passes through `rect` (sampled finely enough
    /// for boxes tens of points across).
    static func segment(from startPoint: CGPoint, to endPoint: CGPoint, crosses rect: CGRect) -> Bool {
        let sampleCount = 60
        for sampleIndex in 0...sampleCount {
            let fraction = CGFloat(sampleIndex) / CGFloat(sampleCount)
            let samplePoint = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * fraction,
                y: startPoint.y + (endPoint.y - startPoint.y) * fraction
            )
            if rect.contains(samplePoint) {
                return true
            }
        }
        return false
    }

    static func route(_ routePoints: [CGPoint], crossesAny rects: [CGRect]) -> Bool {
        guard routePoints.count >= 2 else { return false }
        for pointIndex in 0..<(routePoints.count - 1) {
            for rect in rects where segment(from: routePoints[pointIndex], to: routePoints[pointIndex + 1], crosses: rect) {
                return true
            }
        }
        return false
    }

    /// The line a link follows from box to box: straight when nothing is
    /// in the way, else one bend (across then down, or down then across),
    /// else around the other boxes on whichever side is clear. Works in
    /// any coordinates whose axes are horizontal and vertical.
    static func linkRoute(
        from fromRect: CGRect,
        to toRect: CGRect,
        avoiding otherBoxFrames: [CGRect],
        gap: CGFloat = linkGapInPoints
    ) -> [CGPoint] {
        // The two linked boxes, shrunk a hair so a line starting on their
        // edge doesn't count as crossing them.
        let obstacleFrames = otherBoxFrames.map { $0.insetBy(dx: -4, dy: -4) }
            + [fromRect.insetBy(dx: 1, dy: 1), toRect.insetBy(dx: 1, dy: 1)]

        let straightEnds = linkEndpoints(from: fromRect, to: toRect, gap: gap)
        let straightRoute = [straightEnds.start, straightEnds.end]
        if !route(straightRoute, crossesAny: otherBoxFrames.map { $0.insetBy(dx: -4, dy: -4) }) {
            return straightRoute
        }

        let goesRight = toRect.midX >= fromRect.midX
        let goesUp = toRect.midY >= fromRect.midY
        // Across first: leave from the side, bend above or below the target.
        let acrossThenDown = [
            CGPoint(x: goesRight ? fromRect.maxX + gap : fromRect.minX - gap, y: fromRect.midY),
            CGPoint(x: toRect.midX, y: fromRect.midY),
            CGPoint(x: toRect.midX, y: goesUp ? toRect.minY - gap : toRect.maxY + gap),
        ]
        // Down first: leave from the top or bottom, come in from the side.
        let downThenAcross = [
            CGPoint(x: fromRect.midX, y: goesUp ? fromRect.maxY + gap : fromRect.minY - gap),
            CGPoint(x: fromRect.midX, y: toRect.midY),
            CGPoint(x: goesRight ? toRect.minX - gap : toRect.maxX + gap, y: toRect.midY),
        ]
        for candidateRoute in [acrossThenDown, downThenAcross] where !route(candidateRoute, crossesAny: obstacleFrames) {
            return candidateRoute
        }

        // Around: out of the top (or bottom) of both boxes, along a lane
        // clear of every box in between.
        let everyBox = otherBoxFrames + [fromRect, toRect]
        let highestTop = everyBox.map(\.maxY).max() ?? fromRect.maxY
        let lowestBottom = everyBox.map(\.minY).min() ?? fromRect.minY
        let laneAbove = [
            CGPoint(x: fromRect.midX, y: fromRect.maxY + gap),
            CGPoint(x: fromRect.midX, y: highestTop + 16),
            CGPoint(x: toRect.midX, y: highestTop + 16),
            CGPoint(x: toRect.midX, y: toRect.maxY + gap),
        ]
        let laneBelow = [
            CGPoint(x: fromRect.midX, y: fromRect.minY - gap),
            CGPoint(x: fromRect.midX, y: lowestBottom - 16),
            CGPoint(x: toRect.midX, y: lowestBottom - 16),
            CGPoint(x: toRect.midX, y: toRect.minY - gap),
        ]
        for candidateRoute in [laneAbove, laneBelow] where !route(candidateRoute, crossesAny: obstacleFrames) {
            return candidateRoute
        }
        return straightRoute
    }

    /// The point `fraction` (0 to 1) of the way along a route, by length.
    static func point(atFraction fraction: CGFloat, along routePoints: [CGPoint]) -> CGPoint {
        guard let firstPoint = routePoints.first else { return .zero }
        guard routePoints.count >= 2 else { return firstPoint }
        var segmentLengths: [CGFloat] = []
        for pointIndex in 0..<(routePoints.count - 1) {
            segmentLengths.append(hypot(routePoints[pointIndex + 1].x - routePoints[pointIndex].x, routePoints[pointIndex + 1].y - routePoints[pointIndex].y))
        }
        let totalLength = segmentLengths.reduce(0, +)
        guard totalLength > 0 else { return firstPoint }
        var remainingLength = min(1, max(0, fraction)) * totalLength
        for (segmentIndex, segmentLength) in segmentLengths.enumerated() {
            if remainingLength <= segmentLength || segmentIndex == segmentLengths.count - 1 {
                let segmentFraction = segmentLength > 0 ? min(1, remainingLength / segmentLength) : 0
                let segmentStart = routePoints[segmentIndex]
                let segmentEnd = routePoints[segmentIndex + 1]
                return CGPoint(
                    x: segmentStart.x + (segmentEnd.x - segmentStart.x) * segmentFraction,
                    y: segmentStart.y + (segmentEnd.y - segmentStart.y) * segmentFraction
                )
            }
            remainingLength -= segmentLength
        }
        return routePoints[routePoints.count - 1]
    }
}

// MARK: - Flow Timing

/// How a flowing dot and a lit-up box change over their mark's reveal
/// (0 → 1), so the overlay can draw any frame from the time alone.
nonisolated enum ScreenDrawingFlowTiming {
    static let tripCount = 2
    static let secondsPerTrip: TimeInterval = 1.1
    /// After the last trip the box it reached stays lit, then fades.
    static let secondsAfterLastTrip: TimeInterval = 0.7
    static var flowDurationInSeconds: TimeInterval {
        Double(tripCount) * secondsPerTrip + secondsAfterLastTrip
    }
    static let boxGlowDurationInSeconds: TimeInterval = 2.4

    /// How far along the link the dot is (0 at the start box, 1 at the
    /// end), eased so it sets off and arrives gently. Nil once the trips
    /// are over.
    static func dotTravelFraction(atRevealProgress revealProgress: Double) -> CGFloat? {
        let elapsedSeconds = min(1, max(0, revealProgress)) * flowDurationInSeconds
        let travelSeconds = Double(tripCount) * secondsPerTrip
        guard elapsedSeconds < travelSeconds else { return nil }
        let tripFraction = elapsedSeconds.truncatingRemainder(dividingBy: secondsPerTrip) / secondsPerTrip
        let easedFraction = tripFraction * tripFraction * (3 - 2 * tripFraction)
        return CGFloat(easedFraction)
    }

    /// How lit the box the dot goes to is: rising as the dot comes in,
    /// full when it arrives, fading after.
    static func destinationGlowStrength(atRevealProgress revealProgress: Double) -> Double {
        let elapsedSeconds = min(1, max(0, revealProgress)) * flowDurationInSeconds
        var strongestGlow: Double = 0
        for tripNumber in 1...tripCount {
            let arrivalSeconds = Double(tripNumber) * secondsPerTrip
            let secondsFromArrival = elapsedSeconds - arrivalSeconds
            let glow: Double
            if secondsFromArrival >= -0.25 && secondsFromArrival < 0 {
                glow = (secondsFromArrival + 0.25) / 0.25
            } else if secondsFromArrival >= 0 && secondsFromArrival < secondsAfterLastTrip {
                glow = 1 - secondsFromArrival / secondsAfterLastTrip
            } else {
                glow = 0
            }
            strongestGlow = max(strongestGlow, glow)
        }
        return revealProgress >= 1 ? 0 : strongestGlow
    }

    /// focus("name"): up quickly, held while it is talked about, then down.
    static func boxGlowStrength(atRevealProgress revealProgress: Double) -> Double {
        guard revealProgress > 0, revealProgress < 1 else { return 0 }
        let elapsedSeconds = revealProgress * boxGlowDurationInSeconds
        if elapsedSeconds < 0.25 {
            return elapsedSeconds / 0.25
        }
        let fadeStartSeconds = boxGlowDurationInSeconds - 0.6
        if elapsedSeconds > fadeStartSeconds {
            return max(0, 1 - (elapsedSeconds - fadeStartSeconds) / 0.6)
        }
        return 1
    }
}

// MARK: - Finding Calm Space

/// How busy each part of a display looks: one value per square cell
/// (display points, top-left origin), higher = more going on (text, edges,
/// pictures). Plain backgrounds are near zero.
nonisolated struct ScreenBusynessGrid: Equatable, Sendable {
    let columnCount: Int
    let rowCount: Int
    let cellSizeInPoints: CGFloat
    /// Row by row from the top.
    let busynessValues: [Double]

    func busyness(column: Int, row: Int) -> Double {
        busynessValues[row * columnCount + column]
    }
}

nonisolated enum ScreenDrawingBoardPlacement {

    /// Cells of this size are scored for busyness.
    static let cellSizeInPoints: CGFloat = 16

    /// The top-left corner (display points, top-left origin) for a card of
    /// `cardSize` on a display of `displaySize`: the place where the card
    /// covers the least busy screen and none of `occupiedAreas` (display
    /// points, top-left origin), nearest `preferredCenter` among equally
    /// calm places.
    static func bestCardTopLeft(
        cardSize: CGSize,
        displaySize: CGSize,
        busynessGrid: ScreenBusynessGrid?,
        occupiedAreas: [CGRect],
        preferredCenter: CGPoint
    ) -> CGPoint {
        let margin = ScreenDrawingBoard.displayMarginInPoints
        let highestOriginX = max(margin, displaySize.width - margin - cardSize.width)
        let highestOriginY = max(margin, displaySize.height - margin - cardSize.height)
        let stepInPoints = cellSizeInPoints

        // Busyness summed over any block of cells in constant time.
        let cumulativeBusyness = busynessGrid.map(CumulativeBusyness.init(grid:))

        var bestTopLeft = CGPoint(
            x: min(max(margin, preferredCenter.x - cardSize.width / 2), highestOriginX),
            y: min(max(margin, preferredCenter.y - cardSize.height / 2), highestOriginY)
        )
        var bestCost = Double.infinity

        var candidateY = margin
        while candidateY <= highestOriginY + 0.5 {
            var candidateX = margin
            while candidateX <= highestOriginX + 0.5 {
                let candidateFrame = CGRect(x: candidateX, y: candidateY, width: cardSize.width, height: cardSize.height)
                var candidateCost: Double = 0
                if let cumulativeBusyness, let busynessGrid {
                    candidateCost += cumulativeBusyness.averageBusyness(over: candidateFrame, grid: busynessGrid)
                }
                // Covering something this reply marked is never worth it.
                for occupiedArea in occupiedAreas where candidateFrame.intersects(occupiedArea.insetBy(dx: -12, dy: -12)) {
                    let overlap = candidateFrame.intersection(occupiedArea.insetBy(dx: -12, dy: -12))
                    candidateCost += 1_000 + Double(overlap.width * overlap.height) / 100
                }
                // A tiny pull toward the preferred spot breaks ties.
                let distanceFromPreferredCenter = hypot(candidateFrame.midX - preferredCenter.x, candidateFrame.midY - preferredCenter.y)
                candidateCost += Double(distanceFromPreferredCenter) * 0.0005
                if candidateCost < bestCost {
                    bestCost = candidateCost
                    bestTopLeft = candidateFrame.origin
                }
                candidateX += stepInPoints
            }
            candidateY += stepInPoints
        }
        return bestTopLeft
    }

    /// Busyness from a grayscale picture of `pictureRegionInDisplayPoints`
    /// (one pixel per `pointsPerPixel` points): the spread of brightness in
    /// each cell. Cells the picture doesn't show get the median, so the
    /// card is neither drawn to nor pushed away from what wasn't seen.
    static func busynessGrid(
        grayscalePicture: GrayscalePixelBuffer,
        pointsPerPixel: CGFloat,
        pictureRegionInDisplayPoints: CGRect,
        displaySize: CGSize
    ) -> ScreenBusynessGrid {
        let columnCount = max(1, Int(ceil(displaySize.width / cellSizeInPoints)))
        let rowCount = max(1, Int(ceil(displaySize.height / cellSizeInPoints)))
        let summedAreaTables = SummedAreaTables(picture: grayscalePicture)
        var busynessValues = [Double?](repeating: nil, count: columnCount * rowCount)

        for row in 0..<rowCount {
            for column in 0..<columnCount {
                let cellFrame = CGRect(
                    x: CGFloat(column) * cellSizeInPoints,
                    y: CGFloat(row) * cellSizeInPoints,
                    width: cellSizeInPoints,
                    height: cellSizeInPoints
                )
                let visibleCellFrame = cellFrame.intersection(pictureRegionInDisplayPoints)
                guard !visibleCellFrame.isNull, visibleCellFrame.width >= cellSizeInPoints / 2,
                      visibleCellFrame.height >= cellSizeInPoints / 2 else { continue }
                let pixelX = Int((visibleCellFrame.minX - pictureRegionInDisplayPoints.minX) / pointsPerPixel)
                let pixelY = Int((visibleCellFrame.minY - pictureRegionInDisplayPoints.minY) / pointsPerPixel)
                let pixelWidth = min(grayscalePicture.width - pixelX, max(1, Int(visibleCellFrame.width / pointsPerPixel)))
                let pixelHeight = min(grayscalePicture.height - pixelY, max(1, Int(visibleCellFrame.height / pointsPerPixel)))
                guard pixelX >= 0, pixelY >= 0, pixelWidth > 0, pixelHeight > 0 else { continue }
                let cellSums = summedAreaTables.sums(x: pixelX, y: pixelY, width: pixelWidth, height: pixelHeight)
                let pixelCount = Double(pixelWidth * pixelHeight)
                let meanBrightness = cellSums.sum / pixelCount
                let brightnessVariance = max(0, cellSums.sumOfSquares / pixelCount - meanBrightness * meanBrightness)
                busynessValues[row * columnCount + column] = brightnessVariance.squareRoot()
            }
        }

        let knownValues = busynessValues.compactMap { $0 }.sorted()
        let medianBusyness = knownValues.isEmpty ? 0 : knownValues[knownValues.count / 2]
        return ScreenBusynessGrid(
            columnCount: columnCount,
            rowCount: rowCount,
            cellSizeInPoints: cellSizeInPoints,
            busynessValues: busynessValues.map { $0 ?? medianBusyness }
        )
    }

    /// Prefix sums over the grid, so any block's total is four lookups.
    nonisolated private struct CumulativeBusyness {
        let tableWidth: Int
        let sums: [Double]

        init(grid: ScreenBusynessGrid) {
            tableWidth = grid.columnCount + 1
            var sums = [Double](repeating: 0, count: (grid.columnCount + 1) * (grid.rowCount + 1))
            for row in 0..<grid.rowCount {
                var rowSum: Double = 0
                for column in 0..<grid.columnCount {
                    rowSum += grid.busyness(column: column, row: row)
                    let tableIndex = (row + 1) * (grid.columnCount + 1) + column + 1
                    sums[tableIndex] = sums[tableIndex - (grid.columnCount + 1)] + rowSum
                }
            }
            self.sums = sums
        }

        func averageBusyness(over frameInDisplayPoints: CGRect, grid: ScreenBusynessGrid) -> Double {
            let firstColumn = max(0, min(grid.columnCount, Int(frameInDisplayPoints.minX / grid.cellSizeInPoints)))
            let lastColumn = max(firstColumn, min(grid.columnCount, Int(ceil(frameInDisplayPoints.maxX / grid.cellSizeInPoints))))
            let firstRow = max(0, min(grid.rowCount, Int(frameInDisplayPoints.minY / grid.cellSizeInPoints)))
            let lastRow = max(firstRow, min(grid.rowCount, Int(ceil(frameInDisplayPoints.maxY / grid.cellSizeInPoints))))
            let cellCount = (lastColumn - firstColumn) * (lastRow - firstRow)
            guard cellCount > 0 else { return 0 }
            let total = sums[lastRow * tableWidth + lastColumn]
                - sums[firstRow * tableWidth + lastColumn]
                - sums[lastRow * tableWidth + firstColumn]
                + sums[firstRow * tableWidth + firstColumn]
            return total / Double(cellCount)
        }
    }
}

// MARK: - Placing a Board on Screen

@MainActor
enum ScreenDrawingBoardPlacer {

    /// Where a new board goes: on the screenshot's display when there is
    /// one (calmest part, away from `occupiedFramesInAppKit`), else in the
    /// middle of the display under the mouse.
    static func layoutForNewBoard(
        screenCapture: CompanionScreenCapture?,
        occupiedFramesInAppKit: [CGRect]
    ) async -> ScreenDrawingBoardLayout {
        let displayFrame: CGRect
        if let screenCapture {
            displayFrame = screenCapture.displayFrame
        } else {
            let mouseLocation = NSEvent.mouseLocation
            displayFrame = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })?.frame
                ?? NSScreen.main?.frame
                ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let displaySize = displayFrame.size
        let pointsPerUnit = ScreenDrawingBoard.pointsPerUnit(forDisplaySize: displaySize)
        let cardSize = ScreenDrawingBoard.cardSize(pointsPerUnit: pointsPerUnit)
        let calmestSpot = await calmestTopLeft(
            cardSize: cardSize,
            displayFrame: displayFrame,
            screenCapture: screenCapture,
            occupiedFramesInAppKit: occupiedFramesInAppKit,
            preferredCenterInDisplayPoints: CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)
        )
        let cardTopLeft = calmestSpot.topLeftInDisplayPoints
        print("✏️ Screen drawing: board placed at \(Int(cardTopLeft.x)), \(Int(cardTopLeft.y)) on a \(Int(displaySize.width))x\(Int(displaySize.height)) display (\(calmestSpot.sawTheScreen ? "calmest space" : "no screenshot, centered"))")
        return ScreenDrawingBoard.layout(
            cardTopLeftInDisplayPoints: cardTopLeft,
            pointsPerUnit: pointsPerUnit,
            displayFrame: displayFrame
        )
    }

    /// The top-left corner (display points, top-left origin) of the calmest
    /// spot for a card of `cardSize` on `displayFrame`, away from
    /// `occupiedFramesInAppKit`, gently pulled toward
    /// `preferredCenterInDisplayPoints`. Without a screenshot of that
    /// display, the spot nearest the preferred center that covers nothing.
    /// Shared by whiteboards and the callouts' legend.
    static func calmestTopLeft(
        cardSize: CGSize,
        displayFrame: CGRect,
        screenCapture: CompanionScreenCapture?,
        occupiedFramesInAppKit: [CGRect],
        preferredCenterInDisplayPoints: CGPoint
    ) async -> (topLeftInDisplayPoints: CGPoint, sawTheScreen: Bool) {
        let displaySize = displayFrame.size

        func displayPointsRect(forAppKitRect appKitRect: CGRect) -> CGRect {
            CGRect(
                x: appKitRect.minX - displayFrame.minX,
                y: displayFrame.maxY - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
        }
        let occupiedAreas = occupiedFramesInAppKit
            .filter { $0.intersects(displayFrame) }
            .map(displayPointsRect(forAppKitRect:))

        var busynessGrid: ScreenBusynessGrid?
        if let screenCapture, let sharpestPicture = ScreenDrawingTextLineReader.sharpestPicture(of: screenCapture) {
            let pictureBox = SkillPictureBox(image: sharpestPicture.picture)
            let pictureRegion = sharpestPicture.regionInDisplayPoints
            busynessGrid = await Task.detached(priority: .userInitiated) { () -> ScreenBusynessGrid? in
                // Four points per pixel is plenty to tell text from plain
                // background, and fast.
                let pointsPerPixel: CGFloat = 4
                guard let grayscalePicture = GrayscalePixelBuffer.make(
                    from: pictureBox.image,
                    width: max(1, Int(pictureRegion.width / pointsPerPixel)),
                    height: max(1, Int(pictureRegion.height / pointsPerPixel))
                ) else { return nil }
                return ScreenDrawingBoardPlacement.busynessGrid(
                    grayscalePicture: grayscalePicture,
                    pointsPerPixel: pointsPerPixel,
                    pictureRegionInDisplayPoints: pictureRegion,
                    displaySize: displaySize
                )
            }.value
        }

        let cardTopLeft = ScreenDrawingBoardPlacement.bestCardTopLeft(
            cardSize: cardSize,
            displaySize: displaySize,
            busynessGrid: busynessGrid,
            occupiedAreas: occupiedAreas,
            preferredCenter: preferredCenterInDisplayPoints
        )
        return (cardTopLeft, busynessGrid != nil)
    }
}
