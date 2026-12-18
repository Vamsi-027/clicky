//
//  SensitiveTextReuseTests.swift
//  leanring-buddyTests
//
//  Do it for me's secrets check reads only what changed since the last
//  look: which rows changed, which bands are read, when the whole display
//  is read instead, how old and new readings are put together. Also the
//  model thinking setting asked for in the Fast pace. No screen is read.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

struct SensitiveTextReuseTests {

    private func grayscalePicture(width: Int, height: Int, changingPixels changedPixels: [(column: Int, row: Int, value: Float)] = []) -> GrayscalePixelBuffer {
        var pixels = [Float](repeating: 100, count: width * height)
        for changedPixel in changedPixels {
            pixels[changedPixel.row * width + changedPixel.column] = changedPixel.value
        }
        return GrayscalePixelBuffer(width: width, height: height, pixels: pixels)
    }

    private func textLine(_ text: String, top: CGFloat, bottom: CGFloat) -> RecognizedTextLine {
        RecognizedTextLine(text: text, frameInDisplayPointsTopLeftOrigin: CGRect(x: 10, y: top, width: 120, height: bottom - top))
    }

    private func secretArea(top: CGFloat, bottom: CGFloat) -> SensitiveScreenArea {
        SensitiveScreenArea(kind: .secretKeyOrToken, displayIndex: 0, frameInDisplayPointsTopLeftOrigin: CGRect(x: 20, y: top, width: 60, height: bottom - top))
    }

    // MARK: Changed rows

    @Test func changedRowsCountAnySinglePixelButNotScalingNoise() {
        let pictureBefore = grayscalePicture(width: 4, height: 6)
        let pictureAfter = grayscalePicture(width: 4, height: 6, changingPixels: [
            (column: 3, row: 2, value: 160),
            (column: 0, row: 4, value: 30),
            (column: 1, row: 5, value: 120),
            // A difference of 5 is noise.
            (column: 2, row: 0, value: 105),
        ])
        #expect(SensitiveTextRereadPlanner.changedRowRuns(before: pictureBefore, after: pictureAfter) == [2...2, 4...5])
        #expect(SensitiveTextRereadPlanner.changedRowRuns(before: pictureBefore, after: pictureBefore) == [])
        #expect(SensitiveTextRereadPlanner.changedRowRuns(before: pictureBefore, after: grayscalePicture(width: 4, height: 7)) == nil)
    }

    // MARK: Plan

    @Test func planReadsWholeDisplayWithoutAComparableLastReading() {
        let displaySize = CGSize(width: 200, height: 400)
        let picture = grayscalePicture(width: 100, height: 200)
        let lastReading = SensitiveTextReadingOfDisplay(
            displayIndex: 0,
            displaySizeInPoints: displaySize,
            grayscalePicture: picture,
            recognizedTextLines: [],
            patternMatchAreas: []
        )

        #expect(SensitiveTextRereadPlanner.plan(lastReading: nil, displayIndex: 0, displaySizeInPoints: displaySize, currentGrayscalePicture: picture) == .readWholeDisplay)
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 1, displaySizeInPoints: displaySize, currentGrayscalePicture: picture) == .readWholeDisplay)
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 0, displaySizeInPoints: CGSize(width: 200, height: 300), currentGrayscalePicture: picture) == .readWholeDisplay)
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 0, displaySizeInPoints: displaySize, currentGrayscalePicture: nil) == .readWholeDisplay)
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 0, displaySizeInPoints: displaySize, currentGrayscalePicture: picture) == .reuseLastReading)
    }

    @Test func planReadsOnlyAPaddedFullWidthBandAroundAChange() {
        let displaySize = CGSize(width: 200, height: 400)
        let comparisonPictureSize = SensitiveTextRereadPlanner.comparisonPictureSize(forDisplaySizeInPoints: displaySize)
        #expect(comparisonPictureSize.width == 100)
        #expect(comparisonPictureSize.height == 200)
        let lastReading = SensitiveTextReadingOfDisplay(
            displayIndex: 0,
            displaySizeInPoints: displaySize,
            grayscalePicture: grayscalePicture(width: 100, height: 200),
            recognizedTextLines: [],
            patternMatchAreas: []
        )
        // Pixel row 100 = display points 200 to 202, padded by 24 above and below.
        let pictureWithOneChange = grayscalePicture(width: 100, height: 200, changingPixels: [(column: 50, row: 100, value: 0)])
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 0, displaySizeInPoints: displaySize, currentGrayscalePicture: pictureWithOneChange)
            == .readBands([CGRect(x: 0, y: 176, width: 200, height: 50)]))

        // Changes spread over most of the display: read it all.
        let changedPixels = stride(from: 0, to: 200, by: 10).map { rowIndex in (column: 0, row: rowIndex, value: Float(0)) }
        let pictureWithManyChanges = grayscalePicture(width: 100, height: 200, changingPixels: changedPixels)
        #expect(SensitiveTextRereadPlanner.plan(lastReading: lastReading, displayIndex: 0, displaySizeInPoints: displaySize, currentGrayscalePicture: pictureWithManyChanges) == .readWholeDisplay)
    }

    // MARK: Bands

    @Test func bandsGrowOverCutLinesAndMergeWhenClose() {
        let displaySize = CGSize(width: 300, height: 1000)
        let lastLines = [
            textLine("cut by the merged band", top: 190, bottom: 215),
            textLine("far away", top: 500, bottom: 520),
        ]
        let mergedBands = SensitiveTextRereadPlanner.bandsToRead(
            changedBandsInPoints: [CGRect(x: 0, y: 100, width: 300, height: 4), CGRect(x: 0, y: 170, width: 300, height: 4)],
            lastRecognizedTextLines: lastLines,
            displaySizeInPoints: displaySize
        )
        // 76...128 and 146...198 are 18 apart, so one band, grown to the line's bottom.
        #expect(mergedBands == [CGRect(x: 0, y: 76, width: 300, height: 139)])

        let separateBands = SensitiveTextRereadPlanner.bandsToRead(
            changedBandsInPoints: [CGRect(x: 0, y: 100, width: 300, height: 4), CGRect(x: 0, y: 400, width: 300, height: 4)],
            lastRecognizedTextLines: [],
            displaySizeInPoints: displaySize
        )
        #expect(separateBands == [CGRect(x: 0, y: 76, width: 300, height: 52), CGRect(x: 0, y: 376, width: 300, height: 52)])

        let bandAtTheTop = SensitiveTextRereadPlanner.bandsToRead(
            changedBandsInPoints: [CGRect(x: 0, y: 0, width: 300, height: 4)],
            lastRecognizedTextLines: [],
            displaySizeInPoints: displaySize
        )
        #expect(bandAtTheTop == [CGRect(x: 0, y: 0, width: 300, height: 28)])
    }

    @Test func combiningKeepsOldReadingOutsideTheBandsOnly() {
        let lineAbove = textLine("above", top: 10, bottom: 20)
        let oldLineInBand = textLine("old", top: 100, bottom: 116)
        let lastReading = SensitiveTextReadingOfDisplay(
            displayIndex: 0,
            displaySizeInPoints: CGSize(width: 300, height: 1000),
            grayscalePicture: grayscalePicture(width: 150, height: 500),
            recognizedTextLines: [lineAbove, oldLineInBand],
            patternMatchAreas: [secretArea(top: 12, bottom: 18), secretArea(top: 102, bottom: 110)]
        )
        let newLineInBand = textLine("new", top: 95, bottom: 111)
        let bandReading = SensitiveTextReading(
            patternMatchAreas: [secretArea(top: 96, bottom: 104)],
            recognizedTextLines: [newLineInBand]
        )

        let combinedReading = SensitiveTextRereadPlanner.combining(
            lastReading: lastReading,
            bandReadings: [bandReading],
            readBands: [CGRect(x: 0, y: 90, width: 300, height: 40)]
        )
        #expect(combinedReading.recognizedTextLines == [lineAbove, newLineInBand])
        #expect(combinedReading.patternMatchAreas.map(\.frameInDisplayPointsTopLeftOrigin.minY) == [12, 96])
    }

    // MARK: Model thinking

    @Test func fastPaceAsksForNoReasoningUntilTheModelRefusesIt() {
        let modelIdentifier = "test-model-for-least-reasoning-\(UUID().uuidString)"
        #expect(ComputerActionPace.fast.modelThinking == .least)
        #expect(ComputerActionPace.watch.modelThinking == .usual)
        #expect(ChatModelThinkingSettings.openAIReasoningEffort(for: .usual, model: modelIdentifier) == "low")
        #expect(ChatModelThinkingSettings.openAIReasoningEffort(for: .least, model: modelIdentifier) == "none")

        ChatModelThinkingSettings.rememberModelRejectsLeastReasoningEffort(modelIdentifier)
        #expect(ChatModelThinkingSettings.openAIReasoningEffort(for: .least, model: modelIdentifier) == "low")
    }
}
