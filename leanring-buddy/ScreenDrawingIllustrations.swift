//
//  ScreenDrawingIllustrations.swift
//  leanring-buddy
//
//  The detailed flat pictures on whiteboard explainers (a sun with its
//  rays, a camera, a heron, a photo of a lake), drawn like the launch
//  video's explainer instead of a single SF Symbol. Each picture lives in
//  a 100x100 box (top-left origin, y down) as layers of filled or stroked
//  paths. Two pictures move: the aperture opens and closes with its
//  f-number, and the photo darkens or brightens with its look, so
//  change("lens", "f/2") and change("photo", look: "bright") animate the
//  picture itself. Anything without a picture keeps its SF Symbol.
//

import CoreGraphics
import Foundation
import SwiftUI

/// One layer of a picture: a path in the 100x100 box, filled (optionally
/// with a top-to-bottom gradient) or stroked with round ends.
nonisolated struct ScreenDrawingIllustrationLayer {
    let pathData: String
    let fillHex: String?
    let fillBottomHex: String?
    let strokeHex: String?
    let lineWidth: CGFloat
    let opacity: Double
    let castsShadow: Bool
    /// Fill holes the SVG way (even-odd) instead of nonzero; some library
    /// pictures need it for rings and cut-outs.
    let usesEvenOddFill: Bool

    init(
        _ pathData: String,
        fill fillHex: String? = nil,
        fillBottom fillBottomHex: String? = nil,
        stroke strokeHex: String? = nil,
        lineWidth: CGFloat = 0,
        opacity: Double = 1,
        castsShadow: Bool = false,
        usesEvenOddFill: Bool = false
    ) {
        self.pathData = pathData
        self.fillHex = fillHex
        self.fillBottomHex = fillBottomHex
        self.strokeHex = strokeHex
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.castsShadow = castsShadow
        self.usesEvenOddFill = usesEvenOddFill
    }
}

/// Reads the small SVG path subset the pictures are written in: absolute
/// M, L, C, Q and Z with numbers split by spaces or commas. Anything else
/// makes the whole path nil, so a typo never draws garbage.
nonisolated enum ScreenDrawingIllustrationPathParser {

    static func path(fromPathData pathData: String) -> CGPath? {
        var tokens: [String] = []
        var currentNumberText = ""
        func finishNumber() {
            if !currentNumberText.isEmpty {
                tokens.append(currentNumberText)
                currentNumberText = ""
            }
        }
        for character in pathData {
            if "MLCQZ".contains(character) {
                finishNumber()
                tokens.append(String(character))
            } else if character == " " || character == "," || character == "\n" {
                finishNumber()
            } else if character == "-" && !currentNumberText.isEmpty {
                finishNumber()
                currentNumberText = "-"
            } else if character.isNumber || character == "." || character == "-" {
                currentNumberText.append(character)
            } else {
                return nil
            }
        }
        finishNumber()

        let mutablePath = CGMutablePath()
        var tokenIndex = 0
        var currentCommand: String?
        var hasCurrentPoint = false
        func nextNumbers(_ count: Int) -> [CGFloat]? {
            guard tokenIndex + count <= tokens.count else { return nil }
            var numbers: [CGFloat] = []
            for offset in 0..<count {
                guard let number = Double(tokens[tokenIndex + offset]) else { return nil }
                numbers.append(CGFloat(number))
            }
            tokenIndex += count
            return numbers
        }
        while tokenIndex < tokens.count {
            let token = tokens[tokenIndex]
            if "MLCQZ".contains(token) {
                currentCommand = token
                tokenIndex += 1
                if token == "Z" {
                    guard hasCurrentPoint else { return nil }
                    mutablePath.closeSubpath()
                }
                continue
            }
            // Numbers after a command repeat it (a plain SVG rule).
            switch currentCommand ?? "" {
            case "M":
                guard let numbers = nextNumbers(2) else { return nil }
                mutablePath.move(to: CGPoint(x: numbers[0], y: numbers[1]))
                hasCurrentPoint = true
                currentCommand = "L"
            case "L":
                guard hasCurrentPoint, let numbers = nextNumbers(2) else { return nil }
                mutablePath.addLine(to: CGPoint(x: numbers[0], y: numbers[1]))
            case "C":
                guard hasCurrentPoint, let numbers = nextNumbers(6) else { return nil }
                mutablePath.addCurve(
                    to: CGPoint(x: numbers[4], y: numbers[5]),
                    control1: CGPoint(x: numbers[0], y: numbers[1]),
                    control2: CGPoint(x: numbers[2], y: numbers[3])
                )
            case "Q":
                guard hasCurrentPoint, let numbers = nextNumbers(4) else { return nil }
                mutablePath.addQuadCurve(
                    to: CGPoint(x: numbers[2], y: numbers[3]),
                    control: CGPoint(x: numbers[0], y: numbers[1])
                )
            default:
                return nil
            }
        }
        return hasCurrentPoint ? mutablePath : nil
    }
}

/// What a moving picture looks like at one moment: how far the aperture
/// is open (a fraction of its radius) and how dark the photo is (0 is
/// bright). A change animates between two of these.
nonisolated struct ScreenDrawingIllustrationState: Equatable {
    var apertureOpenness: CGFloat
    var photoDarkness: CGFloat

    func interpolated(to targetState: ScreenDrawingIllustrationState, fraction: CGFloat) -> ScreenDrawingIllustrationState {
        let clampedFraction = min(1, max(0, fraction))
        return ScreenDrawingIllustrationState(
            apertureOpenness: apertureOpenness + (targetState.apertureOpenness - apertureOpenness) * clampedFraction,
            photoDarkness: photoDarkness + (targetState.photoDarkness - photoDarkness) * clampedFraction
        )
    }
}

/// The aperture's shapes in the 100x100 box: the seven-sided opening,
/// one straight blade edge from each corner to the rim (a pinwheel, like
/// a real lens), and every other blade shaded a step lighter.
nonisolated struct ScreenDrawingApertureGeometry {
    static let center = CGPoint(x: 50, y: 50)
    static let rimRadius: CGFloat = 44
    static let bladeCount = 7

    let openingCorners: [CGPoint]
    let bladeEdges: [(start: CGPoint, end: CGPoint)]
    let lighterBladeOutlines: [[CGPoint]]

    init(openness: CGFloat) {
        let center = Self.center
        let rimRadius = Self.rimRadius
        let bladeCount = Self.bladeCount
        let openingRadius = rimRadius * min(0.7, max(0.04, openness))
        // The blades turn a little as they open, like a real lens.
        let turnInRadians = (-90 + Double(openness) * 60) * Double.pi / 180
        let corners: [CGPoint] = (0..<bladeCount).map { cornerIndex in
            let angle = turnInRadians + Double(cornerIndex) * 2 * Double.pi / Double(bladeCount)
            return CGPoint(x: center.x + openingRadius * CGFloat(cos(angle)), y: center.y + openingRadius * CGFloat(sin(angle)))
        }
        var edges: [(start: CGPoint, end: CGPoint)] = []
        for cornerIndex in 0..<bladeCount {
            let fromCorner = corners[cornerIndex]
            let toCorner = corners[(cornerIndex + 1) % bladeCount]
            let edgeLength = max(0.001, hypot(toCorner.x - fromCorner.x, toCorner.y - fromCorner.y))
            let directionX = (toCorner.x - fromCorner.x) / edgeLength
            let directionY = (toCorner.y - fromCorner.y) / edgeLength
            // Carry the opening's edge on past its corner until it meets the rim.
            let offsetX = toCorner.x - center.x
            let offsetY = toCorner.y - center.y
            let projection = offsetX * directionX + offsetY * directionY
            let distanceSquaredFromRim = offsetX * offsetX + offsetY * offsetY - rimRadius * rimRadius
            let distanceToRim = -projection + sqrt(max(0, projection * projection - distanceSquaredFromRim))
            edges.append((toCorner, CGPoint(x: toCorner.x + directionX * distanceToRim, y: toCorner.y + directionY * distanceToRim)))
        }
        var lighterBlades: [[CGPoint]] = []
        for edgeIndex in stride(from: 0, to: bladeCount - 1, by: 2) {
            let thisEdge = edges[edgeIndex]
            let nextEdge = edges[(edgeIndex + 1) % bladeCount]
            let startAngle = atan2(Double(thisEdge.end.y - center.y), Double(thisEdge.end.x - center.x))
            var endAngle = atan2(Double(nextEdge.end.y - center.y), Double(nextEdge.end.x - center.x))
            while endAngle < startAngle { endAngle += 2 * Double.pi }
            // From the rim back toward the opening: the next blade edge's
            // end, around the rim to this edge's end, then in to its corner.
            var outline: [CGPoint] = [thisEdge.start, nextEdge.end]
            for stepIndex in (0...8).reversed() {
                let angle = startAngle + (endAngle - startAngle) * Double(stepIndex) / 8
                outline.append(CGPoint(x: center.x + rimRadius * CGFloat(cos(angle)), y: center.y + rimRadius * CGFloat(sin(angle))))
            }
            lighterBlades.append(outline)
        }
        openingCorners = corners
        bladeEdges = edges
        lighterBladeOutlines = lighterBlades
    }
}

/// A moving picture partway through a change: what it looked like before
/// and how far along the change is. Made only when both the old and new
/// box show the same moving picture (the aperture or the photo), so other
/// changes keep their fade.
nonisolated struct ScreenDrawingPictureMorph: Equatable {
    let textBeforeChange: String
    let stateBeforeChange: ScreenDrawingIllustrationState
    let changeProgress: Double
    let isNameChanging: Bool

    init?(from shapeBeforeChange: ScreenDrawingMarkShape, to shapeAfterChange: ScreenDrawingMarkShape, changeProgress: Double) {
        guard case .node(_, let oldText, _, let oldSymbolName?, let oldLook) = shapeBeforeChange,
              case .node(_, let newText, _, let newSymbolName?, _) = shapeAfterChange,
              oldSymbolName == newSymbolName,
              let illustrationName = ScreenDrawingIllustrations.illustrationName(forSymbolName: newSymbolName),
              ScreenDrawingIllustrations.changesSmoothly(illustrationName: illustrationName) else {
            return nil
        }
        textBeforeChange = oldText
        stateBeforeChange = ScreenDrawingIllustrations.state(forNodeText: oldText, look: oldLook)
        self.changeProgress = min(1, max(0, changeProgress))
        isNameChanging = oldText != newText
    }

    /// The picture moves over the whole change, easing in and out (no
    /// overshoot): the blades slide, the photo brightens.
    var easedMotionProgress: Double {
        changeProgress * changeProgress * (3 - 2 * changeProgress)
    }

    /// The old name is gone by 40% of the change.
    var oldNameOpacity: Double {
        guard isNameChanging else { return 0 }
        return max(0, 1 - changeProgress / ScreenDrawingBoardChangeTiming.oldShapeFadeFraction)
    }

    /// The new name is written in over the rest; an unchanged name stays.
    var newNameProgress: Double {
        guard isNameChanging else { return 1 }
        let fadeFraction = ScreenDrawingBoardChangeTiming.oldShapeFadeFraction
        return max(0, min(1, (changeProgress - fadeFraction) / (1 - fadeFraction)))
    }
}

nonisolated enum ScreenDrawingIllustrations {
    typealias Layer = ScreenDrawingIllustrationLayer

    /// The name of the picture for a node's SF Symbol (what icon words
    /// already map to), or nil to keep the symbol.
    static func illustrationName(forSymbolName symbolName: String) -> String? {
        let illustrationNamesBySymbolName: [String: String] = [
            "sun.max.fill": "sun", "camera.aperture": "aperture", "photo.fill": "photo", "camera.fill": "camera",
            "bird.fill": "bird", "eye.fill": "eye", "lightbulb.fill": "lightbulb", "tree.fill": "tree",
            "cloud.fill": "cloud", "cloud.rain.fill": "rain", "drop.fill": "drop", "leaf.fill": "leaf",
            "flame.fill": "fire", "moon.fill": "moon", "laptopcomputer": "laptop", "iphone": "phone",
            "server.rack": "server", "cylinder.split.1x2": "database", "globe": "globe", "globe.americas.fill": "globe",
            "person.fill": "person", "house.fill": "house", "lock.fill": "lock", "key.fill": "key",
            "envelope.fill": "mail", "heart.fill": "heart", "battery.100": "battery", "book.fill": "book",
            "clock.fill": "clock", "car.fill": "car", "desktopcomputer": "monitor", "display": "monitor",
            "star.fill": "star", "bolt.fill": "bolt",
        ]
        return illustrationNamesBySymbolName[symbolName]
    }

    /// Pictures that show a dim look themselves (a closed aperture, a dark
    /// photo) instead of being drawn faded.
    static func showsDimLookItself(illustrationName: String) -> Bool {
        illustrationName == "aperture" || illustrationName == "photo"
    }

    /// Pictures whose change animates the picture itself.
    static func changesSmoothly(illustrationName: String) -> Bool {
        showsDimLookItself(illustrationName: illustrationName)
    }

    /// Where the photo's picture sits inside its white frame (100x100 box).
    static let photoPictureArea = CGRect(x: 8, y: 22, width: 84, height: 58)
    /// How dark a dim photo gets: a navy wash this strong over the picture.
    static let dimPhotoDarkness: CGFloat = 0.68
    static let photoDarkeningHex = "#14213D"

    /// How open the aperture is for a node's words and look: an f-number
    /// in the words wins ("f/11" small, "f/2" wide, like a real lens),
    /// then the look ("dim"/"closed" small), else half open.
    static func apertureOpenness(forNodeText nodeText: String, look: ScreenDrawingBoardPictureLook) -> CGFloat {
        if let fNumber = fNumber(inNodeText: nodeText) {
            return min(0.62, max(0.08, CGFloat(1.1 / fNumber)))
        }
        return look == .dim ? 0.1 : 0.4
    }

    /// The number after "f/" (or "f" then a number) in a node's words.
    static func fNumber(inNodeText nodeText: String) -> Double? {
        let lowercasedText = nodeText.lowercased()
        guard let fRange = lowercasedText.range(of: #"\bf\s*/\s*\d+(\.\d+)?|\bf\d+(\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        let digitsText = lowercasedText[fRange].filter { $0.isNumber || $0 == "." }
        guard let fNumber = Double(digitsText), fNumber > 0 else { return nil }
        return fNumber
    }

    static func state(forNodeText nodeText: String, look: ScreenDrawingBoardPictureLook) -> ScreenDrawingIllustrationState {
        ScreenDrawingIllustrationState(
            apertureOpenness: apertureOpenness(forNodeText: nodeText, look: look),
            photoDarkness: look == .dim ? dimPhotoDarkness : 0
        )
    }

    // MARK: - Drawing Colors For The Aperture

    static let apertureBodyHex = "#22385E"
    static let apertureLighterBladeHex = "#2C4470"
    static let apertureBladeEdgeHex = "#7F98C2"
    static let apertureRimHex = "#5B78A8"
    static let apertureOpeningHex = "#FFF3D6"

    /// Every picture's layers read into paths once, in layer order (nil
    /// for a layer that didn't parse, which is then skipped).
    static let parsedPathsByIllustrationName: [String: [Path?]] = heroArtByIllustrationName.mapValues(\.layerPaths)

    /// Every hand-made picture ready to draw, read once.
    static let heroArtByIllustrationName: [String: ScreenDrawingPictureArt] = Dictionary(
        uniqueKeysWithValues: layersByIllustrationName.map { illustrationName, layers in
            (illustrationName, ScreenDrawingPictureArt(heroName: illustrationName, layers: layers))
        }
    )

    /// The hand-made picture's art (the aperture has none: it is drawn
    /// from its geometry).
    static func art(forIllustrationName illustrationName: String) -> ScreenDrawingPictureArt? {
        heroArtByIllustrationName[illustrationName]
    }

    // MARK: - The Pictures

    /// Every layered picture, back to front. Written with art.py-style
    /// helpers (circles as four curves, rounded rectangles), flat colors
    /// from the launch video's explainer: navy, steel blues, sun yellow,
    /// warm orange, cream.
    static let layersByIllustrationName: [String: [Layer]] = [
        "sun": [
            Layer("M55 14.4 L56.3 5.4", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M75 24.1 L79.2 19.8", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M85.5 43.7 L94.3 42.2", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M82.4 65.8 L87.7 68.4", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M66.9 81.8 L71.1 89.7", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M45 85.6 L44.2 91.6", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M25 75.9 L18.7 82.4", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M14.5 56.3 L8.6 57.3", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M17.6 34.2 L9.6 30.3", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M33.1 18.2 L30.3 12.9", stroke: "#F4B740", lineWidth: 3.4),
            Layer("M77 50 C77 64.9 64.9 77 50 77 C35.1 77 23 64.9 23 50 C23 35.1 35.1 23 50 23 C64.9 23 77 35.1 77 50 Z", fill: "#FDCB57"),
            Layer("M52 41 C52 44.9 47.5 48 42 48 C36.5 48 32 44.9 32 41 C32 37.1 36.5 34 42 34 C47.5 34 52 37.1 52 41 Z", fill: "#FFE08A", opacity: 0.8),
        ],
        "photo": [
            Layer("M9 18 L91 18 C93.8 18 96 20.2 96 23 L96 79 C96 81.8 93.8 84 91 84 L9 84 C6.2 84 4 81.8 4 79 L4 23 C4 20.2 6.2 18 9 18 Z", fill: "#FFFFFF", castsShadow: true),
            Layer("M8 22 L92 22 L92 80 L8 80 Z", fill: "#9DB9E0", fillBottom: "#E4EDF8"),
            Layer("M74.4 37.1 C74.4 40.3 71.7 43 68.5 43 C65.2 43 62.6 40.3 62.6 37.1 C62.6 33.8 65.2 31.2 68.5 31.2 C71.7 31.2 74.4 33.8 74.4 37.1 Z", fill: "#FFF1C9", opacity: 0.9),
            Layer("M8 55.6 L19.8 42.9 L29.8 48.7 L41.6 38.2 L55 47.5 L65.1 41.7 L78.6 48.7 L92 40.6 L92 58 L8 58 Z", fill: "#A9BCD9"),
            Layer("M8 58 L16.4 49.8 L26.5 54.5 L36.6 47.5 L50 54.5 L61.8 48.7 L73.5 54.5 L85.3 49.8 L92 53.3 L92 59.1 L8 59.1 Z", fill: "#7F98C2"),
            Layer("M8 59.1 L9 56.8 L10.1 54.5 L11.2 56.8 L13.2 55.6 L14.3 53.9 L15.4 56.2 L17.4 54.5 L18.5 53.3 L19.6 55.6 L21.6 56.2 L22.7 52.7 L23.8 55.1 L25.8 55.1 L26.9 52.2 L28 56.8 L30 56.8 L31.1 51.6 L32.2 56.2 L34.2 55.6 L35.3 54.5 L36.4 55.6 L38.4 54.5 L39.5 53.9 L40.6 55.1 L42.6 56.2 L43.7 53.3 L44.8 56.8 L46.8 55.1 L47.9 52.7 L49 56.2 L51 56.8 L52.1 52.2 L53.2 55.6 L55.2 55.6 L56.3 51.6 L57.4 55.1 L59.4 54.5 L60.5 54.5 L61.6 56.8 L63.6 56.2 L64.7 53.9 L65.8 56.2 L67.8 55.1 L68.9 53.3 L70 55.6 L72 56.8 L73.1 52.7 L74.2 55.1 L76.2 55.6 L77.3 52.2 L78.4 56.8 L80.4 54.5 L81.5 51.6 L82.6 56.2 L84.6 56.2 L85.7 54.5 L86.8 55.6 L88.8 55.1 L89.9 53.9 L91 55.1 L93 56.8 L94.1 53.3 L95.2 56.8 L92 59.1 Z", fill: "#3D5A8A"),
            Layer("M8 59.1 L92 59.1 L92 80 L8 80 Z", fill: "#8FA8CF", fillBottom: "#C9D7EC"),
            Layer("M23.1 62.6 L45 62.6", stroke: "#FFFFFF", lineWidth: 1.16, opacity: 0.55),
            Layer("M51.7 66.1 L78.6 66.1", stroke: "#FFFFFF", lineWidth: 1.16, opacity: 0.55),
            Layer("M16.4 70.1 L33.2 70.1", stroke: "#FFFFFF", lineWidth: 1.16, opacity: 0.55),
            Layer("M58.4 73 L71.8 73", stroke: "#FFFFFF", lineWidth: 1.16, opacity: 0.55),
            Layer("M13 80 L13.9 64.9", stroke: "#1B2A4A", lineWidth: 1.008),
            Layer("M15.6 80 L16.4 62.6", stroke: "#1B2A4A", lineWidth: 1.008),
            Layer("M18.1 80 L18.9 66.7", stroke: "#1B2A4A", lineWidth: 1.008),
            Layer("M83.6 80 L84.4 63.8", stroke: "#1B2A4A", lineWidth: 1.008),
            Layer("M86.1 80 L87 61.4", stroke: "#1B2A4A", lineWidth: 1.008),
        ],
        "camera": [
            Layer("M25 26 L41 26 C42.7 26 44 27.3 44 29 L44 33 C44 34.7 42.7 36 41 36 L25 36 C23.3 36 22 34.7 22 33 L22 29 C22 27.3 23.3 26 25 26 Z", fill: "#2C4470"),
            Layer("M17 32 L83 32 C88 32 92 36 92 41 L92 75 C92 80 88 84 83 84 L17 84 C12 84 8 80 8 75 L8 41 C8 36 12 32 17 32 Z", fill: "#22385E"),
            Layer("M8 44 L92 44 C92 44 92 44 92 44 L92 72 C92 72 92 72 92 72 L8 72 C8 72 8 72 8 72 L8 44 C8 44 8 44 8 44 Z", fill: "#2C4470"),
            Layer("M72 26 L80 26 C81.1 26 82 26.9 82 28 L82 31 C82 32.1 81.1 33 80 33 L72 33 C70.9 33 70 32.1 70 31 L70 28 C70 26.9 70.9 26 72 26 Z", fill: "#E5484D"),
            Layer("M71 58 C71 69.6 61.6 79 50 79 C38.4 79 29 69.6 29 58 C29 46.4 38.4 37 50 37 C61.6 37 71 46.4 71 58 Z", fill: "#D6E0EE"),
            Layer("M66 58 C66 66.8 58.8 74 50 74 C41.2 74 34 66.8 34 58 C34 49.2 41.2 42 50 42 C58.8 42 66 49.2 66 58 Z", fill: "#1B2A4A"),
            Layer("M61 58 C61 64.1 56.1 69 50 69 C43.9 69 39 64.1 39 58 C39 51.9 43.9 47 50 47 C56.1 47 61 51.9 61 58 Z", fill: "#3D5A8A"),
            Layer("M56 58 C56 61.3 53.3 64 50 64 C46.7 64 44 61.3 44 58 C44 54.7 46.7 52 50 52 C53.3 52 56 54.7 56 58 Z", fill: "#1B2A4A"),
            Layer("M49 53 C49 54.4 47.2 55.6 45 55.6 C42.8 55.6 41 54.4 41 53 C41 51.6 42.8 50.4 45 50.4 C47.2 50.4 49 51.6 49 53 Z", fill: "#FFFFFF", opacity: 0.7),
            Layer("M78 39 L83 39 C84.1 39 85 39.9 85 41 L85 42 C85 43.1 84.1 44 83 44 L78 44 C76.9 44 76 43.1 76 42 L76 41 C76 39.9 76.9 39 78 39 Z", fill: "#FFE9A8"),
        ],
        "bird": [
            Layer("M46 70 L44 92", stroke: "#1B2A4A", lineWidth: 2.2),
            Layer("M54 70 L56 92", stroke: "#1B2A4A", lineWidth: 2.2),
            Layer("M30 52 C34 40 50 36 62 42 C74 48 84 62 88 76 C76 72 64 72 54 72 C42 72 32 66 30 52 Z", fill: "#5B78A8"),
            Layer("M30 52 C32 64 42 72 54 72 C60 72 64 70 66 66 C58 66 48 62 42 54 C38 48 34 44 30 52 Z", fill: "#A9BCD9"),
            Layer("M52 46 C64 46 76 56 84 72 C72 64 62 58 50 54 Z", fill: "#3D5A8A"),
            Layer("M58 52 C66 56 72 62 76 68", stroke: "#D6E0EE", lineWidth: 1.2, opacity: 0.7),
            Layer("M34 52 C28 44 26 36 32 28 C36 22 34 16 28 14 L32 10 C42 14 42 24 38 30 C34 36 36 44 40 50 Z", fill: "#A9BCD9"),
            Layer("M33 30 C30 36 31 44 35 50", stroke: "#FFFFFF", lineWidth: 1.4, opacity: 0.8),
            Layer("M36 13 C36 16 32.9 18.5 29 18.5 C25.1 18.5 22 16 22 13 C22 10 25.1 7.5 29 7.5 C32.9 7.5 36 10 36 13 Z", fill: "#A9BCD9"),
            Layer("M24 10 C28 7 34 8 36 11 L46 4 L36 10 Z", fill: "#22385E"),
            Layer("M22 12 L6 16 L22 15 Z", fill: "#F28C38"),
            Layer("M28 11.8 C28 12.6 27.3 13.3 26.5 13.3 C25.7 13.3 25 12.6 25 11.8 C25 11 25.7 10.3 26.5 10.3 C27.3 10.3 28 11 28 11.8 Z", fill: "#1B2A4A"),
            Layer("M26.6 11.3 C26.6 11.6 26.4 11.8 26.1 11.8 C25.8 11.8 25.6 11.6 25.6 11.3 C25.6 11 25.8 10.8 26.1 10.8 C26.4 10.8 26.6 11 26.6 11.3 Z", fill: "#FFFFFF"),
            Layer("M30 93 L70 93", stroke: "#7F98C2", lineWidth: 1.6, opacity: 0.8),
            Layer("M38 97 L62 97", stroke: "#A9BCD9", lineWidth: 1.4, opacity: 0.7),
        ],
        "eye": [
            Layer("M6 50 C22 24 78 24 94 50 C78 76 22 76 6 50 Z", fill: "#FFFFFF"),
            Layer("M6 50 C22 24 78 24 94 50 C78 76 22 76 6 50 Z", stroke: "#22385E", lineWidth: 3),
            Layer("M69 50 C69 60.5 60.5 69 50 69 C39.5 69 31 60.5 31 50 C31 39.5 39.5 31 50 31 C60.5 31 69 39.5 69 50 Z", fill: "#3D7BD9"),
            Layer("M63 50 C63 57.2 57.2 63 50 63 C42.8 63 37 57.2 37 50 C37 42.8 42.8 37 50 37 C57.2 37 63 42.8 63 50 Z", fill: "#2A5FB0"),
            Layer("M58 50 C58 54.4 54.4 58 50 58 C45.6 58 42 54.4 42 50 C42 45.6 45.6 42 50 42 C54.4 42 58 45.6 58 50 Z", fill: "#1B2A4A"),
            Layer("M48.5 44 C48.5 46.5 46.5 48.5 44 48.5 C41.5 48.5 39.5 46.5 39.5 44 C39.5 41.5 41.5 39.5 44 39.5 C46.5 39.5 48.5 41.5 48.5 44 Z", fill: "#FFFFFF", opacity: 0.9),
            Layer("M30 31 L27 22", stroke: "#22385E", lineWidth: 2.4),
            Layer("M42 27 L39 18", stroke: "#22385E", lineWidth: 2.4),
            Layer("M58 27 L61 18", stroke: "#22385E", lineWidth: 2.4),
            Layer("M70 31 L73 22", stroke: "#22385E", lineWidth: 2.4),
        ],
        "lightbulb": [
            Layer("M50 10 C30 10 20 25 20 40 C20 52 28 58 34 66 L36 72 L64 72 L66 66 C72 58 80 52 80 40 C80 25 70 10 50 10 Z", fill: "#FFE27A"),
            Layer("M36 24 C30 28 28 34 29 41", stroke: "#FFFFFF", lineWidth: 3.5, opacity: 0.75),
            Layer("M44 70 L44 54 C44 48 50 48 50 54 C50 48 56 48 56 54 L56 70", stroke: "#E0A92E", lineWidth: 2.2),
            Layer("M37 72 L63 72 C64.1 72 65 72.9 65 74 L65 77 C65 78.1 64.1 79 63 79 L37 79 C35.9 79 35 78.1 35 77 L35 74 C35 72.9 35.9 72 37 72 Z", fill: "#8D99AE"),
            Layer("M38 79 L62 79 C63.1 79 64 79.9 64 81 L64 83 C64 84.1 63.1 85 62 85 L38 85 C36.9 85 36 84.1 36 83 L36 81 C36 79.9 36.9 79 38 79 Z", fill: "#C9D2E0"),
            Layer("M40 85 L60 85 C61.1 85 62 85.9 62 87 L62 89 C62 90.1 61.1 91 60 91 L40 91 C38.9 91 38 90.1 38 89 L38 87 C38 85.9 38.9 85 40 85 Z", fill: "#8D99AE"),
            Layer("M44 91 L56 91 L53 96 L47 96 Z", fill: "#22385E"),
        ],
        "tree": [
            Layer("M45 60 L55 60 L57 92 L43 92 Z", fill: "#B07A4E"),
            Layer("M50 72 L60 64", stroke: "#B07A4E", lineWidth: 3),
            Layer("M76 36 C76 50.4 64.4 62 50 62 C35.6 62 24 50.4 24 36 C24 21.6 35.6 10 50 10 C64.4 10 76 21.6 76 36 Z", fill: "#4FA36B"),
            Layer("M47 50 C47 59.4 39.4 67 30 67 C20.6 67 13 59.4 13 50 C13 40.6 20.6 33 30 33 C39.4 33 47 40.6 47 50 Z", fill: "#4FA36B"),
            Layer("M87 50 C87 59.4 79.4 67 70 67 C60.6 67 53 59.4 53 50 C53 40.6 60.6 33 70 33 C79.4 33 87 40.6 87 50 Z", fill: "#2E7D4F"),
            Layer("M73 30 C73 39.4 65.4 47 56 47 C46.6 47 39 39.4 39 30 C39 20.6 46.6 13 56 13 C65.4 13 73 20.6 73 30 Z", fill: "#2E7D4F", opacity: 0.55),
            Layer("M52 28 C52 34.6 46.6 40 40 40 C33.4 40 28 34.6 28 28 C28 21.4 33.4 16 40 16 C46.6 16 52 21.4 52 28 Z", fill: "#86C99A", opacity: 0.75),
            Layer("M76 93 C76 94.9 64.4 96.5 50 96.5 C35.6 96.5 24 94.9 24 93 C24 91.1 35.6 89.5 50 89.5 C64.4 89.5 76 91.1 76 93 Z", fill: "#86C99A", opacity: 0.6),
        ],
        "cloud": [
            Layer("M24 74 C12 74 6 66 6 58 C6 48 14 41 24 42 C26 30 36 22 49 22 C61 22 70 30 73 40 C85 39 94 47 94 57 C94 67 86 74 76 74 Z", fill: "#E6EEF8"),
            Layer("M24 70 C12 70 6 62 6 54 C6 44 14 37 24 38 C26 26 36 18 49 18 C61 18 70 26 73 36 C85 35 94 43 94 53 C94 63 86 70 76 70 Z", fill: "#FFFFFF"),
            Layer("M24 70 C12 70 6 62 6 54 C6 44 14 37 24 38 C26 26 36 18 49 18 C61 18 70 26 73 36 C85 35 94 43 94 53 C94 63 86 70 76 70 Z", stroke: "#7F98C2", lineWidth: 2.2),
            Layer("M50 36 C50 38.8 45.5 41 40 41 C34.5 41 30 38.8 30 36 C30 33.2 34.5 31 40 31 C45.5 31 50 33.2 50 36 Z", fill: "#F4F8FD"),
        ],
        "rain": [
            Layer("M24 62 C12 62 6 54 6 46 C6 36 14 29 24 30 C26 18 36 10 49 10 C61 10 70 18 73 28 C85 27 94 35 94 45 C94 55 86 62 76 62 Z", fill: "#D6E0EE"),
            Layer("M24 62 C12 62 6 54 6 46 C6 36 14 29 24 30 C26 18 36 10 49 10 C61 10 70 18 73 28 C85 27 94 35 94 45 C94 55 86 62 76 62 Z", stroke: "#5B78A8", lineWidth: 2.2),
            Layer("M29 68 L26 76", stroke: "#3D85E0", lineWidth: 3),
            Layer("M45 74 L42 82", stroke: "#3D85E0", lineWidth: 3),
            Layer("M61 68 L58 76", stroke: "#3D85E0", lineWidth: 3),
            Layer("M77 74 L74 82", stroke: "#3D85E0", lineWidth: 3),
            Layer("M37 84 L34 92", stroke: "#3D85E0", lineWidth: 3),
            Layer("M69 84 L66 92", stroke: "#3D85E0", lineWidth: 3),
        ],
        "drop": [
            Layer("M50 8 C58 24 78 42 78 62 C78 80 64 92 50 92 C36 92 22 80 22 62 C22 42 42 24 50 8 Z", fill: "#6FB0F5", fillBottom: "#2F6FCC"),
            Layer("M36 60 C36 70 42 78 50 80", stroke: "#FFFFFF", lineWidth: 4, opacity: 0.7),
            Layer("M39 52 C39 53.7 37.7 55 36 55 C34.3 55 33 53.7 33 52 C33 50.3 34.3 49 36 49 C37.7 49 39 50.3 39 52 Z", fill: "#FFFFFF", opacity: 0.8),
        ],
        "leaf": [
            Layer("M50 92 C50 80 50 70 52 60", stroke: "#2E7D4F", lineWidth: 3.2),
            Layer("M52 62 C30 60 16 44 18 16 C42 16 58 30 52 62 Z", fill: "#4FA36B"),
            Layer("M52 62 C58 40 74 30 90 32 C90 52 74 66 52 62 Z", fill: "#86C99A"),
            Layer("M50 58 C42 46 32 34 22 20", stroke: "#2E7D4F", lineWidth: 1.6, opacity: 0.7),
            Layer("M54 60 C64 50 74 42 86 35", stroke: "#4FA36B", lineWidth: 1.6, opacity: 0.8),
            Layer("M72 92 C72 94.2 62.2 96 50 96 C37.8 96 28 94.2 28 92 C28 89.8 37.8 88 50 88 C62.2 88 72 89.8 72 92 Z", fill: "#B07A4E", opacity: 0.35),
        ],
        "fire": [
            Layer("M50 6 C56 24 76 36 76 60 C76 80 64 94 50 94 C36 94 24 80 24 62 C24 50 30 42 36 36 C36 46 40 52 44 54 C42 36 46 20 50 6 Z", fill: "#F47230"),
            Layer("M50 40 C54 52 66 60 66 72 C66 84 58 92 50 92 C42 92 34 84 34 74 C34 66 40 60 42 56 C44 62 46 64 48 64 C46 56 48 48 50 40 Z", fill: "#FDB43C"),
            Layer("M50 66 C54 72 58 76 58 82 C58 88 54 92 50 92 C46 92 42 88 42 83 C42 77 48 72 50 66 Z", fill: "#FFE27A"),
        ],
        "moon": [
            Layer("M64 12 C44 14 28 30 28 52 C28 74 46 90 68 88 C76 87 82 84 86 80 C66 80 50 66 50 46 C50 32 56 20 64 12 Z", fill: "#F6D77A"),
            Layer("M48 58 C48 60.2 46.2 62 44 62 C41.8 62 40 60.2 40 58 C40 55.8 41.8 54 44 54 C46.2 54 48 55.8 48 58 Z", fill: "#E8C25A"),
            Layer("M57 74 C57 75.7 55.7 77 54 77 C52.3 77 51 75.7 51 74 C51 72.3 52.3 71 54 71 C55.7 71 57 72.3 57 74 Z", fill: "#E8C25A"),
            Layer("M80.2 22 C80.2 23.2 79.2 24.2 78 24.2 C76.8 24.2 75.8 23.2 75.8 22 C75.8 20.8 76.8 19.8 78 19.8 C79.2 19.8 80.2 20.8 80.2 22 Z", fill: "#FDCB57"),
            Layer("M87.6 40 C87.6 40.9 86.9 41.6 86 41.6 C85.1 41.6 84.4 40.9 84.4 40 C84.4 39.1 85.1 38.4 86 38.4 C86.9 38.4 87.6 39.1 87.6 40 Z", fill: "#FDCB57"),
            Layer("M71.4 36 C71.4 36.8 70.8 37.4 70 37.4 C69.2 37.4 68.6 36.8 68.6 36 C68.6 35.2 69.2 34.6 70 34.6 C70.8 34.6 71.4 35.2 71.4 36 Z", fill: "#FDCB57"),
        ],
        "laptop": [
            Layer("M21 18 L79 18 C81.8 18 84 20.2 84 23 L84 59 C84 61.8 81.8 64 79 64 L21 64 C18.2 64 16 61.8 16 59 L16 23 C16 20.2 18.2 18 21 18 Z", fill: "#22385E"),
            Layer("M22 22 L78 22 C79.1 22 80 22.9 80 24 L80 58 C80 59.1 79.1 60 78 60 L22 60 C20.9 60 20 59.1 20 58 L20 24 C20 22.9 20.9 22 22 22 Z", fill: "#E8F0FB"),
            Layer("M26 27 L52 27 C53.1 27 54 27.9 54 29 L54 29 C54 30.1 53.1 31 52 31 L26 31 C24.9 31 24 30.1 24 29 L24 29 C24 27.9 24.9 27 26 27 Z", fill: "#3380FF"),
            Layer("M25.5 35 L66.5 35 C67.3 35 68 35.7 68 36.5 L68 36.5 C68 37.3 67.3 38 66.5 38 L25.5 38 C24.7 38 24 37.3 24 36.5 L24 36.5 C24 35.7 24.7 35 25.5 35 Z", fill: "#A9BCD9"),
            Layer("M25.5 41 L60.5 41 C61.3 41 62 41.7 62 42.5 L62 42.5 C62 43.3 61.3 44 60.5 44 L25.5 44 C24.7 44 24 43.3 24 42.5 L24 42.5 C24 41.7 24.7 41 25.5 41 Z", fill: "#A9BCD9"),
            Layer("M25.5 47 L48.5 47 C49.3 47 50 47.7 50 48.5 L50 48.5 C50 49.3 49.3 50 48.5 50 L25.5 50 C24.7 50 24 49.3 24 48.5 L24 48.5 C24 47.7 24.7 47 25.5 47 Z", fill: "#A9BCD9"),
            Layer("M8 66 L92 66 L88 74 C87 76 85 77 83 77 L17 77 C15 77 13 76 12 74 Z", fill: "#C9D2E0"),
            Layer("M43.5 66 L56.5 66 C57.3 66 58 66.7 58 67.5 L58 67.5 C58 68.3 57.3 69 56.5 69 L43.5 69 C42.7 69 42 68.3 42 67.5 L42 67.5 C42 66.7 42.7 66 43.5 66 Z", fill: "#8D99AE"),
        ],
        "phone": [
            Layer("M37 6 L63 6 C68 6 72 10 72 15 L72 85 C72 90 68 94 63 94 L37 94 C32 94 28 90 28 85 L28 15 C28 10 32 6 37 6 Z", fill: "#22385E"),
            Layer("M37 12 L63 12 C65.8 12 68 14.2 68 17 L68 81 C68 83.8 65.8 86 63 86 L37 86 C34.2 86 32 83.8 32 81 L32 17 C32 14.2 34.2 12 37 12 Z", fill: "#E8F0FB"),
            Layer("M44.5 9 L55.5 9 C56.3 9 57 9.7 57 10.5 L57 10.5 C57 11.3 56.3 12 55.5 12 L44.5 12 C43.7 12 43 11.3 43 10.5 L43 10.5 C43 9.7 43.7 9 44.5 9 Z", fill: "#1B2A4A"),
            Layer("M40 20 L52 20 C54.2 20 56 21.8 56 24 L56 24 C56 26.2 54.2 28 52 28 L40 28 C37.8 28 36 26.2 36 24 L36 24 C36 21.8 37.8 20 40 20 Z", fill: "#3380FF"),
            Layer("M48 32 L60 32 C62.2 32 64 33.8 64 36 L64 36 C64 38.2 62.2 40 60 40 L48 40 C45.8 40 44 38.2 44 36 L44 36 C44 33.8 45.8 32 48 32 Z", fill: "#FFFFFF"),
            Layer("M48 32 L60 32 C62.2 32 64 33.8 64 36 L64 36 C64 38.2 62.2 40 60 40 L48 40 C45.8 40 44 38.2 44 36 L44 36 C44 33.8 45.8 32 48 32 Z", stroke: "#A9BCD9", lineWidth: 1),
            Layer("M40 44 L56 44 C58.2 44 60 45.8 60 48 L60 48 C60 50.2 58.2 52 56 52 L40 52 C37.8 52 36 50.2 36 48 L36 48 C36 45.8 37.8 44 40 44 Z", fill: "#3380FF"),
            Layer("M45 89 L55 89 C55.6 89 56 89.4 56 90 L56 90 C56 90.6 55.6 91 55 91 L45 91 C44.4 91 44 90.6 44 90 L44 90 C44 89.4 44.4 89 45 89 Z", fill: "#7F98C2"),
        ],
        "server": [
            Layer("M20 12 L80 12 C82.2 12 84 13.8 84 16 L84 32 C84 34.2 82.2 36 80 36 L20 36 C17.8 36 16 34.2 16 32 L16 16 C16 13.8 17.8 12 20 12 Z", fill: "#22385E"),
            Layer("M31 24 C31 25.7 29.7 27 28 27 C26.3 27 25 25.7 25 24 C25 22.3 26.3 21 28 21 C29.7 21 31 22.3 31 24 Z", fill: "#4FD18B"),
            Layer("M41 24 C41 25.7 39.7 27 38 27 C36.3 27 35 25.7 35 24 C35 22.3 36.3 21 38 21 C39.7 21 41 22.3 41 24 Z", fill: "#7F98C2"),
            Layer("M54 19 L54 29", stroke: "#7F98C2", lineWidth: 2),
            Layer("M60 19 L60 29", stroke: "#7F98C2", lineWidth: 2),
            Layer("M66 19 L66 29", stroke: "#7F98C2", lineWidth: 2),
            Layer("M72 19 L72 29", stroke: "#7F98C2", lineWidth: 2),
            Layer("M20 40 L80 40 C82.2 40 84 41.8 84 44 L84 60 C84 62.2 82.2 64 80 64 L20 64 C17.8 64 16 62.2 16 60 L16 44 C16 41.8 17.8 40 20 40 Z", fill: "#2C4470"),
            Layer("M31 52 C31 53.7 29.7 55 28 55 C26.3 55 25 53.7 25 52 C25 50.3 26.3 49 28 49 C29.7 49 31 50.3 31 52 Z", fill: "#4FD18B"),
            Layer("M41 52 C41 53.7 39.7 55 38 55 C36.3 55 35 53.7 35 52 C35 50.3 36.3 49 38 49 C39.7 49 41 50.3 41 52 Z", fill: "#FDCB57"),
            Layer("M54 47 L54 57", stroke: "#7F98C2", lineWidth: 2),
            Layer("M60 47 L60 57", stroke: "#7F98C2", lineWidth: 2),
            Layer("M66 47 L66 57", stroke: "#7F98C2", lineWidth: 2),
            Layer("M72 47 L72 57", stroke: "#7F98C2", lineWidth: 2),
            Layer("M20 68 L80 68 C82.2 68 84 69.8 84 72 L84 88 C84 90.2 82.2 92 80 92 L20 92 C17.8 92 16 90.2 16 88 L16 72 C16 69.8 17.8 68 20 68 Z", fill: "#22385E"),
            Layer("M31 80 C31 81.7 29.7 83 28 83 C26.3 83 25 81.7 25 80 C25 78.3 26.3 77 28 77 C29.7 77 31 78.3 31 80 Z", fill: "#4FD18B"),
            Layer("M41 80 C41 81.7 39.7 83 38 83 C36.3 83 35 81.7 35 80 C35 78.3 36.3 77 38 77 C39.7 77 41 78.3 41 80 Z", fill: "#7F98C2"),
            Layer("M54 75 L54 85", stroke: "#7F98C2", lineWidth: 2),
            Layer("M60 75 L60 85", stroke: "#7F98C2", lineWidth: 2),
            Layer("M66 75 L66 85", stroke: "#7F98C2", lineWidth: 2),
            Layer("M72 75 L72 85", stroke: "#7F98C2", lineWidth: 2),
        ],
        "database": [
            Layer("M18 70 L18 84 C18 92 82 92 82 84 L82 70 Z", fill: "#22385E"),
            Layer("M82 70 C82 75 67.7 79 50 79 C32.3 79 18 75 18 70 C18 65 32.3 61 50 61 C67.7 61 82 65 82 70 Z", fill: "#5B78A8"),
            Layer("M18 50 L18 64 C18 72 82 72 82 64 L82 50 Z", fill: "#2C4470"),
            Layer("M82 50 C82 55 67.7 59 50 59 C32.3 59 18 55 18 50 C18 45 32.3 41 50 41 C67.7 41 82 45 82 50 Z", fill: "#5B78A8"),
            Layer("M18 30 L18 44 C18 52 82 52 82 44 L82 30 Z", fill: "#22385E"),
            Layer("M82 30 C82 35 67.7 39 50 39 C32.3 39 18 35 18 30 C18 25 32.3 21 50 21 C67.7 21 82 25 82 30 Z", fill: "#5B78A8"),
            Layer("M82 30 C82 35 67.7 39 50 39 C32.3 39 18 35 18 30 C18 25 32.3 21 50 21 C67.7 21 82 25 82 30 Z", fill: "#7F98C2"),
            Layer("M72 30 C72 32.8 62.2 35 50 35 C37.8 35 28 32.8 28 30 C28 27.2 37.8 25 50 25 C62.2 25 72 27.2 72 30 Z", fill: "#A9BCD9", opacity: 0.6),
            Layer("M30.4 60 C30.4 61.3 29.3 62.4 28 62.4 C26.7 62.4 25.6 61.3 25.6 60 C25.6 58.7 26.7 57.6 28 57.6 C29.3 57.6 30.4 58.7 30.4 60 Z", fill: "#4FD18B"),
            Layer("M30.4 80 C30.4 81.3 29.3 82.4 28 82.4 C26.7 82.4 25.6 81.3 25.6 80 C25.6 78.7 26.7 77.6 28 77.6 C29.3 77.6 30.4 78.7 30.4 80 Z", fill: "#4FD18B"),
        ],
        "globe": [
            Layer("M90 50 C90 72.1 72.1 90 50 90 C27.9 90 10 72.1 10 50 C10 27.9 27.9 10 50 10 C72.1 10 90 27.9 90 50 Z", fill: "#4A90E8"),
            Layer("M30 22 C38 18 46 22 44 30 C42 36 34 34 32 42 C30 48 22 50 16 46 C16 36 22 26 30 22 Z", fill: "#4FA36B"),
            Layer("M56 34 C64 30 74 34 78 42 C84 54 80 66 72 70 C66 72 64 64 60 60 C54 54 50 44 56 34 Z", fill: "#4FA36B"),
            Layer("M36 64 C42 62 48 68 46 76 C44 84 36 86 32 80 C28 74 30 66 36 64 Z", fill: "#4FA36B"),
            Layer("M46 30 C46 33.3 41.5 36 36 36 C30.5 36 26 33.3 26 30 C26 26.7 30.5 24 36 24 C41.5 24 46 26.7 46 30 Z", fill: "#FFFFFF", opacity: 0.25),
            Layer("M90 50 C90 72.1 72.1 90 50 90 C27.9 90 10 72.1 10 50 C10 27.9 27.9 10 50 10 C72.1 10 90 27.9 90 50 Z", stroke: "#22385E", lineWidth: 2.4),
        ],
        "person": [
            Layer("M18 92 C18 70 32 60 50 60 C68 60 82 70 82 92 Z", fill: "#3380FF"),
            Layer("M42 60 L58 60 L50 72 Z", fill: "#FFFFFF", opacity: 0.9),
            Layer("M67 36 C67 45.4 59.4 53 50 53 C40.6 53 33 45.4 33 36 C33 26.6 40.6 19 50 19 C59.4 19 67 26.6 67 36 Z", fill: "#F2C9A0"),
            Layer("M33 34 C33 20 42 16 50 16 C60 16 68 22 67 34 C62 28 56 26 50 26 C44 26 38 28 33 34 Z", fill: "#22385E"),
            Layer("M45.8 38 C45.8 39 45 39.8 44 39.8 C43 39.8 42.2 39 42.2 38 C42.2 37 43 36.2 44 36.2 C45 36.2 45.8 37 45.8 38 Z", fill: "#1B2A4A"),
            Layer("M57.8 38 C57.8 39 57 39.8 56 39.8 C55 39.8 54.2 39 54.2 38 C54.2 37 55 36.2 56 36.2 C57 36.2 57.8 37 57.8 38 Z", fill: "#1B2A4A"),
            Layer("M45 45 C48 47 52 47 55 45", stroke: "#1B2A4A", lineWidth: 1.6),
        ],
        "house": [
            Layer("M18 50 L50 22 L82 50 L82 88 L18 88 Z", fill: "#F4F7FB"),
            Layer("M10 52 L50 16 L90 52 L84 56 L50 26 L16 56 Z", fill: "#E5484D"),
            Layer("M65 20 L72 20 C72.6 20 73 20.4 73 21 L73 37 C73 37.6 72.6 38 72 38 L65 38 C64.4 38 64 37.6 64 37 L64 21 C64 20.4 64.4 20 65 20 Z", fill: "#C23A3F"),
            Layer("M45 62 L56 62 C57.1 62 58 62.9 58 64 L58 86 C58 87.1 57.1 88 56 88 L45 88 C43.9 88 43 87.1 43 86 L43 64 C43 62.9 43.9 62 45 62 Z", fill: "#22385E"),
            Layer("M27 58 L37 58 C38.1 58 39 58.9 39 60 L39 69 C39 70.1 38.1 71 37 71 L27 71 C25.9 71 25 70.1 25 69 L25 60 C25 58.9 25.9 58 27 58 Z", fill: "#9EC5F2"),
            Layer("M64 58 L74 58 C75.1 58 76 58.9 76 60 L76 69 C76 70.1 75.1 71 74 71 L64 71 C62.9 71 62 70.1 62 69 L62 60 C62 58.9 62.9 58 64 58 Z", fill: "#9EC5F2"),
            Layer("M32 58 L32 71", stroke: "#FFFFFF", lineWidth: 1.5),
            Layer("M69 58 L69 71", stroke: "#FFFFFF", lineWidth: 1.5),
            Layer("M18 50 L50 22 L82 50 L82 88 L18 88 Z", stroke: "#22385E", lineWidth: 2),
            Layer("M90 90 C90 91.7 72.1 93 50 93 C27.9 93 10 91.7 10 90 C10 88.3 27.9 87 50 87 C72.1 87 90 88.3 90 90 Z", fill: "#86C99A", opacity: 0.6),
        ],
        "lock": [
            Layer("M32 46 L32 32 C32 20 40 12 50 12 C60 12 68 20 68 32 L68 46", stroke: "#8D99AE", lineWidth: 8),
            Layer("M28 44 L72 44 C76.4 44 80 47.6 80 52 L80 82 C80 86.4 76.4 90 72 90 L28 90 C23.6 90 20 86.4 20 82 L20 52 C20 47.6 23.6 44 28 44 Z", fill: "#F6B93B"),
            Layer("M20 44 L80 44 C80 44 80 44 80 44 L80 54 C80 54 80 54 80 54 L20 54 C20 54 20 54 20 54 L20 44 C20 44 20 44 20 44 Z", fill: "#F9CE6B", opacity: 0.8),
            Layer("M56 64 C56 67.3 53.3 70 50 70 C46.7 70 44 67.3 44 64 C44 60.7 46.7 58 50 58 C53.3 58 56 60.7 56 64 Z", fill: "#22385E"),
            Layer("M47 66 L53 66 L55 80 L45 80 Z", fill: "#22385E"),
        ],
        "key": [
            Layer("M50 50 C50 61 41 70 30 70 C19 70 10 61 10 50 C10 39 19 30 30 30 C41 30 50 39 50 50 Z", fill: "#F6B93B"),
            Layer("M38 50 C38 54.4 34.4 58 30 58 C25.6 58 22 54.4 22 50 C22 45.6 25.6 42 30 42 C34.4 42 38 45.6 38 50 Z", fill: "#FFFFFF"),
            Layer("M49 45 L87 45 C88.7 45 90 46.3 90 48 L90 52 C90 53.7 88.7 55 87 55 L49 55 C47.3 55 46 53.7 46 52 L46 48 C46 46.3 47.3 45 49 45 Z", fill: "#F6B93B"),
            Layer("M71.5 55 L75.5 55 C76.3 55 77 55.7 77 56.5 L77 65.5 C77 66.3 76.3 67 75.5 67 L71.5 67 C70.7 67 70 66.3 70 65.5 L70 56.5 C70 55.7 70.7 55 71.5 55 Z", fill: "#F6B93B"),
            Layer("M82.5 55 L86.5 55 C87.3 55 88 55.7 88 56.5 L88 62.5 C88 63.3 87.3 64 86.5 64 L82.5 64 C81.7 64 81 63.3 81 62.5 L81 56.5 C81 55.7 81.7 55 82.5 55 Z", fill: "#F6B93B"),
            Layer("M18 40 C20 36 24 33 28 32", stroke: "#FFE08A", lineWidth: 2.4, opacity: 0.9),
        ],
        "mail": [
            Layer("M16 24 L84 24 C87.3 24 90 26.7 90 30 L90 72 C90 75.3 87.3 78 84 78 L16 78 C12.7 78 10 75.3 10 72 L10 30 C10 26.7 12.7 24 16 24 Z", fill: "#FFFFFF", castsShadow: true),
            Layer("M10 30 L50 56 L90 30 L90 72 L10 72 Z", fill: "#EEF3FA"),
            Layer("M12 28 L50 54 L88 28", stroke: "#3380FF", lineWidth: 3),
            Layer("M16 24 L84 24 C87.3 24 90 26.7 90 30 L90 72 C90 75.3 87.3 78 84 78 L16 78 C12.7 78 10 75.3 10 72 L10 30 C10 26.7 12.7 24 16 24 Z", stroke: "#22385E", lineWidth: 2.2),
            Layer("M71.5 30 L80.5 30 C81.3 30 82 30.7 82 31.5 L82 38.5 C82 39.3 81.3 40 80.5 40 L71.5 40 C70.7 40 70 39.3 70 38.5 L70 31.5 C70 30.7 70.7 30 71.5 30 Z", fill: "#E5484D", opacity: 0.9),
        ],
        "heart": [
            Layer("M50 86 C30 72 12 58 12 38 C12 24 22 16 33 16 C41 16 47 20 50 27 C53 20 59 16 67 16 C78 16 88 24 88 38 C88 58 70 72 50 86 Z", fill: "#E5484D"),
            Layer("M24 36 C24 28 29 24 35 24", stroke: "#FFFFFF", lineWidth: 4, opacity: 0.6),
        ],
        "battery": [
            Layer("M19 28 L75 28 C78.9 28 82 31.1 82 35 L82 65 C82 68.9 78.9 72 75 72 L19 72 C15.1 72 12 68.9 12 65 L12 35 C12 31.1 15.1 28 19 28 Z", fill: "#22385E"),
            Layer("M84 40 L88 40 C89.1 40 90 40.9 90 42 L90 58 C90 59.1 89.1 60 88 60 L84 60 C82.9 60 82 59.1 82 58 L82 42 C82 40.9 82.9 40 84 40 Z", fill: "#22385E"),
            Layer("M21 34 L73 34 C74.7 34 76 35.3 76 37 L76 63 C76 64.7 74.7 66 73 66 L21 66 C19.3 66 18 64.7 18 63 L18 37 C18 35.3 19.3 34 21 34 Z", fill: "#EEF3FA"),
            Layer("M23 37 L35 37 C36.1 37 37 37.9 37 39 L37 61 C37 62.1 36.1 63 35 63 L23 63 C21.9 63 21 62.1 21 61 L21 39 C21 37.9 21.9 37 23 37 Z", fill: "#4FD18B"),
            Layer("M41 37 L53 37 C54.1 37 55 37.9 55 39 L55 61 C55 62.1 54.1 63 53 63 L41 63 C39.9 63 39 62.1 39 61 L39 39 C39 37.9 39.9 37 41 37 Z", fill: "#4FD18B"),
            Layer("M59 37 L71 37 C72.1 37 73 37.9 73 39 L73 61 C73 62.1 72.1 63 71 63 L59 63 C57.9 63 57 62.1 57 61 L57 39 C57 37.9 57.9 37 59 37 Z", fill: "#4FD18B"),
        ],
        "book": [
            Layer("M50 26 C40 18 24 18 10 22 L10 82 C24 78 40 78 50 86 Z", fill: "#3380FF"),
            Layer("M50 26 C60 18 76 18 90 22 L90 82 C76 78 60 78 50 86 Z", fill: "#2A66CC"),
            Layer("M50 28 C42 22 28 22 16 25 L16 77 C28 74 42 75 50 81 Z", fill: "#FFFFFF"),
            Layer("M50 28 C58 22 72 22 84 25 L84 77 C72 74 58 75 50 81 Z", fill: "#F4F7FB"),
            Layer("M22 36 C30 34 38 35 44 38", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M22 46 C30 44 38 45 44 48", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M22 56 C30 54 38 55 44 58", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M22 66 C30 64 38 65 44 68", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M56 38 C62 35 70 34 78 36", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M56 48 C62 45 70 44 78 46", stroke: "#A9BCD9", lineWidth: 1.6),
            Layer("M56 58 C62 55 70 54 78 56", stroke: "#A9BCD9", lineWidth: 1.6),
        ],
        "clock": [
            Layer("M88 52 C88 73 71 90 50 90 C29 90 12 73 12 52 C12 31 29 14 50 14 C71 14 88 31 88 52 Z", fill: "#FFFFFF"),
            Layer("M88 52 C88 73 71 90 50 90 C29 90 12 73 12 52 C12 31 29 14 50 14 C71 14 88 31 88 52 Z", stroke: "#22385E", lineWidth: 5),
            Layer("M50 25 L50 19", stroke: "#22385E", lineWidth: 3),
            Layer("M65 26 L66.5 23.4", stroke: "#22385E", lineWidth: 2),
            Layer("M76 37 L78.6 35.5", stroke: "#22385E", lineWidth: 2),
            Layer("M77 52 L83 52", stroke: "#22385E", lineWidth: 3),
            Layer("M76 67 L78.6 68.5", stroke: "#22385E", lineWidth: 2),
            Layer("M65 78 L66.5 80.6", stroke: "#22385E", lineWidth: 2),
            Layer("M50 79 L50 85", stroke: "#22385E", lineWidth: 3),
            Layer("M35 78 L33.5 80.6", stroke: "#22385E", lineWidth: 2),
            Layer("M24 67 L21.4 68.5", stroke: "#22385E", lineWidth: 2),
            Layer("M23 52 L17 52", stroke: "#22385E", lineWidth: 3),
            Layer("M24 37 L21.4 35.5", stroke: "#22385E", lineWidth: 2),
            Layer("M35 26 L33.5 23.4", stroke: "#22385E", lineWidth: 2),
            Layer("M50 52 L50 30", stroke: "#22385E", lineWidth: 3.5),
            Layer("M50 52 L64 60", stroke: "#3380FF", lineWidth: 3.5),
            Layer("M53.5 52 C53.5 53.9 51.9 55.5 50 55.5 C48.1 55.5 46.5 53.9 46.5 52 C46.5 50.1 48.1 48.5 50 48.5 C51.9 48.5 53.5 50.1 53.5 52 Z", fill: "#22385E"),
            Layer("M28 10 L18 18", stroke: "#22385E", lineWidth: 4),
            Layer("M72 10 L82 18", stroke: "#22385E", lineWidth: 4),
        ],
        "car": [
            Layer("M10 66 L10 54 C10 50 13 48 17 47 L28 46 L38 32 C40 30 42 29 45 29 L66 29 C70 29 72 30 74 33 L82 46 C88 47 92 50 92 56 L92 66 Z", fill: "#3380FF"),
            Layer("M34 46 L42 35 C43 34 44 33 46 33 L54 33 L54 46 Z", fill: "#CFE3FA"),
            Layer("M58 46 L58 33 L66 33 C68 33 69 34 70 35 L77 46 Z", fill: "#CFE3FA"),
            Layer("M12 56 L16 56 C17.1 56 18 56.9 18 58 L18 59 C18 60.1 17.1 61 16 61 L12 61 C10.9 61 10 60.1 10 59 L10 58 C10 56.9 10.9 56 12 56 Z", fill: "#FFE27A"),
            Layer("M87 55 L90 55 C91.1 55 92 55.9 92 57 L92 58 C92 59.1 91.1 60 90 60 L87 60 C85.9 60 85 59.1 85 58 L85 57 C85 55.9 85.9 55 87 55 Z", fill: "#E5484D"),
            Layer("M38 68 C38 73.5 33.5 78 28 78 C22.5 78 18 73.5 18 68 C18 62.5 22.5 58 28 58 C33.5 58 38 62.5 38 68 Z", fill: "#1B2A4A"),
            Layer("M32 68 C32 70.2 30.2 72 28 72 C25.8 72 24 70.2 24 68 C24 65.8 25.8 64 28 64 C30.2 64 32 65.8 32 68 Z", fill: "#C9D2E0"),
            Layer("M84 68 C84 73.5 79.5 78 74 78 C68.5 78 64 73.5 64 68 C64 62.5 68.5 58 74 58 C79.5 58 84 62.5 84 68 Z", fill: "#1B2A4A"),
            Layer("M78 68 C78 70.2 76.2 72 74 72 C71.8 72 70 70.2 70 68 C70 65.8 71.8 64 74 64 C76.2 64 78 65.8 78 68 Z", fill: "#C9D2E0"),
            Layer("M91 82 C91 83.7 73.1 85 51 85 C28.9 85 11 83.7 11 82 C11 80.3 28.9 79 51 79 C73.1 79 91 80.3 91 82 Z", fill: "#D6E0EE", opacity: 0.8),
        ],
        "monitor": [
            Layer("M15 14 L85 14 C87.8 14 90 16.2 90 19 L90 63 C90 65.8 87.8 68 85 68 L15 68 C12.2 68 10 65.8 10 63 L10 19 C10 16.2 12.2 14 15 14 Z", fill: "#22385E"),
            Layer("M16 18 L84 18 C85.1 18 86 18.9 86 20 L86 60 C86 61.1 85.1 62 84 62 L16 62 C14.9 62 14 61.1 14 60 L14 20 C14 18.9 14.9 18 16 18 Z", fill: "#A9C8EE", fillBottom: "#E8F0FB"),
            Layer("M14 62 L34 40 L46 52 L60 36 L86 62 Z", fill: "#7F98C2"),
            Layer("M75 28 C75 30.8 72.8 33 70 33 C67.2 33 65 30.8 65 28 C65 25.2 67.2 23 70 23 C72.8 23 75 25.2 75 28 Z", fill: "#FDCB57"),
            Layer("M42 68 L58 68 L62 82 L38 82 Z", fill: "#8D99AE"),
            Layer("M32.5 82 L67.5 82 C68.9 82 70 83.1 70 84.5 L70 84.5 C70 85.9 68.9 87 67.5 87 L32.5 87 C31.1 87 30 85.9 30 84.5 L30 84.5 C30 83.1 31.1 82 32.5 82 Z", fill: "#C9D2E0"),
        ],
        "star": [
            Layer("M50 12 L60.6 39.4 L89.9 41 L67.1 59.6 L74.7 88 L50 72 L25.3 88 L32.9 59.6 L10.1 41 L39.4 39.4 Z", fill: "#FDCB57"),
            Layer("M50 12 L60.6 39.4 L89.9 41 L67.1 59.6 L74.7 88 L50 72 L25.3 88 L32.9 59.6 L10.1 41 L39.4 39.4 Z", stroke: "#E9A92F", lineWidth: 2),
            Layer("M47 46 C47 47.7 44.8 49 42 49 C39.2 49 37 47.7 37 46 C37 44.3 39.2 43 42 43 C44.8 43 47 44.3 47 46 Z", fill: "#FFFFFF", opacity: 0.6),
        ],
        "bolt": [
            Layer("M56 6 L22 56 L46 56 L40 94 L78 40 L54 40 Z", fill: "#FDCB57"),
            Layer("M56 6 L22 56 L46 56 L40 94 L78 40 L54 40 Z", stroke: "#E9A92F", lineWidth: 2.2),
        ],    ]
}
