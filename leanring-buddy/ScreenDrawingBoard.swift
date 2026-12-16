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
    /// Room kept between the card and the display's edges.
    static let displayMarginInPoints: CGFloat = 24

    /// The board is drawn at one point per unit on a big display, and
    /// shrinks to at most about half of a small display's width.
    static func pointsPerUnit(forDisplaySize displaySize: CGSize) -> CGFloat {
        let widthLimitedScale = (displaySize.width * 0.5 - cardPaddingInPoints * 2) / widthInUnits
        let heightLimitedScale = (displaySize.height * 0.6 - cardPaddingInPoints * 2 - titleHeightInPoints) / heightInUnits
        return max(0.5, min(1, widthLimitedScale, heightLimitedScale))
    }

    static func cardSize(pointsPerUnit: CGFloat) -> CGSize {
        CGSize(
            width: widthInUnits * pointsPerUnit + cardPaddingInPoints * 2,
            height: heightInUnits * pointsPerUnit + cardPaddingInPoints * 2 + titleHeightInPoints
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
            y: cardFrame.minY + cardPaddingInPoints,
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
        rowCount: Int
    ) -> CGRect {
        let cellWidth = ScreenDrawingBoard.widthInUnits / CGFloat(columnCount)
        let cellHeight = ScreenDrawingBoard.heightInUnits / CGFloat(rowCount)
        // Room between neighbouring boxes for an arrow and its name.
        let widestBox = max(60, cellWidth - 36)
        let tallestBox = max(36, cellHeight - 36)

        let textPadding: CGFloat = 28
        let lettersPerLine = max(4, Int((widestBox - textPadding) / letterWidthInUnits))
        let letterCount = max(1, text.count)
        let lineCount = min(3, Int(ceil(Double(letterCount) / Double(lettersPerLine))))
        let lettersOnLongestLine = min(letterCount, lettersPerLine)
        let boxWidth = min(widestBox, max(96, CGFloat(lettersOnLongestLine) * letterWidthInUnits + textPadding))
        let boxHeight = min(tallestBox, max(44, CGFloat(lineCount) * lineHeightInUnits + 22))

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
            preferredCenter: CGPoint(x: displaySize.width / 2, y: displaySize.height / 2)
        )
        print("✏️ Screen drawing: board placed at \(Int(cardTopLeft.x)), \(Int(cardTopLeft.y)) on a \(Int(displaySize.width))x\(Int(displaySize.height)) display (\(busynessGrid == nil ? "no screenshot, centered" : "calmest space"))")
        return ScreenDrawingBoard.layout(
            cardTopLeftInDisplayPoints: cardTopLeft,
            pointsPerUnit: pointsPerUnit,
            displayFrame: displayFrame
        )
    }
}
