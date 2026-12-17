//
//  ScreenDrawingFreeShapeTests.swift
//  leanring-buddyTests
//
//  Checks free drawing: any shape, any color, fills, dashes, SVG paths
//  and words in any font, as the model writes them.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct ScreenDrawingFreeShapeTests {

    /// The parsed free shape, or nil when the line read as something else.
    private func parsedFreeShape(_ line: String) -> (kindName: String, elements: [ScreenDrawingPathElement], style: ScreenDrawingShapeStyle, label: String?, options: ScreenDrawingMarkOptions)? {
        guard case .command(let command, let options) = ScreenDrawingLineParser.parse(line),
              case .freeShape(let kindName, let elements, let style, let label) = command else { return nil }
        return (kindName, elements, style, label, options)
    }

    // MARK: - Colors

    @Test func readsHexCodesNamesAndRGB() {
        #expect(ScreenDrawingRGBColor.parse("#FF8800") == ScreenDrawingRGBColor(red: 1, green: 136.0 / 255, blue: 0))
        #expect(ScreenDrawingRGBColor.parse("#f80") == ScreenDrawingRGBColor(red: 1, green: 136.0 / 255, blue: 0))
        #expect(ScreenDrawingRGBColor.parse("0FA3A3") != nil)
        #expect(ScreenDrawingRGBColor.parse("teal") != nil)
        #expect(ScreenDrawingRGBColor.parse("Sky Blue") != nil)
        #expect(ScreenDrawingRGBColor.parse("rgba(255, 0, 0, 0.5)")?.alpha == 0.5)
        #expect(ScreenDrawingRGBColor.parse("not a color") == nil)
        #expect(ScreenDrawingRGBColor.parse("#12345") == nil)
    }

    @Test func colorOptionKeepsTheSixInksAndTakesAnyOtherColor() {
        guard case .command(_, let inkOptions) = ScreenDrawingLineParser.parse(#"ring(1, 2, 30, 20, color: "red")"#),
              case .command(_, let customOptions) = ScreenDrawingLineParser.parse(#"ring(1, 2, 30, 20, color: "#0FA3A3")"#) else {
            Issue.record("rings didn't parse")
            return
        }
        #expect(inkOptions.inkColor == .red)
        #expect(inkOptions.customColor == nil)
        #expect(customOptions.inkColor == nil)
        #expect(customOptions.customColor == ScreenDrawingRGBColor.parse("#0FA3A3"))
    }

    @Test func recolorTakesAnyColor() {
        #expect(ScreenDrawingLineParser.parse(#"color("save", "#22C55E")"#)
            == .command(.recolorMark(markIdentifier: "save", inkColor: .blue, customColor: ScreenDrawingRGBColor.parse("#22C55E"))))
        #expect(ScreenDrawingLineParser.parse(#"color("save", "green")"#)
            == .command(.recolorMark(markIdentifier: "save", inkColor: .green)))
    }

    // MARK: - Shapes

    @Test func readsTriangleByCornersWithFillAndLabel() {
        let triangle = parsedFreeShape(#"triangle(100, 50, 160, 150, 40, 150, fill: "#FFD166", thickness: 5, "right angle")"#)
        #expect(triangle?.kindName == "triangle")
        #expect(triangle?.elements.first == .move(to: CGPoint(x: 100, y: 50)))
        #expect(triangle?.elements.last == .close)
        #expect(triangle?.style.fillColor == ScreenDrawingRGBColor.parse("#FFD166"))
        #expect(triangle?.style.lineWidth == 5)
        #expect(triangle?.label == "right angle")
    }

    @Test func circleWithThreeNumbersIsAShapeButWithFourIsStillARing() {
        #expect(parsedFreeShape("circle(200, 120, 40)")?.kindName == "circle")
        #expect(ScreenDrawingLineParser.parse(#"circle(10, 20, 80, 24, "Save")"#)
            == .command(.ring(x: 10, y: 20, width: 80, height: 24, label: "Save")))
    }

    @Test func circleBoundsMatchItsRadius() {
        guard let circle = parsedFreeShape("circle(200, 120, 40)"),
              let bounds = ScreenDrawingFreeShapeBuilder.bounds(of: circle.elements) else {
            Issue.record("circle didn't parse")
            return
        }
        #expect(abs(bounds.minX - 160) < 0.01)
        #expect(abs(bounds.maxX - 240) < 0.01)
        #expect(abs(bounds.minY - 80) < 0.01)
        #expect(abs(bounds.maxY - 160) < 0.01)
    }

    @Test func dotIsFilledSolid() {
        #expect(parsedFreeShape("dot(50, 50)")?.style.inkFillOpacity == 1)
    }

    @Test func readsPolygonsStarsAndRegularShapes() {
        let pentagon = parsedFreeShape(#"polygon(10, 10, 60, 0, 90, 40, 50, 80, 0, 50, dash: "dotted")"#)
        #expect(pentagon?.elements.count == 6)
        #expect(pentagon?.style.dashPattern == [0.5, 7])

        let star = parsedFreeShape("star(300, 200, 60, points: 6)")
        // 12 corners: a move, 11 lines, then close.
        #expect(star?.elements.count == 13)

        let hexagon = parsedFreeShape("hexagon(100, 100, 50)")
        #expect(hexagon?.elements.count == 7)
    }

    @Test func rotationTurnsTheShapeAroundItsMiddle() {
        guard let square = parsedFreeShape("rect(0, 0, 100, 100, rotate: 45)"),
              let bounds = ScreenDrawingFreeShapeBuilder.bounds(of: square.elements) else {
            Issue.record("rect didn't parse")
            return
        }
        // A square turned 45° is wider than it was (its diagonal).
        #expect(bounds.width > 140)
        #expect(abs(bounds.midX - 50) < 0.01)
    }

    @Test func readsArcsWedgesCurvesAndBlobs() {
        #expect(parsedFreeShape("arc(100, 100, 50, 0, 90)")?.kindName == "arc")
        let wedge = parsedFreeShape("wedge(100, 100, 50, -90, 0)")
        #expect(wedge?.kindName == "wedge")
        #expect(wedge?.elements.first == .move(to: CGPoint(x: 100, y: 100)))
        #expect(parsedFreeShape("curve(0, 0, 50, 40, 100, 0)")?.kindName == "curve")
        #expect(parsedFreeShape("blob(0, 0, 50, 40, 100, 0, 60, -30)")?.elements.last == .close)
        #expect(parsedFreeShape("bezier(0, 0, 20, 40, 80, 40, 100, 0)")?.elements.count == 2)
    }

    @Test func plainLineStaysATraceButAStyledLineIsAFreeShape() {
        #expect(ScreenDrawingLineParser.parse("line(0, 0, 100, 100)")
            == .command(.trace(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], label: nil)))
        #expect(parsedFreeShape(#"line(0, 0, 100, 100, thickness: 8, dash: "dashed")"#)?.style.lineWidth == 8)
    }

    @Test func shapeWithoutOutlineOrFillStillShows() {
        #expect(parsedFreeShape(#"rect(0, 0, 50, 50, stroke: "none")"#)?.style.inkFillOpacity == 1)
    }

    @Test func strokeColorSetsTheLineColor() {
        #expect(parsedFreeShape(#"hexagon(100, 100, 50, stroke: "#123456")"#)?.options.customColor == ScreenDrawingRGBColor.parse("#123456"))
    }

    // MARK: - SVG Paths

    @Test func readsAbsoluteAndRelativeSVGPaths() {
        let absoluteElements = ScreenDrawingSVGPathParser.elements(fromPathData: "M10 10 L90 10 Q120 40 90 70 Z")
        #expect(absoluteElements == [
            .move(to: CGPoint(x: 10, y: 10)),
            .line(to: CGPoint(x: 90, y: 10)),
            .quadCurve(to: CGPoint(x: 90, y: 70), control: CGPoint(x: 120, y: 40)),
            .close,
        ])
        let relativeElements = ScreenDrawingSVGPathParser.elements(fromPathData: "m10 10 h80 v20 l-80 0z")
        #expect(relativeElements?[1] == .line(to: CGPoint(x: 90, y: 10)))
        #expect(relativeElements?[2] == .line(to: CGPoint(x: 90, y: 30)))
        #expect(relativeElements?[3] == .line(to: CGPoint(x: 10, y: 30)))
    }

    @Test func readsCompactNumbersAndArcs() {
        let compactElements = ScreenDrawingSVGPathParser.elements(fromPathData: "M0,0L10-5L.5.5")
        #expect(compactElements?[1] == .line(to: CGPoint(x: 10, y: -5)))
        #expect(compactElements?[2] == .line(to: CGPoint(x: 0.5, y: 0.5)))

        let arcElements = ScreenDrawingSVGPathParser.elements(fromPathData: "M0 50 A50 50 0 0 1 100 50")
        guard case .cubicCurve(let arcEnd, _, _)? = arcElements?.last else {
            Issue.record("arc wasn't turned into curves")
            return
        }
        #expect(arcEnd == CGPoint(x: 100, y: 50))
        // A half circle over the top reaches y = 0.
        let arcBounds = arcElements.flatMap { ScreenDrawingFreeShapeBuilder.bounds(of: $0) }
        #expect((arcBounds?.minY ?? 100) < 5)
    }

    @Test func refusesAnythingButPathData() {
        #expect(ScreenDrawingSVGPathParser.elements(fromPathData: "M0 0 <script>") == nil)
        #expect(ScreenDrawingSVGPathParser.elements(fromPathData: "") == nil)
        #expect(parsedFreeShape(#"svg("M10 10 L50 50 L10 50 Z", fill: "teal")"#)?.kindName == "shape")
    }

    // MARK: - Words

    @Test func readsTitlesAndStyledText() {
        guard case .command(.styledText(let x, let y, let text, let style), _) = ScreenDrawingLineParser.parse(
            #"text(40, 30, "Pythagoras", font: "serif", size: 32, italic: true, background: "#FFF3B0", align: "center")"#
        ) else {
            Issue.record("styled text didn't parse")
            return
        }
        #expect(x == 40 && y == 30 && text == "Pythagoras")
        #expect(style.fontName == "serif")
        #expect(style.size == 32)
        #expect(style.isItalic)
        #expect(style.backgroundColor == ScreenDrawingRGBColor.parse("#FFF3B0"))
        #expect(style.alignment == .center)

        guard case .command(.styledText(_, _, _, let titleStyle), _) = ScreenDrawingLineParser.parse(#"title(10, 10, "How light bends")"#) else {
            Issue.record("title didn't parse")
            return
        }
        #expect(titleStyle.isBold && titleStyle.isTitle)
    }

    @Test func plainTextStaysAHandwrittenLabel() {
        #expect(ScreenDrawingLineParser.parse(#"text(10, 20, "hi")"#) == .command(.label(x: 10, y: 20, text: "hi")))
    }

    @Test func fontNamesMapToFamilies() {
        #expect(ScreenDrawingFontFamily.named(nil) == .handwritten)
        #expect(ScreenDrawingFontFamily.named("serif") == .systemSerif)
        #expect(ScreenDrawingFontFamily.named("marker") == .installed(familyName: "Marker Felt"))
        #expect(ScreenDrawingFontFamily.named("Avenir Next") == .installed(familyName: "Avenir Next"))
    }

    @Test func textSizeFollowsTheScreenshotScaleWithinLimits() {
        var style = ScreenDrawingTextStyle()
        style.size = 20
        #expect(ScreenDrawingConductor.styledTextSizeInPoints(style: style, pointsPerUnit: 1.5) == 30)
        style.size = 1_000
        #expect(ScreenDrawingConductor.styledTextSizeInPoints(style: style, pointsPerUnit: 1) == ScreenDrawingTextStyle.sizeRangeInPoints.upperBound)
        style.size = nil
        style.isTitle = true
        #expect(ScreenDrawingConductor.styledTextSizeInPoints(style: style, pointsPerUnit: 1) == ScreenDrawingTextStyle.titleSizeInPoints)
    }

    // MARK: - Marks

    @Test func freeShapeMovesToViewCoordinatesAndDescribesItself() {
        let shape = ScreenDrawingMarkShape.freeShape(
            kindName: "triangle",
            elements: [.move(to: CGPoint(x: 10, y: 90)), .line(to: CGPoint(x: 50, y: 90)), .close],
            style: ScreenDrawingShapeStyle(),
            label: "slope"
        )
        let viewShape = shape.convertedToView(ofScreenFrame: CGRect(x: 0, y: 0, width: 100, height: 100))
        guard case .freeShape(_, let viewElements, _, _) = viewShape else {
            Issue.record("shape changed kind")
            return
        }
        #expect(viewElements.first == .move(to: CGPoint(x: 10, y: 10)))
        #expect(shape.descriptionForModel == "drew a triangle \"slope\"")
    }

    @Test func recolorSetsAnyColorOnACanvasMark() {
        let screenDrawingCanvas = ScreenDrawingCanvas()
        screenDrawingCanvas.addMark(
            shape: .check(center: .zero),
            drawStartDate: Date(),
            revealDurationInSeconds: 0.3,
            markIdentifier: "a"
        )
        let teal = ScreenDrawingRGBColor.parse("teal")
        #expect(screenDrawingCanvas.recolorMark(withIdentifier: "a", to: .blue, customColor: teal))
        #expect(screenDrawingCanvas.marks.first?.customInkColor == teal)
    }
}
