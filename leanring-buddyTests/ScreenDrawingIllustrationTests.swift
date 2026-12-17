//
//  ScreenDrawingIllustrationTests.swift
//  leanring-buddyTests
//
//  Checks the detailed whiteboard pictures: every picture's paths read,
//  the aperture opens with its f-number, and the aperture and photo
//  change themselves instead of fading.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct ScreenDrawingIllustrationTests {

    @Test func everyPictureLayerReadsAndStaysInItsBox() {
        for (illustrationName, layers) in ScreenDrawingIllustrations.layersByIllustrationName {
            #expect(!layers.isEmpty, "\(illustrationName) has no layers")
            for layer in layers {
                let parsedPath = ScreenDrawingIllustrationPathParser.path(fromPathData: layer.pathData)
                #expect(parsedPath != nil, "\(illustrationName): \(layer.pathData.prefix(30))")
                if let parsedPath {
                    let bounds = parsedPath.boundingBoxOfPath
                    #expect(bounds.minX >= -2 && bounds.minY >= -2 && bounds.maxX <= 102 && bounds.maxY <= 102, "\(illustrationName) leaves its box")
                }
                #expect(layer.fillHex != nil || layer.strokeHex != nil)
            }
        }
    }

    @Test func pathReaderTakesOnlyTheSmallSubset() {
        let square = ScreenDrawingIllustrationPathParser.path(fromPathData: "M0 0 L10 0 L10 10 L0 10 Z")
        #expect(square?.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 10, height: 10))
        // Numbers after a command repeat it.
        let repeated = ScreenDrawingIllustrationPathParser.path(fromPathData: "M0 0 L5,5 20,0")
        #expect(repeated?.boundingBoxOfPath.maxX == 20)
        #expect(ScreenDrawingIllustrationPathParser.path(fromPathData: "M0 0 A5 5 0 0 1 10 10") == nil)
        #expect(ScreenDrawingIllustrationPathParser.path(fromPathData: "L10 10") == nil)
        #expect(ScreenDrawingIllustrationPathParser.path(fromPathData: "M0 0 C1 2 3") == nil)
    }

    @Test func iconWordsFindTheirPictures() {
        #expect(ScreenDrawingIllustrations.illustrationName(forSymbolName: "sun.max.fill") == "sun")
        #expect(ScreenDrawingIllustrations.illustrationName(forSymbolName: "camera.aperture") == "aperture")
        #expect(ScreenDrawingBoardIcons.symbolName(forIconWord: "heron") == "bird.fill")
        #expect(ScreenDrawingIllustrations.illustrationName(forSymbolName: "atom") == nil)
        // Every mapped picture exists (the aperture is drawn from its geometry).
        for symbolName in ["sun.max.fill", "photo.fill", "camera.fill", "bird.fill", "lightbulb.fill", "server.rack", "globe.americas.fill"] {
            let illustrationName = ScreenDrawingIllustrations.illustrationName(forSymbolName: symbolName)
            #expect(illustrationName.flatMap { ScreenDrawingIllustrations.layersByIllustrationName[$0] } != nil, "\(symbolName)")
        }
    }

    @Test func apertureOpensWithItsFNumber() {
        #expect(ScreenDrawingIllustrations.fNumber(inNodeText: "f/11") == 11)
        #expect(ScreenDrawingIllustrations.fNumber(inNodeText: "F/2.8") == 2.8)
        #expect(ScreenDrawingIllustrations.fNumber(inNodeText: "lens at f2") == 2)
        #expect(ScreenDrawingIllustrations.fNumber(inNodeText: "two of 2 lenses") == nil)
        #expect(abs(ScreenDrawingIllustrations.apertureOpenness(forNodeText: "f/11", look: .normal) - 0.1) < 0.0001)
        #expect(abs(ScreenDrawingIllustrations.apertureOpenness(forNodeText: "f/2", look: .normal) - 0.55) < 0.0001)
        #expect(ScreenDrawingIllustrations.apertureOpenness(forNodeText: "f/1", look: .normal) == 0.62)
        #expect(ScreenDrawingIllustrations.apertureOpenness(forNodeText: "lens", look: .dim) == 0.1)
        #expect(ScreenDrawingIllustrations.apertureOpenness(forNodeText: "lens", look: .normal) == 0.4)
    }

    @Test func apertureBladesReachTheRim() {
        let geometry = ScreenDrawingApertureGeometry(openness: 0.3)
        #expect(geometry.openingCorners.count == 7)
        #expect(geometry.bladeEdges.count == 7)
        #expect(geometry.lighterBladeOutlines.count == 3)
        let center = ScreenDrawingApertureGeometry.center
        for bladeEdge in geometry.bladeEdges {
            let rimDistance = hypot(bladeEdge.end.x - center.x, bladeEdge.end.y - center.y)
            #expect(abs(rimDistance - ScreenDrawingApertureGeometry.rimRadius) < 0.01)
        }
        for corner in geometry.openingCorners {
            #expect(abs(hypot(corner.x - center.x, corner.y - center.y) - 44 * 0.3) < 0.01)
        }
    }

    @Test func apertureChangesItselfWithItsName() throws {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        let closedLens = ScreenDrawingMarkShape.node(rect: rect, text: "f/11", style: .box, iconSymbolName: "camera.aperture", look: .normal)
        let openLens = ScreenDrawingMarkShape.node(rect: rect, text: "f/2", style: .box, iconSymbolName: "camera.aperture", look: .normal)
        let earlyMorph = try #require(ScreenDrawingPictureMorph(from: closedLens, to: openLens, changeProgress: 0.2))
        #expect(earlyMorph.isNameChanging)
        #expect(abs(earlyMorph.oldNameOpacity - 0.5) < 0.0001)
        #expect(earlyMorph.newNameProgress == 0)
        #expect(abs(earlyMorph.stateBeforeChange.apertureOpenness - 0.1) < 0.0001)
        let laterMorph = try #require(ScreenDrawingPictureMorph(from: closedLens, to: openLens, changeProgress: 0.7))
        #expect(abs(laterMorph.newNameProgress - 0.5) < 0.0001)
        let halfwayMorph = try #require(ScreenDrawingPictureMorph(from: closedLens, to: openLens, changeProgress: 0.5))
        #expect(abs(halfwayMorph.easedMotionProgress - 0.5) < 0.0001)
    }

    @Test func photoBrightensWithoutRewritingItsName() throws {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        let darkPhoto = ScreenDrawingMarkShape.node(rect: rect, text: "your photo", style: .box, iconSymbolName: "photo.fill", look: .dim)
        let brightPhoto = ScreenDrawingMarkShape.node(rect: rect, text: "your photo", style: .box, iconSymbolName: "photo.fill", look: .normal)
        let photoMorph = try #require(ScreenDrawingPictureMorph(from: darkPhoto, to: brightPhoto, changeProgress: 0.3))
        #expect(!photoMorph.isNameChanging)
        #expect(photoMorph.oldNameOpacity == 0)
        #expect(photoMorph.newNameProgress == 1)
        #expect(photoMorph.stateBeforeChange.photoDarkness == ScreenDrawingIllustrations.dimPhotoDarkness)
        let midway = photoMorph.stateBeforeChange.interpolated(
            to: ScreenDrawingIllustrations.state(forNodeText: "your photo", look: .normal),
            fraction: 0.5
        )
        #expect(abs(midway.photoDarkness - ScreenDrawingIllustrations.dimPhotoDarkness / 2) < 0.0001)
    }

    @Test func otherChangesKeepTheirFade() {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        let sun = ScreenDrawingMarkShape.node(rect: rect, text: "light", style: .box, iconSymbolName: "sun.max.fill", look: .normal)
        let dimSun = ScreenDrawingMarkShape.node(rect: rect, text: "light", style: .box, iconSymbolName: "sun.max.fill", look: .dim)
        let moon = ScreenDrawingMarkShape.node(rect: rect, text: "night", style: .box, iconSymbolName: "moon.fill", look: .normal)
        #expect(ScreenDrawingPictureMorph(from: sun, to: dimSun, changeProgress: 0.3) == nil)
        #expect(ScreenDrawingPictureMorph(from: sun, to: moon, changeProgress: 0.3) == nil)
    }
}
