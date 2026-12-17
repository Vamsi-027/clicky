//
//  ScreenDrawingFreeShapes.swift
//  leanring-buddy
//
//  Free drawing: any shape (triangles, polygons, stars, arcs, smooth
//  curves, Bézier curves, any SVG path), in any color, filled or not, with
//  any line width and dashes, and words in any font and size. The model
//  writes plain call lines like `triangle(...)`, `star(...)`,
//  `svg("M10 10 C…")` or `title(x, y, "words", font: "serif", size: 40)`;
//  they are parsed here into path pieces and styles (never run as code),
//  mapped onto the screen or a whiteboard by the conductor, and drawn by
//  the overlay.
//

import CoreGraphics
import Foundation

// MARK: - Colors

/// Any color the model names: a hex code (#rgb, #rrggbb, #rrggbbaa),
/// rgb(...)/rgba(...), or a plain color name ("teal", "navy", "coral").
nonisolated struct ScreenDrawingRGBColor: Equatable, Sendable, Hashable {
    /// Each part from 0 to 1.
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    /// Clicky's navy ink, the default color of free words.
    static let navy = ScreenDrawingRGBColor(red: 14.0 / 255, green: 28.0 / 255, blue: 54.0 / 255)

    /// Everyday color names, as hex. Picked to look good on screen (a bit
    /// softer than the raw CSS colors), so "red" or "green" from the model
    /// never comes out harsh.
    static let hexCodesByColorName: [String: String] = [
        "black": "#111418", "white": "#FFFFFF",
        "gray": "#8A94A3", "grey": "#8A94A3", "lightgray": "#D0D5DD", "lightgrey": "#D0D5DD",
        "darkgray": "#4A5361", "darkgrey": "#4A5361", "silver": "#C0C6CF", "charcoal": "#33435D",
        "navy": "#0E1C36", "ink": "#0E1C36", "blue": "#3380FF", "darkblue": "#1E3A8A", "royalblue": "#3B5BDB",
        "lightblue": "#A9CCFF", "skyblue": "#5AB8F0", "sky": "#5AB8F0", "steel": "#56647A",
        "cyan": "#22C3E6", "aqua": "#22C3E6", "teal": "#0FA3A3", "turquoise": "#2EC4B6",
        "green": "#22C55E", "darkgreen": "#166534", "lightgreen": "#A7E9B9", "lime": "#84CC16",
        "olive": "#7A7A1F", "mint": "#7EDCB5", "emerald": "#10B981", "forest": "#2F6B3A",
        "yellow": "#FACC15", "gold": "#E0A800", "lemon": "#FDE047", "cream": "#FFF6DF", "beige": "#F5EBDD",
        "orange": "#FF9F1A", "amber": "#F59E0B", "peach": "#FFC4A3", "coral": "#FF7F6B", "salmon": "#FA8072",
        "red": "#FF4D4F", "darkred": "#991B1B", "crimson": "#DC143C", "maroon": "#7F1D1D", "brick": "#B5442E",
        "pink": "#F472B6", "hotpink": "#FF4FA3", "rose": "#FB7185", "magenta": "#D946EF", "fuchsia": "#D946EF",
        "purple": "#A855F7", "violet": "#8B5CF6", "indigo": "#4F46E5", "lavender": "#C4B5FD", "plum": "#8E4585",
        "brown": "#8B5A2B", "chocolate": "#6B3E1F", "tan": "#D2B48C", "sand": "#E2C391", "wood": "#A0703C",
        "sun": "#FFC83D", "sunshine": "#FFC83D", "skin": "#F1C9A5", "sea": "#2B7BB9", "ocean": "#1F5F99",
        "grass": "#4CAF50", "sky blue": "#5AB8F0",
    ]

    /// Nil when the text isn't a color.
    static func parse(_ colorText: String) -> ScreenDrawingRGBColor? {
        let trimmedText = colorText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedText.isEmpty else { return nil }
        if trimmedText.hasPrefix("#") {
            return fromHexCode(String(trimmedText.dropFirst()))
        }
        if trimmedText.hasPrefix("rgb") {
            return fromRGBFunctionText(trimmedText)
        }
        let nameWithoutSpaces = trimmedText
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        if let hexCode = hexCodesByColorName[nameWithoutSpaces] ?? hexCodesByColorName[trimmedText] {
            return fromHexCode(String(hexCode.dropFirst()))
        }
        // A bare six-digit hex code without its "#".
        if nameWithoutSpaces.count == 6, nameWithoutSpaces.allSatisfy(\.isHexDigit) {
            return fromHexCode(nameWithoutSpaces)
        }
        return nil
    }

    /// "f80", "f80c", "ff8800", "ff8800cc" (no "#").
    static func fromHexCode(_ hexDigits: String) -> ScreenDrawingRGBColor? {
        guard hexDigits.allSatisfy(\.isHexDigit) else { return nil }
        var expandedDigits = hexDigits
        if hexDigits.count == 3 || hexDigits.count == 4 {
            expandedDigits = hexDigits.map { "\($0)\($0)" }.joined()
        }
        guard expandedDigits.count == 6 || expandedDigits.count == 8,
              let packedValue = UInt64(expandedDigits, radix: 16) else { return nil }
        if expandedDigits.count == 6 {
            return ScreenDrawingRGBColor(
                red: Double((packedValue >> 16) & 0xFF) / 255,
                green: Double((packedValue >> 8) & 0xFF) / 255,
                blue: Double(packedValue & 0xFF) / 255
            )
        }
        return ScreenDrawingRGBColor(
            red: Double((packedValue >> 24) & 0xFF) / 255,
            green: Double((packedValue >> 16) & 0xFF) / 255,
            blue: Double((packedValue >> 8) & 0xFF) / 255,
            alpha: Double(packedValue & 0xFF) / 255
        )
    }

    /// "rgb(255, 128, 0)" or "rgba(255, 128, 0, 0.5)".
    private static func fromRGBFunctionText(_ functionText: String) -> ScreenDrawingRGBColor? {
        guard let openIndex = functionText.firstIndex(of: "("),
              let closeIndex = functionText.lastIndex(of: ")"),
              openIndex < closeIndex else { return nil }
        let partTexts = functionText[functionText.index(after: openIndex)..<closeIndex]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .map { String($0) }
        let partNumbers = partTexts.compactMap { Double($0.replacingOccurrences(of: "%", with: "")) }
        guard partNumbers.count == 3 || partNumbers.count == 4, partNumbers.count == partTexts.count else { return nil }
        func channel(_ channelValue: Double) -> Double { min(1, max(0, channelValue / 255)) }
        var alpha = partNumbers.count == 4 ? partNumbers[3] : 1
        if alpha > 1 { alpha /= 100 }
        return ScreenDrawingRGBColor(
            red: channel(partNumbers[0]),
            green: channel(partNumbers[1]),
            blue: channel(partNumbers[2]),
            alpha: min(1, max(0, alpha))
        )
    }

    /// WCAG relative luminance (0 black … 1 white).
    var relativeLuminance: Double {
        func linearChannel(_ channelValue: Double) -> Double {
            channelValue <= 0.03928 ? channelValue / 12.92 : pow((channelValue + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearChannel(red) + 0.7152 * linearChannel(green) + 0.0722 * linearChannel(blue)
    }

    /// True for light colors (yellow, cream, white): words on them are
    /// navy, and a line in them gets a dark casing instead of a white one.
    var isLight: Bool {
        relativeLuminance > 0.45
    }
}

// MARK: - Path Pieces

/// One piece of a free shape's outline. Points are in whatever space the
/// shape is in (screenshot pixels or board units in a command, AppKit or
/// view points once placed).
nonisolated enum ScreenDrawingPathElement: Equatable, Sendable {
    case move(to: CGPoint)
    case line(to: CGPoint)
    case quadCurve(to: CGPoint, control: CGPoint)
    case cubicCurve(to: CGPoint, control1: CGPoint, control2: CGPoint)
    case close

    /// The same piece with every point moved by `transformPoint` (an
    /// affine mapping keeps curves exact).
    func mapped(_ transformPoint: (CGPoint) -> CGPoint) -> ScreenDrawingPathElement {
        switch self {
        case .move(let toPoint):
            return .move(to: transformPoint(toPoint))
        case .line(let toPoint):
            return .line(to: transformPoint(toPoint))
        case .quadCurve(let toPoint, let controlPoint):
            return .quadCurve(to: transformPoint(toPoint), control: transformPoint(controlPoint))
        case .cubicCurve(let toPoint, let firstControlPoint, let secondControlPoint):
            return .cubicCurve(
                to: transformPoint(toPoint),
                control1: transformPoint(firstControlPoint),
                control2: transformPoint(secondControlPoint)
            )
        case .close:
            return .close
        }
    }

    /// Every point the piece names (end and control points).
    var namedPoints: [CGPoint] {
        switch self {
        case .move(let toPoint), .line(let toPoint):
            return [toPoint]
        case .quadCurve(let toPoint, let controlPoint):
            return [controlPoint, toPoint]
        case .cubicCurve(let toPoint, let firstControlPoint, let secondControlPoint):
            return [firstControlPoint, secondControlPoint, toPoint]
        case .close:
            return []
        }
    }
}

// MARK: - Styles

/// How a free shape is drawn. The line color is the mark's color
/// (`color:`), so it can be recolored later like any mark.
nonisolated struct ScreenDrawingShapeStyle: Equatable, Sendable {
    /// Inside color; nil = not filled (unless `inkFillOpacity`).
    var fillColor: ScreenDrawingRGBColor? = nil
    /// Filled with the line's own color at this opacity (`fill: true` is a
    /// soft wash, a dot is solid); nil = no ink fill.
    var inkFillOpacity: Double? = nil
    /// Line width in points; nil = Clicky's pen (3.5 pt).
    var lineWidth: CGFloat? = nil
    /// Dash and gap lengths in points; nil = a solid line.
    var dashPattern: [CGFloat]? = nil
    /// `stroke: "none"`: only the fill is drawn.
    var hasOutline = true
    /// 0…1 for the whole shape.
    var opacity: Double = 1

    static let defaultLineWidth: CGFloat = 3.5
    static let lineWidthRange: ClosedRange<CGFloat> = 0.5...24

    var isFilled: Bool {
        fillColor != nil || inkFillOpacity != nil
    }

    /// "dashed"/true → long dashes, "dotted" → dots, "6 4" → those lengths.
    static func dashPattern(fromText dashText: String) -> [CGFloat]? {
        let normalizedText = dashText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedText {
        case "", "false", "no", "none", "solid", "0":
            return nil
        case "true", "yes", "dash", "dashed", "dashes", "1":
            return [10, 7]
        case "dot", "dots", "dotted":
            return [0.5, 7]
        case "long", "longdash":
            return [18, 9]
        default:
            let lengths = normalizedText
                .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "/" })
                .compactMap { Double($0) }
                .map { CGFloat(min(80, max(0.5, $0))) }
            return lengths.isEmpty ? nil : Array(lengths.prefix(6))
        }
    }
}

/// How free words look: font, size, weight, slant, an optional colored
/// card behind them. Their color is the mark's color (`color:`); without
/// one they are Clicky's navy.
nonisolated struct ScreenDrawingTextStyle: Equatable, Sendable {
    /// What the model wrote for `font:`, lowercased ("serif", "marker",
    /// "Avenir Next"…); nil = Clicky's handwriting.
    var fontName: String? = nil
    /// Size in the command's units (screenshot pixels or board units);
    /// the conductor turns it into points.
    var size: CGFloat? = nil
    var isBold = false
    var isItalic = false
    /// title(...) / heading(...): bigger by default.
    var isTitle = false
    /// A card behind the words; nil = none (a soft white halo keeps them
    /// readable on a busy screen).
    var backgroundColor: ScreenDrawingRGBColor? = nil
    /// "center" or "right" makes x, y the words' top center or top right.
    var alignment: ScreenDrawingTextAlignment = .leading

    var hasAnyStyle: Bool {
        fontName != nil || size != nil || isBold || isItalic || backgroundColor != nil || alignment != .leading
    }

    /// Default size in points when `size:` is left out.
    static let defaultSizeInPoints: CGFloat = 24
    /// title(...) and heading(...) start bigger and bold.
    static let titleSizeInPoints: CGFloat = 40
    static let sizeRangeInPoints: ClosedRange<CGFloat> = 9...180
}

nonisolated enum ScreenDrawingTextAlignment: String, Equatable, Sendable {
    case leading
    case center
    case trailing

    static func named(_ alignmentText: String) -> ScreenDrawingTextAlignment? {
        switch alignmentText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "left", "start", "leading": return .leading
        case "center", "centre", "middle": return .center
        case "right", "end", "trailing": return .trailing
        default: return nil
        }
    }
}

/// The font families free words can use, by everyday name. Anything else
/// is tried as an installed font's name ("Avenir Next", "Georgia").
nonisolated enum ScreenDrawingFontFamily: Equatable, Sendable {
    /// Clicky's own Shantell Sans (the default).
    case handwritten
    case systemSans
    case systemRounded
    case systemSerif
    case systemMonospaced
    /// A font installed on every Mac, by its family name.
    case installed(familyName: String)

    static func named(_ fontName: String?) -> ScreenDrawingFontFamily {
        guard let fontName else { return .handwritten }
        let normalizedName = fontName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedName {
        case "", "hand", "handwriting", "handwritten", "clicky", "shantell", "shantell sans", "pen", "note":
            return .handwritten
        case "sans", "sans-serif", "sansserif", "system", "default", "plain", "clean", "modern", "sf", "sf pro":
            return .systemSans
        case "rounded", "round", "friendly", "soft":
            return .systemRounded
        case "serif", "book", "classic", "newspaper", "new york", "times":
            return .systemSerif
        case "mono", "monospace", "monospaced", "code", "terminal", "sf mono":
            return .systemMonospaced
        case "marker", "felt", "sharpie", "marker felt":
            return .installed(familyName: "Marker Felt")
        case "chalk", "chalkboard", "comic", "casual", "kid", "kids":
            return .installed(familyName: "Chalkboard SE")
        case "typewriter", "type", "old", "vintage":
            return .installed(familyName: "American Typewriter")
        case "script", "cursive", "fancy", "elegant", "wedding", "calligraphy":
            return .installed(familyName: "Snell Roundhand")
        case "didot", "fashion", "magazine", "luxury":
            return .installed(familyName: "Didot")
        case "poster", "impact", "headline", "bold poster":
            return .installed(familyName: "Impact")
        case "futura", "geometric":
            return .installed(familyName: "Futura")
        case "avenir", "avenir next":
            return .installed(familyName: "Avenir Next")
        case "georgia":
            return .installed(familyName: "Georgia")
        case "helvetica", "helvetica neue":
            return .installed(familyName: "Helvetica Neue")
        case "menlo":
            return .installed(familyName: "Menlo")
        case "papyrus":
            return .installed(familyName: "Papyrus")
        case "noteworthy", "notes":
            return .installed(familyName: "Noteworthy")
        case "bradley", "bradley hand", "handwritten note":
            return .installed(familyName: "Bradley Hand")
        default:
            // Kept as written, capitalized the way font names usually are.
            return .installed(familyName: fontName.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

// MARK: - Shape Builders

/// Builds the outline of each kind of free shape from the numbers in a
/// call. Everything stays in the call's own units.
nonisolated enum ScreenDrawingFreeShapeBuilder {

    /// Most pieces one shape may have, so a runaway path can't stall drawing.
    static let maximumElementCount = 600
    /// How far a control point sits along a quarter circle's tangent for
    /// a cubic Bézier that matches the circle closely.
    static let quarterCircleControlFraction: CGFloat = 0.552_284_75

    static func polygon(through points: [CGPoint], isClosed: Bool) -> [ScreenDrawingPathElement] {
        guard let firstPoint = points.first, points.count >= 2 else { return [] }
        var elements: [ScreenDrawingPathElement] = [.move(to: firstPoint)]
        for point in points.dropFirst() {
            elements.append(.line(to: point))
        }
        if isClosed {
            elements.append(.close)
        }
        return elements
    }

    /// A rectangle, with rounded corners when `cornerRadius` > 0.
    static func rectangle(_ rect: CGRect, cornerRadius requestedCornerRadius: CGFloat) -> [ScreenDrawingPathElement] {
        let standardRect = rect.standardized
        let cornerRadius = max(0, min(requestedCornerRadius, min(standardRect.width, standardRect.height) / 2))
        guard cornerRadius > 0 else {
            return polygon(
                through: [
                    CGPoint(x: standardRect.minX, y: standardRect.minY),
                    CGPoint(x: standardRect.maxX, y: standardRect.minY),
                    CGPoint(x: standardRect.maxX, y: standardRect.maxY),
                    CGPoint(x: standardRect.minX, y: standardRect.maxY),
                ],
                isClosed: true
            )
        }
        let controlOffset = cornerRadius * (1 - quarterCircleControlFraction)
        let minX = standardRect.minX, maxX = standardRect.maxX
        let minY = standardRect.minY, maxY = standardRect.maxY
        return [
            .move(to: CGPoint(x: minX + cornerRadius, y: minY)),
            .line(to: CGPoint(x: maxX - cornerRadius, y: minY)),
            .cubicCurve(
                to: CGPoint(x: maxX, y: minY + cornerRadius),
                control1: CGPoint(x: maxX - controlOffset, y: minY),
                control2: CGPoint(x: maxX, y: minY + controlOffset)
            ),
            .line(to: CGPoint(x: maxX, y: maxY - cornerRadius)),
            .cubicCurve(
                to: CGPoint(x: maxX - cornerRadius, y: maxY),
                control1: CGPoint(x: maxX, y: maxY - controlOffset),
                control2: CGPoint(x: maxX - controlOffset, y: maxY)
            ),
            .line(to: CGPoint(x: minX + cornerRadius, y: maxY)),
            .cubicCurve(
                to: CGPoint(x: minX, y: maxY - cornerRadius),
                control1: CGPoint(x: minX + controlOffset, y: maxY),
                control2: CGPoint(x: minX, y: maxY - controlOffset)
            ),
            .line(to: CGPoint(x: minX, y: minY + cornerRadius)),
            .cubicCurve(
                to: CGPoint(x: minX + cornerRadius, y: minY),
                control1: CGPoint(x: minX, y: minY + controlOffset),
                control2: CGPoint(x: minX + controlOffset, y: minY)
            ),
            .close,
        ]
    }

    /// An ellipse filling `rect` (a circle when it is square), starting at
    /// the top so the pen draws it clockwise from 12 o'clock.
    static func ellipse(in rect: CGRect) -> [ScreenDrawingPathElement] {
        let standardRect = rect.standardized
        let center = CGPoint(x: standardRect.midX, y: standardRect.midY)
        let radiusX = standardRect.width / 2
        let radiusY = standardRect.height / 2
        let controlX = radiusX * quarterCircleControlFraction
        let controlY = radiusY * quarterCircleControlFraction
        let top = CGPoint(x: center.x, y: center.y - radiusY)
        let right = CGPoint(x: center.x + radiusX, y: center.y)
        let bottom = CGPoint(x: center.x, y: center.y + radiusY)
        let left = CGPoint(x: center.x - radiusX, y: center.y)
        return [
            .move(to: top),
            .cubicCurve(to: right, control1: CGPoint(x: top.x + controlX, y: top.y), control2: CGPoint(x: right.x, y: right.y - controlY)),
            .cubicCurve(to: bottom, control1: CGPoint(x: right.x, y: right.y + controlY), control2: CGPoint(x: bottom.x + controlX, y: bottom.y)),
            .cubicCurve(to: left, control1: CGPoint(x: bottom.x - controlX, y: bottom.y), control2: CGPoint(x: left.x, y: left.y + controlY)),
            .cubicCurve(to: top, control1: CGPoint(x: left.x, y: left.y - controlY), control2: CGPoint(x: top.x - controlX, y: top.y)),
            .close,
        ]
    }

    /// Corners of a regular polygon (triangle, hexagon…) around `center`,
    /// the first one straight up unless rotated.
    static func regularPolygonCorners(center: CGPoint, radius: CGFloat, sideCount: Int, rotationInDegrees: CGFloat = 0) -> [CGPoint] {
        let clampedSideCount = min(24, max(3, sideCount))
        return (0..<clampedSideCount).map { cornerIndex in
            let angleInRadians = (-90 + rotationInDegrees + 360 * CGFloat(cornerIndex) / CGFloat(clampedSideCount)) * .pi / 180
            return CGPoint(x: center.x + radius * cos(angleInRadians), y: center.y + radius * sin(angleInRadians))
        }
    }

    /// A star with `pointCount` tips; inner corners at `innerRadiusFraction`
    /// of the outer radius.
    static func star(center: CGPoint, outerRadius: CGFloat, pointCount: Int, innerRadiusFraction: CGFloat) -> [ScreenDrawingPathElement] {
        let clampedPointCount = min(24, max(3, pointCount))
        let innerRadius = outerRadius * min(0.95, max(0.1, innerRadiusFraction))
        var corners: [CGPoint] = []
        for cornerIndex in 0..<(clampedPointCount * 2) {
            let cornerRadius = cornerIndex.isMultiple(of: 2) ? outerRadius : innerRadius
            let angleInRadians = (-90 + 180 * CGFloat(cornerIndex) / CGFloat(clampedPointCount)) * .pi / 180
            corners.append(CGPoint(x: center.x + cornerRadius * cos(angleInRadians), y: center.y + cornerRadius * sin(angleInRadians)))
        }
        return polygon(through: corners, isClosed: true)
    }

    /// An arc of a circle from `startDegrees` to `endDegrees` (0 = 3
    /// o'clock, growing clockwise on screen). `closesToCenter` makes a pie
    /// wedge.
    static func arc(center: CGPoint, radius: CGFloat, startDegrees: CGFloat, endDegrees: CGFloat, closesToCenter: Bool) -> [ScreenDrawingPathElement] {
        var sweepDegrees = endDegrees - startDegrees
        if abs(sweepDegrees) > 360 {
            sweepDegrees = sweepDegrees > 0 ? 360 : -360
        }
        guard abs(sweepDegrees) > 0.01, radius > 0 else { return [] }
        let startRadians = startDegrees * .pi / 180
        let startPoint = CGPoint(x: center.x + radius * cos(startRadians), y: center.y + radius * sin(startRadians))
        var elements: [ScreenDrawingPathElement] = []
        if closesToCenter {
            elements.append(.move(to: center))
            elements.append(.line(to: startPoint))
        } else {
            elements.append(.move(to: startPoint))
        }
        elements += arcCurves(center: center, radiusX: radius, radiusY: radius, rotationInRadians: 0,
                              startRadians: startRadians, sweepRadians: sweepDegrees * .pi / 180)
        if closesToCenter {
            elements.append(.close)
        }
        return elements
    }

    /// Cubic pieces (at most a quarter turn each) along an elliptical arc,
    /// starting where the arc starts (the caller has already moved there).
    static func arcCurves(
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        rotationInRadians: CGFloat,
        startRadians: CGFloat,
        sweepRadians: CGFloat
    ) -> [ScreenDrawingPathElement] {
        let pieceCount = max(1, Int((abs(sweepRadians) / (.pi / 2)).rounded(.up)))
        let pieceSweep = sweepRadians / CGFloat(pieceCount)
        // Tangent length for a piece of this angle.
        let tangentFraction = 4.0 / 3.0 * tan(pieceSweep / 4)
        let cosRotation = cos(rotationInRadians)
        let sinRotation = sin(rotationInRadians)
        func pointOnEllipse(_ angleInRadians: CGFloat) -> CGPoint {
            let localX = radiusX * cos(angleInRadians)
            let localY = radiusY * sin(angleInRadians)
            return CGPoint(
                x: center.x + localX * cosRotation - localY * sinRotation,
                y: center.y + localX * sinRotation + localY * cosRotation
            )
        }
        func derivativeOnEllipse(_ angleInRadians: CGFloat) -> CGPoint {
            let localX = -radiusX * sin(angleInRadians)
            let localY = radiusY * cos(angleInRadians)
            return CGPoint(
                x: localX * cosRotation - localY * sinRotation,
                y: localX * sinRotation + localY * cosRotation
            )
        }
        var elements: [ScreenDrawingPathElement] = []
        for pieceIndex in 0..<pieceCount {
            let pieceStartAngle = startRadians + pieceSweep * CGFloat(pieceIndex)
            let pieceEndAngle = pieceStartAngle + pieceSweep
            let pieceStartPoint = pointOnEllipse(pieceStartAngle)
            let pieceEndPoint = pointOnEllipse(pieceEndAngle)
            let startDerivative = derivativeOnEllipse(pieceStartAngle)
            let endDerivative = derivativeOnEllipse(pieceEndAngle)
            elements.append(.cubicCurve(
                to: pieceEndPoint,
                control1: CGPoint(x: pieceStartPoint.x + tangentFraction * startDerivative.x, y: pieceStartPoint.y + tangentFraction * startDerivative.y),
                control2: CGPoint(x: pieceEndPoint.x - tangentFraction * endDerivative.x, y: pieceEndPoint.y - tangentFraction * endDerivative.y)
            ))
        }
        return elements
    }

    /// A smooth curve through every point (Catmull-Rom as cubic pieces);
    /// closed curves loop back smoothly to the first point (a blob).
    static func smoothCurve(through points: [CGPoint], isClosed: Bool) -> [ScreenDrawingPathElement] {
        guard let firstPoint = points.first, points.count >= 2 else { return [] }
        guard points.count >= 3 else {
            return polygon(through: points, isClosed: false)
        }
        var elements: [ScreenDrawingPathElement] = [.move(to: firstPoint)]
        let segmentCount = isClosed ? points.count : points.count - 1
        func point(at pointIndex: Int) -> CGPoint {
            if isClosed {
                return points[((pointIndex % points.count) + points.count) % points.count]
            }
            return points[min(points.count - 1, max(0, pointIndex))]
        }
        for segmentIndex in 0..<segmentCount {
            let previousPoint = point(at: segmentIndex - 1)
            let startPoint = point(at: segmentIndex)
            let endPoint = point(at: segmentIndex + 1)
            let nextPoint = point(at: segmentIndex + 2)
            elements.append(.cubicCurve(
                to: endPoint,
                control1: CGPoint(x: startPoint.x + (endPoint.x - previousPoint.x) / 6, y: startPoint.y + (endPoint.y - previousPoint.y) / 6),
                control2: CGPoint(x: endPoint.x - (nextPoint.x - startPoint.x) / 6, y: endPoint.y - (nextPoint.y - startPoint.y) / 6)
            ))
        }
        if isClosed {
            elements.append(.close)
        }
        return elements
    }

    /// bezier(x0, y0, c1x, c1y, c2x, c2y, x1, y1, …): a start point, then
    /// groups of six numbers (a cubic piece each). Exactly six numbers in
    /// all make one quadratic piece (start, control, end).
    static func bezier(fromNumbers numbers: [CGFloat]) -> [ScreenDrawingPathElement] {
        guard numbers.count >= 6 else { return [] }
        let startPoint = CGPoint(x: numbers[0], y: numbers[1])
        if numbers.count < 8 {
            return [
                .move(to: startPoint),
                .quadCurve(to: CGPoint(x: numbers[4], y: numbers[5]), control: CGPoint(x: numbers[2], y: numbers[3])),
            ]
        }
        var elements: [ScreenDrawingPathElement] = [.move(to: startPoint)]
        var numberIndex = 2
        while numberIndex + 6 <= numbers.count {
            elements.append(.cubicCurve(
                to: CGPoint(x: numbers[numberIndex + 4], y: numbers[numberIndex + 5]),
                control1: CGPoint(x: numbers[numberIndex], y: numbers[numberIndex + 1]),
                control2: CGPoint(x: numbers[numberIndex + 2], y: numbers[numberIndex + 3])
            ))
            numberIndex += 6
        }
        return elements
    }

    /// A heart centered on `center`, `size` wide.
    static func heart(center: CGPoint, size: CGFloat) -> [ScreenDrawingPathElement] {
        let halfSize = size / 2
        // Drawn in a -1…1 box, then scaled.
        func heartPoint(_ unitX: CGFloat, _ unitY: CGFloat) -> CGPoint {
            CGPoint(x: center.x + unitX * halfSize, y: center.y + unitY * halfSize)
        }
        return [
            .move(to: heartPoint(0, -0.45)),
            .cubicCurve(to: heartPoint(1, -0.35), control1: heartPoint(0.15, -0.95), control2: heartPoint(0.95, -0.95)),
            .cubicCurve(to: heartPoint(0, 0.95), control1: heartPoint(1.05, 0.15), control2: heartPoint(0.45, 0.5)),
            .cubicCurve(to: heartPoint(-1, -0.35), control1: heartPoint(-0.45, 0.5), control2: heartPoint(-1.05, 0.15)),
            .cubicCurve(to: heartPoint(0, -0.45), control1: heartPoint(-0.95, -0.95), control2: heartPoint(-0.15, -0.95)),
            .close,
        ]
    }

    /// The shape turned by `degrees` around the middle of its bounds
    /// (clockwise on screen).
    static func rotated(_ elements: [ScreenDrawingPathElement], byDegrees degrees: CGFloat) -> [ScreenDrawingPathElement] {
        guard abs(degrees) > 0.01, let shapeBounds = bounds(of: elements) else { return elements }
        let pivotPoint = CGPoint(x: shapeBounds.midX, y: shapeBounds.midY)
        let angleInRadians = degrees * .pi / 180
        let cosAngle = cos(angleInRadians)
        let sinAngle = sin(angleInRadians)
        return elements.map { element in
            element.mapped { point in
                let offsetX = point.x - pivotPoint.x
                let offsetY = point.y - pivotPoint.y
                return CGPoint(
                    x: pivotPoint.x + offsetX * cosAngle - offsetY * sinAngle,
                    y: pivotPoint.y + offsetX * sinAngle + offsetY * cosAngle
                )
            }
        }
    }

    /// The box around every named point (control points included, so it
    /// can be a little larger than the curve itself). Nil when empty.
    static func bounds(of elements: [ScreenDrawingPathElement]) -> CGRect? {
        let allPoints = elements.flatMap(\.namedPoints)
        guard let firstPoint = allPoints.first else { return nil }
        var minimumX = firstPoint.x, maximumX = firstPoint.x
        var minimumY = firstPoint.y, maximumY = firstPoint.y
        for point in allPoints.dropFirst() {
            minimumX = min(minimumX, point.x)
            maximumX = max(maximumX, point.x)
            minimumY = min(minimumY, point.y)
            maximumY = max(maximumY, point.y)
        }
        return CGRect(x: minimumX, y: minimumY, width: maximumX - minimumX, height: maximumY - minimumY)
    }

    /// True when every point is a real number, there is something to draw,
    /// and it isn't absurdly long.
    static func isDrawable(_ elements: [ScreenDrawingPathElement]) -> Bool {
        guard elements.count >= 2, elements.count <= maximumElementCount else { return false }
        return elements.allSatisfy { element in
            element.namedPoints.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 100_000 && abs($0.y) < 100_000 }
        }
    }

    /// The outline as a Core Graphics path, for drawing.
    static func cgPath(from elements: [ScreenDrawingPathElement]) -> CGPath {
        let mutablePath = CGMutablePath()
        var hasCurrentPoint = false
        for element in elements {
            switch element {
            case .move(let toPoint):
                mutablePath.move(to: toPoint)
                hasCurrentPoint = true
            case .line(let toPoint):
                if hasCurrentPoint { mutablePath.addLine(to: toPoint) } else { mutablePath.move(to: toPoint) }
                hasCurrentPoint = true
            case .quadCurve(let toPoint, let controlPoint):
                if !hasCurrentPoint { mutablePath.move(to: controlPoint) }
                mutablePath.addQuadCurve(to: toPoint, control: controlPoint)
                hasCurrentPoint = true
            case .cubicCurve(let toPoint, let firstControlPoint, let secondControlPoint):
                if !hasCurrentPoint { mutablePath.move(to: firstControlPoint) }
                mutablePath.addCurve(to: toPoint, control1: firstControlPoint, control2: secondControlPoint)
                hasCurrentPoint = true
            case .close:
                if hasCurrentPoint { mutablePath.closeSubpath() }
            }
        }
        return mutablePath
    }
}

// MARK: - SVG Path Data

/// Reads SVG path data ("M10 10 L50 10 Q70 30 50 50 Z", relative
/// lowercase commands, H/V, S/T and A arcs too) into path pieces. Only
/// numbers and command letters are read; anything else makes it nil.
nonisolated enum ScreenDrawingSVGPathParser {

    static let maximumPathDataLength = 6_000

    static func elements(fromPathData pathData: String) -> [ScreenDrawingPathElement]? {
        guard pathData.count <= maximumPathDataLength,
              let tokens = tokens(fromPathData: pathData) else { return nil }

        var elements: [ScreenDrawingPathElement] = []
        var tokenIndex = 0
        var currentPoint = CGPoint.zero
        var subpathStartPoint = CGPoint.zero
        var lastCubicSecondControlPoint: CGPoint?
        var lastQuadControlPoint: CGPoint?
        var currentCommand: Character?

        func nextNumbers(_ count: Int) -> [CGFloat]? {
            guard tokenIndex + count <= tokens.count else { return nil }
            var numbers: [CGFloat] = []
            for offset in 0..<count {
                guard case .number(let numberValue) = tokens[tokenIndex + offset] else { return nil }
                numbers.append(numberValue)
            }
            tokenIndex += count
            return numbers
        }

        while tokenIndex < tokens.count {
            if case .command(let commandLetter) = tokens[tokenIndex] {
                currentCommand = commandLetter
                tokenIndex += 1
                if commandLetter == "Z" || commandLetter == "z" {
                    elements.append(.close)
                    currentPoint = subpathStartPoint
                    lastCubicSecondControlPoint = nil
                    lastQuadControlPoint = nil
                    currentCommand = nil
                }
                continue
            }
            guard let commandLetter = currentCommand else { return nil }
            let isRelative = commandLetter.isLowercase
            func absolutePoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                isRelative ? CGPoint(x: currentPoint.x + x, y: currentPoint.y + y) : CGPoint(x: x, y: y)
            }

            switch commandLetter.uppercased() {
            case "M":
                guard let numbers = nextNumbers(2) else { return nil }
                currentPoint = absolutePoint(numbers[0], numbers[1])
                subpathStartPoint = currentPoint
                elements.append(.move(to: currentPoint))
                // More pairs after a move are lines (plain SVG rule).
                currentCommand = isRelative ? "l" : "L"
                lastCubicSecondControlPoint = nil
                lastQuadControlPoint = nil
            case "L":
                guard let numbers = nextNumbers(2) else { return nil }
                currentPoint = absolutePoint(numbers[0], numbers[1])
                elements.append(.line(to: currentPoint))
                lastCubicSecondControlPoint = nil
                lastQuadControlPoint = nil
            case "H":
                guard let numbers = nextNumbers(1) else { return nil }
                currentPoint = CGPoint(x: isRelative ? currentPoint.x + numbers[0] : numbers[0], y: currentPoint.y)
                elements.append(.line(to: currentPoint))
                lastCubicSecondControlPoint = nil
                lastQuadControlPoint = nil
            case "V":
                guard let numbers = nextNumbers(1) else { return nil }
                currentPoint = CGPoint(x: currentPoint.x, y: isRelative ? currentPoint.y + numbers[0] : numbers[0])
                elements.append(.line(to: currentPoint))
                lastCubicSecondControlPoint = nil
                lastQuadControlPoint = nil
            case "C":
                guard let numbers = nextNumbers(6) else { return nil }
                let firstControlPoint = absolutePoint(numbers[0], numbers[1])
                let secondControlPoint = absolutePoint(numbers[2], numbers[3])
                let endPoint = absolutePoint(numbers[4], numbers[5])
                elements.append(.cubicCurve(to: endPoint, control1: firstControlPoint, control2: secondControlPoint))
                currentPoint = endPoint
                lastCubicSecondControlPoint = secondControlPoint
                lastQuadControlPoint = nil
            case "S":
                guard let numbers = nextNumbers(4) else { return nil }
                // The first control point mirrors the last curve's second one.
                let firstControlPoint = lastCubicSecondControlPoint.map {
                    CGPoint(x: 2 * currentPoint.x - $0.x, y: 2 * currentPoint.y - $0.y)
                } ?? currentPoint
                let secondControlPoint = absolutePoint(numbers[0], numbers[1])
                let endPoint = absolutePoint(numbers[2], numbers[3])
                elements.append(.cubicCurve(to: endPoint, control1: firstControlPoint, control2: secondControlPoint))
                currentPoint = endPoint
                lastCubicSecondControlPoint = secondControlPoint
                lastQuadControlPoint = nil
            case "Q":
                guard let numbers = nextNumbers(4) else { return nil }
                let controlPoint = absolutePoint(numbers[0], numbers[1])
                let endPoint = absolutePoint(numbers[2], numbers[3])
                elements.append(.quadCurve(to: endPoint, control: controlPoint))
                currentPoint = endPoint
                lastQuadControlPoint = controlPoint
                lastCubicSecondControlPoint = nil
            case "T":
                guard let numbers = nextNumbers(2) else { return nil }
                let controlPoint = lastQuadControlPoint.map {
                    CGPoint(x: 2 * currentPoint.x - $0.x, y: 2 * currentPoint.y - $0.y)
                } ?? currentPoint
                let endPoint = absolutePoint(numbers[0], numbers[1])
                elements.append(.quadCurve(to: endPoint, control: controlPoint))
                currentPoint = endPoint
                lastQuadControlPoint = controlPoint
                lastCubicSecondControlPoint = nil
            case "A":
                guard let numbers = nextNumbers(7) else { return nil }
                let endPoint = absolutePoint(numbers[5], numbers[6])
                elements += arcElements(
                    from: currentPoint,
                    to: endPoint,
                    radiusX: numbers[0],
                    radiusY: numbers[1],
                    xAxisRotationInDegrees: numbers[2],
                    isLargeArc: numbers[3] != 0,
                    isSweepClockwise: numbers[4] != 0
                )
                currentPoint = endPoint
                lastCubicSecondControlPoint = nil
                lastQuadControlPoint = nil
            default:
                return nil
            }
            if elements.count > ScreenDrawingFreeShapeBuilder.maximumElementCount {
                return nil
            }
        }
        return elements.isEmpty ? nil : elements
    }

    private enum PathToken: Equatable {
        case command(Character)
        case number(CGFloat)
    }

    /// Splits path data into command letters and numbers ("10-5" is two
    /// numbers, ".5.5" too, "1e-3" one).
    private static func tokens(fromPathData pathData: String) -> [PathToken]? {
        let commandLetters: Set<Character> = ["M", "m", "L", "l", "H", "h", "V", "v", "C", "c", "S", "s", "Q", "q", "T", "t", "A", "a", "Z", "z"]
        var tokens: [PathToken] = []
        var currentNumberText = ""

        func finishNumber() -> Bool {
            guard !currentNumberText.isEmpty else { return true }
            guard let numberValue = Double(currentNumberText), numberValue.isFinite else { return false }
            tokens.append(.number(CGFloat(numberValue)))
            currentNumberText = ""
            return true
        }

        for character in pathData {
            if commandLetters.contains(character) {
                guard finishNumber() else { return nil }
                tokens.append(.command(character))
            } else if character == " " || character == "," || character == "\n" || character == "\t" || character == "\r" {
                guard finishNumber() else { return nil }
            } else if character == "-" || character == "+" {
                // A sign starts a new number, unless it follows an exponent.
                if let lastCharacter = currentNumberText.last, lastCharacter == "e" || lastCharacter == "E" {
                    currentNumberText.append(character)
                } else {
                    guard finishNumber() else { return nil }
                    currentNumberText = String(character)
                }
            } else if character == "." {
                // A second dot in one number starts the next number.
                if currentNumberText.contains(".") && !currentNumberText.lowercased().contains("e") {
                    guard finishNumber() else { return nil }
                }
                currentNumberText.append(character)
            } else if character.isNumber || character == "e" || character == "E" {
                currentNumberText.append(character)
            } else {
                return nil
            }
        }
        guard finishNumber() else { return nil }
        return tokens
    }

    /// An SVG arc (endpoint form) as cubic pieces, by the SVG spec's
    /// conversion to a center, two radii and angles.
    static func arcElements(
        from startPoint: CGPoint,
        to endPoint: CGPoint,
        radiusX requestedRadiusX: CGFloat,
        radiusY requestedRadiusY: CGFloat,
        xAxisRotationInDegrees: CGFloat,
        isLargeArc: Bool,
        isSweepClockwise: Bool
    ) -> [ScreenDrawingPathElement] {
        var radiusX = abs(requestedRadiusX)
        var radiusY = abs(requestedRadiusY)
        if startPoint == endPoint {
            return []
        }
        if radiusX == 0 || radiusY == 0 {
            return [.line(to: endPoint)]
        }
        let rotationInRadians = xAxisRotationInDegrees * .pi / 180
        let cosRotation = cos(rotationInRadians)
        let sinRotation = sin(rotationInRadians)
        let halfDeltaX = (startPoint.x - endPoint.x) / 2
        let halfDeltaY = (startPoint.y - endPoint.y) / 2
        let rotatedX = cosRotation * halfDeltaX + sinRotation * halfDeltaY
        let rotatedY = -sinRotation * halfDeltaX + cosRotation * halfDeltaY

        // Radii too small to reach are scaled up just enough.
        let radiiCheck = (rotatedX * rotatedX) / (radiusX * radiusX) + (rotatedY * rotatedY) / (radiusY * radiusY)
        if radiiCheck > 1 {
            let radiusScale = sqrt(radiiCheck)
            radiusX *= radiusScale
            radiusY *= radiusScale
        }

        let numerator = radiusX * radiusX * radiusY * radiusY
            - radiusX * radiusX * rotatedY * rotatedY
            - radiusY * radiusY * rotatedX * rotatedX
        let denominator = radiusX * radiusX * rotatedY * rotatedY + radiusY * radiusY * rotatedX * rotatedX
        var centerFactor = denominator == 0 ? 0 : sqrt(max(0, numerator / denominator))
        if isLargeArc == isSweepClockwise {
            centerFactor = -centerFactor
        }
        let rotatedCenterX = centerFactor * (radiusX * rotatedY / radiusY)
        let rotatedCenterY = centerFactor * -(radiusY * rotatedX / radiusX)
        let center = CGPoint(
            x: cosRotation * rotatedCenterX - sinRotation * rotatedCenterY + (startPoint.x + endPoint.x) / 2,
            y: sinRotation * rotatedCenterX + cosRotation * rotatedCenterY + (startPoint.y + endPoint.y) / 2
        )

        func angleBetween(_ firstX: CGFloat, _ firstY: CGFloat, _ secondX: CGFloat, _ secondY: CGFloat) -> CGFloat {
            atan2(firstX * secondY - firstY * secondX, firstX * secondX + firstY * secondY)
        }
        let startVectorX = (rotatedX - rotatedCenterX) / radiusX
        let startVectorY = (rotatedY - rotatedCenterY) / radiusY
        let endVectorX = (-rotatedX - rotatedCenterX) / radiusX
        let endVectorY = (-rotatedY - rotatedCenterY) / radiusY
        let startAngle = angleBetween(1, 0, startVectorX, startVectorY)
        var sweepAngle = angleBetween(startVectorX, startVectorY, endVectorX, endVectorY)
        if !isSweepClockwise && sweepAngle > 0 {
            sweepAngle -= 2 * .pi
        } else if isSweepClockwise && sweepAngle < 0 {
            sweepAngle += 2 * .pi
        }

        var elements = ScreenDrawingFreeShapeBuilder.arcCurves(
            center: center,
            radiusX: radiusX,
            radiusY: radiusY,
            rotationInRadians: rotationInRadians,
            startRadians: startAngle,
            sweepRadians: sweepAngle
        )
        // Land exactly on the requested end point.
        if case .cubicCurve(_, let firstControlPoint, let secondControlPoint)? = elements.last {
            elements[elements.count - 1] = .cubicCurve(to: endPoint, control1: firstControlPoint, control2: secondControlPoint)
        }
        return elements
    }
}

// MARK: - Styled Words Layout

nonisolated enum ScreenDrawingStyledTextLayout {
    /// Longer words wrap at this width.
    static let maximumLineWidthInPoints: CGFloat = 900

    /// The words' frame from their spot: x, y is the top-left, the top
    /// middle (align: "center") or the top-right (align: "right").
    static func frame(origin: CGPoint, size: CGSize, alignment: ScreenDrawingTextAlignment) -> CGRect {
        switch alignment {
        case .leading:
            return CGRect(origin: origin, size: size)
        case .center:
            return CGRect(x: origin.x - size.width / 2, y: origin.y, width: size.width, height: size.height)
        case .trailing:
            return CGRect(x: origin.x - size.width, y: origin.y, width: size.width, height: size.height)
        }
    }

    /// A rough size before the words are measured (for skipping marks off
    /// a display and keeping notes apart).
    static func estimatedSize(of text: String, style: ScreenDrawingTextStyle) -> CGSize {
        let fontSize = style.size ?? ScreenDrawingTextStyle.defaultSizeInPoints
        let averageLetterWidth = fontSize * (style.isBold ? 0.62 : 0.57)
        let oneLineWidth = CGFloat(text.count) * averageLetterWidth
        let lineCount = max(1, (oneLineWidth / maximumLineWidthInPoints).rounded(.up))
        return CGSize(width: min(oneLineWidth, maximumLineWidthInPoints), height: lineCount * fontSize * 1.3)
    }

    /// Room between the words and the edge of their card.
    static func cardPadding(forFontSize fontSize: CGFloat) -> CGFloat {
        min(22, max(8, fontSize * 0.4))
    }
}

// MARK: - Timing

nonisolated enum ScreenDrawingFreeShapeTiming {
    /// The pen takes longer on bigger shapes with more pieces, within
    /// limits so a drawing keeps pace with the voice.
    static func revealDuration(forElementCount elementCount: Int) -> TimeInterval {
        min(2.2, max(0.5, 0.35 + 0.07 * Double(elementCount)))
    }

    /// Words appear letter by letter, quicker than handwriting.
    static func revealDuration(forText text: String) -> TimeInterval {
        min(2.4, max(0.35, 0.035 * Double(text.count)))
    }

    /// A fill comes in once the outline is mostly drawn (or over the whole
    /// reveal when there is no outline).
    static func fillOpacity(revealProgress: Double, hasOutline: Bool) -> Double {
        guard hasOutline else { return min(1, max(0, revealProgress)) }
        return min(1, max(0, (revealProgress - 0.35) / 0.65))
    }
}

// MARK: - Reading Free Drawing Calls

/// A circle's middle and radius, as read from a call.
nonisolated struct ScreenDrawingCircleSpot {
    let center: CGPoint
    let radius: CGFloat
}

nonisolated extension ScreenDrawingLineParser {

    /// The free drawing calls (shapes and styled words). Nil when the call
    /// is something else, so the usual calls read it.
    static func makeFreeDrawingCommand(
        functionName: String,
        arguments: [ScreenDrawingArgument],
        freeDrawingOptions: [String: ScreenDrawingArgument]
    ) -> ScreenDrawingCommand? {
        let numbers = arguments.map(\.numberValue)

        func number(at argumentIndex: Int) -> CGFloat? {
            guard argumentIndex < numbers.count, let numberValue = numbers[argumentIndex], numberValue.isFinite else { return nil }
            return CGFloat(numberValue)
        }
        func optionArgument(_ optionNames: [String]) -> ScreenDrawingArgument? {
            for optionName in optionNames {
                if let optionArgument = freeDrawingOptions[optionName] { return optionArgument }
            }
            return nil
        }
        func optionNumber(_ optionNames: String...) -> CGFloat? {
            guard let numberValue = optionArgument(optionNames)?.numberValue, numberValue.isFinite else { return nil }
            return CGFloat(numberValue)
        }
        func optionText(_ optionNames: String...) -> String? {
            guard let optionText = optionArgument(optionNames)?.textValue.trimmingCharacters(in: .whitespacesAndNewlines),
                  !optionText.isEmpty else { return nil }
            return optionText
        }
        func optionFlag(_ optionNames: String...) -> Bool? {
            guard let flagText = optionArgument(optionNames)?.textValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
            switch flagText {
            case "true", "yes", "1", "on": return true
            case "false", "no", "0", "off", "none": return false
            default: return nil
            }
        }

        /// The first word argument at or after an index (labels, words).
        func text(from argumentIndex: Int) -> String? {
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

        /// x1, y1, x2, y2, … from the start, and the index after them.
        func leadingPoints() -> (points: [CGPoint], nextArgumentIndex: Int) {
            var points: [CGPoint] = []
            var coordinateIndex = 0
            while let pointX = number(at: coordinateIndex), let pointY = number(at: coordinateIndex + 1) {
                points.append(CGPoint(x: pointX, y: pointY))
                coordinateIndex += 2
            }
            return (points, coordinateIndex)
        }

        /// How many numbers lead the call.
        func leadingNumberCount() -> Int {
            var numberCount = 0
            while number(at: numberCount) != nil { numberCount += 1 }
            return numberCount
        }

        let hasShapeStyleOptions = ["fill", "thickness", "linewidth", "strokewidth", "lineweight", "pen", "dash", "dashed", "dashes", "opacity", "alpha", "outline", "rotate", "rotation", "turn"]
            .contains { freeDrawingOptions[$0] != nil }
            || (freeDrawingOptions["stroke"].map { ScreenDrawingRGBColor.parse($0.textValue) == nil } ?? false)

        func shapeStyle() -> ScreenDrawingShapeStyle {
            var style = ScreenDrawingShapeStyle()
            if let fillText = optionText("fill") {
                switch fillText.lowercased() {
                case "true", "yes", "solid", "ink", "on":
                    style.inkFillOpacity = fillText.lowercased() == "solid" ? 1 : 0.3
                case "false", "no", "none", "off", "transparent":
                    break
                default:
                    style.fillColor = ScreenDrawingRGBColor.parse(fillText)
                }
            }
            if let lineWidth = optionNumber("thickness", "linewidth", "strokewidth", "lineweight", "pen") {
                style.lineWidth = min(ScreenDrawingShapeStyle.lineWidthRange.upperBound, max(ScreenDrawingShapeStyle.lineWidthRange.lowerBound, lineWidth))
            }
            if let dashText = optionText("dash", "dashed", "dashes") {
                style.dashPattern = ScreenDrawingShapeStyle.dashPattern(fromText: dashText)
            }
            if let strokeText = optionText("stroke", "outline")?.lowercased(),
               ["none", "no", "false", "off", "0"].contains(strokeText) {
                style.hasOutline = false
            }
            if optionFlag("outline") == false {
                style.hasOutline = false
            }
            // A shape with neither outline nor fill would be invisible.
            if !style.hasOutline && !style.isFilled {
                style.inkFillOpacity = 1
            }
            if let opacity = optionNumber("opacity", "alpha") {
                style.opacity = Double(min(1, max(0.05, opacity > 1 ? opacity / 100 : opacity)))
            }
            return style
        }

        func freeShape(_ kindName: String, _ elements: [ScreenDrawingPathElement], label shapeLabel: String?) -> ScreenDrawingCommand? {
            var finalElements = elements
            if let rotationInDegrees = optionNumber("rotate", "rotation", "turn") {
                finalElements = ScreenDrawingFreeShapeBuilder.rotated(finalElements, byDegrees: rotationInDegrees)
            }
            guard ScreenDrawingFreeShapeBuilder.isDrawable(finalElements) else { return nil }
            return .freeShape(kindName: kindName, elements: finalElements, style: shapeStyle(), label: shapeLabel)
        }

        func textStyle(isTitle: Bool) -> ScreenDrawingTextStyle {
            var style = ScreenDrawingTextStyle()
            style.fontName = optionText("font", "fontname", "family", "typeface")
            if let size = optionNumber("size", "fontsize", "textsize"), size > 0 {
                style.size = size
            }
            style.isBold = isTitle
            style.isTitle = isTitle
            if let isBold = optionFlag("bold") { style.isBold = isBold }
            if let weightText = optionText("weight")?.lowercased() {
                if let weightNumber = Double(weightText) {
                    style.isBold = weightNumber >= 600
                } else {
                    style.isBold = ["bold", "heavy", "black", "semibold", "strong", "thick"].contains(weightText)
                }
            }
            if let isItalic = optionFlag("italic") { style.isItalic = isItalic }
            if let backgroundText = optionText("background", "bg", "backgroundcolor") {
                style.backgroundColor = ScreenDrawingRGBColor.parse(backgroundText)
            }
            if let alignmentText = optionText("align", "alignment"),
               let alignment = ScreenDrawingTextAlignment.named(alignmentText) {
                style.alignment = alignment
            }
            return style
        }

        func styledText(isTitle: Bool) -> ScreenDrawingCommand? {
            guard let x = number(at: 0), let y = number(at: 1),
                  let words = text(from: 2) else { return nil }
            return .styledText(x: x, y: y, text: String(words.prefix(400)), style: textStyle(isTitle: isTitle))
        }

        /// circle(cx, cy, r): a circle by its center and radius.
        let isScreenDrawingCircleSpotCall = number(at: 0) != nil && number(at: 1) != nil
            && (number(at: 2) != nil || optionNumber("radius", "r") != nil)
            && number(at: 3) == nil

        func centerAndRadius(defaultRadius: CGFloat?) -> ScreenDrawingCircleSpot? {
            guard let centerX = number(at: 0), let centerY = number(at: 1),
                  let radius = number(at: 2) ?? optionNumber("radius", "r", "size") ?? defaultRadius,
                  radius > 0 else { return nil }
            return ScreenDrawingCircleSpot(center: CGPoint(x: centerX, y: centerY), radius: radius)
        }

        func regularPolygon(_ kindName: String, sideCount: Int, rotationInDegrees: CGFloat = 0) -> ScreenDrawingCommand? {
            guard let circleSpot = centerAndRadius(defaultRadius: nil) else { return nil }
            let center = circleSpot.center
            let radius = circleSpot.radius
            let corners = ScreenDrawingFreeShapeBuilder.regularPolygonCorners(
                center: center, radius: radius, sideCount: sideCount, rotationInDegrees: rotationInDegrees
            )
            return freeShape(kindName, ScreenDrawingFreeShapeBuilder.polygon(through: corners, isClosed: true), label: text(from: 3))
        }

        let hasTextStyleOptions = textStyle(isTitle: false).hasAnyStyle

        switch functionName {
        case "circle" where isScreenDrawingCircleSpotCall, "disc", "disk", "dot", "filledcircle":
            let isDot = functionName != "circle"
            guard let circleSpot = centerAndRadius(defaultRadius: isDot ? 6 : nil) else { return nil }
            let center = circleSpot.center
            let radius = circleSpot.radius
            let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            guard var command = freeShape(isDot ? "dot" : "circle", ScreenDrawingFreeShapeBuilder.ellipse(in: circleRect), label: text(from: 3)) else { return nil }
            if isDot, case .freeShape(let kindName, let elements, var style, let shapeLabel) = command, !style.isFilled {
                style.inkFillOpacity = 1
                command = .freeShape(kindName: kindName, elements: elements, style: style, label: shapeLabel)
            }
            return command

        case "ellipse", "oval":
            if isScreenDrawingCircleSpotCall {
                guard let circleSpot = centerAndRadius(defaultRadius: nil) else { return nil }
            let center = circleSpot.center
            let radius = circleSpot.radius
                return freeShape("circle", ScreenDrawingFreeShapeBuilder.ellipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), label: text(from: 3))
            }
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2), let height = number(at: 3), width > 0, height > 0 else { return nil }
            return freeShape("ellipse", ScreenDrawingFreeShapeBuilder.ellipse(in: CGRect(x: x, y: y, width: width, height: height)), label: text(from: 4))

        case "rect", "rectangle", "roundrect", "roundedrect", "roundedrectangle", "square":
            guard let x = number(at: 0), let y = number(at: 1),
                  let width = number(at: 2) ?? optionNumber("size") else { return nil }
            let isSquare = functionName == "square"
            let height = (isSquare ? nil : number(at: 3)) ?? width
            guard width > 0, height > 0 else { return nil }
            let labelIndex = isSquare || number(at: 3) == nil ? 3 : 4
            let defaultCornerRadius: CGFloat = functionName.hasPrefix("round") ? 12 : 0
            let cornerRadius = optionNumber("corner", "corners", "rounded", "radius", "r") ?? defaultCornerRadius
            return freeShape(
                isSquare ? "square" : "rectangle",
                ScreenDrawingFreeShapeBuilder.rectangle(CGRect(x: x, y: y, width: width, height: height), cornerRadius: cornerRadius),
                label: text(from: labelIndex)
            )

        case "triangle", "tri":
            let numberCount = leadingNumberCount()
            if numberCount >= 6 {
                let (points, nextArgumentIndex) = leadingPoints()
                return freeShape("triangle", ScreenDrawingFreeShapeBuilder.polygon(through: Array(points.prefix(3)), isClosed: true), label: text(from: nextArgumentIndex))
            }
            if numberCount >= 4, let x = number(at: 0), let y = number(at: 1), let width = number(at: 2), let height = number(at: 3) {
                // A box: the tip at the top middle, the base along the bottom.
                let corners = [CGPoint(x: x + width / 2, y: y), CGPoint(x: x + width, y: y + height), CGPoint(x: x, y: y + height)]
                return freeShape("triangle", ScreenDrawingFreeShapeBuilder.polygon(through: corners, isClosed: true), label: text(from: 4))
            }
            return regularPolygon("triangle", sideCount: 3)

        case "polygon", "poly", "shape" where number(at: 0) != nil:
            if leadingNumberCount() == 3, let sideCount = optionNumber("sides") {
                return regularPolygon("polygon", sideCount: Int(sideCount))
            }
            let (points, nextArgumentIndex) = leadingPoints()
            guard points.count >= 3 else { return nil }
            return freeShape("polygon", ScreenDrawingFreeShapeBuilder.polygon(through: points, isClosed: true), label: text(from: nextArgumentIndex))

        case "polyline", "lines", "zigzag", "segments", "straightline", "line" where hasShapeStyleOptions:
            let (points, nextArgumentIndex) = leadingPoints()
            guard points.count >= 2 else { return nil }
            return freeShape("line", ScreenDrawingFreeShapeBuilder.polygon(through: points, isClosed: optionFlag("closed", "close") ?? false), label: text(from: nextArgumentIndex))

        case "pentagon":
            return regularPolygon("pentagon", sideCount: 5)
        case "hexagon":
            return regularPolygon("hexagon", sideCount: 6, rotationInDegrees: 30)
        case "heptagon":
            return regularPolygon("heptagon", sideCount: 7)
        case "octagon":
            return regularPolygon("octagon", sideCount: 8, rotationInDegrees: 22.5)
        case "diamond", "rhombus":
            return regularPolygon("diamond", sideCount: 4)
        case "ngon", "regularpolygon":
            return regularPolygon("polygon", sideCount: Int(optionNumber("sides") ?? number(at: 3) ?? 6))

        case "star":
            guard let circleSpot = centerAndRadius(defaultRadius: nil) else { return nil }
            let center = circleSpot.center
            let radius = circleSpot.radius
            let pointCount = Int(optionNumber("points", "tips", "sides") ?? 5)
            let innerFraction = optionNumber("inner") ?? (pointCount <= 4 ? 0.4 : 0.45)
            return freeShape("star", ScreenDrawingFreeShapeBuilder.star(center: center, outerRadius: radius, pointCount: pointCount, innerRadiusFraction: innerFraction), label: text(from: 3))

        case "arc", "wedge", "sector", "slice", "pieslice":
            guard let centerX = number(at: 0), let centerY = number(at: 1), let radius = number(at: 2), radius > 0,
                  let startDegrees = number(at: 3), let endDegrees = number(at: 4) else { return nil }
            let closesToCenter = functionName != "arc" || (optionFlag("closed", "close") ?? false)
            return freeShape(
                closesToCenter ? "wedge" : "arc",
                ScreenDrawingFreeShapeBuilder.arc(center: CGPoint(x: centerX, y: centerY), radius: radius, startDegrees: startDegrees, endDegrees: endDegrees, closesToCenter: closesToCenter),
                label: text(from: 5)
            )

        case "curve", "spline", "smooth", "smoothcurve", "wave", "squiggle", "blob", "closedcurve", "loop":
            let (points, nextArgumentIndex) = leadingPoints()
            guard points.count >= 2 else { return nil }
            let isClosed = ["blob", "closedcurve", "loop"].contains(functionName) || (optionFlag("closed", "close") ?? false)
            return freeShape(isClosed ? "blob" : "curve", ScreenDrawingFreeShapeBuilder.smoothCurve(through: points, isClosed: isClosed), label: text(from: nextArgumentIndex))

        case "bezier", "cubic", "quadratic", "quad":
            let numberCount = leadingNumberCount()
            let curveNumbers = (0..<numberCount).compactMap { number(at: $0) }
            return freeShape("curve", ScreenDrawingFreeShapeBuilder.bezier(fromNumbers: curveNumbers), label: text(from: numberCount))

        case "heart":
            guard let centerX = number(at: 0), let centerY = number(at: 1) else { return nil }
            let size = number(at: 2) ?? optionNumber("size") ?? 40
            guard size > 0 else { return nil }
            return freeShape("heart", ScreenDrawingFreeShapeBuilder.heart(center: CGPoint(x: centerX, y: centerY), size: size), label: text(from: 3))

        case "svg", "svgpath", "pathdata", "vector", "drawpath", "path" where number(at: 0) == nil, "shape" where number(at: 0) == nil:
            guard let pathData = arguments.first?.textValue,
                  let elements = ScreenDrawingSVGPathParser.elements(fromPathData: pathData) else { return nil }
            return freeShape("shape", elements, label: text(from: 1))

        case "title", "heading", "headline", "bigtext":
            return styledText(isTitle: true)

        case "caption", "words", "print", "typetext", "textbox", "font":
            return styledText(isTitle: false)

        case "text" where hasTextStyleOptions, "label" where hasTextStyleOptions, "note" where hasTextStyleOptions:
            return styledText(isTitle: false)

        default:
            return nil
        }
    }
}
