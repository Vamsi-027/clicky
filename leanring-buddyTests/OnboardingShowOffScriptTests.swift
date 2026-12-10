//
//  OnboardingShowOffScriptTests.swift
//  leanring-buddyTests
//
//  Checks the onboarding tour's built-in show-off drawing (played when the
//  model can't write one) and the check that decides whether a model reply
//  is a usable show-off.
//

import CoreGraphics
import Foundation
import Testing
@testable import leanring_buddy

@MainActor
struct OnboardingShowOffScriptTests {

    private func makeScreenCapture(widthInPixels: Int, heightInPixels: Int, widthInPoints: Int, heightInPoints: Int) -> CompanionScreenCapture {
        CompanionScreenCapture(
            imageData: Data(),
            label: "",
            isCursorScreen: true,
            displayWidthInPoints: widthInPoints,
            displayHeightInPoints: heightInPoints,
            displayFrame: CGRect(x: 0, y: 0, width: widthInPoints, height: heightInPoints),
            screenshotWidthInPixels: widthInPixels,
            screenshotHeightInPixels: heightInPixels
        )
    }

    /// The lines between the ```draw fence and the closing fence.
    private func blockLines(of drawingScript: String) -> [String] {
        drawingScript
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
    }

    @Test func builtInShowOffIsAUsableDrawing() {
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1440, heightInPoints: 900)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)
        #expect(CompanionManager.isUsableOnboardingShowOffScript(builtInScript))
    }

    @Test func everyBuiltInShowOffLineIsADrawingCall() {
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1440, heightInPoints: 900)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)

        let scriptLines = blockLines(of: builtInScript)
        #expect(scriptLines.count >= 10)
        for scriptLine in scriptLines {
            guard case .command = ScreenDrawingLineParser.parse(scriptLine) else {
                Issue.record("not a drawing call: \(scriptLine)")
                continue
            }
        }
    }

    @Test func builtInStickyNotesStayOnScreen() {
        // A small screen: the three notes in a row must still fit.
        let screenCapture = makeScreenCapture(widthInPixels: 1024, heightInPixels: 640, widthInPoints: 1280, heightInPoints: 800)
        let builtInScript = CompanionManager.builtInOnboardingShowOffScript(for: screenCapture)

        let stickyNoteLines = blockLines(of: builtInScript).filter { $0.hasPrefix("sticky(") }
        #expect(stickyNoteLines.count == 3)
        for stickyNoteLine in stickyNoteLines {
            guard case .command(.sticky(let x, let y, _), _) = ScreenDrawingLineParser.parse(stickyNoteLine) else {
                Issue.record("sticky line didn't parse: \(stickyNoteLine)")
                continue
            }
            #expect(x >= 0 && x < 1024)
            #expect(y >= 0 && y < 640)
        }
    }

    @Test func plainReplyIsNotAUsableShowOff() {
        #expect(!CompanionManager.isUsableOnboardingShowOffScript("hi! i'm clicky, nice to meet you."))
    }

    @Test func drawingWithTooFewBeatsIsNotAUsableShowOff() {
        let shortDrawing = """
        ```draw
        say("hi there")
        ring(10, 10, 100, 20, "title")
        ```
        """
        #expect(!CompanionManager.isUsableOnboardingShowOffScript(shortDrawing))
    }
}
