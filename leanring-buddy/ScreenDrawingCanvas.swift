//
//  ScreenDrawingCanvas.swift
//  leanring-buddy
//
//  What screen drawing has on screen, and how it is drawn. Marks live in
//  AppKit global coordinates (bottom-left origin) so one list serves every
//  display: each display's overlay draws the marks that fall on it.
//
//  Each mark has a start date (when the voice reaches it) and a reveal
//  duration: the stroke is drawn like a pen moving along it (a trimmed
//  path), so no animation state lives in the view, just dates. The overlay
//  redraws only while something is being revealed or erased.
//

import AppKit
import Combine
import SwiftUI

/// The shape of one mark, in AppKit global coordinates.
nonisolated enum ScreenDrawingMarkShape: Equatable, Sendable {
    /// Small ring under the blue cursor when it points at something.
    case pointRing(center: CGPoint)
    case ring(rect: CGRect, label: String?)
    case highlight(rect: CGRect)
    /// `start` is the left end of the line (just under the text).
    case underline(start: CGPoint, width: CGFloat)
    case arrow(from: CGPoint, to: CGPoint, label: String?)
    /// `topLeft` is where the first letter starts.
    case label(topLeft: CGPoint, text: String)
    case stepNumber(center: CGPoint, number: Int)
    /// Dashed box around an area.
    case frame(rect: CGRect, label: String?)
    /// Smooth line through the points, in order.
    case trace(points: [CGPoint], label: String?)
    /// Handwriting written letter by letter; `topLeft` is where it starts.
    case write(topLeft: CGPoint, text: String)
    /// Note card; `topLeft` is its top-left corner.
    case sticky(topLeft: CGPoint, text: String)
    case check(center: CGPoint)
    case cross(center: CGPoint)
    /// Everything except this box is dimmed, on every display.
    case spotlight(rect: CGRect)
    /// Whiteboard: a white card on calm space with an optional title
    /// (`rect` is the whole card).
    case board(rect: CGRect, title: String?, pageLabel: String? = nil)
    /// Whiteboard: a rounded box with words in it, drawn on a board.
    /// `look` .dim fades its picture (until a change(...) brightens it).
    case node(rect: CGRect, text: String, style: ScreenDrawingBoardBoxStyle = .box, iconSymbolName: String? = nil, look: ScreenDrawingBoardPictureLook = .normal)
    /// Whiteboard: an arrow between two boxes along `points` (straight, or
    /// bent around other boxes), with an optional name at its middle.
    case link(points: [CGPoint], label: String?)
    /// Whiteboard: a dot that travels `from` → `to` twice while its line is
    /// spoken (a request going to a server), with its label riding along;
    /// `destinationRect`, the box it reaches, lights up as it arrives.
    case flowDot(points: [CGPoint], destinationRect: CGRect?, label: String?)
    /// Whiteboard: a dashed outline around some boxes with its name at the
    /// top-left ("your Mac", "the internet").
    case group(rect: CGRect, label: String?)
    /// Whiteboard: a box lights up for a moment (`rect` is the box).
    case boxGlow(rect: CGRect)
    /// Whiteboard: a bar, line or pie chart filling `rect`, drawn piece by
    /// piece (`ScreenDrawingChartLayout` does the geometry).
    case chart(kind: ScreenDrawingChartKind, rect: CGRect, items: [ScreenDrawingChartItem], unit: String?)
    /// Whiteboard: a table in `rect`, written row by row (first row = header).
    case table(rect: CGRect, rows: [[String]])
    /// Whiteboard: a formula set neatly, centered on `center`.
    case formula(center: CGPoint, text: String, fontSize: CGFloat)
    /// Whiteboard: a numbered step list (or, for a recap, key points with
    /// checks), one row per item, written one after another.
    case stepList(rowFrames: [CGRect], items: [String], isRecap: Bool, fontSize: CGFloat)
    /// Whiteboard to screen: an arrow from a box on the board to a real
    /// thing on screen (`to` is on the ring's edge), which is ringed.
    case tie(from: CGPoint, to: CGPoint, ringRect: CGRect, label: String?)
    /// Zoom: an outline around `sourceRect` (the small thing on screen), a
    /// line to `lensRect`, and there an enlarged picture of it (kept in
    /// `ScreenDrawingZoomPictureStore` under `pictureIdentifier`).
    case zoom(sourceRect: CGRect, lensRect: CGRect, pictureIdentifier: Int, label: String?)
    /// Callout: an outline around `rect` with a numbered badge on its
    /// corner, and (when there is room in the legend) a row in the legend
    /// card at `legendRowRect` with the same number and `text`.
    case callout(rect: CGRect, number: Int, text: String, legendRowRect: CGRect?)
    /// ask("..."): the question in a navy pill above a whiteboard card.
    case questionPill(rect: CGRect, text: String)
    /// The soft, blurred copy of the screen behind a whiteboard card
    /// (`ScreenDrawingBoardBackdrop`), kept in the zoom picture store.
    case boardBackdrop(rect: CGRect, pictureIdentifier: Int)
    /// Free drawing (ScreenDrawingFreeShapes.swift): any outline with its
    /// fill, width and dashes; the label sits to its right.
    case freeShape(kindName: String, elements: [ScreenDrawingPathElement], style: ScreenDrawingShapeStyle, label: String?)
    /// Words in a chosen font and size (`style.size` in points);
    /// `origin` is their top-left, top middle or top-right by alignment.
    case styledText(origin: CGPoint, text: String, style: ScreenDrawingTextStyle)

    /// The same shape in a display overlay's view coordinates (top-left
    /// origin of that display).
    func convertedToView(ofScreenFrame screenFrame: CGRect) -> ScreenDrawingMarkShape {
        func viewPoint(_ appKitPoint: CGPoint) -> CGPoint {
            CGPoint(x: appKitPoint.x - screenFrame.minX, y: screenFrame.maxY - appKitPoint.y)
        }
        func viewRect(_ appKitRect: CGRect) -> CGRect {
            CGRect(
                x: appKitRect.minX - screenFrame.minX,
                y: screenFrame.maxY - appKitRect.maxY,
                width: appKitRect.width,
                height: appKitRect.height
            )
        }
        switch self {
        case .pointRing(let center):
            return .pointRing(center: viewPoint(center))
        case .ring(let rect, let label):
            return .ring(rect: viewRect(rect), label: label)
        case .highlight(let rect):
            return .highlight(rect: viewRect(rect))
        case .underline(let start, let width):
            return .underline(start: viewPoint(start), width: width)
        case .arrow(let from, let to, let label):
            return .arrow(from: viewPoint(from), to: viewPoint(to), label: label)
        case .label(let topLeft, let text):
            return .label(topLeft: viewPoint(topLeft), text: text)
        case .stepNumber(let center, let number):
            return .stepNumber(center: viewPoint(center), number: number)
        case .frame(let rect, let label):
            return .frame(rect: viewRect(rect), label: label)
        case .trace(let points, let label):
            return .trace(points: points.map(viewPoint), label: label)
        case .write(let topLeft, let text):
            return .write(topLeft: viewPoint(topLeft), text: text)
        case .sticky(let topLeft, let text):
            return .sticky(topLeft: viewPoint(topLeft), text: text)
        case .check(let center):
            return .check(center: viewPoint(center))
        case .cross(let center):
            return .cross(center: viewPoint(center))
        case .spotlight(let rect):
            return .spotlight(rect: viewRect(rect))
        case .board(let rect, let title, let pageLabel):
            return .board(rect: viewRect(rect), title: title, pageLabel: pageLabel)
        case .node(let rect, let text, let style, let iconSymbolName, let look):
            return .node(rect: viewRect(rect), text: text, style: style, iconSymbolName: iconSymbolName, look: look)
        case .link(let points, let label):
            return .link(points: points.map(viewPoint), label: label)
        case .flowDot(let points, let destinationRect, let label):
            return .flowDot(points: points.map(viewPoint), destinationRect: destinationRect.map(viewRect), label: label)
        case .group(let rect, let label):
            return .group(rect: viewRect(rect), label: label)
        case .boxGlow(let rect):
            return .boxGlow(rect: viewRect(rect))
        case .chart(let kind, let rect, let items, let unit):
            return .chart(kind: kind, rect: viewRect(rect), items: items, unit: unit)
        case .table(let rect, let rows):
            return .table(rect: viewRect(rect), rows: rows)
        case .formula(let center, let text, let fontSize):
            return .formula(center: viewPoint(center), text: text, fontSize: fontSize)
        case .stepList(let rowFrames, let items, let isRecap, let fontSize):
            return .stepList(rowFrames: rowFrames.map(viewRect), items: items, isRecap: isRecap, fontSize: fontSize)
        case .tie(let from, let to, let ringRect, let label):
            return .tie(from: viewPoint(from), to: viewPoint(to), ringRect: viewRect(ringRect), label: label)
        case .zoom(let sourceRect, let lensRect, let pictureIdentifier, let label):
            return .zoom(sourceRect: viewRect(sourceRect), lensRect: viewRect(lensRect), pictureIdentifier: pictureIdentifier, label: label)
        case .callout(let rect, let number, let text, let legendRowRect):
            return .callout(rect: viewRect(rect), number: number, text: text, legendRowRect: legendRowRect.map(viewRect))
        case .questionPill(let rect, let text):
            return .questionPill(rect: viewRect(rect), text: text)
        case .boardBackdrop(let rect, let pictureIdentifier):
            return .boardBackdrop(rect: viewRect(rect), pictureIdentifier: pictureIdentifier)
        case .freeShape(let kindName, let elements, let style, let label):
            return .freeShape(kindName: kindName, elements: elements.map { $0.mapped(viewPoint) }, style: style, label: label)
        case .styledText(let origin, let text, let style):
            return .styledText(origin: viewPoint(origin), text: text, style: style)
        }
    }

    /// The same shape moved by an offset (AppKit coordinates). Used when a
    /// page tour's page landed a little above or below where its
    /// screenshot was taken, so the mark follows the page.
    func offsetBy(dx: CGFloat, dy: CGFloat) -> ScreenDrawingMarkShape {
        func movedPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x + dx, y: point.y + dy)
        }
        func movedRect(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: dx, dy: dy)
        }
        switch self {
        case .pointRing(let center):
            return .pointRing(center: movedPoint(center))
        case .ring(let rect, let label):
            return .ring(rect: movedRect(rect), label: label)
        case .highlight(let rect):
            return .highlight(rect: movedRect(rect))
        case .underline(let start, let width):
            return .underline(start: movedPoint(start), width: width)
        case .arrow(let from, let to, let label):
            return .arrow(from: movedPoint(from), to: movedPoint(to), label: label)
        case .label(let topLeft, let text):
            return .label(topLeft: movedPoint(topLeft), text: text)
        case .stepNumber(let center, let number):
            return .stepNumber(center: movedPoint(center), number: number)
        case .frame(let rect, let label):
            return .frame(rect: movedRect(rect), label: label)
        case .trace(let points, let label):
            return .trace(points: points.map(movedPoint), label: label)
        case .write(let topLeft, let text):
            return .write(topLeft: movedPoint(topLeft), text: text)
        case .sticky(let topLeft, let text):
            return .sticky(topLeft: movedPoint(topLeft), text: text)
        case .check(let center):
            return .check(center: movedPoint(center))
        case .cross(let center):
            return .cross(center: movedPoint(center))
        case .spotlight(let rect):
            return .spotlight(rect: movedRect(rect))
        case .board(let rect, let title, let pageLabel):
            return .board(rect: movedRect(rect), title: title, pageLabel: pageLabel)
        case .node(let rect, let text, let style, let iconSymbolName, let look):
            return .node(rect: movedRect(rect), text: text, style: style, iconSymbolName: iconSymbolName, look: look)
        case .link(let points, let label):
            return .link(points: points.map(movedPoint), label: label)
        case .flowDot(let points, let destinationRect, let label):
            return .flowDot(points: points.map(movedPoint), destinationRect: destinationRect.map(movedRect), label: label)
        case .group(let rect, let label):
            return .group(rect: movedRect(rect), label: label)
        case .boxGlow(let rect):
            return .boxGlow(rect: movedRect(rect))
        case .chart(let kind, let rect, let items, let unit):
            return .chart(kind: kind, rect: movedRect(rect), items: items, unit: unit)
        case .table(let rect, let rows):
            return .table(rect: movedRect(rect), rows: rows)
        case .formula(let center, let text, let fontSize):
            return .formula(center: movedPoint(center), text: text, fontSize: fontSize)
        case .stepList(let rowFrames, let items, let isRecap, let fontSize):
            return .stepList(rowFrames: rowFrames.map(movedRect), items: items, isRecap: isRecap, fontSize: fontSize)
        case .tie(let from, let to, let ringRect, let label):
            return .tie(from: movedPoint(from), to: movedPoint(to), ringRect: movedRect(ringRect), label: label)
        case .zoom(let sourceRect, let lensRect, let pictureIdentifier, let label):
            // The lens is placed on calm space, not on the page, so only the
            // outline moves with the page.
            return .zoom(sourceRect: movedRect(sourceRect), lensRect: lensRect, pictureIdentifier: pictureIdentifier, label: label)
        case .callout(let rect, let number, let text, let legendRowRect):
            return .callout(rect: movedRect(rect), number: number, text: text, legendRowRect: legendRowRect)
        case .questionPill(let rect, let text):
            return .questionPill(rect: movedRect(rect), text: text)
        case .boardBackdrop(let rect, let pictureIdentifier):
            return .boardBackdrop(rect: movedRect(rect), pictureIdentifier: pictureIdentifier)
        case .freeShape(let kindName, let elements, let style, let label):
            return .freeShape(kindName: kindName, elements: elements.map { $0.mapped(movedPoint) }, style: style, label: label)
        case .styledText(let origin, let text, let style):
            return .styledText(origin: movedPoint(origin), text: text, style: style)
        }
    }

    /// A short note for the conversation history, so a follow-up like
    /// "what's the circled thing?" makes sense to the model.
    var descriptionForModel: String {
        switch self {
        case .pointRing:
            return "pointed"
        case .ring(_, let label):
            return label.map { "circled \"\($0)\"" } ?? "circled something"
        case .highlight:
            return "highlighted an area"
        case .underline:
            return "underlined text"
        case .arrow(_, _, let label):
            return label.map { "arrow to \"\($0)\"" } ?? "drew an arrow"
        case .label(_, let text):
            return "wrote \"\(text)\""
        case .stepNumber(_, let number):
            return "step \(number)"
        case .frame(_, let label):
            return label.map { "framed \"\($0)\"" } ?? "framed an area"
        case .trace(_, let label):
            return label.map { "traced \"\($0)\"" } ?? "traced a shape"
        case .write(_, let text):
            return "wrote \"\(text.prefix(60))\""
        case .sticky(_, let text):
            return "stuck a note \"\(text.prefix(60))\""
        case .check:
            return "drew a check mark"
        case .cross:
            return "drew a cross"
        case .spotlight:
            return "spotlighted an area"
        case .board(_, let title, _):
            return title.map { "drew a whiteboard \"\($0)\"" } ?? "drew a whiteboard"
        case .node(_, let text, _, _, _):
            return "box \"\(text.prefix(40))\""
        case .group(_, let label):
            return label.map { "grouped boxes as \"\($0)\"" } ?? "grouped some boxes"
        case .link(_, let label):
            return label.map { "linked boxes \"\($0)\"" } ?? "linked two boxes"
        case .flowDot(_, _, let label):
            return label.map { "showed \"\($0)\" flowing between boxes" } ?? "showed something flowing between boxes"
        case .boxGlow:
            return "lit up a box"
        case .chart(let kind, _, let items, _):
            let itemNames = items.prefix(6).map(\.label).joined(separator: ", ")
            return "drew a \(kind.rawValue) chart of \(itemNames)"
        case .table(_, let rows):
            return "drew a table of \(rows.first?.joined(separator: " / ") ?? "rows")"
        case .formula(_, let text, _):
            return "wrote \"\(text.prefix(60))\""
        case .stepList(_, let items, let isRecap, _):
            return (isRecap ? "recapped: " : "listed steps: ") + items.joined(separator: "; ")
        case .tie(_, _, _, let label):
            return label.map { "tied a box to \"\($0)\" on screen" } ?? "tied a box to something on screen"
        case .zoom(_, _, _, let label):
            return label.map { "zoomed in on \"\($0)\"" } ?? "zoomed in on something small"
        case .callout(_, let number, let text, _):
            return "callout \(number): \"\(text.prefix(40))\""
        case .questionPill(_, let text):
            return "asked \"\(text.prefix(60))\" above the board"
        case .boardBackdrop:
            return "softened the screen behind the board"
        case .freeShape(let kindName, _, _, let label):
            return label.map { "drew a \(kindName) \"\($0)\"" } ?? "drew a \(kindName)"
        case .styledText(_, let text, _):
            return "wrote \"\(text.prefix(60))\""
        }
    }

    /// A rough box around everything the mark covers, for a shape already in
    /// view coordinates (top-left origin). Used to skip marks that aren't
    /// on a display.
    var approximateBounds: CGRect {
        switch self {
        case .pointRing(let center):
            return CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40)
        case .ring(let rect, _), .highlight(let rect):
            return rect.insetBy(dx: -12, dy: -12)
        case .underline(let start, let width):
            return CGRect(x: start.x, y: start.y - 4, width: width, height: 8)
        case .arrow(let from, let to, _):
            return CGRect(
                x: min(from.x, to.x), y: min(from.y, to.y),
                width: abs(to.x - from.x), height: abs(to.y - from.y)
            ).insetBy(dx: -16, dy: -16)
        case .label(let topLeft, let text):
            return CGRect(x: topLeft.x, y: topLeft.y, width: CGFloat(text.count) * 11, height: 30)
        case .stepNumber(let center, _):
            return CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
        case .frame(let rect, _):
            return rect.insetBy(dx: -12, dy: -30)
        case .trace(let points, _):
            let xValues = points.map(\.x)
            let yValues = points.map(\.y)
            let minimumX = xValues.min() ?? 0
            let minimumY = yValues.min() ?? 0
            return CGRect(
                x: minimumX, y: minimumY,
                width: (xValues.max() ?? 0) - minimumX, height: (yValues.max() ?? 0) - minimumY
            ).insetBy(dx: -16, dy: -16)
        case .write(let topLeft, _):
            return CGRect(x: topLeft.x, y: topLeft.y, width: ScreenDrawingMarkPathBuilder.writingWidthInPoints, height: 400)
        case .sticky(let topLeft, _):
            return CGRect(x: topLeft.x, y: topLeft.y, width: ScreenDrawingMarkPathBuilder.stickyNoteWidthInPoints, height: 300)
        case .check(let center), .cross(let center):
            return CGRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32)
        case .spotlight:
            // The dimming covers every display, so it is never skipped.
            return CGRect(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000)
        case .board(let rect, _, _):
            return rect.insetBy(dx: -24, dy: -24)
        case .stepList(let rowFrames, _, _, _):
            guard let firstRowFrame = rowFrames.first else { return .zero }
            return rowFrames.dropFirst().reduce(firstRowFrame) { $0.union($1) }.insetBy(dx: -8, dy: -8)
        case .node(let rect, _, _, _, _), .boxGlow(let rect), .chart(_, let rect, _, _), .table(let rect, _):
            return rect.insetBy(dx: -8, dy: -8)
        case .formula(let center, let text, let fontSize):
            let roughWidth = CGFloat(text.count) * fontSize * 0.6 + 40
            return CGRect(x: center.x - roughWidth / 2, y: center.y - fontSize * 1.5, width: roughWidth, height: fontSize * 3)
        case .group(let rect, _):
            return rect.insetBy(dx: -8, dy: -8)
        case .link(let points, _):
            return Self.boundsOfPoints(points).insetBy(dx: -60, dy: -24)
        case .flowDot(let points, let destinationRect, _):
            let travelBounds = Self.boundsOfPoints(points).insetBy(dx: -80, dy: -40)
            return destinationRect.map { travelBounds.union($0.insetBy(dx: -8, dy: -8)) } ?? travelBounds
        case .tie(let from, _, let ringRect, _):
            return CGRect(origin: from, size: .zero).union(ringRect).insetBy(dx: -24, dy: -24)
        case .zoom(let sourceRect, let lensRect, _, _):
            // Room for the label pill under the lens.
            return sourceRect.union(lensRect).insetBy(dx: -24, dy: -48)
        case .callout(let rect, _, _, let legendRowRect):
            let calloutBounds = rect.insetBy(dx: -20, dy: -20)
            return legendRowRect.map { calloutBounds.union($0.insetBy(dx: -8, dy: -8)) } ?? calloutBounds
        case .questionPill(let rect, _):
            return rect.insetBy(dx: -24, dy: -12)
        case .boardBackdrop(let rect, _):
            return rect
        case .freeShape(_, let elements, let style, let label):
            let shapeBounds = ScreenDrawingFreeShapeBuilder.bounds(of: elements) ?? .zero
            let lineAllowance = (style.lineWidth ?? ScreenDrawingShapeStyle.defaultLineWidth) + 8
            var paddedBounds = shapeBounds.insetBy(dx: -lineAllowance, dy: -lineAllowance)
            if let label {
                paddedBounds.size.width += CGFloat(label.count) * 11 + 40
            }
            return paddedBounds
        case .styledText(let origin, let text, let style):
            let textSize = ScreenDrawingStyledTextLayout.estimatedSize(of: text, style: style)
            return ScreenDrawingStyledTextLayout.frame(origin: origin, size: textSize, alignment: style.alignment).insetBy(dx: -12, dy: -12)
        }
    }

    static func boundsOfPoints(_ points: [CGPoint]) -> CGRect {
        let xValues = points.map(\.x)
        let yValues = points.map(\.y)
        let minimumX = xValues.min() ?? 0
        let minimumY = yValues.min() ?? 0
        return CGRect(
            x: minimumX, y: minimumY,
            width: (xValues.max() ?? 0) - minimumX, height: (yValues.max() ?? 0) - minimumY
        )
    }
}

nonisolated struct ScreenDrawingMark: Identifiable, Sendable {
    let id: Int
    let shape: ScreenDrawingMarkShape
    /// When the pen starts on this mark (may be in the future: marks are
    /// queued to start with the spoken line they belong to).
    let drawStartDate: Date
    let revealDurationInSeconds: TimeInterval
    /// Makes each mark's hand-drawn wobble different but stable between
    /// redraws.
    let wobbleSeed: UInt64
    /// Pen color; can be changed later by the model (color("id", "red")).
    var inkColor: ScreenDrawingInkColor = .blue
    /// The name the model gave the mark (`id: "save"`), if any.
    var markIdentifier: String? = nil
    /// Set while this one mark fades away (erase("id")).
    var individualErasingStartDate: Date? = nil
    /// A whiteboard box changed in place (change("lens", "f/2")): what it
    /// looked like before, faded out while the new one comes in.
    var shapeBeforeChange: ScreenDrawingMarkShape? = nil
    var changeStartDate: Date? = nil
    /// On a whiteboard: the board's drawing area (AppKit), so the mark moves
    /// with the board's camera and pans with a page turn.
    var boardContentRect: CGRect? = nil
    /// A thing on a turned page: slides in from the right as it arrives.
    var slidesInWithPageTurn = false
    /// The question pill and the soft scene behind the card stay through a
    /// page turn.
    var staysThroughPageTurns = false
    /// Set when a page turn fades this mark: it pans off to the left too.
    var slidesAwayWhileErasing = false
    /// Any color beyond the six inks (`color: "#0FA3A3"`); drawn instead of
    /// `inkColor` when set.
    var customInkColor: ScreenDrawingRGBColor? = nil
    /// Set when a later storyboard beat starts: this note, point or ring
    /// eases down to 40% so the new beat stands out.
    var dimmingStartDate: Date? = nil

    var revealEndDate: Date {
        drawStartDate.addingTimeInterval(revealDurationInSeconds)
    }

    /// 0 before the pen reaches it, 1 once fully drawn.
    func revealProgress(at date: Date) -> Double {
        guard revealDurationInSeconds > 0 else { return date >= drawStartDate ? 1 : 0 }
        let elapsedSeconds = date.timeIntervalSince(drawStartDate)
        return min(1, max(0, elapsedSeconds / revealDurationInSeconds))
    }
}

/// Everything drawn on screen for the current answer.
@MainActor
final class ScreenDrawingCanvas: ObservableObject {
    @Published private(set) var marks: [ScreenDrawingMark] = []
    /// True while some mark is still being revealed or the drawing is being
    /// erased. The overlay redraws every frame only then.
    @Published private(set) var isAnimating = false
    /// Set while the drawing fades away.
    @Published private(set) var erasingStartDate: Date?
    /// Every whiteboard camera move (zoom("lens"), zoomOut()) since the
    /// drawing started, oldest first.
    @Published private(set) var boardCameraMoves: [ScreenDrawingBoardCameraMove] = []

    static let eraseDurationInSeconds: TimeInterval = 0.45
    /// Marks erase themselves this long after the last one finished drawing
    /// Short, so the drawing never sits over what the user is working on.
    static let marksStayOnScreenInSeconds: TimeInterval = 3
    /// A drawing with a whiteboard card stays longer, so the finished
    /// explainer can be read at leisure (the next push-to-talk still
    /// clears it at once).
    static let boardStaysOnScreenInSeconds: TimeInterval = 12

    /// True while a walkthrough waits for the user to click its target:
    /// the drawing stays up (no automatic erase) so the ring is still there
    /// when they find the button. Reset when the drawing is erased.
    var keepsMarksUntilErased = false {
        didSet {
            guard keepsMarksUntilErased != oldValue else { return }
            if keepsMarksUntilErased {
                automaticEraseTask?.cancel()
            } else if hasMarks {
                scheduleAutomaticErase()
            }
        }
    }

    private var nextMarkIdentifier = 0
    /// While a link is up its dashes flow, so the overlay keeps redrawing
    /// until this date (set when a link is added, cleared with the marks).
    private var flowingLinksAnimationEndDate: Date?
    private var stopAnimatingTask: Task<Void, Never>?
    private var automaticEraseTask: Task<Void, Never>?
    /// Reasons the drawing must stay up a while longer (a picture the model
    /// is still drawing), each with the latest time it may hold until.
    private var automaticEraseHoldEndDatesByReason: [String: Date] = [:]
    private var finishErasingTask: Task<Void, Never>?
    /// Looks at the window list while marks are up, so they fade when the
    /// screen under them changes (`ScreenDrawingScreenChangeRules`).
    private var screenChangeWatchTask: Task<Void, Never>?
    private var windowsWhenDrawingStarted: [OnScreenWindowSummary] = []
    static let screenChangeCheckIntervalInSeconds: TimeInterval = 0.4

    var hasMarks: Bool {
        !marks.isEmpty
    }

    func addMark(
        shape: ScreenDrawingMarkShape,
        drawStartDate: Date,
        revealDurationInSeconds: TimeInterval,
        inkColor: ScreenDrawingInkColor = .blue,
        markIdentifier: String? = nil,
        boardContentRect: CGRect? = nil,
        slidesInWithPageTurn: Bool = false,
        staysThroughPageTurns: Bool = false,
        customInkColor: ScreenDrawingRGBColor? = nil
    ) {
        // A new mark while the old drawing is fading: drop the old one now.
        if erasingStartDate != nil {
            removeAllMarksNow()
        }

        // A new board caption: the one before it fades just as this one
        // starts, so the strip holds one line at a time.
        if markIdentifier == ScreenDrawingBoardCaptionStrip.markIdentifier, boardContentRect != nil {
            let earlierCaptionFadeStartDate = drawStartDate.addingTimeInterval(-ScreenDrawingBoardCaptionStrip.earlierCaptionFadeLeadInSeconds)
            for markIndex in marks.indices where marks[markIndex].markIdentifier == ScreenDrawingBoardCaptionStrip.markIdentifier
                && marks[markIndex].drawStartDate < drawStartDate
                && marks[markIndex].individualErasingStartDate == nil {
                marks[markIndex].individualErasingStartDate = earlierCaptionFadeStartDate
            }
        }

        nextMarkIdentifier += 1
        marks.append(ScreenDrawingMark(
            id: nextMarkIdentifier,
            shape: shape,
            drawStartDate: drawStartDate,
            revealDurationInSeconds: revealDurationInSeconds,
            wobbleSeed: UInt64(nextMarkIdentifier) &* 2_654_435_761 &+ UInt64(Date().timeIntervalSince1970 * 1000),
            inkColor: inkColor,
            markIdentifier: markIdentifier,
            boardContentRect: boardContentRect,
            slidesInWithPageTurn: slidesInWithPageTurn,
            staysThroughPageTurns: staysThroughPageTurns,
            customInkColor: customInkColor
        ))
        // Links' dashes keep flowing while the drawing is up, so the
        // overlay keeps redrawing (an erase sets its own end).
        let hasFlowingLinks = marks.contains { mark in
            if case .link = mark.shape { return true }
            return false
        }
        var lastRevealEndDate = marks.map(\.revealEndDate).max() ?? Date()
        if slidesInWithPageTurn {
            lastRevealEndDate = max(lastRevealEndDate, drawStartDate.addingTimeInterval(ScreenDrawingBoardPagePan.slideInDurationInSeconds))
        }
        if hasFlowingLinks {
            flowingLinksAnimationEndDate = Date().addingTimeInterval(60)
        }
        animateUntil(lastRevealEndDate)
        scheduleAutomaticErase()
        startWatchingForScreenChangesIfNeeded()
    }

    /// Fades out and removes every mark (a new question, "clear()", or the
    /// drawing sat unchanged for a minute).
    func eraseAllMarks() {
        guard hasMarks, erasingStartDate == nil else { return }
        automaticEraseTask?.cancel()
        let eraseStartDate = Date()
        erasingStartDate = eraseStartDate
        animateUntil(eraseStartDate.addingTimeInterval(Self.eraseDurationInSeconds))

        finishErasingTask?.cancel()
        finishErasingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.eraseDurationInSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.erasingStartDate == eraseStartDate else { return }
            self.removeAllMarksNow()
        }
    }

    /// Fades out the marks already drawn (or being drawn), keeping the ones
    /// scheduled to start later. Used when a page tour scrolls on: the old
    /// marks belong to the part of the page scrolling away, the queued ones
    /// to the part arriving.
    /// With `slidingBoardContentAway` (a lesson turning its page), the
    /// board's things pan off to the left as they fade, and the question
    /// pill and the soft scene behind the card stay.
    func eraseMarksAlreadyStarted(slidingBoardContentAway: Bool = false) {
        let eraseStartDate = Date()
        var didFindMark = false
        for markIndex in marks.indices where marks[markIndex].drawStartDate <= eraseStartDate
            && marks[markIndex].individualErasingStartDate == nil {
            if slidingBoardContentAway && marks[markIndex].staysThroughPageTurns {
                continue
            }
            marks[markIndex].individualErasingStartDate = eraseStartDate
            marks[markIndex].slidesAwayWhileErasing = slidingBoardContentAway && marks[markIndex].boardContentRect != nil
            didFindMark = true
        }
        guard didFindMark else { return }
        animateUntil(max(
            eraseStartDate.addingTimeInterval(Self.eraseDurationInSeconds),
            marks.map(\.revealEndDate).max() ?? eraseStartDate
        ))

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.eraseDurationInSeconds * 1_000_000_000))
            self?.marks.removeAll { mark in
                mark.individualErasingStartDate == eraseStartDate
            }
        }
    }

    /// The board pictures that can be clicked to ask about them: fully
    /// drawn, not fading, on a board whose camera isn't pushed in (the
    /// pictures are elsewhere on screen then), with words under them.
    func boardClickTargets(at date: Date) -> [ScreenDrawingBoardClickTarget] {
        var boardTitlesByContentRect: [(rect: CGRect, title: String?)] = []
        for mark in marks {
            if case .board(let boardRect, let boardTitle, _) = mark.shape, mark.individualErasingStartDate == nil {
                boardTitlesByContentRect.append((boardRect, boardTitle))
            }
        }
        var clickTargets: [ScreenDrawingBoardClickTarget] = []
        for mark in marks {
            guard case .node(let nodeRect, let nodeText, _, let iconSymbolName, _) = mark.shape,
                  iconSymbolName != nil,
                  let boardContentRect = mark.boardContentRect,
                  mark.individualErasingStartDate == nil,
                  mark.revealProgress(at: date) >= 1,
                  !nodeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let cameraMovesOnThisBoard = boardCameraMoves.filter { $0.boardContentRect == boardContentRect }
            if let latestCameraMove = cameraMovesOnThisBoard.last, latestCameraMove.targetRect != nil {
                continue
            }
            let nodeCenter = CGPoint(x: nodeRect.midX, y: nodeRect.midY)
            let boardTitle = boardTitlesByContentRect.last { $0.rect.contains(nodeCenter) }?.title
            clickTargets.append(ScreenDrawingBoardClickTarget(frame: nodeRect, thingText: nodeText, boardTitle: boardTitle))
        }
        return clickTargets
    }

    /// How far earlier storyboard notes dim, and how long that takes.
    nonisolated static let dimmedNoteOpacity: Double = 0.4
    nonisolated static let noteDimmingDurationInSeconds: TimeInterval = 0.45

    /// Dims the board's notes, points, rings and hand-drawn ticks that
    /// started before `date` (an earlier beat's), leaving the pictures and
    /// links bright. Marks on the real screen are left alone.
    func dimBoardNoteMarks(startedBefore date: Date) {
        let dimmingStartDate = Date()
        var didDimMark = false
        for markIndex in marks.indices {
            let mark = marks[markIndex]
            guard mark.boardContentRect != nil,
                  mark.drawStartDate < date,
                  mark.individualErasingStartDate == nil,
                  mark.dimmingStartDate == nil,
                  Self.isNoteLikeMark(mark.shape) else { continue }
            marks[markIndex].dimmingStartDate = dimmingStartDate
            didDimMark = true
        }
        if didDimMark {
            animateUntil(dimmingStartDate.addingTimeInterval(Self.noteDimmingDurationInSeconds))
        }
    }

    /// Notes and call-outs, not the diagram itself.
    nonisolated static func isNoteLikeMark(_ markShape: ScreenDrawingMarkShape) -> Bool {
        switch markShape {
        case .pointRing, .ring, .styledText, .label, .write, .underline, .check, .cross:
            return true
        default:
            return false
        }
    }

    /// 1 until a mark is dimmed, then eases (smoothstep) down to 40%.
    nonisolated static func dimmedOpacity(dimmingStartDate: Date?, at drawingDate: Date) -> Double {
        guard let dimmingStartDate else { return 1 }
        let linearProgress = min(1, max(0, drawingDate.timeIntervalSince(dimmingStartDate) / noteDimmingDurationInSeconds))
        let easedProgress = linearProgress * linearProgress * (3 - 2 * linearProgress)
        return 1 - (1 - dimmedNoteOpacity) * easedProgress
    }

    /// Fades out the marks the model named `markIdentifier`. Returns false
    /// when there is no such mark on screen.
    @discardableResult
    func eraseMark(withIdentifier markIdentifier: String) -> Bool {
        let eraseStartDate = Date()
        var didFindMark = false
        for markIndex in marks.indices where marks[markIndex].markIdentifier == markIdentifier
            && marks[markIndex].individualErasingStartDate == nil {
            marks[markIndex].individualErasingStartDate = eraseStartDate
            didFindMark = true
        }
        guard didFindMark else { return false }
        animateUntil(eraseStartDate.addingTimeInterval(Self.eraseDurationInSeconds))

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.eraseDurationInSeconds * 1_000_000_000))
            self?.marks.removeAll { mark in
                mark.markIdentifier == markIdentifier && mark.individualErasingStartDate == eraseStartDate
            }
        }
        return true
    }

    /// Changes the pen color of the marks the model named `markIdentifier`.
    /// Returns false when there is no such mark on screen.
    @discardableResult
    func recolorMark(withIdentifier markIdentifier: String, to inkColor: ScreenDrawingInkColor, customColor: ScreenDrawingRGBColor? = nil) -> Bool {
        var didFindMark = false
        for markIndex in marks.indices where marks[markIndex].markIdentifier == markIdentifier {
            marks[markIndex].inkColor = inkColor
            marks[markIndex].customInkColor = customColor
            didFindMark = true
        }
        return didFindMark
    }

    /// Changes a whiteboard box in place: the box drawn at `boxRect` (AppKit
    /// coordinates) becomes `newShape`, its old look fading out while the
    /// new one pops in (`ScreenDrawingBoardChangeTiming`). Returns false
    /// when no box is drawn there.
    @discardableResult
    func changeBoardBoxMark(at boxRect: CGRect, to newShape: ScreenDrawingMarkShape) -> Bool {
        guard let markIndex = marks.lastIndex(where: { mark in
            guard mark.individualErasingStartDate == nil, case .node(let markRect, _, _, _, _) = mark.shape else { return false }
            return markRect == boxRect
        }) else { return false }
        let changeStartDate = Date()
        let oldMark = marks[markIndex]
        // A change before the box finished drawing just starts from it.
        marks[markIndex] = ScreenDrawingMark(
            id: oldMark.id,
            shape: newShape,
            drawStartDate: min(oldMark.drawStartDate, changeStartDate),
            revealDurationInSeconds: oldMark.revealDurationInSeconds,
            wobbleSeed: oldMark.wobbleSeed,
            inkColor: oldMark.inkColor,
            markIdentifier: oldMark.markIdentifier,
            individualErasingStartDate: nil,
            shapeBeforeChange: oldMark.shape,
            changeStartDate: changeStartDate,
            boardContentRect: oldMark.boardContentRect,
            slidesInWithPageTurn: oldMark.slidesInWithPageTurn,
            staysThroughPageTurns: oldMark.staysThroughPageTurns,
            customInkColor: oldMark.customInkColor
        )
        animateUntil(max(
            changeStartDate.addingTimeInterval(ScreenDrawingBoardChangeTiming.durationInSeconds),
            marks.map(\.revealEndDate).max() ?? changeStartDate
        ))
        scheduleAutomaticErase()
        return true
    }

    /// Pushes the board's camera into `targetRect` (AppKit), or pulls it
    /// back to the whole board when nil, easing over 0.9 s from wherever it is.
    func moveBoardCamera(boardContentRect: CGRect, toTargetRect targetRect: CGRect?) {
        let moveStartDate = Date()
        let movesOnThisBoard = boardCameraMoves.filter { $0.boardContentRect == boardContentRect }
        // Pulling back when the camera is already on the whole board does nothing.
        if targetRect == nil, movesOnThisBoard.last?.targetRect == nil {
            return
        }
        boardCameraMoves.append(ScreenDrawingBoardCameraMove(
            boardContentRect: boardContentRect,
            targetRect: targetRect,
            startDate: moveStartDate
        ))
        animateUntil(max(
            moveStartDate.addingTimeInterval(ScreenDrawingBoardCamera.moveDurationInSeconds),
            marks.map(\.revealEndDate).max() ?? moveStartDate
        ))
        scheduleAutomaticErase()
    }

    func removeAllMarksNow() {
        automaticEraseTask?.cancel()
        finishErasingTask?.cancel()
        screenChangeWatchTask?.cancel()
        screenChangeWatchTask = nil
        marks.removeAll()
        boardCameraMoves.removeAll()
        automaticEraseHoldEndDatesByReason.removeAll()
        erasingStartDate = nil
        flowingLinksAnimationEndDate = nil
        keepsMarksUntilErased = false
        // Nothing left to redraw (flowing links may have asked for more).
        stopAnimatingTask?.cancel()
        isAnimating = false
    }

    private func animateUntil(_ requestedAnimationEndDate: Date) {
        // Flowing links keep the redraw going even when a shorter change
        // (an erase, a box changing) asks for an end.
        var animationEndDate = requestedAnimationEndDate
        if erasingStartDate == nil, let flowingLinksAnimationEndDate {
            animationEndDate = max(animationEndDate, flowingLinksAnimationEndDate)
        }
        isAnimating = true
        stopAnimatingTask?.cancel()
        // A little past the end, so the last frame drawn is the finished one.
        let secondsUntilStop = max(0, animationEndDate.timeIntervalSinceNow) + 0.1
        stopAnimatingTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secondsUntilStop * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.isAnimating = false
        }
    }

    /// While marks are up, checks a few times a second whether a menu or
    /// window opened over them or the window under them moved. If so, the
    /// marks already drawn fade (they point at a screen that is gone); marks
    /// still waiting for their line in the voice stay. Walkthrough rings are
    /// left alone: the walkthrough itself watches the click and looks again.
    private func startWatchingForScreenChangesIfNeeded() {
        guard screenChangeWatchTask == nil else { return }
        windowsWhenDrawingStarted = OnScreenWindowList.currentWindows()
        screenChangeWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.screenChangeCheckIntervalInSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard self.hasMarks else {
                    self.screenChangeWatchTask = nil
                    return
                }
                self.fadeMarksIfScreenChangedUnderThem()
            }
        }
    }

    private func fadeMarksIfScreenChangedUnderThem() {
        guard !keepsMarksUntilErased, erasingStartDate == nil else { return }
        let now = Date()
        let mainDisplayHeight = NSScreen.screens.first?.frame.height ?? 0
        let drawnMarkFrames = marks
            .filter { $0.drawStartDate <= now && $0.individualErasingStartDate == nil }
            .compactMap { ScreenDrawingScreenChangeRules.anchoredFrame(of: $0.shape) }
            .map { ScreenDrawingScreenChangeRules.coreGraphicsFrame(forAppKitFrame: $0, mainDisplayHeight: mainDisplayHeight) }
        guard !drawnMarkFrames.isEmpty else { return }

        let windowsNow = OnScreenWindowList.currentWindows()
        guard ScreenDrawingScreenChangeRules.screenChangedUnderMarks(
            markFramesInCoreGraphicsCoordinates: drawnMarkFrames,
            windowsWhenDrawn: windowsWhenDrawingStarted,
            windowsNow: windowsNow
        ) else { return }

        print("✏️ Screen drawing: the screen changed under the drawing (a menu or window opened over it, or its window moved), so the marks fade")
        // Later marks are judged against the screen as it is now.
        windowsWhenDrawingStarted = windowsNow
        eraseMarksAlreadyStarted()
    }

    /// Keeps the drawing up (no automatic erase) until the hold is released
    /// or `atMostSeconds` pass, e.g. while a picture is being drawn.
    func holdAutomaticErase(forReason holdReason: String, atMostSeconds: TimeInterval) {
        automaticEraseHoldEndDatesByReason[holdReason] = Date().addingTimeInterval(atMostSeconds)
        if !marks.isEmpty {
            scheduleAutomaticErase()
        }
    }

    func releaseAutomaticEraseHold(forReason holdReason: String) {
        guard automaticEraseHoldEndDatesByReason.removeValue(forKey: holdReason) != nil else { return }
        if !marks.isEmpty {
            scheduleAutomaticErase()
        }
    }

    private func scheduleAutomaticErase() {
        automaticEraseTask?.cancel()
        guard !keepsMarksUntilErased else { return }
        let lastRevealEndDate = marks.map(\.revealEndDate).max() ?? Date()
        // A diagram needs a moment to read after its last stroke.
        let hasBoard = marks.contains { mark in
            if case .board = mark.shape { return true }
            return false
        }
        let secondsToStay = hasBoard ? Self.boardStaysOnScreenInSeconds : Self.marksStayOnScreenInSeconds
        var secondsUntilErase = max(0, lastRevealEndDate.timeIntervalSinceNow) + secondsToStay
        if let latestHoldEndDate = automaticEraseHoldEndDatesByReason.values.max() {
            secondsUntilErase = max(secondsUntilErase, latestHoldEndDate.timeIntervalSinceNow)
        }
        automaticEraseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(secondsUntilErase * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.eraseAllMarks()
        }
    }
}

// MARK: - Hand-Drawn Paths

/// Builds the pen paths for marks, in view coordinates. A little seeded
/// wobble makes them look drawn by hand without changing between frames.
nonisolated enum ScreenDrawingMarkPathBuilder {

    static let pointRingRadiusInPoints: CGFloat = 18
    /// Handwriting wraps at this width.
    static let writingWidthInPoints: CGFloat = 360
    static let stickyNoteWidthInPoints: CGFloat = 220
    /// Space between a frame and the area it goes around.
    static let framePaddingInPoints: CGFloat = 6

    /// The pen path for a stroked mark. Nil for marks drawn as text or a
    /// filled badge (label, step number).
    static func strokePath(for viewShape: ScreenDrawingMarkShape, wobbleSeed: UInt64) -> Path? {
        var randomNumbers = SeededRandomNumbers(seed: wobbleSeed)
        switch viewShape {
        case .pointRing(let center):
            return loopPath(
                around: CGRect(
                    x: center.x - pointRingRadiusInPoints, y: center.y - pointRingRadiusInPoints,
                    width: pointRingRadiusInPoints * 2, height: pointRingRadiusInPoints * 2
                ),
                randomNumbers: &randomNumbers
            )
        case .ring(let rect, _):
            return ringLoopPath(hugging: rect, randomNumbers: &randomNumbers)
        case .highlight(let rect):
            return wavyLinePath(
                from: CGPoint(x: rect.minX, y: rect.midY),
                to: CGPoint(x: rect.maxX, y: rect.midY),
                waveHeight: 0.8,
                randomNumbers: &randomNumbers
            )
        case .underline(let start, let width):
            return wavyLinePath(
                from: CGPoint(x: start.x, y: start.y + 3),
                to: CGPoint(x: start.x + width, y: start.y + 3 + randomNumbers.nextCGFloat(in: -2...2)),
                waveHeight: 1.4,
                randomNumbers: &randomNumbers
            )
        case .arrow(let from, let to, _):
            return arrowPath(from: from, to: to, randomNumbers: &randomNumbers)
        case .frame(let rect, _):
            let paddedRect = rect.insetBy(dx: -framePaddingInPoints, dy: -framePaddingInPoints)
            return Path(roundedRect: paddedRect, cornerRadius: 10, style: .continuous)
        case .trace(let points, _):
            return smoothPath(through: points)
        case .check(let center):
            // A short stroke down, then a long one up, drawn in that order.
            var path = Path()
            path.move(to: CGPoint(x: center.x - 11, y: center.y - 1))
            path.addLine(to: CGPoint(x: center.x - 3, y: center.y + 8 + randomNumbers.nextCGFloat(in: -1...1)))
            path.addLine(to: CGPoint(x: center.x + 13, y: center.y - 12 + randomNumbers.nextCGFloat(in: -1.5...1.5)))
            return path
        case .cross(let center):
            var path = Path()
            path.move(to: CGPoint(x: center.x - 10, y: center.y - 10))
            path.addLine(to: CGPoint(x: center.x + 10 + randomNumbers.nextCGFloat(in: -1.5...1.5), y: center.y + 10))
            path.move(to: CGPoint(x: center.x + 10, y: center.y - 10))
            path.addLine(to: CGPoint(x: center.x - 10, y: center.y + 10 + randomNumbers.nextCGFloat(in: -1.5...1.5)))
            return path
        case .node(let rect, _, let style, let iconSymbolName, _):
            // A picture box has no outline (see `drawPictureNode`).
            if ScreenDrawingBoardPictureNode.isPicture(style: style, hasIcon: iconSymbolName != nil) {
                return nil
            }
            // Drawn as one pen stroke around the box, so it reveals like
            // the other marks.
            return boardBoxOutlinePath(for: rect, style: style)
        case .group(let rect, _):
            return Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
        case .link(let points, _):
            return softLinkPath(through: points)
        case .tie(let from, let to, let ringRect, _):
            // The arrow first, then the loop around the real thing.
            var path = straightArrowPath(from: from, to: to)
            path.addPath(ringLoopPath(hugging: ringRect, randomNumbers: &randomNumbers))
            return path
        case .zoom(let sourceRect, let lensRect, _, _):
            // A neat outline around the small thing, then a line from it to
            // the lens, drawn in that order.
            let outlinedRect = sourceRect.insetBy(dx: -4, dy: -4)
            var path = Path(roundedRect: outlinedRect, cornerRadius: 6, style: .continuous)
            let lineEnds = ScreenDrawingBoardDiagramLayout.linkEndpoints(from: outlinedRect, to: lensRect, gap: 4)
            path.move(to: lineEnds.start)
            path.addLine(to: lineEnds.end)
            return path
        case .callout(let rect, _, _, _):
            return Path(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerRadius: 8, style: .continuous)
        case .label, .stepNumber, .write, .sticky, .spotlight, .board, .flowDot, .boxGlow, .chart, .table, .formula, .stepList,
             .questionPill, .boardBackdrop, .freeShape, .styledText:
            return nil
        }
    }

    /// A smooth curve through every point (Catmull-Rom turned into cubic
    /// Bézier pieces), so a few points the model gives read as one stroke.
    static func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let firstPoint = points.first else { return path }
        path.move(to: firstPoint)
        guard points.count > 2 else {
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
            return path
        }
        for segmentIndex in 0..<(points.count - 1) {
            let previousPoint = points[max(0, segmentIndex - 1)]
            let startPoint = points[segmentIndex]
            let endPoint = points[segmentIndex + 1]
            let nextPoint = points[min(points.count - 1, segmentIndex + 2)]
            let firstControlPoint = CGPoint(
                x: startPoint.x + (endPoint.x - previousPoint.x) / 6,
                y: startPoint.y + (endPoint.y - previousPoint.y) / 6
            )
            let secondControlPoint = CGPoint(
                x: endPoint.x - (nextPoint.x - startPoint.x) / 6,
                y: endPoint.y - (nextPoint.y - startPoint.y) / 6
            )
            path.addCurve(to: endPoint, control1: firstControlPoint, control2: secondControlPoint)
        }
        return path
    }

    /// How a ring's loop hugs the box it goes around.
    nonisolated struct RingLoopGeometry: Equatable {
        /// 2 is an oval; higher values square the loop off, like a pill.
        let roundnessExponent: Double
        let center: CGPoint
        let radiusX: CGFloat
        let radiusY: CGFloat
    }

    /// The loop for ring(...): a pill for wide or tall things (a file row,
    /// a line of text, a sidebar) and a rounder loop for compact ones (a
    /// button, an icon). Either way every corner of the box is inside the
    /// loop, instead of an oval that cuts through the ends of a wide box or
    /// balloons far past it.
    static func ringLoopGeometry(hugging targetRect: CGRect) -> RingLoopGeometry {
        let targetAspectRatio = targetRect.width / max(1, targetRect.height)
        let isElongated = targetAspectRatio >= 2.2 || targetAspectRatio <= 1 / 2.2

        // A little room between the box and the pen line.
        var paddedRect = isElongated
            ? targetRect.insetBy(dx: -6, dy: -5)
            : targetRect.insetBy(dx: -4, dy: -4)
        // Very flat boxes (a menu title, a line of text) still get a loop
        // you can see, not a squashed line.
        let minimumPaddedHeight: CGFloat = 22
        if paddedRect.height < minimumPaddedHeight {
            paddedRect = paddedRect.insetBy(dx: 0, dy: -(minimumPaddedHeight - paddedRect.height) / 2)
        }
        let minimumPaddedWidth: CGFloat = 22
        if paddedRect.width < minimumPaddedWidth {
            paddedRect = paddedRect.insetBy(dx: -(minimumPaddedWidth - paddedRect.width) / 2, dy: 0)
        }

        let roundnessExponent: Double = isElongated ? 4 : 2.6
        let halfWidth = paddedRect.width / 2
        let halfHeight = paddedRect.height / 2
        // The loop is |x/rx|^n + |y/ry|^n = 1. Scaling both radii by
        // 2^(1/n) puts the box's corners exactly on it. For a pill, the
        // short side gets a fixed margin and the long side only as much as
        // the corners need, so a wide row's ring stays close to its ends.
        let radiusX: CGFloat
        let radiusY: CGFloat
        if isElongated {
            let shortSideScale = 1.3
            let longSideScale = pow(1 - pow(1 / shortSideScale, roundnessExponent), -1 / roundnessExponent)
            if targetAspectRatio >= 1 {
                radiusX = halfWidth * CGFloat(longSideScale)
                radiusY = halfHeight * CGFloat(shortSideScale)
            } else {
                radiusX = halfWidth * CGFloat(shortSideScale)
                radiusY = halfHeight * CGFloat(longSideScale)
            }
        } else {
            let cornerScale = CGFloat(pow(2, 1 / roundnessExponent))
            radiusX = halfWidth * cornerScale
            radiusY = halfHeight * cornerScale
        }
        return RingLoopGeometry(
            roundnessExponent: roundnessExponent,
            center: CGPoint(x: paddedRect.midX, y: paddedRect.midY),
            radiusX: radiusX,
            radiusY: radiusY
        )
    }

    /// A pen loop following `ringLoopGeometry`, with the same seeded wobble
    /// and small overshoot as `loopPath`.
    static func ringLoopPath(hugging targetRect: CGRect, randomNumbers: inout SeededRandomNumbers) -> Path {
        let geometry = ringLoopGeometry(hugging: targetRect)
        let startAngle = -Double.pi * 0.62 + randomNumbers.nextValue(in: -0.2...0.2)
        let sweepAngle = Double.pi * 2 * 1.09
        let firstWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        let secondWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        let spiralGrowth = randomNumbers.nextValue(in: 0.03...0.06)
        let shapePower = 2 / geometry.roundnessExponent

        var path = Path()
        let stepCount = 96
        for stepIndex in 0...stepCount {
            let stepFraction = Double(stepIndex) / Double(stepCount)
            let angle = startAngle + sweepAngle * stepFraction
            let wobble = 1
                + 0.02 * sin(3 * angle + firstWavePhase)
                + 0.012 * sin(5 * angle + secondWavePhase)
                + spiralGrowth * stepFraction
            let cosine = cos(angle)
            let sine = sin(angle)
            // Superellipse: the sign keeps the quadrant, the power squares it.
            let shapedX = (cosine < 0 ? -1 : 1) * pow(abs(cosine), shapePower)
            let shapedY = (sine < 0 ? -1 : 1) * pow(abs(sine), shapePower)
            let point = CGPoint(
                x: geometry.center.x + CGFloat(shapedX * wobble) * geometry.radiusX,
                y: geometry.center.y + CGFloat(shapedY * wobble) * geometry.radiusY
            )
            if stepIndex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    /// An oval loop around a box, started near the top-left and overshooting
    /// a little past where it began, like a circle drawn with a pen.
    static func loopPath(around rect: CGRect, randomNumbers: inout SeededRandomNumbers) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radiusX = rect.width / 2
        let radiusY = rect.height / 2
        let startAngle = -Double.pi * 0.62 + randomNumbers.nextValue(in: -0.2...0.2)
        let sweepAngle = Double.pi * 2 * 1.09
        let firstWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        let secondWavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        // The loop ends a little outside where it started, so the overlap
        // shows instead of closing perfectly.
        let spiralGrowth = randomNumbers.nextValue(in: 0.03...0.07)

        var path = Path()
        let stepCount = 72
        for stepIndex in 0...stepCount {
            let stepFraction = Double(stepIndex) / Double(stepCount)
            let angle = startAngle + sweepAngle * stepFraction
            let wobble = 1
                + 0.025 * sin(3 * angle + firstWavePhase)
                + 0.015 * sin(5 * angle + secondWavePhase)
                + spiralGrowth * stepFraction
            let point = CGPoint(
                x: center.x + CGFloat(cos(angle) * wobble) * radiusX,
                y: center.y + CGFloat(sin(angle) * wobble) * radiusY
            )
            if stepIndex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    static func wavyLinePath(
        from startPoint: CGPoint,
        to endPoint: CGPoint,
        waveHeight: CGFloat,
        randomNumbers: inout SeededRandomNumbers
    ) -> Path {
        let lineLength = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
        let stepCount = max(2, Int(lineLength / 8))
        let wavePhase = randomNumbers.nextValue(in: 0...(2 * Double.pi))
        // Perpendicular to the line, for the wobble.
        let normalX = lineLength > 0 ? -(endPoint.y - startPoint.y) / lineLength : 0
        let normalY = lineLength > 0 ? (endPoint.x - startPoint.x) / lineLength : 1

        var path = Path()
        for stepIndex in 0...stepCount {
            let stepFraction = CGFloat(stepIndex) / CGFloat(stepCount)
            let offset = waveHeight * CGFloat(sin(Double(stepFraction) * 9 + wavePhase))
            let point = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * stepFraction + normalX * offset,
                y: startPoint.y + (endPoint.y - startPoint.y) * stepFraction + normalY * offset
            )
            if stepIndex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    /// The explainer's link: a straight route becomes a gentle arc (bowing
    /// up, like a hand-drawn line); a bent route keeps its bends. No arrow
    /// head: the flowing dashes show which way it goes.
    static func softLinkPath(through routePoints: [CGPoint]) -> Path {
        var path = Path()
        guard let firstPoint = routePoints.first, routePoints.count >= 2 else { return path }
        path.move(to: firstPoint)
        if routePoints.count == 2 {
            path.addQuadCurve(to: routePoints[1], control: softLinkControlPoint(from: firstPoint, to: routePoints[1]))
        } else {
            for routePoint in routePoints.dropFirst() {
                path.addLine(to: routePoint)
            }
        }
        return path
    }

    /// The arc's control point: off the middle of the line, toward the top
    /// of the screen (smaller y in view coordinates), by 8% of its length
    /// and at most 18 points.
    static func softLinkControlPoint(from startPoint: CGPoint, to endPoint: CGPoint) -> CGPoint {
        let lineLength = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
        guard lineLength > 0.001 else { return startPoint }
        let bowDistance = min(18, lineLength * 0.08)
        // The perpendicular that points up the screen.
        var perpendicular = CGPoint(x: (endPoint.y - startPoint.y) / lineLength, y: -(endPoint.x - startPoint.x) / lineLength)
        if perpendicular.y > 0 {
            perpendicular = CGPoint(x: -perpendicular.x, y: -perpendicular.y)
        }
        return CGPoint(
            x: (startPoint.x + endPoint.x) / 2 + perpendicular.x * bowDistance,
            y: (startPoint.y + endPoint.y) / 2 + perpendicular.y * bowDistance
        )
    }

    /// A point `fraction` of the way along a link as `softLinkPath` draws it,
    /// so a flowing dot rides on the line.
    static func pointOnSoftLink(atFraction fraction: CGFloat, through routePoints: [CGPoint]) -> CGPoint {
        guard routePoints.count == 2 else {
            return ScreenDrawingBoardDiagramLayout.point(atFraction: fraction, along: routePoints)
        }
        let clampedFraction = min(1, max(0, fraction))
        let startPoint = routePoints[0]
        let endPoint = routePoints[1]
        let controlPoint = softLinkControlPoint(from: startPoint, to: endPoint)
        let remainingFraction = 1 - clampedFraction
        return CGPoint(
            x: remainingFraction * remainingFraction * startPoint.x + 2 * remainingFraction * clampedFraction * controlPoint.x + clampedFraction * clampedFraction * endPoint.x,
            y: remainingFraction * remainingFraction * startPoint.y + 2 * remainingFraction * clampedFraction * controlPoint.y + clampedFraction * clampedFraction * endPoint.y
        )
    }

    /// The outline of a whiteboard box in its style, in view coordinates
    /// (y down), drawn as one stroke.
    static func boardBoxOutlinePath(for rect: CGRect, style: ScreenDrawingBoardBoxStyle) -> Path {
        switch style {
        case .box, .person:
            return Path(roundedRect: rect, cornerRadius: min(12, rect.height / 2), style: .continuous)
        case .pill:
            return Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        case .circle:
            return Path(ellipseIn: rect)
        case .diamond:
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        case .document:
            let foldSize = min(16, rect.width / 4, rect.height / 3)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + 6, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - foldSize, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + foldSize))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 6))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - 6, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + 6, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - 6), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6))
            path.addQuadCurve(to: CGPoint(x: rect.minX + 6, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            path.closeSubpath()
            // The folded corner.
            path.move(to: CGPoint(x: rect.maxX - foldSize, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - foldSize, y: rect.minY + foldSize))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + foldSize))
            return path
        case .database:
            // A cylinder: sides and the rounded bottom, then the top's oval.
            let ovalHeight = min(18, rect.height * 0.28)
            let radiusX = rect.width / 2
            let radiusY = ovalHeight / 2
            let bezierHandle: CGFloat = 0.5523
            let topCenterY = rect.minY + radiusY
            let bottomCenterY = rect.maxY - radiusY
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: topCenterY))
            path.addLine(to: CGPoint(x: rect.minX, y: bottomCenterY))
            path.addCurve(
                to: CGPoint(x: rect.midX, y: rect.maxY),
                control1: CGPoint(x: rect.minX, y: bottomCenterY + bezierHandle * radiusY),
                control2: CGPoint(x: rect.midX - bezierHandle * radiusX, y: rect.maxY)
            )
            path.addCurve(
                to: CGPoint(x: rect.maxX, y: bottomCenterY),
                control1: CGPoint(x: rect.midX + bezierHandle * radiusX, y: rect.maxY),
                control2: CGPoint(x: rect.maxX, y: bottomCenterY + bezierHandle * radiusY)
            )
            path.addLine(to: CGPoint(x: rect.maxX, y: topCenterY))
            path.addEllipse(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: ovalHeight))
            return path
        case .cloud:
            // Bumps around an oval: each piece of the oval bulges outward.
            let bumpCount = max(7, Int((rect.width + rect.height) / 34))
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radiusX = rect.width / 2 * 0.86
            let radiusY = rect.height / 2 * 0.80
            func ovalPoint(_ angle: CGFloat, scale: CGFloat) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * radiusX * scale, y: center.y + sin(angle) * radiusY * scale)
            }
            var path = Path()
            path.move(to: ovalPoint(-CGFloat.pi / 2, scale: 1))
            for bumpIndex in 0..<bumpCount {
                let startAngle = -CGFloat.pi / 2 + CGFloat(bumpIndex) / CGFloat(bumpCount) * 2 * CGFloat.pi
                let endAngle = -CGFloat.pi / 2 + CGFloat(bumpIndex + 1) / CGFloat(bumpCount) * 2 * CGFloat.pi
                path.addQuadCurve(to: ovalPoint(endAngle, scale: 1), control: ovalPoint((startAngle + endAngle) / 2, scale: 1.32))
            }
            path.closeSubpath()
            return path
        }
    }

    /// A straight shaft and its head, for whiteboard links: a dot can then
    /// travel exactly along it.
    static func straightArrowPath(from startPoint: CGPoint, to endPoint: CGPoint) -> Path {
        let arrowLength = max(1, hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y))
        let arrivalAngle = atan2(endPoint.y - startPoint.y, endPoint.x - startPoint.x)
        let headLength = min(13, arrowLength * 0.35)
        let headSpreadAngle: CGFloat = 0.5
        var path = Path()
        path.move(to: startPoint)
        path.addLine(to: endPoint)
        path.move(to: CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle - headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle - headSpreadAngle)
        ))
        path.addLine(to: endPoint)
        path.addLine(to: CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle + headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle + headSpreadAngle)
        ))
        return path
    }

    /// A gently curved shaft, then the two strokes of the head, in drawing
    /// order (so a trimmed path draws the head last).
    static func arrowPath(from startPoint: CGPoint, to endPoint: CGPoint, randomNumbers: inout SeededRandomNumbers) -> Path {
        let deltaX = endPoint.x - startPoint.x
        let deltaY = endPoint.y - startPoint.y
        let arrowLength = max(1, hypot(deltaX, deltaY))
        let bendDirection: CGFloat = randomNumbers.nextValue(in: 0.0...1.0) < 0.5 ? -1 : 1
        let bendAmount = min(arrowLength * 0.18, 60) * bendDirection
        let controlPoint = CGPoint(
            x: (startPoint.x + endPoint.x) / 2 - deltaY / arrowLength * bendAmount,
            y: (startPoint.y + endPoint.y) / 2 + deltaX / arrowLength * bendAmount
        )

        var path = Path()
        path.move(to: startPoint)
        path.addQuadCurve(to: endPoint, control: controlPoint)

        // The head follows the curve's direction where it arrives.
        let arrivalAngle = atan2(endPoint.y - controlPoint.y, endPoint.x - controlPoint.x)
        let headLength = min(15, arrowLength * 0.35)
        let headSpreadAngle: CGFloat = 0.5
        let firstHeadEnd = CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle - headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle - headSpreadAngle)
        )
        let secondHeadEnd = CGPoint(
            x: endPoint.x - headLength * cos(arrivalAngle + headSpreadAngle),
            y: endPoint.y - headLength * sin(arrivalAngle + headSpreadAngle)
        )
        path.move(to: firstHeadEnd)
        path.addLine(to: endPoint)
        path.addLine(to: secondHeadEnd)
        return path
    }
}

/// Small deterministic random numbers (SplitMix64), so a mark's wobble is
/// the same on every frame.
nonisolated struct SeededRandomNumbers {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func nextValue(in range: ClosedRange<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        mixed = mixed ^ (mixed >> 31)
        let unitValue = Double(mixed >> 11) / Double(1 << 53)
        return range.lowerBound + (range.upperBound - range.lowerBound) * unitValue
    }

    mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat(nextValue(in: Double(range.lowerBound)...Double(range.upperBound)))
    }
}

// MARK: - Overlay View

/// Draws the marks on one display's overlay. Click-through, like the rest
/// of the overlay, and never in screenshots (Clicky leaves its own windows
/// out of captures).
struct ScreenDrawingMarksView: View {
    @ObservedObject var screenDrawingCanvas: ScreenDrawingCanvas
    let screenFrame: CGRect

    /// Labels, notes and sticky notes use Clicky's display face (Shantell
    /// Sans, bundled), the same hand as the download site's notes. Labels
    /// and written notes sit on a solid card in a deeper step of the mark's
    /// ink with white text (text in ink alone was hard to read on busy or
    /// dark screens; every card passes 4.5:1, see `cardFillColor`), with a
    /// thin white edge so the card still stands out on blue backgrounds.
    private static let textCardTextColor = Color.white
    /// White on yellow is unreadable, so yellow cards get Clicky's navy ink
    /// (11:1).
    private static let textOnYellowCardColor = Color(hex: "#0E1C36")

    private static func textColor(onCardOfColor cardColor: Color) -> Color {
        cardColor == swiftUIColor(for: .yellow) ? textOnYellowCardColor : textCardTextColor
    }

    /// The bright inks are right for lines but too light under small white
    /// text, so cards use a deeper step of the same hue. Contrast of white
    /// on each: blue 4.97, red 5.62, green 5.62, orange 6.06, purple 5.96.
    private static func cardFillColor(forInkColor inkColor: Color) -> Color {
        if inkColor == swiftUIColor(for: .blue) { return Color(hex: "#076BE3") }
        if inkColor == swiftUIColor(for: .red) { return Color(hex: "#C62828") }
        if inkColor == swiftUIColor(for: .green) { return Color(hex: "#007834") }
        if inkColor == swiftUIColor(for: .orange) { return Color(hex: "#A84300") }
        if inkColor == swiftUIColor(for: .purple) { return Color(hex: "#7B3FD6") }
        return inkColor
    }

    private static let labelPillFontSize: CGFloat = 16
    private static let writtenNoteFontSize: CGFloat = 17
    private static let penLineWidth: CGFloat = 3.5
    private static let stickyNotePaperColor = Color(red: 1.0, green: 0.95, blue: 0.69)
    private static let stickyNoteInkColor = Color(hex: "#0E1C36")

    /// The mark's own color (any color the model named), else its ink;
    /// on a board the ink names use the board's palette.
    static func penColor(for mark: ScreenDrawingMark) -> Color {
        if let customInkColor = mark.customInkColor {
            // Clicky's navy is the default for free words; on a board it
            // means "the board's text color" (navy would vanish on the
            // dark card).
            if mark.boardContentRect != nil, customInkColor == .navy {
                return Color(hex: ScreenDrawingBoardTheme.current.primaryTextHex)
            }
            return swiftUIColor(for: customInkColor)
        }
        if mark.boardContentRect != nil {
            return Color(hex: ScreenDrawingBoardTheme.current.inkHex(for: mark.inkColor))
        }
        return swiftUIColor(for: mark.inkColor)
    }

    static func swiftUIColor(for rgbColor: ScreenDrawingRGBColor) -> Color {
        Color(.sRGB, red: rgbColor.red, green: rgbColor.green, blue: rgbColor.blue, opacity: rgbColor.alpha)
    }

    static func swiftUIColor(for inkColor: ScreenDrawingInkColor) -> Color {
        switch inkColor {
        case .blue:
            return DS.Colors.overlayCursorBlue
        case .red:
            return Color(red: 1.0, green: 0.3, blue: 0.31)
        case .green:
            return Color(red: 0.13, green: 0.77, blue: 0.37)
        case .orange:
            return Color(red: 1.0, green: 0.62, blue: 0.1)
        case .purple:
            return Color(red: 0.66, green: 0.33, blue: 0.97)
        case .yellow:
            return Color(red: 0.98, green: 0.8, blue: 0.08)
        }
    }

    var body: some View {
        TimelineView(.animation(paused: !screenDrawingCanvas.isAnimating)) { timelineContext in
            Canvas { graphicsContext, canvasSize in
                // When nothing is animating, the timeline's date is stale;
                // every mark is finished by then anyway.
                let drawingDate = screenDrawingCanvas.isAnimating ? timelineContext.date : Date()
                let wholeDrawingOpacity = Self.fadeOpacity(erasingStartDate: screenDrawingCanvas.erasingStartDate, at: drawingDate)
                guard wholeDrawingOpacity > 0 else { return }
                graphicsContext.opacity = wholeDrawingOpacity

                let visibleArea = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -40, dy: -40)

                // Spotlights first, so the dimming sits under every other
                // mark, then whiteboard cards, so their marks sit on them,
                // then groups, so their boxes sit inside them.
                // The soft scene behind a card goes under everything.
                let marksInDrawingOrder = screenDrawingCanvas.marks.filter { Self.isBackdrop($0.shape) }
                    + screenDrawingCanvas.marks.filter { Self.isSpotlight($0.shape) }
                    + screenDrawingCanvas.marks.filter { Self.isBoard($0.shape) }
                    + screenDrawingCanvas.marks.filter { Self.isGroup($0.shape) }
                    + screenDrawingCanvas.marks.filter {
                        !Self.isBackdrop($0.shape) && !Self.isSpotlight($0.shape) && !Self.isBoard($0.shape) && !Self.isGroup($0.shape)
                    }

                for mark in marksInDrawingOrder {
                    let revealProgress = mark.revealProgress(at: drawingDate)
                    guard revealProgress > 0 else { continue }
                    let markOpacity = Self.fadeOpacity(erasingStartDate: mark.individualErasingStartDate, at: drawingDate)
                        * ScreenDrawingCanvas.dimmedOpacity(dimmingStartDate: mark.dimmingStartDate, at: drawingDate)
                    guard markOpacity > 0 else { continue }
                    let viewShape = mark.shape.convertedToView(ofScreenFrame: screenFrame)
                    guard viewShape.approximateBounds.intersects(visibleArea) else { continue }

                    var markContext = graphicsContext
                    markContext.opacity *= markOpacity

                    // On a whiteboard: the page pans and the camera pushes
                    // in, both inside the card.
                    if let boardContentRect = mark.boardContentRect {
                        applyBoardScene(
                            boardContentRect: boardContentRect,
                            mark: mark,
                            viewShape: viewShape,
                            drawingDate: drawingDate,
                            to: &markContext
                        )
                    }

                    // A box changing in place: the old one fades out while
                    // the new one pops in and is written in again.
                    var revealProgressForShape = revealProgress
                    var pictureMorphForShape: ScreenDrawingPictureMorph?
                    if let changeStartDate = mark.changeStartDate, let shapeBeforeChange = mark.shapeBeforeChange {
                        let changeProgress = ScreenDrawingBoardChangeTiming.progress(
                            secondsSinceChange: drawingDate.timeIntervalSince(changeStartDate)
                        )
                        if changeProgress < 1,
                           let pictureMorph = ScreenDrawingPictureMorph(from: shapeBeforeChange, to: mark.shape, changeProgress: changeProgress) {
                            // A moving picture (the aperture, the photo)
                            // changes itself instead of fading out.
                            pictureMorphForShape = pictureMorph
                        } else if changeProgress < 1 {
                            let oldShapeOpacity = ScreenDrawingBoardChangeTiming.oldShapeOpacity(changeProgress: changeProgress)
                            if oldShapeOpacity > 0 {
                                var oldShapeContext = markContext
                                oldShapeContext.opacity *= oldShapeOpacity
                                draw(
                                    shapeBeforeChange.convertedToView(ofScreenFrame: screenFrame),
                                    drawingDate: drawingDate,
                                    wobbleSeed: mark.wobbleSeed,
                                    inkColor: Self.penColor(for: mark),
                                    isOnBoard: mark.boardContentRect != nil,
                                    revealProgress: 1,
                                    canvasSize: canvasSize,
                                    in: oldShapeContext
                                )
                            }
                            revealProgressForShape = min(revealProgress, ScreenDrawingBoardChangeTiming.newShapeRevealProgress(changeProgress: changeProgress))
                            guard revealProgressForShape > 0 else { continue }
                        }
                    }

                    draw(
                        viewShape,
                        drawingDate: drawingDate,
                        wobbleSeed: mark.wobbleSeed,
                        inkColor: Self.penColor(for: mark),
                        isOnBoard: mark.boardContentRect != nil,
                        revealProgress: revealProgressForShape,
                        canvasSize: canvasSize,
                        pictureMorph: pictureMorphForShape,
                        in: markContext
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }

    private static func isBoard(_ markShape: ScreenDrawingMarkShape) -> Bool {
        if case .board = markShape {
            return true
        }
        return false
    }

    private static func isBackdrop(_ markShape: ScreenDrawingMarkShape) -> Bool {
        if case .boardBackdrop = markShape {
            return true
        }
        return false
    }

    private static func viewRect(_ appKitRect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: appKitRect.minX - screenFrame.minX,
            y: screenFrame.maxY - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    /// The box a mark is about, for telling whether the camera is on it.
    private static func cameraTargetRect(of viewShape: ScreenDrawingMarkShape) -> CGRect? {
        switch viewShape {
        case .node(let rect, _, _, _, _), .boxGlow(let rect):
            return rect
        default:
            return nil
        }
    }

    /// Moves a whiteboard mark with its board: a page turn pans it (off to
    /// the left while the old page fades, in from the right on the new
    /// page), and the camera scales the board around the box it pushed
    /// into, blurring and fading everything else. Both stay inside the
    /// card, below its title.
    private func applyBoardScene(
        boardContentRect: CGRect,
        mark: ScreenDrawingMark,
        viewShape: ScreenDrawingMarkShape,
        drawingDate: Date,
        to markContext: inout GraphicsContext
    ) {
        // Captions sit in the strip under the drawing: the camera and the
        // page pan leave them where they are.
        guard mark.markIdentifier != ScreenDrawingBoardCaptionStrip.markIdentifier else { return }
        let viewBoardContentRect = Self.viewRect(boardContentRect, screenFrame: screenFrame)

        var pageTurnOffset: CGFloat = 0
        if mark.slidesAwayWhileErasing, let erasingStartDate = mark.individualErasingStartDate {
            pageTurnOffset = ScreenDrawingBoardPagePan.outgoingOffset(
                secondsSinceTurn: drawingDate.timeIntervalSince(erasingStartDate),
                eraseDurationInSeconds: ScreenDrawingCanvas.eraseDurationInSeconds,
                boardWidth: viewBoardContentRect.width
            )
        } else if mark.slidesInWithPageTurn {
            let incoming = ScreenDrawingBoardPagePan.incoming(
                secondsSinceStart: drawingDate.timeIntervalSince(mark.drawStartDate),
                boardWidth: viewBoardContentRect.width
            )
            pageTurnOffset = incoming.offset
            markContext.opacity *= incoming.opacity
        }

        let cameraMovesOnThisBoard = screenDrawingCanvas.boardCameraMoves
            .filter { $0.boardContentRect == boardContentRect }
            .map { cameraMove in
                ScreenDrawingBoardCameraMove(
                    boardContentRect: viewBoardContentRect,
                    targetRect: cameraMove.targetRect.map { Self.viewRect($0, screenFrame: screenFrame) },
                    startDate: cameraMove.startDate
                )
            }
        let cameraShot: ScreenDrawingBoardCameraShot? = cameraMovesOnThisBoard.isEmpty
            ? nil
            : ScreenDrawingBoardCamera.shot(at: drawingDate, moves: cameraMovesOnThisBoard, boardContentRect: viewBoardContentRect)
        let isPushedIn = cameraShot?.isPushedIn == true
        guard abs(pageTurnOffset) > 0.5 || isPushedIn else { return }

        // Inside the card only, so nothing slides or zooms over its edge
        // or its title.
        let cardPadding = ScreenDrawingBoard.cardPaddingInPoints
        let insideCardRect = CGRect(
            x: viewBoardContentRect.minX - cardPadding + 2,
            y: viewBoardContentRect.minY - 6,
            width: viewBoardContentRect.width + (cardPadding - 2) * 2,
            height: viewBoardContentRect.height + 6 + cardPadding - 2
        )
        markContext.clip(to: Path(roundedRect: insideCardRect, cornerRadius: 14, style: .continuous))
        if abs(pageTurnOffset) > 0.5 {
            markContext.translateBy(x: pageTurnOffset, y: 0)
        }
        guard let cameraShot, isPushedIn else { return }
        markContext.translateBy(x: viewBoardContentRect.midX, y: viewBoardContentRect.midY)
        markContext.scaleBy(x: cameraShot.scale, y: cameraShot.scale)
        markContext.translateBy(x: -cameraShot.focusPoint.x, y: -cameraShot.focusPoint.y)
        if !ScreenDrawingBoardCamera.isCameraTarget(markRect: Self.cameraTargetRect(of: viewShape), targetRect: cameraShot.targetRect) {
            let closeness = cameraShot.closeness
            markContext.opacity *= 1 - ScreenDrawingBoardCamera.backgroundFadeAmount * Double(closeness)
            markContext.addFilter(.blur(radius: ScreenDrawingBoardCamera.backgroundBlurRadiusInPoints * closeness))
        }
    }

    private static func isGroup(_ markShape: ScreenDrawingMarkShape) -> Bool {
        if case .group = markShape {
            return true
        }
        return false
    }

    private static func isSpotlight(_ markShape: ScreenDrawingMarkShape) -> Bool {
        if case .spotlight = markShape {
            return true
        }
        return false
    }

    /// 1 until a fade starts, then down to 0 over the erase duration.
    private static func fadeOpacity(erasingStartDate: Date?, at drawingDate: Date) -> Double {
        guard let erasingStartDate else { return 1 }
        let erasedFraction = drawingDate.timeIntervalSince(erasingStartDate) / ScreenDrawingCanvas.eraseDurationInSeconds
        // A fade can be set to start later (a board caption fades when the
        // next one starts), so before then the mark stays fully there.
        return min(1, max(0, 1 - erasedFraction))
    }

    private func draw(
        _ viewShape: ScreenDrawingMarkShape,
        drawingDate: Date,
        wobbleSeed: UInt64,
        inkColor penColor: Color,
        isOnBoard: Bool = false,
        revealProgress: Double,
        canvasSize: CGSize,
        pictureMorph: ScreenDrawingPictureMorph? = nil,
        in graphicsContext: GraphicsContext
    ) {
        // On a board: clean geometric lines (no hand-drawn wobble) and,
        // instead of the white casing that keeps lines readable on the
        // real screen, the card's own color, which leaves a neat gap
        // where lines cross.
        let casingColor: Color = isOnBoard ? Self.boardCardColor : .white.opacity(0.85)
        let boardTheme = ScreenDrawingBoardTheme.current
        let boardStrokePath = (isOnBoard && boardTheme.usesCrispLines)
            ? ScreenDrawingMarkPathBuilder.crispBoardStrokePath(for: viewShape)
            : nil
        if let strokePath = boardStrokePath ?? ScreenDrawingMarkPathBuilder.strokePath(for: viewShape, wobbleSeed: wobbleSeed) {
            let revealedPath = strokePath.trimmedPath(from: 0, to: revealProgress)
            let isHighlighterBand: Bool
            if case .highlight = viewShape { isHighlighterBand = true } else { isHighlighterBand = false }
            if isOnBoard, boardTheme.paintsWatercolorWashUnderLines, !isHighlighterBand {
                // Storybook watercolor: a wide, blurred, see-through stroke
                // of the same color under the line, so it looks soaked into
                // the paper instead of printed on it.
                var watercolorWashContext = graphicsContext
                watercolorWashContext.addFilter(.blur(radius: 2.5))
                let washColor: Color
                if case .link = viewShape {
                    washColor = Self.boardFlowLineColor
                } else {
                    washColor = penColor
                }
                watercolorWashContext.stroke(
                    revealedPath,
                    with: .color(washColor.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round)
                )
            }
            switch viewShape {
            case .highlight(let rect):
                // A highlighter: a wide translucent band, no glow.
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(penColor.opacity(0.28)),
                    style: StrokeStyle(lineWidth: max(8, rect.height + 4), lineCap: .butt, lineJoin: .round)
                )
            case .link:
                // One calm solid stroke in the look's link color (the dark
                // math-video look adds a small arrow head through
                // `crispBoardStrokePath`); motion comes from the flowing
                // dots, not the line itself.
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(Self.boardFlowLineColor),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            case .group:
                // A soft dashed outline around boxes that belong together
                // ("your Mac", "the internet"): lighter than the boxes, so
                // it reads as an area, not another box.
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(penColor.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [8, 6])
                )
            case .frame:
                // Dashed, a little thinner than the pen, so it reads as "this
                // whole area" rather than "this one thing".
                // A white casing under the ink (instead of a glow) keeps the
                // line readable on dark, blue or busy screens.
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(casingColor),
                    style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round, dash: [10, 7])
                )
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(penColor),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [10, 7])
                )
            default:
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(casingColor),
                    style: StrokeStyle(lineWidth: Self.penLineWidth + 2.5, lineCap: .round, lineJoin: .round)
                )
                graphicsContext.stroke(
                    revealedPath,
                    with: .color(penColor),
                    style: StrokeStyle(lineWidth: Self.penLineWidth, lineCap: .round, lineJoin: .round)
                )
            }
        }

        // Words appear once their shape is mostly drawn.
        let textOpacity = max(0, min(1, (revealProgress - 0.55) / 0.45))

        switch viewShape {
        case .ring(let rect, let label):
            guard let label, textOpacity > 0 else { return }
            if isOnBoard {
                // On a board: plain words in the ring's color just right of
                // the rectangle (left when the right is the card's edge),
                // no pill.
                var boardLabelContext = graphicsContext
                boardLabelContext.opacity *= textOpacity
                let resolvedBoardLabel = boardLabelContext.resolve(
                    Text(label)
                        .font(Self.boardFont(size: Self.boardNodeFontSize, weight: .medium))
                        .foregroundColor(penColor)
                )
                let boardLabelWidth = resolvedBoardLabel.measure(in: CGSize(width: 400, height: 100)).width
                let surroundingRect = rect.insetBy(dx: -6, dy: -6)
                let fitsOnTheRight = surroundingRect.maxX + 10 + boardLabelWidth < canvasSize.width
                boardLabelContext.draw(
                    resolvedBoardLabel,
                    at: fitsOnTheRight
                        ? CGPoint(x: surroundingRect.maxX + 10, y: rect.midY)
                        : CGPoint(x: surroundingRect.minX - 10, y: rect.midY),
                    anchor: fitsOnTheRight ? .leading : .trailing
                )
                return
            }
            // The name sits just outside the loop (which is wider than the
            // box), on the right unless it would run off the screen.
            let ringLoopGeometry = ScreenDrawingMarkPathBuilder.ringLoopGeometry(hugging: rect)
            let ringRightEdge = ringLoopGeometry.center.x + ringLoopGeometry.radiusX + 8
            let ringLeftEdge = ringLoopGeometry.center.x - ringLoopGeometry.radiusX - 8
            let fitsOnTheRight = ringRightEdge + estimatedLabelPillWidth(of: label) < canvasSize.width
            drawLabelPill(
                label,
                at: fitsOnTheRight
                    ? CGPoint(x: ringRightEdge, y: rect.midY)
                    : CGPoint(x: ringLeftEdge, y: rect.midY),
                anchor: fitsOnTheRight ? .leading : .trailing,
                color: penColor,
                opacity: textOpacity,
                canvasSize: canvasSize,
                in: graphicsContext
            )

        case .frame(let rect, let label):
            guard let label, textOpacity > 0 else { return }
            // The name sits just above the frame's top-left corner, or just
            // inside it when the frame touches the top of the screen.
            let frameTop = rect.minY - ScreenDrawingMarkPathBuilder.framePaddingInPoints
            let labelFitsAbove = frameTop > 30
            drawLabelPill(
                label,
                at: CGPoint(x: rect.minX, y: labelFitsAbove ? frameTop - 4 : frameTop + 6),
                anchor: labelFitsAbove ? .bottomLeading : .topLeading,
                color: penColor,
                opacity: textOpacity,
                canvasSize: canvasSize,
                in: graphicsContext
            )

        case .trace(let points, let label):
            guard let label, let lastPoint = points.last, textOpacity > 0 else { return }
            drawLabelPill(label, at: CGPoint(x: lastPoint.x + 10, y: lastPoint.y), anchor: .leading, color: penColor, opacity: textOpacity, canvasSize: canvasSize, in: graphicsContext)

        case .arrow(let from, let to, let label):
            guard let label, textOpacity > 0 else { return }
            // The name sits at the arrow's tail, on the side away from where
            // the arrow goes.
            let deltaX = to.x - from.x
            let deltaY = to.y - from.y
            let labelAnchor: UnitPoint
            let labelPosition: CGPoint
            if abs(deltaX) >= abs(deltaY) {
                labelAnchor = deltaX >= 0 ? .trailing : .leading
                labelPosition = CGPoint(x: from.x + (deltaX >= 0 ? -8 : 8), y: from.y)
            } else {
                labelAnchor = deltaY >= 0 ? .bottom : .top
                labelPosition = CGPoint(x: from.x, y: from.y + (deltaY >= 0 ? -6 : 6))
            }
            drawLabelPill(label, at: labelPosition, anchor: labelAnchor, color: penColor, opacity: textOpacity, canvasSize: canvasSize, in: graphicsContext)

        case .label(let topLeft, let text):
            // Written words have no stroke, so they fade in over the reveal.
            drawLabelPill(text, at: topLeft, anchor: .topLeading, color: penColor, opacity: revealProgress, canvasSize: canvasSize, in: graphicsContext)

        case .write(let topLeft, let text):
            drawWrittenNote(text, topLeft: topLeft, inkColor: penColor, revealProgress: revealProgress, canvasSize: canvasSize, in: graphicsContext)

        case .sticky(let topLeft, let text):
            drawStickyNote(text, topLeft: topLeft, revealProgress: revealProgress, canvasSize: canvasSize, in: graphicsContext)

        case .spotlight(let rect):
            // Dim the whole display except a rounded hole around the box.
            var dimmingPath = Path(CGRect(origin: .zero, size: canvasSize))
            dimmingPath.addPath(Path(roundedRect: rect.insetBy(dx: -8, dy: -8), cornerRadius: 12, style: .continuous))
            graphicsContext.fill(
                dimmingPath,
                with: .color(Color.black.opacity(0.45 * revealProgress)),
                style: FillStyle(eoFill: true)
            )

        case .stepNumber(let center, let number):
            // A badge that pops in.
            let badgeRadius: CGFloat = 13 * CGFloat(min(1, revealProgress * 1.15))
            let badgeRect = CGRect(x: center.x - badgeRadius, y: center.y - badgeRadius, width: badgeRadius * 2, height: badgeRadius * 2)
            graphicsContext.fill(Path(ellipseIn: badgeRect.insetBy(dx: -1.5, dy: -1.5)), with: .color(.white.opacity(0.9)))
            graphicsContext.fill(Path(ellipseIn: badgeRect), with: .color(Self.cardFillColor(forInkColor: penColor)))
            var numberContext = graphicsContext
            numberContext.opacity *= revealProgress
            numberContext.draw(
                Text("\(number)").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundColor(.white),
                at: center,
                anchor: .center
            )

        case .board(let rect, let title, let pageLabel):
            drawBoardCard(rect: rect, title: title, pageLabel: pageLabel, revealProgress: revealProgress, in: graphicsContext)

        case .node(let rect, let text, let style, let iconSymbolName, let look):
            if let iconSymbolName, ScreenDrawingBoardPictureNode.isPicture(style: style, hasIcon: true) {
                drawPictureNode(rect: rect, text: text, symbolName: iconSymbolName, look: look, revealProgress: revealProgress, pictureMorph: pictureMorph, in: graphicsContext)
                return
            }
            // A pale wash of the ink inside the box's shape, then a small
            // icon, then the words written in from left to right.
            var washContext = graphicsContext
            washContext.opacity *= revealProgress
            washContext.fill(
                ScreenDrawingMarkPathBuilder.boardBoxOutlinePath(for: rect, style: style),
                with: .color(penColor.opacity(0.1))
            )
            guard textOpacity > 0 else { return }
            let textArea = Self.boardBoxTextArea(in: rect, style: style)
            let textPadding: CGFloat = 8
            var iconWidthWithGap: CGFloat = 0
            var resolvedIconImage: GraphicsContext.ResolvedText?
            if let iconSymbolName, NSImage(systemSymbolName: iconSymbolName, accessibilityDescription: nil) != nil {
                // Set as text with an explicit color (template shading
                // isn't reliably applied in this Canvas).
                resolvedIconImage = graphicsContext.resolve(
                    Text(Image(systemName: iconSymbolName))
                        .font(.system(size: Self.boardNodeIconSize * 0.85, weight: .medium))
                        .foregroundColor(penColor)
                )
                iconWidthWithGap = Self.boardNodeIconSize + 6
            }
            let resolvedNodeText = graphicsContext.resolve(
                Text(text)
                    .font(Self.boardFont(size: Self.boardNodeFontSize))
                    .foregroundColor(Self.boardInkColor)
            )
            let availableTextSize = CGSize(
                width: max(10, textArea.width - textPadding * 2 - iconWidthWithGap),
                height: max(10, textArea.height - textPadding * 2)
            )
            var resolvedNodeTextThatFits = resolvedNodeText
            var measuredTextSize = resolvedNodeText.measure(in: CGSize(width: availableTextSize.width, height: 1_000))
            if measuredTextSize.height > availableTextSize.height {
                // A board shrunk for a small display: a smaller size fits.
                resolvedNodeTextThatFits = graphicsContext.resolve(
                    Text(text)
                        .font(Self.boardFont(size: Self.boardNodeSmallFontSize))
                        .foregroundColor(Self.boardInkColor)
                )
                measuredTextSize = resolvedNodeTextThatFits.measure(in: availableTextSize)
            } else {
                measuredTextSize = resolvedNodeText.measure(in: availableTextSize)
            }
            // The icon and the words are centered together in the box.
            let contentWidth = iconWidthWithGap + measuredTextSize.width
            let contentLeft = textArea.midX - contentWidth / 2
            let centeredTextRect = CGRect(
                x: contentLeft + iconWidthWithGap,
                y: textArea.midY - measuredTextSize.height / 2,
                width: measuredTextSize.width,
                height: measuredTextSize.height
            )
            if let resolvedIconImage {
                var iconContext = graphicsContext
                iconContext.opacity *= textOpacity
                iconContext.draw(
                    resolvedIconImage,
                    at: CGPoint(x: contentLeft + Self.boardNodeIconSize / 2, y: textArea.midY),
                    anchor: .center
                )
            }
            // Written in: the words show from left to right as if the pen
            // moved across them, instead of fading in all at once.
            var textContext = graphicsContext
            textContext.clip(to: Path(CGRect(
                x: centeredTextRect.minX - 2,
                y: centeredTextRect.minY - 4,
                width: (centeredTextRect.width + 4) * CGFloat(textOpacity),
                height: centeredTextRect.height + 8
            )))
            textContext.draw(resolvedNodeTextThatFits, in: centeredTextRect)

        case .link(let points, let label):
            guard let label, textOpacity > 0 else { return }
            // Small navy words just above the line's middle, no pill, so the
            // board stays calm.
            let lineMiddle = ScreenDrawingMarkPathBuilder.pointOnSoftLink(atFraction: 0.5, through: points)
            var linkLabelContext = graphicsContext
            linkLabelContext.opacity *= textOpacity
            linkLabelContext.draw(
                Text(label)
                    .font(Self.boardFont(size: Self.boardGroupLabelFontSize).italic())
                    .foregroundColor(Self.boardSecondaryTextColor),
                at: CGPoint(x: lineMiddle.x, y: lineMiddle.y - 8),
                anchor: .bottom
            )

        case .group(let rect, let label):
            guard let label, textOpacity > 0 else { return }
            // The group's name sits inside its top-left corner, small and
            // in the group's ink, so it labels the area without a pill.
            var groupLabelContext = graphicsContext
            groupLabelContext.opacity *= textOpacity
            groupLabelContext.draw(
                Text(label)
                    .font(Self.boardFont(size: Self.boardGroupLabelFontSize).italic())
                    .foregroundColor(Self.boardSecondaryTextColor),
                at: CGPoint(x: rect.minX + 14, y: rect.minY + 5),
                anchor: .topLeading
            )

        case .flowDot(let points, let destinationRect, let label):
            if let destinationRect {
                drawBoxGlow(
                    around: destinationRect,
                    strength: ScreenDrawingFlowTiming.destinationGlowStrength(atRevealProgress: revealProgress),
                    color: penColor,
                    in: graphicsContext
                )
            }
            guard let travelFraction = ScreenDrawingFlowTiming.dotTravelFraction(atRevealProgress: revealProgress) else { return }
            // The dot follows the same route as the link, bends included.
            func pointAlongLink(_ fraction: CGFloat) -> CGPoint {
                ScreenDrawingMarkPathBuilder.pointOnSoftLink(atFraction: fraction, through: points)
            }
            // A short fading tail behind the dot shows which way it goes.
            for tailStep in 1...4 {
                let tailFraction = travelFraction - CGFloat(tailStep) * 0.035
                guard tailFraction > 0 else { break }
                let tailRadius = 5.5 - CGFloat(tailStep)
                let tailCenter = pointAlongLink(tailFraction)
                graphicsContext.fill(
                    Path(ellipseIn: CGRect(x: tailCenter.x - tailRadius, y: tailCenter.y - tailRadius, width: tailRadius * 2, height: tailRadius * 2)),
                    with: .color(penColor.opacity(0.5 - Double(tailStep) * 0.1))
                )
            }
            let dotCenter = pointAlongLink(travelFraction)
            let dotRadius: CGFloat = 7
            graphicsContext.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotRadius - 2.5, y: dotCenter.y - dotRadius - 2.5, width: (dotRadius + 2.5) * 2, height: (dotRadius + 2.5) * 2)),
                with: .color(.white)
            )
            graphicsContext.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotRadius, y: dotCenter.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)),
                with: .color(penColor)
            )
            if let label {
                // What travels (a request, a key) rides just above the dot.
                drawLabelPill(
                    label,
                    at: CGPoint(x: dotCenter.x, y: dotCenter.y - dotRadius - 6),
                    anchor: .bottom,
                    color: penColor,
                    opacity: 1,
                    canvasSize: canvasSize,
                    in: graphicsContext
                )
            }

        case .boxGlow(let rect):
            drawBoxGlow(
                around: rect,
                strength: ScreenDrawingFlowTiming.boxGlowStrength(atRevealProgress: revealProgress),
                color: penColor,
                in: graphicsContext
            )

        case .tie(_, _, let ringRect, let label):
            guard let label, textOpacity > 0 else { return }
            let ringLoopGeometry = ScreenDrawingMarkPathBuilder.ringLoopGeometry(hugging: ringRect)
            let ringRightEdge = ringLoopGeometry.center.x + ringLoopGeometry.radiusX + 8
            let ringLeftEdge = ringLoopGeometry.center.x - ringLoopGeometry.radiusX - 8
            let fitsOnTheRight = ringRightEdge + estimatedLabelPillWidth(of: label) < canvasSize.width
            drawLabelPill(
                label,
                at: fitsOnTheRight ? CGPoint(x: ringRightEdge, y: ringRect.midY) : CGPoint(x: ringLeftEdge, y: ringRect.midY),
                anchor: fitsOnTheRight ? .leading : .trailing,
                color: penColor,
                opacity: textOpacity,
                canvasSize: canvasSize,
                in: graphicsContext
            )

        case .chart(let kind, let rect, let items, let unit):
            drawChart(kind: kind, rect: rect, items: items, unit: unit, inkColor: penColor, revealProgress: revealProgress, in: graphicsContext)

        case .table(let rect, let rows):
            drawTable(rect: rect, rows: rows, inkColor: penColor, revealProgress: revealProgress, in: graphicsContext)

        case .formula(let center, let text, let fontSize):
            drawFormula(text, centeredOn: center, fontSize: fontSize, revealProgress: revealProgress, in: graphicsContext)

        case .stepList(let rowFrames, let items, let isRecap, let fontSize):
            drawStepList(rowFrames: rowFrames, items: items, isRecap: isRecap, fontSize: fontSize, inkColor: penColor, revealProgress: revealProgress, in: graphicsContext)

        case .zoom(_, let lensRect, let pictureIdentifier, let label):
            drawZoomLens(
                lensRect: lensRect,
                pictureIdentifier: pictureIdentifier,
                label: label,
                inkColor: penColor,
                revealProgress: revealProgress,
                canvasSize: canvasSize,
                in: graphicsContext
            )

        case .callout(let rect, let number, let text, let legendRowRect):
            // The badge pops in on the outline's top-left corner.
            let outlinedRect = rect.insetBy(dx: -4, dy: -4)
            drawNumberBadge(
                number,
                center: CGPoint(x: outlinedRect.minX, y: outlinedRect.minY),
                radius: 12,
                inkColor: penColor,
                revealProgress: min(1, revealProgress * 2.5),
                in: graphicsContext
            )
            if let legendRowRect {
                drawLegendRow(
                    number: number,
                    text: text,
                    rowRect: legendRowRect,
                    inkColor: penColor,
                    revealProgress: max(0, min(1, (revealProgress - 0.4) / 0.6)),
                    in: graphicsContext
                )
            }

        case .questionPill(let rect, let text):
            drawQuestionPill(rect: rect, text: text, revealProgress: revealProgress, in: graphicsContext)

        case .boardBackdrop(let rect, let pictureIdentifier):
            guard let softScenePicture = ScreenDrawingZoomPictureStore.picture(forIdentifier: pictureIdentifier) else { return }
            var backdropContext = graphicsContext
            backdropContext.opacity *= ScreenDrawingSceneEasing.easeOut(revealProgress)
            backdropContext.draw(Image(decorative: softScenePicture, scale: 1).interpolation(.medium), in: rect)

        case .freeShape(_, let elements, let style, let label):
            drawFreeShape(elements: elements, style: style, inkColor: penColor, revealProgress: revealProgress, in: graphicsContext)
            guard let label, textOpacity > 0, let shapeBounds = ScreenDrawingFreeShapeBuilder.bounds(of: elements) else { return }
            let fitsOnTheRight = shapeBounds.maxX + 12 + estimatedLabelPillWidth(of: label) < canvasSize.width
            drawLabelPill(
                label,
                at: fitsOnTheRight ? CGPoint(x: shapeBounds.maxX + 12, y: shapeBounds.midY) : CGPoint(x: shapeBounds.minX - 12, y: shapeBounds.midY),
                anchor: fitsOnTheRight ? .leading : .trailing,
                color: penColor,
                opacity: textOpacity,
                canvasSize: canvasSize,
                in: graphicsContext
            )

        case .styledText(let origin, let text, let style):
            drawStyledText(text, origin: origin, style: style, inkColor: penColor, isOnBoard: isOnBoard, revealProgress: revealProgress, in: graphicsContext)

        case .pointRing, .highlight, .underline, .check, .cross:
            return
        }
    }

    /// Free drawing: the outline is drawn by the pen (a white casing under
    /// it on the real screen keeps it readable), and the fill washes in
    /// once the outline is mostly there.
    private func drawFreeShape(
        elements: [ScreenDrawingPathElement],
        style: ScreenDrawingShapeStyle,
        inkColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let shapePath = Path(ScreenDrawingFreeShapeBuilder.cgPath(from: elements))
        var shapeContext = graphicsContext
        shapeContext.opacity *= style.opacity

        let fillOpacity = ScreenDrawingFreeShapeTiming.fillOpacity(revealProgress: revealProgress, hasOutline: style.hasOutline)
        if fillOpacity > 0 {
            if let fillColor = style.fillColor {
                shapeContext.fill(shapePath, with: .color(Self.swiftUIColor(for: fillColor).opacity(fillOpacity)))
            } else if let inkFillOpacity = style.inkFillOpacity {
                shapeContext.fill(shapePath, with: .color(inkColor.opacity(inkFillOpacity * fillOpacity)))
            }
        }

        guard style.hasOutline else { return }
        let lineWidth = style.lineWidth ?? ScreenDrawingShapeStyle.defaultLineWidth
        let revealedPath = shapePath.trimmedPath(from: 0, to: revealProgress)
        let dashPattern = style.dashPattern ?? []
        // Dotted lines need round caps to show as dots.
        shapeContext.stroke(
            revealedPath,
            with: .color(.white.opacity(0.85)),
            style: StrokeStyle(lineWidth: lineWidth + 2.5, lineCap: .round, lineJoin: .round, dash: dashPattern)
        )
        shapeContext.stroke(
            revealedPath,
            with: .color(inkColor),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dashPattern)
        )
    }

    /// Words in their chosen font, typed in letter by letter, on an
    /// optional card; without a card a thin white casing (the same idea as
    /// the pen's) keeps them readable over a busy screen.
    private func drawStyledText(
        _ text: String,
        origin: CGPoint,
        style: ScreenDrawingTextStyle,
        inkColor: Color,
        isOnBoard: Bool = false,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let visibleCharacterCount = Int((Double(text.count) * revealProgress).rounded(.up))
        guard visibleCharacterCount > 0 else { return }
        let font = Self.styledTextFont(for: style)
        let fontSize = style.size ?? ScreenDrawingTextStyle.defaultSizeInPoints

        // Measured once in full, so the typed part never shifts as the
        // rest arrives (the rest is laid out but clear).
        let fullTextSize = graphicsContext.resolve(Text(text).font(font)).measure(
            in: CGSize(width: ScreenDrawingStyledTextLayout.maximumLineWidthInPoints, height: 4_000)
        )
        let textFrame = ScreenDrawingStyledTextLayout.frame(origin: origin, size: fullTextSize, alignment: style.alignment)

        if let backgroundColor = style.backgroundColor {
            let cardPadding = ScreenDrawingStyledTextLayout.cardPadding(forFontSize: fontSize)
            let cardRect = textFrame.insetBy(dx: -cardPadding, dy: -cardPadding * 0.6)
            var cardContext = graphicsContext
            cardContext.opacity *= min(1, revealProgress * 4)
            cardContext.fill(
                Path(roundedRect: cardRect, cornerRadius: min(14, cardRect.height / 3), style: .continuous),
                with: .color(Self.swiftUIColor(for: backgroundColor))
            )
        }

        let visibleText = String(text.prefix(visibleCharacterCount))
        let hiddenRemainder = String(text.dropFirst(visibleCharacterCount))
        func typedWords(in wordsColor: Color) -> Text {
            Text(visibleText).font(font).foregroundColor(wordsColor)
                + Text(hiddenRemainder).font(font).foregroundColor(.clear)
        }

        // On a board the card is calm already, so the words need no casing.
        if style.backgroundColor == nil, !isOnBoard {
            let casingWidth = max(1.2, fontSize / 18)
            let casingText = graphicsContext.resolve(typedWords(in: .white.opacity(0.9)))
            for casingAngleIndex in 0..<8 {
                let casingAngle = Double(casingAngleIndex) * .pi / 4
                let casingOffset = CGSize(width: cos(casingAngle) * casingWidth, height: sin(casingAngle) * casingWidth)
                graphicsContext.draw(casingText, in: textFrame.offsetBy(dx: casingOffset.width, dy: casingOffset.height))
            }
        }
        graphicsContext.draw(typedWords(in: inkColor), in: textFrame)
    }

    /// The SwiftUI font for free words: Clicky's handwriting by default,
    /// the system faces by design, or an installed font by name.
    static func styledTextFont(for style: ScreenDrawingTextStyle) -> Font {
        let fontSize = style.size ?? ScreenDrawingTextStyle.defaultSizeInPoints
        let systemWeight: Font.Weight = style.isBold ? .bold : .medium
        var font: Font
        switch ScreenDrawingFontFamily.named(style.fontName) {
        case .handwritten:
            font = style.isBold ? ClickyFonts.display(size: fontSize) : ClickyFonts.spoken(size: fontSize)
        case .systemSans:
            font = .system(size: fontSize, weight: systemWeight, design: .default)
        case .systemRounded:
            font = .system(size: fontSize, weight: systemWeight, design: .rounded)
        case .systemSerif:
            font = .system(size: fontSize, weight: systemWeight, design: .serif)
        case .systemMonospaced:
            font = .system(size: fontSize, weight: systemWeight, design: .monospaced)
        case .installed(let familyName):
            font = .custom(familyName, size: fontSize)
            if style.isBold {
                font = font.bold()
            }
        }
        if style.isItalic {
            font = font.italic()
        }
        return font
    }

    /// The question above a whiteboard: a navy pill opens from the middle,
    /// then the words are written in from left to right.
    private func drawQuestionPill(rect: CGRect, text: String, revealProgress: Double, in graphicsContext: GraphicsContext) {
        let sidePadding = ScreenDrawingQuestionPillLayout.sidePaddingInPoints
        let resolvedQuestion = graphicsContext.resolve(
            Text(text)
                .font(Self.boardFont(size: ScreenDrawingQuestionPillLayout.fontSize, weight: .medium))
                .foregroundColor(.white)
        )
        let questionSize = resolvedQuestion.measure(in: CGSize(width: max(40, rect.width - sidePadding * 2), height: rect.height))
        let fullPillWidth = min(rect.width, questionSize.width + sidePadding * 2)
        let openProgress = ScreenDrawingSceneEasing.easeOut(min(1, revealProgress / 0.3))
        let currentPillWidth = max(rect.height, fullPillWidth * CGFloat(openProgress))
        let pillRect = CGRect(x: rect.midX - currentPillWidth / 2, y: rect.minY, width: currentPillWidth, height: rect.height)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: rect.height / 2, style: .continuous)

        var pillContext = graphicsContext
        pillContext.opacity *= min(1, revealProgress * 5)
        pillContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 4))
            shadowContext.fill(pillPath, with: .color(Self.questionPillColor))
        }

        let writeProgress = max(0, min(1, (revealProgress - 0.3) / 0.7))
        guard writeProgress > 0 else { return }
        let questionRect = CGRect(
            x: rect.midX - questionSize.width / 2,
            y: rect.midY - questionSize.height / 2,
            width: questionSize.width,
            height: questionSize.height
        )
        var questionContext = pillContext
        questionContext.clip(to: Path(CGRect(
            x: questionRect.minX - 2,
            y: questionRect.minY - 4,
            width: (questionRect.width + 4) * CGFloat(writeProgress),
            height: questionRect.height + 8
        )))
        questionContext.draw(resolvedQuestion, in: questionRect)
    }

    private static let questionPillColor = Color(hex: "#0E1C36")

    // MARK: - Zoom And Callouts

    /// The lens: a white card that grows out of the line's end, showing the
    /// zoomed picture with an ink edge, and the label under it.
    private func drawZoomLens(
        lensRect: CGRect,
        pictureIdentifier: Int,
        label: String?,
        inkColor lensColor: Color,
        revealProgress: Double,
        canvasSize: CGSize,
        in graphicsContext: GraphicsContext
    ) {
        // The outline and line draw first; the lens opens as the line
        // reaches it.
        let lensProgress = max(0, min(1, (revealProgress - 0.45) / 0.55))
        guard lensProgress > 0 else { return }
        let growScale = CGFloat(0.85 + 0.15 * lensProgress)
        var lensContext = graphicsContext
        lensContext.opacity *= min(1, lensProgress * 2)
        lensContext.translateBy(x: lensRect.midX, y: lensRect.midY)
        lensContext.scaleBy(x: growScale, y: growScale)
        lensContext.translateBy(x: -lensRect.midX, y: -lensRect.midY)

        let cardRect = lensRect.insetBy(dx: -5, dy: -5)
        let cardPath = Path(roundedRect: cardRect, cornerRadius: 14, style: .continuous)
        lensContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(0.25), radius: 14, x: 0, y: 5))
            shadowContext.fill(cardPath, with: .color(.white))
        }
        let picturePath = Path(roundedRect: lensRect, cornerRadius: 10, style: .continuous)
        if let zoomedPicture = ScreenDrawingZoomPictureStore.picture(forIdentifier: pictureIdentifier) {
            var pictureContext = lensContext
            pictureContext.clip(to: picturePath)
            pictureContext.draw(
                Image(decorative: zoomedPicture, scale: 1).interpolation(.high),
                in: lensRect
            )
        }
        lensContext.stroke(cardPath, with: .color(lensColor), lineWidth: 2.5)

        guard let label, revealProgress > 0.85 else { return }
        // Under the lens, or above it when the lens sits at the screen's
        // bottom.
        let labelFitsBelow = lensRect.maxY + 48 < canvasSize.height
        drawLabelPill(
            label,
            at: CGPoint(x: lensRect.midX, y: labelFitsBelow ? cardRect.maxY + 8 : cardRect.minY - 8),
            anchor: labelFitsBelow ? .top : .bottom,
            color: lensColor,
            opacity: min(1, (revealProgress - 0.85) / 0.15),
            canvasSize: canvasSize,
            in: graphicsContext
        )
    }

    /// A round badge in a deeper step of the ink with a white number,
    /// growing in with `revealProgress`.
    private func drawNumberBadge(
        _ number: Int,
        center: CGPoint,
        radius: CGFloat,
        inkColor badgeColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        guard revealProgress > 0 else { return }
        let grownRadius = radius * CGFloat(min(1, revealProgress * 1.15))
        let badgeRect = CGRect(x: center.x - grownRadius, y: center.y - grownRadius, width: grownRadius * 2, height: grownRadius * 2)
        graphicsContext.fill(Path(ellipseIn: badgeRect.insetBy(dx: -1.5, dy: -1.5)), with: .color(.white.opacity(0.9)))
        graphicsContext.fill(Path(ellipseIn: badgeRect), with: .color(Self.cardFillColor(forInkColor: badgeColor)))
        var numberContext = graphicsContext
        numberContext.opacity *= revealProgress
        numberContext.draw(
            Text("\(number)").font(.system(size: radius * 1.05, weight: .bold, design: .rounded)).foregroundColor(.white),
            at: center,
            anchor: .center
        )
    }

    /// One row of the callouts' legend: a small white card with the
    /// callout's badge and its words, written in from left to right. The
    /// card is only as wide as its words need.
    private func drawLegendRow(
        number: Int,
        text: String,
        rowRect: CGRect,
        inkColor badgeColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        guard revealProgress > 0 else { return }
        let badgeCenter = CGPoint(x: rowRect.minX + 18, y: rowRect.midY)
        let textLeft = rowRect.minX + 36
        let rightPadding: CGFloat = 14
        let resolvedRowText = graphicsContext.resolve(
            Text(text)
                .font(ClickyFonts.spoken(size: Self.legendRowFontSize))
                .foregroundColor(Self.boardInkColor)
        )
        let availableTextWidth = max(20, rowRect.maxX - rightPadding - textLeft)
        let measuredTextSize = resolvedRowText.measure(in: CGSize(width: availableTextWidth, height: rowRect.height))
        let cardRect = CGRect(
            x: rowRect.minX,
            y: rowRect.minY,
            width: min(rowRect.width, textLeft - rowRect.minX + measuredTextSize.width + rightPadding),
            height: rowRect.height
        )
        let cardPath = Path(roundedRect: cardRect, cornerRadius: 10, style: .continuous)

        var rowContext = graphicsContext
        rowContext.opacity *= min(1, revealProgress * 3)
        rowContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(0.2), radius: 6, x: 0, y: 2))
            shadowContext.fill(cardPath, with: .color(.white))
        }
        rowContext.stroke(cardPath, with: .color(Self.boardInkColor.opacity(0.08)), lineWidth: 1)
        drawNumberBadge(number, center: badgeCenter, radius: 11, inkColor: badgeColor, revealProgress: 1, in: rowContext)

        let textRect = CGRect(
            x: textLeft,
            y: rowRect.midY - measuredTextSize.height / 2,
            width: measuredTextSize.width,
            height: measuredTextSize.height
        )
        var textContext = rowContext
        textContext.clip(to: Path(CGRect(
            x: textRect.minX - 2,
            y: textRect.minY - 4,
            width: (textRect.width + 4) * CGFloat(revealProgress),
            height: textRect.height + 8
        )))
        textContext.draw(resolvedRowText, in: textRect)
    }

    private static let legendRowFontSize: CGFloat = 14

    /// A box on the board lit up: a soft wash of ink and a bright edge,
    /// at `strength` (0 = not lit, 1 = fully lit).
    /// "Look at this one": a soft wash of the ink behind the box and a
    /// pen underline under its name, like a teacher underlining a word.
    private func drawBoxGlow(around boxRect: CGRect, strength: Double, color glowColor: Color, in graphicsContext: GraphicsContext) {
        guard strength > 0 else { return }
        let washRect = boxRect.insetBy(dx: -8, dy: -6)
        let washPath = Path(roundedRect: washRect, cornerRadius: min(18, washRect.height / 2), style: .continuous)
        graphicsContext.fill(washPath, with: .color(glowColor.opacity(0.1 * strength)))
        let underlineWidth = min(boxRect.width * 0.7, 110)
        var underlinePath = Path()
        underlinePath.move(to: CGPoint(x: boxRect.midX - underlineWidth / 2, y: boxRect.maxY + 4))
        underlinePath.addQuadCurve(
            to: CGPoint(x: boxRect.midX + underlineWidth / 2, y: boxRect.maxY + 3),
            control: CGPoint(x: boxRect.midX, y: boxRect.maxY + 6)
        )
        graphicsContext.stroke(
            underlinePath.trimmedPath(from: 0, to: min(1, strength * 1.5)),
            with: .color(glowColor.opacity(strength)),
            style: StrokeStyle(lineWidth: 3, lineCap: .round)
        )
    }

    /// The explainer look for a box with an icon: a big picture (a yellow
    /// sun, a navy lens) that pops in, and its name written in under it
    /// from left to right. No outline.
    private func drawPictureNode(
        rect: CGRect,
        text: String,
        symbolName: String,
        look: ScreenDrawingBoardPictureLook,
        revealProgress: Double,
        pictureMorph: ScreenDrawingPictureMorph? = nil,
        in graphicsContext: GraphicsContext
    ) {
        let nameFontSize = rect.height < 70 ? Self.boardNodeSmallFontSize : Self.boardNodeFontSize
        func resolvedNameText(_ nameText: String) -> GraphicsContext.ResolvedText {
            graphicsContext.resolve(
                Text(nameText)
                    .font(Self.boardFont(size: nameFontSize))
                    .foregroundColor(Self.boardInkColor)
            )
        }
        let resolvedName = resolvedNameText(text)
        let nameSize = resolvedName.measure(in: CGSize(width: rect.width + 24, height: 200))
        let pictureNodeParts = ScreenDrawingBoardPictureNode.parts(of: rect, nameHeight: nameSize.height, gap: 6)

        // A moving picture changing in place stays fully drawn while it
        // changes; otherwise the picture builds up first, layer by layer.
        let pictureProgress = pictureMorph == nil ? min(1, revealProgress / ScreenDrawingPictureBuild.pictureShareOfReveal) : 1
        let easedPictureProgress = ScreenDrawingSceneEasing.easeOut(pictureProgress)
        let popScale = CGFloat(0.7 + 0.3 * easedPictureProgress)

        // Storybook watercolor: a pale, soft-edged color bloom behind the
        // picture, painted in as the picture builds.
        if pictureProgress > 0, let bloomHex = ScreenDrawingBoardTheme.current.pictureBloomHex(forPictureNamed: text) {
            var bloomContext = graphicsContext
            bloomContext.addFilter(.blur(radius: 6))
            bloomContext.opacity *= 0.65 * min(1, pictureProgress * 1.4)
            let bloomSize = pictureNodeParts.picture.width * 1.12 * popScale
            let bloomRect = CGRect(
                x: pictureNodeParts.picture.midX - bloomSize / 2,
                y: pictureNodeParts.picture.midY - bloomSize * 0.46,
                width: bloomSize,
                height: bloomSize * 0.92
            )
            bloomContext.fill(Path(ellipseIn: bloomRect), with: .color(Color(hex: bloomHex)))
        }
        var heroIllustrationName: String?
        if case .symbol(let pictureSymbolName) = ScreenDrawingPictureReference(storedName: symbolName) {
            heroIllustrationName = ScreenDrawingIllustrations.illustrationName(forSymbolName: pictureSymbolName)
        }
        let pictureArt = ScreenDrawingPictureLookup.art(forStoredName: symbolName)
        if pictureProgress > 0, heroIllustrationName == "aperture" || pictureArt != nil {
            // The detailed flat picture, like the launch video's explainer:
            // a hand-made one, one from the library or one the model drew.
            var illustrationState = ScreenDrawingIllustrations.state(forNodeText: text, look: look)
            if let pictureMorph {
                illustrationState = pictureMorph.stateBeforeChange.interpolated(
                    to: illustrationState,
                    fraction: CGFloat(pictureMorph.easedMotionProgress)
                )
            }
            var pictureContext = graphicsContext
            let showsDimLookItself = heroIllustrationName.map { ScreenDrawingIllustrations.showsDimLookItself(illustrationName: $0) } ?? false
            if !showsDimLookItself {
                pictureContext.opacity *= look.pictureOpacity
            }
            pictureContext.translateBy(x: pictureNodeParts.picture.midX, y: pictureNodeParts.picture.midY)
            let unitScale = pictureNodeParts.picture.width / 100
            pictureContext.scaleBy(x: unitScale, y: unitScale)
            pictureContext.translateBy(x: -50, y: -50)
            if heroIllustrationName == "aperture" {
                // The aperture is drawn from its geometry: it pops in whole.
                pictureContext.opacity *= min(1, pictureProgress * 1.6)
                pictureContext.translateBy(x: 50, y: 50)
                pictureContext.scaleBy(x: popScale, y: popScale)
                pictureContext.translateBy(x: -50, y: -50)
                drawAperture(openness: illustrationState.apertureOpenness, in: pictureContext)
            } else if let pictureArt {
                drawPictureArt(pictureArt, state: illustrationState, buildProgress: pictureProgress, in: pictureContext)
            }
        } else if pictureProgress > 0, NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) != nil {
            let pictureColor = ScreenDrawingBoardPictureNode.naturalColorHex(forSymbolName: symbolName).map { Color(hex: $0) }
                ?? Self.boardPictureInkColor
            // The symbol is set as text with an explicit color: a template
            // image's shading isn't reliably applied in the overlay's
            // Canvas, where it came out white on the white card.
            let resolvedPicture = graphicsContext.resolve(
                Text(Image(systemName: symbolName))
                    .font(.system(size: pictureNodeParts.picture.height * 0.8, weight: .medium))
                    .foregroundColor(pictureColor)
            )
            // Fitted into its square without stretching, popping in from a
            // little smaller with a soft ease out.
            let symbolSize = resolvedPicture.measure(in: CGSize(width: 1000, height: 1000))
            let fitScale = min(
                1,
                pictureNodeParts.picture.width / max(1, symbolSize.width),
                pictureNodeParts.picture.height / max(1, symbolSize.height)
            )
            var pictureContext = graphicsContext
            pictureContext.opacity *= min(1, pictureProgress * 1.6) * look.pictureOpacity
            pictureContext.translateBy(x: pictureNodeParts.picture.midX, y: pictureNodeParts.picture.midY)
            pictureContext.scaleBy(x: fitScale * popScale, y: fitScale * popScale)
            pictureContext.draw(resolvedPicture, at: .zero, anchor: .center)
        }

        // While a moving picture changes, its old name fades out and the
        // new one is written in after it.
        if let pictureMorph, pictureMorph.oldNameOpacity > 0 {
            let resolvedOldName = resolvedNameText(pictureMorph.textBeforeChange)
            let oldNameSize = resolvedOldName.measure(in: CGSize(width: rect.width + 24, height: 200))
            var oldNameContext = graphicsContext
            oldNameContext.opacity *= pictureMorph.oldNameOpacity
            oldNameContext.draw(resolvedOldName, in: CGRect(
                x: rect.midX - oldNameSize.width / 2,
                y: pictureNodeParts.name.minY,
                width: oldNameSize.width,
                height: oldNameSize.height
            ))
        }
        let nameProgress = pictureMorph?.newNameProgress ?? max(0, min(1, (revealProgress - 0.6) / 0.4))
        guard nameProgress > 0 else { return }
        let nameRect = CGRect(
            x: rect.midX - nameSize.width / 2,
            y: pictureNodeParts.name.minY,
            width: nameSize.width,
            height: nameSize.height
        )
        var nameContext = graphicsContext
        nameContext.clip(to: Path(CGRect(
            x: nameRect.minX - 2,
            y: nameRect.minY - 4,
            width: (nameRect.width + 4) * CGFloat(nameProgress),
            height: nameRect.height + 8
        )))
        nameContext.draw(resolvedName, in: nameRect)
    }

    /// One detailed picture in its 100x100 box (the context is already
    /// moved and scaled there): its layers back to front, each arriving a
    /// beat after the one behind it (`ScreenDrawingPictureBuild`; a few
    /// hand-made parts turn, drop or grow into place once), with the photo
    /// darkened by its state.
    private func drawPictureArt(
        _ pictureArt: ScreenDrawingPictureArt,
        state illustrationState: ScreenDrawingIllustrationState,
        buildProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let layerCount = pictureArt.layers.count
        for (layerIndex, layerAndPath) in zip(pictureArt.layers, pictureArt.layerPaths).enumerated() {
            let layer = layerAndPath.0
            guard let layerPath = layerAndPath.1 else { continue }
            let layerProgress = buildProgress >= 1
                ? 1
                : ScreenDrawingPictureBuild.layerProgress(layerIndex: layerIndex, layerCount: layerCount, buildProgress: buildProgress)
            guard layerProgress > 0 else { continue }
            var layerContext = graphicsContext
            layerContext.opacity *= layer.opacity
            if layerProgress < 1 {
                let partMotion = ScreenDrawingPictureBuild.partMotion(illustrationName: pictureArt.heroName, layerIndex: layerIndex)
                let arrival = ScreenDrawingPictureBuild.transform(for: partMotion, layerProgress: layerProgress)
                layerContext.opacity *= arrival.opacity
                layerContext.concatenate(arrival.transform)
            }
            if let strokeHex = layer.strokeHex {
                layerContext.stroke(
                    layerPath,
                    with: .color(Color(hex: strokeHex)),
                    style: StrokeStyle(lineWidth: layer.lineWidth, lineCap: .round, lineJoin: .round)
                )
                continue
            }
            guard let fillHex = layer.fillHex else { continue }
            if layer.castsShadow {
                layerContext.addFilter(.shadow(color: Color(hex: "#1B2A4A").opacity(0.22), radius: 2.2, x: 0, y: 2))
            }
            let fillStyle = FillStyle(eoFill: layer.usesEvenOddFill)
            if let fillBottomHex = layer.fillBottomHex {
                let layerBounds = layerPath.boundingRect
                layerContext.fill(layerPath, with: .linearGradient(
                    Gradient(colors: [Color(hex: fillHex), Color(hex: fillBottomHex)]),
                    startPoint: CGPoint(x: layerBounds.midX, y: layerBounds.minY),
                    endPoint: CGPoint(x: layerBounds.midX, y: layerBounds.maxY)
                ), style: fillStyle)
            } else {
                layerContext.fill(layerPath, with: .color(Color(hex: fillHex)), style: fillStyle)
            }
        }
        if pictureArt.heroName == "photo", illustrationState.photoDarkness > 0 {
            var darkeningContext = graphicsContext
            darkeningContext.opacity *= Double(illustrationState.photoDarkness) * min(1, buildProgress * 1.5)
            darkeningContext.fill(
                Path(ScreenDrawingIllustrations.photoPictureArea),
                with: .color(Color(hex: ScreenDrawingIllustrations.photoDarkeningHex))
            )
        }
    }

    /// The lens's aperture: a navy disc, every other blade a step lighter,
    /// thin blade edges in a pinwheel, and the cream opening, sized by how
    /// open it is.
    private func drawAperture(openness: CGFloat, in graphicsContext: GraphicsContext) {
        let apertureGeometry = ScreenDrawingApertureGeometry(openness: openness)
        let center = ScreenDrawingApertureGeometry.center
        let rimRadius = ScreenDrawingApertureGeometry.rimRadius
        let rimRect = CGRect(x: center.x - rimRadius, y: center.y - rimRadius, width: rimRadius * 2, height: rimRadius * 2)
        graphicsContext.fill(Path(ellipseIn: rimRect), with: .color(Color(hex: ScreenDrawingIllustrations.apertureBodyHex)))
        for bladeOutline in apertureGeometry.lighterBladeOutlines {
            var bladePath = Path()
            bladePath.addLines(bladeOutline)
            bladePath.closeSubpath()
            graphicsContext.fill(bladePath, with: .color(Color(hex: ScreenDrawingIllustrations.apertureLighterBladeHex)))
        }
        for bladeEdge in apertureGeometry.bladeEdges {
            var edgePath = Path()
            edgePath.move(to: bladeEdge.start)
            edgePath.addLine(to: bladeEdge.end)
            graphicsContext.stroke(
                edgePath,
                with: .color(Color(hex: ScreenDrawingIllustrations.apertureBladeEdgeHex).opacity(0.9)),
                style: StrokeStyle(lineWidth: 1.1, lineCap: .round)
            )
        }
        var openingPath = Path()
        openingPath.addLines(apertureGeometry.openingCorners)
        openingPath.closeSubpath()
        graphicsContext.fill(openingPath, with: .color(Color(hex: ScreenDrawingIllustrations.apertureOpeningHex)))
        graphicsContext.stroke(
            Path(ellipseIn: rimRect),
            with: .color(Color(hex: ScreenDrawingIllustrations.apertureRimHex)),
            lineWidth: 1.4
        )
    }

    // MARK: - Charts, Tables And Formulas

    /// Pie slice colors, in a fixed order (never cycled): the validated
    /// categorical palette for a white surface, blue first.
    private static let chartSliceColors: [Color] = [
        Color(hex: "#257de0"), Color(hex: "#f47230"), Color(hex: "#00b894"),
        Color(hex: "#f2a600"), Color(hex: "#ee7fac"), Color(hex: "#008a17"),
    ]
    /// Axis lines stay quiet so the data stands out.
    private static var chartAxisColor: Color { Color(hex: ScreenDrawingBoardTheme.current.ruleHex) }
    private static var chartSecondaryTextColor: Color { boardSecondaryTextColor }
    private static let chartLabelFontSize: CGFloat = 12

    private func chartText(_ words: String, isStrong: Bool = false) -> Text {
        Text(words)
            .font(Self.boardFont(size: Self.chartLabelFontSize, weight: isStrong ? .semibold : .regular))
            .foregroundColor(isStrong ? Self.boardInkColor : Self.chartSecondaryTextColor)
    }

    private func drawChart(
        kind: ScreenDrawingChartKind,
        rect: CGRect,
        items: [ScreenDrawingChartItem],
        unit: String?,
        inkColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        switch kind {
        case .bar:
            drawBarChart(rect: rect, items: items, unit: unit, inkColor: inkColor, revealProgress: revealProgress, in: graphicsContext)
        case .line:
            drawLineChart(rect: rect, items: items, unit: unit, inkColor: inkColor, revealProgress: revealProgress, in: graphicsContext)
        case .pie:
            drawPieChart(rect: rect, items: items, revealProgress: revealProgress, in: graphicsContext)
        }
    }

    private func drawChartBaseline(under plotRect: CGRect, revealProgress: Double, in graphicsContext: GraphicsContext) {
        var baselinePath = Path()
        baselinePath.move(to: CGPoint(x: plotRect.minX, y: plotRect.maxY))
        baselinePath.addLine(to: CGPoint(x: plotRect.minX + plotRect.width * CGFloat(min(1, revealProgress * 4)), y: plotRect.maxY))
        graphicsContext.stroke(baselinePath, with: .color(Self.chartAxisColor), lineWidth: 1)
    }

    /// Bars grow from the baseline one after another; each gets its number
    /// on top once it's full height, and its name underneath.
    private func drawBarChart(
        rect: CGRect,
        items: [ScreenDrawingChartItem],
        unit: String?,
        inkColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let plotRect = ScreenDrawingChartLayout.plotRect(in: rect)
        drawChartBaseline(under: plotRect, revealProgress: revealProgress, in: graphicsContext)
        let barFrames = ScreenDrawingChartLayout.barFrames(for: items.map(\.value), in: rect)
        for (barIndex, barFrame) in barFrames.enumerated() {
            let barProgress = ScreenDrawingChartLayout.pieceProgress(index: barIndex, count: barFrames.count, revealProgress: revealProgress)
            guard barProgress > 0 else { continue }
            // Ease out, so each bar slows as it reaches its height.
            let easedBarProgress = 1 - pow(1 - barProgress, 3)
            let grownHeight = barFrame.height * CGFloat(easedBarProgress)
            let grownBarFrame = CGRect(x: barFrame.minX, y: barFrame.maxY - grownHeight, width: barFrame.width, height: grownHeight)
            if grownHeight > 0.5 {
                // Rounded only at the top: the bottom sits on the baseline.
                let cornerRadius = min(4, grownHeight / 2, barFrame.width / 2)
                graphicsContext.fill(
                    Path(roundedRect: grownBarFrame, cornerRadii: RectangleCornerRadii(
                        topLeading: cornerRadius, bottomLeading: 0, bottomTrailing: 0, topTrailing: cornerRadius
                    )),
                    with: .color(inkColor)
                )
            }
            var labelContext = graphicsContext
            labelContext.opacity *= min(1, barProgress * 2)
            labelContext.draw(
                chartText(items[barIndex].label),
                at: CGPoint(x: barFrame.midX, y: plotRect.maxY + 5),
                anchor: .top
            )
            if barProgress >= 1 {
                graphicsContext.draw(
                    chartText(ScreenDrawingChartLayout.valueText(items[barIndex].value, unit: unit), isStrong: true),
                    at: CGPoint(x: barFrame.midX, y: barFrame.minY - 4),
                    anchor: .bottom
                )
            }
        }
    }

    /// The line is drawn left to right; dots appear as the pen passes
    /// them. Only the first and last values are written, to keep it calm.
    private func drawLineChart(
        rect: CGRect,
        items: [ScreenDrawingChartItem],
        unit: String?,
        inkColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let plotRect = ScreenDrawingChartLayout.plotRect(in: rect)
        drawChartBaseline(under: plotRect, revealProgress: revealProgress, in: graphicsContext)
        let linePoints = ScreenDrawingChartLayout.linePoints(for: items.map(\.value), in: rect)
        guard let firstPoint = linePoints.first else { return }
        var linePath = Path()
        linePath.move(to: firstPoint)
        for linePoint in linePoints.dropFirst() {
            linePath.addLine(to: linePoint)
        }
        graphicsContext.stroke(
            linePath.trimmedPath(from: 0, to: revealProgress),
            with: .color(inkColor),
            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        )
        let showsEveryName = linePoints.count <= 8
        for (pointIndex, linePoint) in linePoints.enumerated() {
            let pointFraction = linePoints.count == 1 ? 0 : Double(pointIndex) / Double(linePoints.count - 1)
            guard revealProgress >= pointFraction else { continue }
            let markerRadius: CGFloat = 4.5
            let markerRect = CGRect(x: linePoint.x - markerRadius, y: linePoint.y - markerRadius, width: markerRadius * 2, height: markerRadius * 2)
            graphicsContext.fill(Path(ellipseIn: markerRect.insetBy(dx: -2, dy: -2)), with: .color(.white))
            graphicsContext.fill(Path(ellipseIn: markerRect), with: .color(inkColor))
            let isFirstOrLast = pointIndex == 0 || pointIndex == linePoints.count - 1
            if showsEveryName || isFirstOrLast {
                graphicsContext.draw(chartText(items[pointIndex].label), at: CGPoint(x: linePoint.x, y: plotRect.maxY + 5), anchor: .top)
            }
            if isFirstOrLast {
                graphicsContext.draw(
                    chartText(ScreenDrawingChartLayout.valueText(items[pointIndex].value, unit: unit), isStrong: true),
                    at: CGPoint(x: linePoint.x, y: linePoint.y - 9),
                    anchor: .bottom
                )
            }
        }
    }

    /// The pie sweeps round clockwise from 12 o'clock; each slice gets its
    /// name and share once it is complete. A thin white gap parts slices.
    private func drawPieChart(
        rect: CGRect,
        items: [ScreenDrawingChartItem],
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        let pieItems = ScreenDrawingChartLayout.foldedPieItems(items)
        let sliceAngles = ScreenDrawingChartLayout.pieSliceAngles(for: pieItems.map(\.value))
        let pieCircle = ScreenDrawingChartLayout.pieCircle(in: rect)
        let sweptAngle = -Double.pi / 2 + revealProgress * 2 * Double.pi
        let pieTotal = pieItems.reduce(0) { $0 + max(0, $1.value) }
        for (sliceIndex, sliceAngle) in sliceAngles.enumerated() {
            let visibleEnd = min(sliceAngle.end, sweptAngle)
            guard visibleEnd > sliceAngle.start else { continue }
            var slicePath = Path()
            slicePath.move(to: pieCircle.center)
            slicePath.addArc(
                center: pieCircle.center,
                radius: pieCircle.radius,
                startAngle: .radians(sliceAngle.start),
                endAngle: .radians(visibleEnd),
                clockwise: false
            )
            slicePath.closeSubpath()
            let sliceColor = Self.chartSliceColors[sliceIndex % Self.chartSliceColors.count]
            graphicsContext.fill(slicePath, with: .color(sliceColor))
            graphicsContext.stroke(slicePath, with: .color(.white), lineWidth: 2)

            guard sweptAngle >= sliceAngle.end, pieTotal > 0 else { continue }
            let middleAngle = (sliceAngle.start + sliceAngle.end) / 2
            let labelPoint = CGPoint(
                x: pieCircle.center.x + CGFloat(cos(middleAngle)) * (pieCircle.radius + 10),
                y: pieCircle.center.y + CGFloat(sin(middleAngle)) * (pieCircle.radius + 10)
            )
            let sharePercent = (max(0, pieItems[sliceIndex].value) / pieTotal * 100).rounded()
            graphicsContext.draw(
                chartText("\(pieItems[sliceIndex].label) \(Int(sharePercent))%", isStrong: true),
                at: labelPoint,
                anchor: cos(middleAngle) >= 0 ? .leading : .trailing
            )
        }
    }

    /// A compare table: a header row on a pale wash of the ink, then rows
    /// written in one after another with quiet rules between them. Cells
    /// that say yes or no become a green check or a red cross.
    private func drawTable(rect: CGRect, rows: [[String]], inkColor: Color, revealProgress: Double, in graphicsContext: GraphicsContext) {
        let rowFrames = ScreenDrawingChartLayout.tableRowFrames(rowCount: rows.count, in: rect)
        let columnCount = max(1, rows.map(\.count).max() ?? 1)
        let columnWidth = rect.width / CGFloat(columnCount)
        for (rowIndex, rowFrame) in rowFrames.enumerated() {
            let rowProgress = ScreenDrawingChartLayout.pieceProgress(index: rowIndex, count: rowFrames.count, revealProgress: revealProgress)
            guard rowProgress > 0 else { continue }
            let isHeaderRow = rowIndex == 0 && rows.count > 1
            if isHeaderRow {
                graphicsContext.fill(
                    Path(roundedRect: rowFrame.insetBy(dx: 0, dy: 3), cornerRadius: 8, style: .continuous),
                    with: .color(inkColor.opacity(0.12 * rowProgress))
                )
            } else if rowIndex < rowFrames.count - 1 {
                var rulePath = Path()
                rulePath.move(to: CGPoint(x: rowFrame.minX, y: rowFrame.maxY))
                rulePath.addLine(to: CGPoint(x: rowFrame.minX + rowFrame.width * CGFloat(rowProgress), y: rowFrame.maxY))
                graphicsContext.stroke(rulePath, with: .color(Self.chartAxisColor), lineWidth: 1)
            }
            var rowContext = graphicsContext
            rowContext.opacity *= rowProgress
            for (columnIndex, cellText) in rows[rowIndex].enumerated() {
                let cellFrame = CGRect(
                    x: rowFrame.minX + columnWidth * CGFloat(columnIndex),
                    y: rowFrame.minY,
                    width: columnWidth,
                    height: rowFrame.height
                ).insetBy(dx: 10, dy: 2)
                let cellAnswer = ScreenDrawingChartLayout.yesOrNoAnswer(in: cellText)
                let cellWords: Text
                if let cellAnswer {
                    cellWords = Text(cellAnswer ? "✓" : "✗")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(cellAnswer ? Color(hex: "#008a17") : Color(hex: "#dc3c3d"))
                } else {
                    cellWords = Text(cellText)
                        .font(.system(size: 14, weight: isHeaderRow ? .semibold : .regular, design: .rounded))
                        .foregroundColor(Self.boardInkColor)
                }
                let resolvedCellWords = rowContext.resolve(cellWords)
                let measuredCellSize = resolvedCellWords.measure(in: cellFrame.size)
                rowContext.draw(
                    resolvedCellWords,
                    in: CGRect(
                        x: cellFrame.minX,
                        y: cellFrame.midY - measuredCellSize.height / 2,
                        width: cellFrame.width,
                        height: min(cellFrame.height, measuredCellSize.height)
                    )
                )
            }
        }
    }

    /// A step list: rows written one after another, each with a number
    /// badge (a pale wash of the ink with the number) or, in a recap, a
    /// green check; the words are written in from left to right.
    private func drawStepList(
        rowFrames: [CGRect],
        items: [String],
        isRecap: Bool,
        fontSize: CGFloat,
        inkColor: Color,
        revealProgress: Double,
        in graphicsContext: GraphicsContext
    ) {
        for (rowIndex, rowFrame) in rowFrames.enumerated() where rowIndex < items.count {
            let rowProgress = ScreenDrawingChartLayout.pieceProgress(index: rowIndex, count: rowFrames.count, revealProgress: revealProgress)
            guard rowProgress > 0 else { continue }
            let badgeCenter = ScreenDrawingLessonLayout.badgeCenter(inStepRow: rowFrame)
            let badgeRadius = ScreenDrawingLessonLayout.badgeRadius(inStepRow: rowFrame) * CGFloat(min(1, rowProgress * 3))
            let badgeRect = CGRect(x: badgeCenter.x - badgeRadius, y: badgeCenter.y - badgeRadius, width: badgeRadius * 2, height: badgeRadius * 2)
            if isRecap {
                let recapGreen = Color(hex: "#008a17")
                graphicsContext.fill(Path(ellipseIn: badgeRect), with: .color(recapGreen.opacity(0.14)))
                var checkPath = Path()
                checkPath.move(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.45, y: badgeCenter.y))
                checkPath.addLine(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.1, y: badgeCenter.y + badgeRadius * 0.38))
                checkPath.addLine(to: CGPoint(x: badgeCenter.x + badgeRadius * 0.5, y: badgeCenter.y - badgeRadius * 0.4))
                graphicsContext.stroke(
                    checkPath.trimmedPath(from: 0, to: min(1, rowProgress * 2)),
                    with: .color(recapGreen),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            } else {
                graphicsContext.fill(Path(ellipseIn: badgeRect), with: .color(inkColor.opacity(0.14)))
                var numberContext = graphicsContext
                numberContext.opacity *= min(1, rowProgress * 2)
                numberContext.draw(
                    Text("\(rowIndex + 1)")
                        .font(.system(size: max(10, fontSize * 0.85), weight: .bold, design: .rounded))
                        .foregroundColor(Self.boardInkColor),
                    at: badgeCenter,
                    anchor: .center
                )
            }
            let textRect = ScreenDrawingLessonLayout.textRect(inStepRow: rowFrame)
            let resolvedStepText = graphicsContext.resolve(
                Text(items[rowIndex])
                    .font(Self.boardFont(size: fontSize))
                    .foregroundColor(Self.boardInkColor)
            )
            let measuredStepTextSize = resolvedStepText.measure(in: textRect.size)
            let stepTextRect = CGRect(
                x: textRect.minX,
                y: textRect.midY - measuredStepTextSize.height / 2,
                width: measuredStepTextSize.width,
                height: min(textRect.height, measuredStepTextSize.height)
            )
            var stepTextContext = graphicsContext
            stepTextContext.clip(to: Path(CGRect(
                x: stepTextRect.minX - 2,
                y: stepTextRect.minY - 4,
                width: (stepTextRect.width + 4) * CGFloat(rowProgress),
                height: stepTextRect.height + 8
            )))
            stepTextContext.draw(resolvedStepText, in: stepTextRect)
        }
    }

    /// A formula in a serif face, superscripts and subscripts raised and
    /// lowered, written in from left to right.
    private func drawFormula(_ formulaText: String, centeredOn center: CGPoint, fontSize: CGFloat, revealProgress: Double, in graphicsContext: GraphicsContext) {
        let formulaPieces = ScreenDrawingFormulaText.pieces(from: formulaText)
        var formulaWords = Text("")
        for formulaPiece in formulaPieces {
            switch formulaPiece.position {
            case .normal:
                formulaWords = formulaWords + Text(formulaPiece.text).font(.system(size: fontSize, design: .serif))
            case .superscript:
                formulaWords = formulaWords + Text(formulaPiece.text)
                    .font(.system(size: fontSize * 0.62, design: .serif))
                    .baselineOffset(fontSize * 0.42)
            case .subscript:
                formulaWords = formulaWords + Text(formulaPiece.text)
                    .font(.system(size: fontSize * 0.62, design: .serif))
                    .baselineOffset(-fontSize * 0.18)
            }
        }
        let resolvedFormula = graphicsContext.resolve(formulaWords.foregroundColor(Self.boardInkColor))
        let measuredFormulaSize = resolvedFormula.measure(in: CGSize(width: 2_000, height: 400))
        let formulaRect = CGRect(
            x: center.x - measuredFormulaSize.width / 2,
            y: center.y - measuredFormulaSize.height / 2,
            width: measuredFormulaSize.width,
            height: measuredFormulaSize.height
        )
        var formulaContext = graphicsContext
        formulaContext.clip(to: Path(CGRect(
            x: formulaRect.minX - 4,
            y: formulaRect.minY - fontSize,
            width: (formulaRect.width + 8) * CGFloat(revealProgress),
            height: formulaRect.height + fontSize * 2
        )))
        formulaContext.draw(resolvedFormula, in: formulaRect)
    }

    private static let boardNodeFontSize: CGFloat = 16
    private static let boardNodeSmallFontSize: CGFloat = 13
    private static let boardNodeIconSize: CGFloat = 18
    private static let boardGroupLabelFontSize: CGFloat = 13

    /// Where a box's icon and words go: the whole box for most shapes,
    /// the part below the lid for a database, the middle of a diamond or
    /// circle (whose corners are outside the shape).
    static func boardBoxTextArea(in rect: CGRect, style: ScreenDrawingBoardBoxStyle) -> CGRect {
        switch style {
        case .database:
            // Same lid height as `boardBoxOutlinePath`'s top oval.
            let lidHeight = min(18, rect.height * 0.28)
            return CGRect(x: rect.minX, y: rect.minY + lidHeight, width: rect.width, height: rect.height - lidHeight)
        case .diamond:
            return rect.insetBy(dx: rect.width * 0.15, dy: rect.height * 0.15)
        case .circle, .cloud:
            return rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
        case .document:
            return CGRect(x: rect.minX, y: rect.minY, width: rect.width - 6, height: rect.height)
        case .box, .pill, .person:
            return rect
        }
    }
    private static let boardTitleFontSize: CGFloat = 22
    /// Words on the board, in the board's look (`ScreenDrawingBoardTheme`:
    /// off-white on the dark card, navy on the white one).
    private static var boardInkColor: Color { Color(hex: ScreenDrawingBoardTheme.current.primaryTextHex) }
    /// Lines between pictures: a calm gray, so pictures and words lead.
    private static var boardFlowLineColor: Color { Color(hex: ScreenDrawingBoardTheme.current.linkLineHex) }
    /// Pictures without a natural color.
    private static var boardPictureInkColor: Color { Color(hex: ScreenDrawingBoardTheme.current.pictureInkHex) }
    private static var boardSecondaryTextColor: Color { Color(hex: ScreenDrawingBoardTheme.current.secondaryTextHex) }
    /// What sits under a board line where the real screen gets a white
    /// casing: the card's own color, so crossing lines get a clean gap.
    private static var boardCardColor: Color { Color(hex: ScreenDrawingBoardTheme.current.cardFillHex) }

    /// Every word on a board is set in the board's crisp serif.
    private static func boardFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        ScreenDrawingBoardTheme.font(size: size, weight: weight)
    }

    /// The board's card (near black in the math-video look, white in the
    /// light one) settles in from slightly smaller, then its title is
    /// wiped in from left to right in the board's serif. The model's
    /// diagram is drawn on top of it.
    private func drawBoardCard(rect: CGRect, title: String?, pageLabel: String?, revealProgress: Double, in graphicsContext: GraphicsContext) {
        let boardTheme = ScreenDrawingBoardTheme.current
        let settleScale = CGFloat(0.97 + 0.03 * min(1, revealProgress * 3))
        var cardContext = graphicsContext
        // The card is in quickly; the rest of the reveal writes the title.
        cardContext.opacity *= min(1, revealProgress * 4)
        cardContext.translateBy(x: rect.midX, y: rect.midY)
        cardContext.scaleBy(x: settleScale, y: settleScale)
        cardContext.translateBy(x: -rect.midX, y: -rect.midY)

        let cardPath = Path(roundedRect: rect, cornerRadius: 18, style: .continuous)
        cardContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(boardTheme.cardShadowOpacity), radius: 18, x: 0, y: 6))
            shadowContext.fill(cardPath, with: .color(Self.boardCardColor))
        }
        cardContext.stroke(cardPath, with: .color(Color(hex: boardTheme.cardEdgeHex).opacity(boardTheme.cardEdgeOpacity)), lineWidth: 1)

        if let pageLabel {
            // "2 of 3", quiet in the top-right corner.
            cardContext.draw(
                chartText(pageLabel),
                at: CGPoint(x: rect.maxX - ScreenDrawingBoard.cardPaddingInPoints - 2, y: rect.minY + 16),
                anchor: .topTrailing
            )
        }

        guard let title, !title.isEmpty else { return }
        // Centered at the top and wiped in from left to right, like the
        // titles of a math video.
        let titleProgress = ScreenDrawingSceneEasing.easeOut(max(0, min(1, (revealProgress - 0.15) / 0.85)))
        guard titleProgress > 0 else { return }
        let resolvedTitle = cardContext.resolve(
            Text(title)
                .font(Self.boardFont(size: Self.boardTitleFontSize, weight: .medium))
                .foregroundColor(Self.boardInkColor)
        )
        let fullTitleSize = resolvedTitle.measure(in: CGSize(width: rect.width - ScreenDrawingBoard.cardPaddingInPoints * 2, height: 60))
        let titleRect = CGRect(
            x: rect.midX - fullTitleSize.width / 2,
            y: rect.minY + 10,
            width: fullTitleSize.width,
            height: fullTitleSize.height
        )
        var titleContext = cardContext
        titleContext.clip(to: Path(CGRect(
            x: titleRect.minX - 2,
            y: titleRect.minY - 4,
            width: (titleRect.width + 4) * CGFloat(titleProgress),
            height: titleRect.height + 8
        )))
        titleContext.draw(resolvedTitle, in: titleRect)
    }

    /// A pale yellow card with handwriting, tilted a little and popping in
    /// from its corner.
    private func drawStickyNote(
        _ noteText: String,
        topLeft: CGPoint,
        revealProgress: Double,
        canvasSize: CGSize,
        in graphicsContext: GraphicsContext
    ) {
        let cardPadding: CGFloat = 12
        let cardWidth = ScreenDrawingMarkPathBuilder.stickyNoteWidthInPoints
        let noteTextView = Text(noteText)
            .font(ClickyFonts.display(size: 17))
            .foregroundColor(Self.stickyNoteInkColor)
        let resolvedNoteText = graphicsContext.resolve(noteTextView)
        let measuredTextSize = resolvedNoteText.measure(in: CGSize(width: cardWidth - cardPadding * 2, height: 400))
        let cardHeight = min(320, measuredTextSize.height + cardPadding * 2)

        // Keep the whole card on this display.
        let cardOriginX = min(max(8, topLeft.x), canvasSize.width - cardWidth - 8)
        let cardOriginY = min(max(8, topLeft.y), canvasSize.height - cardHeight - 8)
        let cardRect = CGRect(x: cardOriginX, y: cardOriginY, width: cardWidth, height: cardHeight)

        let popScale = CGFloat(0.6 + 0.4 * min(1, revealProgress * 1.1))
        var cardContext = graphicsContext
        cardContext.opacity *= min(1, revealProgress * 2)
        cardContext.translateBy(x: cardRect.minX, y: cardRect.minY)
        cardContext.scaleBy(x: popScale, y: popScale)
        cardContext.rotate(by: .degrees(-1.5))

        let cardShapeRect = CGRect(origin: .zero, size: cardRect.size)
        cardContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 3))
            shadowContext.fill(Path(roundedRect: cardShapeRect, cornerRadius: 4), with: .color(Self.stickyNotePaperColor))
        }
        cardContext.draw(
            resolvedNoteText,
            in: cardShapeRect.insetBy(dx: cardPadding, dy: cardPadding)
        )
    }

    /// A short label on a dark rounded pill with white text and an ink
    /// colored border. `position` and `anchor` say where the pill goes, like
    /// `GraphicsContext.draw(_:at:anchor:)`; the pill is kept on the display.
    private func drawLabelPill(
        _ text: String,
        at position: CGPoint,
        anchor: UnitPoint,
        color cardColor: Color,
        opacity: Double,
        canvasSize: CGSize,
        in graphicsContext: GraphicsContext
    ) {
        let horizontalPadding: CGFloat = 10
        let verticalPadding: CGFloat = 5
        let resolvedLabelText = graphicsContext.resolve(
            Text(text)
                .font(ClickyFonts.spoken(size: Self.labelPillFontSize))
                .foregroundColor(Self.textColor(onCardOfColor: cardColor))
        )
        let measuredTextSize = resolvedLabelText.measure(in: CGSize(width: 320, height: 200))
        let pillSize = CGSize(
            width: measuredTextSize.width + horizontalPadding * 2,
            height: measuredTextSize.height + verticalPadding * 2
        )
        var pillOrigin = CGPoint(
            x: position.x - anchor.x * pillSize.width,
            y: position.y - anchor.y * pillSize.height
        )
        pillOrigin.x = min(max(6, pillOrigin.x), canvasSize.width - pillSize.width - 6)
        pillOrigin.y = min(max(6, pillOrigin.y), canvasSize.height - pillSize.height - 6)
        let pillRect = CGRect(origin: pillOrigin, size: pillSize)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: pillSize.height / 2, style: .continuous)

        var pillContext = graphicsContext
        pillContext.opacity *= opacity
        drawTextCardBackground(pillPath, cardColor: cardColor, in: pillContext)
        pillContext.draw(
            resolvedLabelText,
            in: pillRect.insetBy(dx: horizontalPadding, dy: verticalPadding)
        )
    }

    /// `write(...)`: a card in the mark's ink with white text, sized for the
    /// whole note up front (so it doesn't grow as it types) and filled in
    /// letter by letter.
    private func drawWrittenNote(
        _ noteText: String,
        topLeft: CGPoint,
        inkColor cardColor: Color,
        revealProgress: Double,
        canvasSize: CGSize,
        in graphicsContext: GraphicsContext
    ) {
        let horizontalPadding: CGFloat = 14
        let verticalPadding: CGFloat = 10
        let maximumCardWidth = min(ScreenDrawingMarkPathBuilder.writingWidthInPoints, max(120, canvasSize.width - 16))
        let maximumTextWidth = maximumCardWidth - horizontalPadding * 2
        let noteTextColor = Self.textColor(onCardOfColor: cardColor)

        func styledNoteText(_ text: String) -> Text {
            Text(text)
                .font(ClickyFonts.spoken(size: Self.writtenNoteFontSize))
                .foregroundColor(noteTextColor)
        }

        let fullTextSize = graphicsContext.resolve(styledNoteText(noteText))
            .measure(in: CGSize(width: maximumTextWidth, height: 600))
        let cardSize = CGSize(
            width: min(maximumCardWidth, fullTextSize.width + horizontalPadding * 2),
            height: min(600, fullTextSize.height + verticalPadding * 2)
        )
        let cardOrigin = CGPoint(
            x: min(max(8, topLeft.x), canvasSize.width - cardSize.width - 8),
            y: min(max(8, topLeft.y), canvasSize.height - cardSize.height - 8)
        )
        let cardRect = CGRect(origin: cardOrigin, size: cardSize)
        let cardPath = Path(roundedRect: cardRect, cornerRadius: 10, style: .continuous)

        var cardContext = graphicsContext
        cardContext.opacity *= min(1, revealProgress * 4)
        drawTextCardBackground(cardPath, cardColor: cardColor, in: cardContext)

        let revealedCharacterCount = Int((Double(noteText.count) * revealProgress).rounded(.up))
        let revealedText = String(noteText.prefix(revealedCharacterCount))
        cardContext.draw(
            styledNoteText(revealedText),
            in: CGRect(
                x: cardRect.minX + horizontalPadding,
                y: cardRect.minY + verticalPadding,
                width: maximumTextWidth,
                height: cardRect.height - verticalPadding * 2
            )
        )
    }

    /// The shared look of labels and written notes: a solid fill in a deeper
    /// step of the mark's ink, a small soft shadow and a thin white edge.
    private func drawTextCardBackground(_ cardPath: Path, cardColor: Color, in graphicsContext: GraphicsContext) {
        graphicsContext.drawLayer { shadowContext in
            shadowContext.addFilter(.shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 1))
            shadowContext.fill(cardPath, with: .color(Self.cardFillColor(forInkColor: cardColor)))
        }
        graphicsContext.stroke(cardPath, with: .color(.white.opacity(0.85)), lineWidth: 1.25)
    }

    private func estimatedLabelPillWidth(of text: String) -> CGFloat {
        CGFloat(text.count) * 8.5 + 24
    }
}
