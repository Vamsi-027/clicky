//
//  ScreenDrawingBoardTheme.swift
//  leanring-buddy
//
//  How whiteboard explainers look. The default is the storybook
//  watercolor look Vamsi picked from the preview of eight styles: warm
//  white paper, soft watercolor pictures and lines with a blurred wash
//  under every stroke, a pale color bloom behind each picture, and gentle
//  rounded words (the system rounded face) instead of handwriting. Notes
//  are one caption at a time in a strip at the bottom of the card instead
//  of words squeezed under pictures. Two other looks stay available
//  through UserDefaults: `light` (the clean white card) and `dark` (a
//  math-video look with crisp geometric lines).
//

import Foundation
import SwiftUI

/// Which look boards use. Stored in UserDefaults under
/// `explainerBoardStyle` ("storybook", "light" or "dark"); anything else
/// is storybook.
nonisolated enum ScreenDrawingBoardStyle: String, Sendable {
    case storybook
    case light
    case dark

    static let userDefaultsKey = "explainerBoardStyle"

    static var current: ScreenDrawingBoardStyle {
        let storedValue = UserDefaults.standard.string(forKey: userDefaultsKey) ?? ""
        return ScreenDrawingBoardStyle(rawValue: storedValue) ?? .storybook
    }
}

/// The face every word on a board is set in.
nonisolated enum ScreenDrawingBoardFontDesign: Sendable {
    /// The system rounded face (SF Pro Rounded): soft and friendly.
    case rounded
    /// The system serif (New York), close to a math video's text.
    case serif
}

nonisolated struct ScreenDrawingBoardTheme: Sendable {
    /// The card itself.
    let cardFillHex: String
    /// A hairline around the card, so it still has an edge on a screen of
    /// the same color.
    let cardEdgeHex: String
    let cardEdgeOpacity: Double
    let cardShadowOpacity: Double
    /// Titles, picture names, box words, captions.
    let primaryTextHex: String
    /// Link words, chart labels, page numbers.
    let secondaryTextHex: String
    /// Chart axes and table rules.
    let ruleHex: String
    /// Pictures that have no natural color of their own.
    let pictureInkHex: String
    /// Lines between pictures.
    let linkLineHex: String
    /// The six ink names on a board, in this look's palette.
    let inkHexByInkColor: [ScreenDrawingInkColor: String]
    let fontDesign: ScreenDrawingBoardFontDesign
    /// Geometric lines (rounded rectangles instead of loops, straight
    /// underlines, links with an arrow head) instead of the hand-drawn pen.
    let usesCrispLines: Bool
    /// Watercolor: a wide, blurred, see-through stroke of the same color
    /// under every board line, so edges look soaked into the paper.
    let paintsWatercolorWashUnderLines: Bool
    /// Soft colors bloomed behind pictures (none = no bloom), picked per
    /// picture by its name so neighbours differ but never change.
    let pictureBloomHexes: [String]

    /// Storybook watercolor (the default): warm white paper, soft inks.
    static let storybook = ScreenDrawingBoardTheme(
        cardFillHex: "#FDFCF8",
        cardEdgeHex: "#3B3A4A",
        cardEdgeOpacity: 0.08,
        cardShadowOpacity: 0.18,
        primaryTextHex: "#3B3A4A",
        secondaryTextHex: "#6B6A7A",
        ruleHex: "#E4E1D8",
        pictureInkHex: "#6F9BCB",
        linkLineHex: "#F2B84B",
        inkHexByInkColor: [
            .blue: "#6F9BCB",
            .red: "#E07A7A",
            .green: "#7DB870",
            .orange: "#F2A65A",
            .purple: "#A98BD4",
            .yellow: "#F2B84B"
        ],
        fontDesign: .rounded,
        usesCrispLines: false,
        paintsWatercolorWashUnderLines: true,
        pictureBloomHexes: ["#CFE8FF", "#FFE7B8", "#D8F0CF", "#F6D5E0", "#E6DDF7"]
    )

    /// The clean white card.
    static let light = ScreenDrawingBoardTheme(
        cardFillHex: "#FFFFFF",
        cardEdgeHex: "#0E1C36",
        cardEdgeOpacity: 0.08,
        cardShadowOpacity: 0.22,
        primaryTextHex: "#0E1C36",
        secondaryTextHex: "#56647A",
        ruleHex: "#C9CED8",
        pictureInkHex: "#22385E",
        linkLineHex: "#F2A93B",
        inkHexByInkColor: [
            .blue: "#1F6FE0",
            .red: "#D93025",
            .green: "#1E8E3E",
            .orange: "#C25B00",
            .purple: "#7B3FD6",
            .yellow: "#B88A00"
        ],
        fontDesign: .rounded,
        usesCrispLines: false,
        paintsWatercolorWashUnderLines: false,
        pictureBloomHexes: []
    )

    /// Math video: Manim's palette (BLUE_C, RED_C, GREEN_C, YELLOW_C,
    /// PURPLE_C and an orange) on a near-black card, serif words.
    static let dark = ScreenDrawingBoardTheme(
        cardFillHex: "#101317",
        cardEdgeHex: "#FFFFFF",
        cardEdgeOpacity: 0.10,
        cardShadowOpacity: 0.35,
        primaryTextHex: "#ECEFF4",
        secondaryTextHex: "#A3ADBC",
        ruleHex: "#3A424E",
        pictureInkHex: "#58C4DD",
        linkLineHex: "#8C96A6",
        inkHexByInkColor: [
            .blue: "#58C4DD",
            .red: "#FC6255",
            .green: "#83C167",
            .orange: "#FF862F",
            .purple: "#9A72AC",
            .yellow: "#F7D96F"
        ],
        fontDesign: .serif,
        usesCrispLines: true,
        paintsWatercolorWashUnderLines: false,
        pictureBloomHexes: []
    )

    static var current: ScreenDrawingBoardTheme {
        switch ScreenDrawingBoardStyle.current {
        case .storybook:
            return .storybook
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    func inkHex(for inkColor: ScreenDrawingInkColor) -> String {
        inkHexByInkColor[inkColor] ?? primaryTextHex
    }

    /// The bloom color behind a picture named `pictureName`, or nil when
    /// this look has none. The same name always gets the same color.
    func pictureBloomHex(forPictureNamed pictureName: String) -> String? {
        guard !pictureBloomHexes.isEmpty else { return nil }
        let letterSum = pictureName.lowercased().unicodeScalars.reduce(0) { sum, scalar in sum + Int(scalar.value) }
        return pictureBloomHexes[letterSum % pictureBloomHexes.count]
    }

    /// Every word on a board, in the current look's face; never the
    /// handwriting face.
    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch current.fontDesign {
        case .rounded:
            return .system(size: size, weight: weight, design: .rounded)
        case .serif:
            return .system(size: size, weight: weight, design: .serif)
        }
    }

    /// The `font:` name board captions are set in (see
    /// `ScreenDrawingFontFamily`), so they match the rest of the board.
    static var captionFontName: String {
        switch current.fontDesign {
        case .rounded:
            return "rounded"
        case .serif:
            return "serif"
        }
    }
}

// MARK: - Caption Strip

/// Notes about a picture (`note("lens", "lets light in")`) don't go under
/// the picture, where they ran into links, other pictures and each other.
/// They go in a strip along the bottom of the card, under the drawing area
/// (`ScreenDrawingBoardLayout.captionStripFrame`), one at a time: a new
/// caption fades the one before it, like a narrator's line in a video.
nonisolated enum ScreenDrawingBoardCaptionStrip {

    /// Marks with this name are captions; each new one fades the earlier,
    /// and the board's camera and page pan leave them where they are.
    static let markIdentifier = "__board_caption"

    /// The caption's top center (AppKit coordinates, y up): centered in
    /// the strip for a caption `captionHeightInPoints` tall.
    static func captionTopCenter(captionStripFrame: CGRect, captionHeightInPoints: CGFloat) -> CGPoint {
        CGPoint(
            x: captionStripFrame.midX,
            y: captionStripFrame.midY + min(captionHeightInPoints, captionStripFrame.height) / 2
        )
    }

    /// Captions read as narration: a little bigger than picture names.
    static func fontSizeInPoints(pointsPerUnit: CGFloat) -> CGFloat {
        min(19, max(13, 18 * pointsPerUnit))
    }

    /// Captions stay on one line: longer ones are cut to this many words
    /// (the storyboard already keeps notes to six).
    static let maximumWordCount = 9

    /// How long before a new caption starts the old one begins to fade,
    /// so the two barely overlap.
    static let earlierCaptionFadeLeadInSeconds: TimeInterval = 0.3
}

// MARK: - Crisp Board Lines

nonisolated extension ScreenDrawingMarkPathBuilder {

    /// The math-video look's pen on a board: geometric shapes with no
    /// hand-drawn wobble (a rounded rectangle around a thing instead of a
    /// loose loop, a circle, a straight underline, links with a small
    /// arrow head). Nil keeps the usual path (box outlines, groups and
    /// frames are geometric already; everything drawn as text or fill).
    static func crispBoardStrokePath(for viewShape: ScreenDrawingMarkShape) -> Path? {
        switch viewShape {
        case .pointRing(let center):
            let radius = pointRingRadiusInPoints
            return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        case .ring(let rect, _):
            return surroundingRectanglePath(around: rect)
        case .underline(let start, let width):
            var path = Path()
            path.move(to: CGPoint(x: start.x, y: start.y + 3))
            path.addLine(to: CGPoint(x: start.x + width, y: start.y + 3))
            return path
        case .arrow(let from, let to, _):
            return straightArrowPath(from: from, to: to)
        case .link(let points, _):
            return softLinkPathWithArrowHead(through: points)
        case .tie(let from, let to, let ringRect, _):
            var path = straightArrowPath(from: from, to: to)
            path.addPath(surroundingRectanglePath(around: ringRect))
            return path
        case .check(let center):
            var path = Path()
            path.move(to: CGPoint(x: center.x - 11, y: center.y - 1))
            path.addLine(to: CGPoint(x: center.x - 3, y: center.y + 8))
            path.addLine(to: CGPoint(x: center.x + 13, y: center.y - 12))
            return path
        case .cross(let center):
            var path = Path()
            path.move(to: CGPoint(x: center.x - 10, y: center.y - 10))
            path.addLine(to: CGPoint(x: center.x + 10, y: center.y + 10))
            path.move(to: CGPoint(x: center.x + 10, y: center.y - 10))
            path.addLine(to: CGPoint(x: center.x - 10, y: center.y + 10))
            return path
        default:
            return nil
        }
    }

    /// Like Manim's SurroundingRectangle: a rounded rectangle a little
    /// outside the thing, drawn as one stroke from its top-left corner.
    static func surroundingRectanglePath(around rect: CGRect) -> Path {
        let paddedRect = rect.insetBy(dx: -6, dy: -6)
        return Path(roundedRect: paddedRect, cornerRadius: min(12, paddedRect.height / 4), style: .continuous)
    }

    /// The link's gentle arc (so flowing dots still ride on it), then a
    /// small open arrow head at its end, pointing along the arc.
    static func softLinkPathWithArrowHead(through routePoints: [CGPoint]) -> Path {
        var path = softLinkPath(through: routePoints)
        guard routePoints.count >= 2, let endPoint = routePoints.last else { return path }
        // The direction the line arrives from: the arc's control point for
        // a two-point route, else the last bend.
        let arrivingFrom = routePoints.count == 2
            ? softLinkControlPoint(from: routePoints[0], to: endPoint)
            : routePoints[routePoints.count - 2]
        let segmentLength = hypot(endPoint.x - arrivingFrom.x, endPoint.y - arrivingFrom.y)
        guard segmentLength > 0.001 else { return path }
        let arrivalAngle = atan2(endPoint.y - arrivingFrom.y, endPoint.x - arrivingFrom.x)
        let headLength = min(11, segmentLength * 0.4)
        let headSpreadAngle: CGFloat = 0.45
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
}
