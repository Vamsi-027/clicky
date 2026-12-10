//
//  PageTourTests.swift
//  leanring-buddyTests
//
//  Checks scroll and explain: which questions start a page tour, the
//  scrollTo(n) script line, and lining up two screenshots of a scrolled
//  page (made-up row fingerprints, no screen needed).
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct PageTourTests {

    // MARK: - Asking For A Tour

    @Test func reviewOfMyWebsiteStartsATour() {
        #expect(PageTourRequestDetector.isAskingForPageTour("How can I improve my portfolio website?"))
        #expect(PageTourRequestDetector.isAskingForPageTour("review this landing page"))
        #expect(PageTourRequestDetector.isAskingForPageTour("Explain this article to me"))
        #expect(PageTourRequestDetector.isAskingForPageTour("walk me through this page"))
        #expect(PageTourRequestDetector.isAskingForPageTour("can you scroll through and tell me what's wrong"))
        #expect(PageTourRequestDetector.isAskingForPageTour("give me feedback on the whole page"))
    }

    @Test func ordinaryQuestionsDontStartATour() {
        #expect(!PageTourRequestDetector.isAskingForPageTour("who is Virat Kohli"))
        #expect(!PageTourRequestDetector.isAskingForPageTour("where is the save button"))
        #expect(!PageTourRequestDetector.isAskingForPageTour("what does this error mean"))
        // A page noun without a review verb is just a question about it.
        #expect(!PageTourRequestDetector.isAskingForPageTour("is this page secure"))
    }

    // MARK: - Script Line

    @Test func parsesScrollTo() {
        #expect(ScreenDrawingLineParser.parse("scrollTo(3)") == .command(.scrollToPageScreen(screenNumber: 3)))
        #expect(ScreenDrawingLineParser.parse("scroll(screen: 2);") == .command(.scrollToPageScreen(screenNumber: 2)))
        #expect(ScreenDrawingCommand.scrollToPageScreen(screenNumber: 1).isMark == false)
    }

    // MARK: - Lining Up Screenshots

    /// A made-up page: each row's brightness depends on its position on
    /// the page, so any window onto it can be told apart.
    private func pageBrightness(atPageRow pageRow: Int, columnBlock: Int) -> Float {
        let wave = sin(Double(pageRow) * 0.37 + Double(columnBlock) * 0.9) + cos(Double(pageRow) * 0.11)
        return Float(128 + 60 * wave)
    }

    /// The fingerprint of a page area `rowCount` rows tall, scrolled
    /// `firstPageRow` rows down, with an optional sticky header.
    private func fingerprint(firstPageRow: Int, rowCount: Int, stickyHeaderRows: Int = 0) -> PageAreaRowFingerprint {
        var rowFeatures: [Float] = []
        for areaRow in 0..<rowCount {
            for columnBlock in 0..<PageAreaRowFingerprint.columnBlockCount {
                if areaRow < stickyHeaderRows {
                    rowFeatures.append(Float(30 + columnBlock))
                } else {
                    rowFeatures.append(pageBrightness(atPageRow: firstPageRow + areaRow, columnBlock: columnBlock))
                }
            }
        }
        return PageAreaRowFingerprint(rowCount: rowCount, rowFeatures: rowFeatures)
    }

    @Test func measuresHowFarThePageMoved() {
        let earlier = fingerprint(firstPageRow: 0, rowCount: 300)
        let later = fingerprint(firstPageRow: 240, rowCount: 300)
        let measuredShift = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
            from: earlier, to: later, expectedShiftInPoints: 480, maximumShiftInPoints: 600
        )
        // 240 rows of 2 points.
        #expect(measuredShift == 480)
    }

    @Test func aStickyHeaderDoesntHideTheScroll() {
        let earlier = fingerprint(firstPageRow: 0, rowCount: 300, stickyHeaderRows: 30)
        let later = fingerprint(firstPageRow: 200, rowCount: 300, stickyHeaderRows: 30)
        let measuredShift = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
            from: earlier, to: later, expectedShiftInPoints: 480, maximumShiftInPoints: 600
        )
        #expect(measuredShift == 400)
    }

    @Test func thePageNotMovingMeasuresZero() {
        let unchanged = fingerprint(firstPageRow: 50, rowCount: 300)
        #expect(PageScrollShiftEstimator.estimatedScrollShiftInPoints(
            from: unchanged, to: unchanged, expectedShiftInPoints: 480, maximumShiftInPoints: 600
        ) == 0)
    }

    @Test func measuresLandingSlightlyAbove() {
        // Playback landed 6 rows (12 points) above where the screenshot was taken.
        let stored = fingerprint(firstPageRow: 400, rowCount: 300)
        let landed = fingerprint(firstPageRow: 394, rowCount: 300)
        #expect(PageScrollShiftEstimator.estimatedScrollShiftInPoints(
            from: stored, to: landed, expectedShiftInPoints: 0, maximumShiftInPoints: 300
        ) == -12)
    }

    @Test func aPlainBackgroundBandStillMeasuresTheScroll() {
        // A page whose top and bottom thirds are one plain color, with
        // content only in the middle: the plain parts look unchanged after
        // scrolling, but must not be taken for a sticky header and footer.
        func plainBandFingerprint(firstPageRow: Int) -> PageAreaRowFingerprint {
            var rowFeatures: [Float] = []
            for areaRow in 0..<300 {
                let pageRow = firstPageRow + areaRow
                let isInsideContent = pageRow >= 250 && pageRow < 450
                for columnBlock in 0..<PageAreaRowFingerprint.columnBlockCount {
                    rowFeatures.append(isInsideContent ? pageBrightness(atPageRow: pageRow, columnBlock: columnBlock) : 20)
                }
            }
            return PageAreaRowFingerprint(rowCount: 300, rowFeatures: rowFeatures)
        }
        let measuredShift = PageScrollShiftEstimator.estimatedScrollShiftInPoints(
            from: plainBandFingerprint(firstPageRow: 0),
            to: plainBandFingerprint(firstPageRow: 120),
            expectedShiftInPoints: 240,
            maximumShiftInPoints: 600
        )
        #expect(measuredShift == 240)
    }

    @Test func identicalScreenshotsMeanTheEndOfThePage() {
        let bottom = fingerprint(firstPageRow: 900, rowCount: 300)
        #expect(PageScrollShiftEstimator.fingerprintsLookIdentical(bottom, bottom))
        #expect(!PageScrollShiftEstimator.fingerprintsLookIdentical(bottom, fingerprint(firstPageRow: 960, rowCount: 300)))
    }

    // MARK: - Marks follow the page

    @Test func marksMoveWithThePageWhenItLandsOff() {
        let ring = ScreenDrawingMarkShape.ring(rect: CGRect(x: 100, y: 200, width: 80, height: 30), label: "Contact")
        #expect(ring.offsetBy(dx: 0, dy: 12) == .ring(rect: CGRect(x: 100, y: 212, width: 80, height: 30), label: "Contact"))

        let trace = ScreenDrawingMarkShape.trace(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 5)], label: nil)
        #expect(trace.offsetBy(dx: 0, dy: -4) == .trace(points: [CGPoint(x: 0, y: -4), CGPoint(x: 10, y: 1)], label: nil))
    }
}
