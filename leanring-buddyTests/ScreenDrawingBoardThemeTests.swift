//
//  ScreenDrawingBoardThemeTests.swift
//  leanring-buddyTests
//
//  Checks the looks of whiteboard explainers: storybook watercolor is the
//  default, ink names use the board's palette, the dark look's lines are
//  crisp shapes, pictures get a stable color bloom in storybook, and notes
//  become captions in a strip under the drawing.
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import leanring_buddy

@MainActor
struct ScreenDrawingBoardThemeTests {

    // MARK: - Theme

    @Test func storybookIsTheDefaultLook() {
        let savedValue = UserDefaults.standard.string(forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        defer { UserDefaults.standard.set(savedValue, forKey: ScreenDrawingBoardStyle.userDefaultsKey) }

        UserDefaults.standard.removeObject(forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardStyle.current == .storybook)
        UserDefaults.standard.set("light", forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardStyle.current == .light)
        UserDefaults.standard.set("dark", forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardStyle.current == .dark)
        UserDefaults.standard.set("something else", forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardStyle.current == .storybook)
    }

    @Test func storybookIsSoftWatercolorAndDarkIsCrisp() {
        #expect(ScreenDrawingBoardTheme.storybook.usesCrispLines == false)
        #expect(ScreenDrawingBoardTheme.storybook.paintsWatercolorWashUnderLines)
        #expect(ScreenDrawingBoardTheme.storybook.fontDesign == .rounded)
        #expect(ScreenDrawingBoardTheme.dark.usesCrispLines)
        #expect(ScreenDrawingBoardTheme.dark.paintsWatercolorWashUnderLines == false)
    }

    @Test func pictureBloomsAreStablePerNameAndOnlyInStorybook() {
        let sunBloom = ScreenDrawingBoardTheme.storybook.pictureBloomHex(forPictureNamed: "sun")
        #expect(sunBloom != nil)
        #expect(ScreenDrawingBoardTheme.storybook.pictureBloomHex(forPictureNamed: "Sun") == sunBloom)
        #expect(ScreenDrawingBoardTheme.storybook.pictureBloomHexes.contains(sunBloom ?? ""))
        #expect(ScreenDrawingBoardTheme.dark.pictureBloomHex(forPictureNamed: "sun") == nil)
        #expect(ScreenDrawingBoardTheme.light.pictureBloomHex(forPictureNamed: "sun") == nil)
    }

    @Test func captionsUseTheLooksFace() {
        let savedValue = UserDefaults.standard.string(forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        defer { UserDefaults.standard.set(savedValue, forKey: ScreenDrawingBoardStyle.userDefaultsKey) }
        UserDefaults.standard.removeObject(forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardTheme.captionFontName == "rounded")
        UserDefaults.standard.set("dark", forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        #expect(ScreenDrawingBoardTheme.captionFontName == "serif")
    }

    @Test func everyInkHasAColorInEveryLook() {
        for inkColor in ScreenDrawingInkColor.allCases {
            #expect(ScreenDrawingBoardTheme.storybook.inkHexByInkColor[inkColor] != nil)
            #expect(ScreenDrawingBoardTheme.dark.inkHexByInkColor[inkColor] != nil)
            #expect(ScreenDrawingBoardTheme.light.inkHexByInkColor[inkColor] != nil)
        }
        #expect(ScreenDrawingBoardTheme.dark.inkHex(for: .blue) == "#58C4DD")
    }

    @Test func boardMarksUseTheBoardPaletteAndNavyBecomesTheTextColor() {
        let savedValue = UserDefaults.standard.string(forKey: ScreenDrawingBoardStyle.userDefaultsKey)
        defer { UserDefaults.standard.set(savedValue, forKey: ScreenDrawingBoardStyle.userDefaultsKey) }
        UserDefaults.standard.set("dark", forKey: ScreenDrawingBoardStyle.userDefaultsKey)

        let boardArea = CGRect(x: 0, y: 0, width: 600, height: 360)
        var boardMark = ScreenDrawingMark(
            id: 1,
            shape: .pointRing(center: .zero),
            drawStartDate: Date(),
            revealDurationInSeconds: 1,
            wobbleSeed: 1
        )
        boardMark.boardContentRect = boardArea
        #expect(ScreenDrawingMarksView.penColor(for: boardMark) == Color(hex: "#58C4DD"))

        boardMark.customInkColor = .navy
        #expect(ScreenDrawingMarksView.penColor(for: boardMark) == Color(hex: ScreenDrawingBoardTheme.dark.primaryTextHex))

        // On the real screen nothing changes.
        var screenMark = boardMark
        screenMark.boardContentRect = nil
        screenMark.customInkColor = nil
        #expect(ScreenDrawingMarksView.penColor(for: screenMark) == ScreenDrawingMarksView.swiftUIColor(for: ScreenDrawingInkColor.blue))
    }

    // MARK: - Crisp Lines

    @Test func boardRingsAreRoundedRectanglesAroundTheThing() {
        let thingRect = CGRect(x: 100, y: 100, width: 80, height: 60)
        let ringPath = ScreenDrawingMarkPathBuilder.crispBoardStrokePath(for: .ring(rect: thingRect, label: nil))
        #expect(ringPath?.boundingRect == thingRect.insetBy(dx: -6, dy: -6))
    }

    @Test func boardUnderlinesAreStraight() {
        let underlinePath = ScreenDrawingMarkPathBuilder.crispBoardStrokePath(for: .underline(start: CGPoint(x: 10, y: 50), width: 120))
        let bounds = underlinePath?.boundingRect ?? .null
        #expect(bounds.height == 0)
        #expect(bounds.width == 120)
    }

    @Test func boardLinksEndInAnArrowHead() {
        let routePoints = [CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100)]
        let plainLink = ScreenDrawingMarkPathBuilder.softLinkPath(through: routePoints)
        let linkWithHead = ScreenDrawingMarkPathBuilder.crispBoardStrokePath(for: .link(points: routePoints, label: nil))
        // The head sticks out on both sides of the line's end.
        #expect((linkWithHead?.boundingRect.maxY ?? 0) > plainLink.boundingRect.maxY)
    }

    @Test func boxOutlinesKeepTheirUsualPath() {
        let boxShape = ScreenDrawingMarkShape.node(rect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "dns")
        #expect(ScreenDrawingMarkPathBuilder.crispBoardStrokePath(for: boxShape) == nil)
    }

    // MARK: - Caption Strip

    @Test func theCardHasACaptionStripUnderTheDrawing() {
        let layout = ScreenDrawingBoard.layout(
            cardTopLeftInDisplayPoints: CGPoint(x: 100, y: 100),
            pointsPerUnit: 1,
            displayFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440)
        )
        let captionStrip = layout.captionStripFrame
        #expect(layout.cardFrame.contains(captionStrip))
        #expect(captionStrip.maxY == layout.drawingAreaFrame.minY)
        #expect(captionStrip.height >= ScreenDrawingBoard.captionStripHeightInPoints)
        #expect(captionStrip.width == layout.drawingAreaFrame.width)
    }

    @Test func captionsAreCenteredInTheStrip() {
        let captionStrip = CGRect(x: 0, y: 0, width: 600, height: 50)
        let topCenter = ScreenDrawingBoardCaptionStrip.captionTopCenter(captionStripFrame: captionStrip, captionHeightInPoints: 20)
        #expect(topCenter == CGPoint(x: 300, y: 35))
    }

    @Test func captionsStayOnOneShortLine() {
        let longNote = "one two three four five six seven eight nine ten eleven"
        let caption = ScreenDrawingStoryboardText.limitedToWordCount(longNote, maximumWordCount: ScreenDrawingBoardCaptionStrip.maximumWordCount)
        #expect(caption.split(separator: " ").count <= ScreenDrawingBoardCaptionStrip.maximumWordCount)
    }
}
